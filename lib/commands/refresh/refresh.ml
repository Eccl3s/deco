type mutation =
  | Stop_container
  | Remove_container
  | Remove_volume
  | Build_image
  | Create_volume
  | Create_container
  | Start_container

type outcome = {
  stopped : bool;
  container_removed : bool;
  image_rebuilt : bool;
  image_id : string;
  container_id : string;
}

type cause =
  | Planning of string
  | Podman of Podman.error
  | Conflict of string
  | Runtime of string
  | Container_appeared
  | Hook of Hook.failure

type error = { cause : cause; completed : mutation list }

type progress =
  | Image_rebuilt
  | Image_kept
  | Container_removed of { stopped : bool }
  | No_container
  | Volumes_removed of string list
  | Container_started

let run ?now ?execute ?read_many ?probe ?hook ?warn
    ?(progress = fun (_ : progress) -> ()) ?(volumes = false)
    ?(root_gone = Ownership.root_gone)
    ?(on_moved = fun (_ : Remove.moved) -> ()) (loaded : Config_loader.t)
    ~keep_image =
  let injected = execute in
  let execute =
    Option.value ~default:(fun output argv -> Process.run ~output argv) execute
  in
  let capture argv = execute Process.Capture argv in
  let completed = ref [] in
  let record mutation = completed := mutation :: !completed in
  let fail cause = Error { cause; completed = List.rev !completed } in
  let ( let* ) r f = match r with Ok x -> f x | Error e -> Error e in
  let owned = function
    | Ok x -> Ok x
    | Error (Container_runtime.Podman e) -> fail (Podman e)
    | Error (Container_runtime.Conflict e) -> fail (Conflict e)
  in
  let* plan =
    match Refresh_plan.make ~volumes loaded ~keep_image with
    | Ok plan -> Ok plan
    | Error e -> fail (Planning e)
  in
  (* Every refusal is decided here, before any resource changes. *)
  let* initial =
    match
      Container_runtime.preflight
        ?run:(Option.map (fun _ -> capture) injected)
        ?read_many
        [
          Podman_command.version;
          Podman_command.inspect "container" plan.container_name;
          Podman_command.inspect "image" plan.image_reference;
        ]
    with
    | Ok reader -> Ok reader
    | Error e -> fail (Podman e)
  in
  let* () =
    match Podman.available ~run:initial () with
    | Ok () -> Ok ()
    | Error e -> fail (Podman e)
  in
  (* A limit Podman cannot apply would fail only after the old container is
     gone; refuse it first, and never drop it. *)
  let* () =
    match Container_runtime.check_resources ~run:capture loaded with
    | Ok [] -> Ok ()
    | Ok problems -> fail (Planning (String.concat "; " problems))
    | Error e -> fail (Podman e)
  in
  (* A container or image left by a moved copy of the project whose old root
     is gone is replaced like an owned one; the moved container is stopped
     without hooks. *)
  let* container =
    owned
      (Container_runtime.inspect_removable_container ~run:initial ~root_gone
         loaded)
  in
  let* image =
    owned
      (Container_runtime.inspect_removable_image ~run:initial ~root_gone loaded)
  in
  let* () =
    match image with
    | Podman.Absent when keep_image ->
        fail
          (Conflict
             "Configured image is missing; run deco refresh without \
              --keep-image")
    | Present { moved_from = Some old_root; _ } when keep_image ->
        fail
          (Conflict
             ("Image "
             ^ Terminal_text.escape plan.image_reference
             ^ " was left by this project at "
             ^ Terminal_text.escape old_root
             ^ ", which no longer exists; run deco refresh without \
                --keep-image to rebuild it"))
    | Absent | Present _ -> Ok ()
  in
  let container =
    match container with
    | Podman.Absent -> Podman.Absent
    | Present { resource; _ } -> Present resource
  and image =
    match image with
    | Podman.Absent -> Podman.Absent
    | Present { resource; _ } -> Present resource
  in
  (* The replacement needs every secret and image mount source; check before
     building or removing anything. *)
  let* () = owned (Container_runtime.check_secrets ~run:capture loaded) in
  let* () = owned (Container_runtime.check_image_sources ~run:capture loaded) in
  (* Every named volume must be missing or owned; those --volumes removes must
     not be used by any container but the one being replaced. *)
  let* existing_volumes =
    owned (Container_runtime.inspect_owned_volumes ~run:capture loaded)
  in
  let removed_volumes =
    if volumes then
      List.filter_map
        (function
          | name, Podman.Present _ -> Some name | _, Podman.Absent -> None)
        existing_volumes
    else []
  in
  let* () =
    owned
      (Container_runtime.check_volume_users ~run:capture
         ~except:
           (match container with
           | Podman.Present (c : Podman.container) -> [ c.id ]
           | Absent -> [])
         removed_volumes)
  in
  let stale =
    match image with
    | Podman.Absent -> false
    | Present (i : Podman.image) -> (
        let now = Option.value ~default:Unix.gettimeofday now () in
        match
          Image_age.of_labels ~now ~max_age:loaded.effective.image.max_age
            i.labels
        with
        | Built { stale; _ } -> stale
        | Unknown -> false)
  in
  let build =
    match plan.stale_build with
    | Some build when stale -> Some build
    | Some _ | None -> plan.build
  in
  (* Build first: the old container keeps running, and a failed build leaves
     it unchanged. [image] becomes the image the replacement will use. *)
  let* image =
    match build with
    | None -> Ok image
    | Some build -> (
        let* () =
          match
            execute Process.Inherit
              (Command_plan.resolve ?now ~image_id:"" ~container_id:"" build)
          with
          | Error e -> fail (Runtime (e.operation ^ ": " ^ e.message))
          | Ok r when r.status = Unix.WEXITED 0 ->
              record Build_image;
              Ok ()
          | Ok r -> fail (Runtime ("Image build failed: " ^ Podman.message r))
        in
        let* rebuilt =
          owned (Container_runtime.inspect_owned_image ~run:capture loaded)
        in
        match rebuilt with
        | Podman.Present _ -> Ok rebuilt
        | Absent -> fail (Runtime "Image is missing after build"))
  in
  (* Assemble refuses this too, but only after the old container is gone. *)
  let* () =
    match image with
    | Podman.Absent -> Ok ()
    | Present image -> (
        match Container_runtime.unapplied_capabilities loaded image with
        | None -> Ok ()
        | Some message -> fail (Conflict message))
  in
  progress (if Option.is_some plan.build then Image_rebuilt else Image_kept);
  let* stopped, container_removed =
    match container with
    | Podman.Absent -> Ok (false, false)
    | Present _ -> (
        match
          Remove.run ~run:capture ?hook ?warn ~keep_volumes:true
            ~accept_moved:true ~root_gone ~on_moved loaded ~keep_image:true
        with
        | Ok outcome ->
            if outcome.stopped then record Stop_container;
            if outcome.container_removed then record Remove_container;
            Ok (outcome.stopped, outcome.container_removed)
        | Error error ->
            List.iter
              (function
                | Remove.Stop_container -> record Stop_container
                | Remove_container -> record Remove_container
                | Remove_volume | Stop_dependent | Remove_dependent
                | Remove_image ->
                    ())
              error.completed;
            fail
              (match error.cause with
              | Remove.Planning e -> Planning e
              | Podman e -> Podman e
              | Conflict e -> Conflict e
              | Runtime e -> Runtime e
              | Image_in_use _ -> Conflict "Image is in use"
              | Hook failure -> Hook failure))
  in
  progress
    (if container_removed then Container_removed { stopped } else No_container);
  let* () =
    List.fold_left
      (fun acc name ->
        let* () = acc in
        let* () =
          match capture (Podman_command.remove_volume name) with
          | Error e -> fail (Runtime (e.operation ^ ": " ^ e.message))
          | Ok r when r.status = Unix.WEXITED 0 ->
              record Remove_volume;
              Ok ()
          | Ok r -> fail (Runtime (Podman.message r))
        in
        match Podman.inspect_volume ~run:capture name with
        | Ok Podman.Absent -> Ok ()
        | Ok (Podman.Present _) -> fail (Runtime "Volume remains after removal")
        | Error e -> fail (Podman e))
      (Ok ()) removed_volumes
  in
  if removed_volumes <> [] then progress (Volumes_removed removed_volumes);
  (* The replacement is recorded and reported as soon as it is running, so a
     failed hook after it is reported against a started container. A container
     that appeared after the removal was reused by assemble rather than
     created; it is refused before any hook runs. *)
  let ready = ref false and appeared = ref false in
  let on_ready (outcome : Assemble.outcome) =
    ready := true;
    if not outcome.created then (
      appeared := true;
      if outcome.started then record Start_container;
      Error (Assemble.Conflict "Container appeared"))
    else (
      record Create_container;
      if outcome.started then record Start_container;
      progress Container_started;
      Ok ())
  in
  match
    Assemble.run ?now ?execute:injected ?read_many ?probe ?hook ?warn ~on_ready
      ~root_gone ~on_moved loaded
  with
  | Ok outcome ->
      Ok
        {
          stopped;
          container_removed;
          image_rebuilt = Option.is_some plan.build;
          image_id = outcome.image_id;
          container_id = outcome.container_id;
        }
  | Error _ when !appeared -> fail Container_appeared
  | Error error ->
      if not !ready then
        List.iter
          (fun command ->
            match String.split_on_char ' ' command with
            | [ "podman"; "--remote=false"; "build" ] -> record Build_image
            | [ "podman"; "--remote=false"; "volume" ] -> record Create_volume
            | [ "podman"; "--remote=false"; "create" ] ->
                record Create_container
            | [ "podman"; "--remote=false"; "start" ] -> record Start_container
            | _ -> ())
          error.completed;
      fail
        (match error.cause with
        | Assemble.Planning e -> Planning e
        | Podman e -> Podman e
        | Conflict e -> Conflict e
        | Runtime e -> Runtime e
        | Hook failure -> Hook failure)
