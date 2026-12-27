open Assemble_plan

let pasta_hint =
  "  network.mode is \"pasta\", which needs Podman 4.4 or later with passt \
   installed.\n\
  \  If pasta is unavailable, set network.mode to \"bridge\" or remove it in \
   .deco/config.toml."

type runner =
  Process.output -> string list -> (Process.result, Process.error) result

type cause =
  | Planning of string
  | Podman of Podman.error
  | Conflict of string
  | Runtime of string
  | Hook of Hook.failure

type error = { cause : cause; completed : string list }

type outcome = {
  image_id : string;
  container_id : string;
  created : bool;
  started : bool;
}

let compatibility = Container_runtime.compatibility
let step argv = String.concat " " (List.filteri (fun i _ -> i < 3) argv)
let stopped_step = step (Podman_command.stop "")
let container_removed_step = step (Podman_command.remove_container "")
let image_removed_step = step (Podman_command.remove_image "")
let volume_created_step = step (Podman_command.create_volume ~labels:[] "")
let created_step = step [ "podman"; "--remote=false"; "create" ]
let built_step = step [ "podman"; "--remote=false"; "build" ]

let run ?now ?execute ?read_many
    ?(probe = fun () -> Container_runtime.local_selinux ()) ?hook
    ?(warn = fun (_ : string) -> ()) ?(on_ready = fun (_ : outcome) -> Ok ())
    ?(on_image = fun (_ : Podman.image) -> ())
    ?(root_gone = Ownership.root_gone)
    ?(on_moved = fun (_ : Remove.moved) -> ()) loaded =
  let concurrent = Option.is_some read_many || Option.is_none execute in
  let injected = execute in
  let execute =
    Option.value ~default:(fun output argv -> Process.run ~output argv) execute
  in
  let read_many =
    match (read_many, injected) with
    | Some batch, _ -> batch
    | None, Some _ -> List.map (execute Process.Capture)
    | None, None -> fun commands -> Process.run_many commands
  in
  let prefetched = ref [] in
  let completed = ref [] in
  let fail cause = Error { cause; completed = List.rev !completed } in
  let ( let* ) result f =
    match result with Ok x -> f x | Error e -> Error e
  in
  let read argv =
    match List.assoc_opt argv !prefetched with
    | Some r ->
        prefetched := List.remove_assoc argv !prefetched;
        r
    | None -> execute Process.Capture argv
  in
  let selinux = Container_runtime.make_selinux_resolver ~run:read ~probe () in
  let check image container =
    match
      Container_runtime.check_compatibility ~selinux loaded image container
    with
    | Ok () -> Ok ()
    | Error (Container_runtime.Conflict e) -> fail (Conflict e)
    | Error (Container_runtime.Podman e) -> fail (Podman e)
  in
  let mutation output argv =
    match execute output argv with
    | Error e -> fail (Runtime (e.operation ^ ": " ^ e.message))
    | Ok r -> (
        match r.status with
        | Unix.WEXITED 0 ->
            completed := step argv :: !completed;
            Ok r
        | _ -> fail (Runtime (Podman.message r)))
  in
  let* plan =
    match Assemble_plan.make loaded with
    | Ok p -> Ok p
    | Error e -> fail (Planning e)
  in
  let own resource labels =
    match Container_runtime.verify_ownership loaded resource labels with
    | Ok () -> Ok ()
    | Error (Container_runtime.Conflict e) -> fail (Conflict e)
    | Error (Container_runtime.Podman e) -> fail (Podman e)
  in
  (* The container is named by its configured name even in the steps that
     inspect it by ID: those inspect the container assemble just created under
     that name, and the name is what a recovery hint should show. *)
  let image_resource = Container_runtime.Image plan.Assemble_plan.image_name
  and container_resource =
    Container_runtime.Container loaded.Config_loader.effective.container.name
  in
  let own_image = own image_resource
  and own_container = own container_resource in
  (* The initial inspections also accept a resource left by a moved copy of
     the project whose old root is gone, recording its old root; it is
     replaced before anything else changes. *)
  let image_moved = ref None and container_moved = ref None in
  let own_or_moved found resource labels =
    match
      Container_runtime.verify_ownership_or_moved ~run:read ~root_gone loaded
        resource labels
    with
    | Ok moved ->
        found := moved;
        Ok ()
    | Error (Container_runtime.Conflict e) -> fail (Conflict e)
    | Error (Container_runtime.Podman e) -> fail (Podman e)
  in
  (* The planned command for [operation] with its placeholders resolved. The
     plan holds every operation exactly once, so the lookup cannot fail. *)
  let command ?(image_id = "") ?(container_id = "") operation =
    let step =
      List.find
        (fun (step : Assemble_plan.step) -> step.operation = operation)
        plan.steps
    in
    Assemble_plan.resolve ?now ~image_id ~container_id step.command
  in
  (* Before any mutation, the resources found must fit together. Ownership was
     already verified when each one was inspected. *)
  let ready image container =
    match (image, container) with
    | None, Some _ ->
        fail (Conflict "Existing container has no configured image")
    | Some i, Some (c : Podman.container) ->
        let* () = check i c in
        if Container_runtime.supported_state c.state then Ok ()
        else fail (Conflict "Unsupported container state")
    | _ -> Ok ()
  in
  (* A failed read is ambiguous before anything has changed: Podman itself may
     be down. After a mutation it is reported as it is. *)
  let read_failure ~initial message =
    if initial then
      match Podman.info ~run:read () with
      | Error e -> fail (Podman e)
      | Ok _ -> fail (Runtime message)
    else fail (Runtime message)
  in
  (* Inspect with a planned command. [Ok None] means the resource is absent;
     a non-zero inspect falls back to an existence check to tell absence from
     failure. Ownership is verified for every resource found. *)
  let inspect ~initial ~operation ~decode ~lookup ~owned argv =
    let* r =
      match read argv with
      | Ok r -> Ok r
      | Error e -> read_failure ~initial (e.Process.operation ^ ": " ^ e.message)
    in
    if r.Process.status = Unix.WEXITED 0 then
      let* x =
        match decode r.stdout with
        | Ok x -> Ok x
        | Error message ->
            fail (Podman (Invalid_response { operation; message }))
      in
      let* () = owned x in
      Ok (Some x)
    else
      let name = List.hd (List.rev argv) in
      let run command = if command = argv then Ok r else read command in
      match lookup ~run name with
      | Ok Podman.Absent -> Ok None
      (* Not expected: the lookup replays this failed inspection. *)
      | Ok (Podman.Present _) ->
          read_failure ~initial "Resource missing after mutation"
      | Error (Podman.Runtime { message; _ }) -> read_failure ~initial message
      | Error e -> fail (Podman e)
  in
  let inspect_image ~initial =
    inspect ~initial ~operation:"image inspect" ~decode:Podman.decode_image
      ~lookup:(fun ~run name -> Podman.inspect_image ~run name)
      ~owned:(fun (i : Podman.image) ->
        if initial then own_or_moved image_moved image_resource i.labels
        else own_image i.labels)
  in
  let inspect_container ~initial =
    inspect ~initial ~operation:"container inspect"
      ~decode:Podman.decode_container
      ~lookup:(fun ~run name -> Podman.inspect_container ~run name)
      ~owned:(fun (c : Podman.container) ->
        if initial then own_or_moved container_moved container_resource c.labels
        else own_container c.labels)
  in
  let in_use (users : Podman.container_summary list) =
    Conflict
      ("Image "
      ^ Terminal_text.escape plan.Assemble_plan.image_name
      ^ " left at another root is still used by other containers: "
      ^ String.concat ", "
          (List.map
             (fun (c : Podman.container_summary) ->
               Terminal_text.escape
                 (match c.names with name :: _ -> name | [] -> c.id))
             users)
      ^ "\n  Remove them, or run deco remove --force --keep-volumes.")
  in
  (* Before anything changes: a moved image that will be removed must not be
     used by any container but the project container, which is removed with
     it. *)
  let check_moved_image_users image container =
    match (!image_moved, image) with
    | Some _, Some (i : Podman.image) -> (
        let project =
          match container with
          | Some (c : Podman.container) -> [ c.id ]
          | None -> []
        in
        match Podman.list_containers ~run:read () with
        | Error e -> fail (Podman e)
        | Ok containers -> (
            match
              List.filter
                (fun (c : Podman.container_summary) ->
                  c.image_id = i.id && not (List.mem c.id project))
                containers
            with
            | [] -> Ok ()
            | users -> fail (in_use users)))
    | (None | Some _), _ -> Ok ()
  in
  (* Remove what a moved copy left, keeping named volumes: the container,
     whether moved or owned, and the image only if it is the moved resource.
     An owned container is removed as [remove] removes it, running
     [pre_stop], because it must be recreated from the rebuilt image; a moved
     one is stopped without hooks. On success the container is gone, so the
     result is [(image, None)] when the image was kept and [(None, None)]
     when it was removed. On failure only the stop and the container and
     image removals can have completed: volumes are kept and dependents are
     never touched without [force]. *)
  let replace_moved image =
    let keep_image = !image_moved = None in
    (* Recorded as [mutation] records the same commands. *)
    let record (m : Remove.mutation) =
      match m with
      | Remove.Stop_container -> completed := stopped_step :: !completed
      | Remove_container -> completed := container_removed_step :: !completed
      | Remove_image -> completed := image_removed_step :: !completed
      | Remove_volume | Stop_dependent | Remove_dependent -> ()
    in
    match
      Remove.run ~run:(execute Process.Capture) ~accept_moved:true
        ~keep_volumes:true ~root_gone ~on_moved ?hook ~warn loaded ~keep_image
    with
    | Ok (o : Remove.outcome) ->
        if o.stopped then record Stop_container;
        if o.container_removed then record Remove_container;
        if o.image_removed then record Remove_image;
        Ok ((if keep_image then image else None), None)
    | Error error -> (
        List.iter record error.completed;
        match error.cause with
        | Remove.Planning e -> fail (Planning e)
        | Podman e -> fail (Podman e)
        | Conflict e -> fail (Conflict e)
        | Runtime e -> fail (Runtime e)
        | Hook failure -> fail (Hook failure)
        (* Checked before, unless a container started using the image
           since. *)
        | Image_in_use users -> fail (in_use users))
  in
  (* Only the initial inspections may find a resource absent. *)
  let present = function
    | Some x -> Ok x
    | None -> fail (Runtime "Resource missing after mutation")
  in
  let created_id (r : Process.result) =
    let id = String.trim r.stdout in
    if
      String.length id = 64
      && String.for_all
           (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false)
           id
    then Ok id
    else fail (Runtime "Invalid created container ID")
  in
  let availability argv =
    let* r =
      match read argv with
      | Ok r -> Ok r
      | Error e -> fail (Podman (Podman.unavailable e))
    in
    if r.status <> Unix.WEXITED 0 then
      fail (Podman (Unavailable (Podman.message r)))
    else (
      (if concurrent then
         let commands = [ command Image_inspect; command Container_inspect ] in
         prefetched := List.combine commands (read_many commands));
      Ok ())
  in
  (* Re-inspect the container after creating or starting it: it must still be
     the same container, owned and compatible with the image. *)
  let inspect_after_mutation ~image ~id ~running argv =
    let* c = Result.bind (inspect_container ~initial:false argv) present in
    let* () =
      if c.Podman.id <> id then fail (Conflict "Container ID differs")
      else Ok ()
    in
    let* () = check image c in
    if running && c.state <> "running" then
      fail (Runtime "Container is not running after start")
    else Ok c
  in
  let ensure_image = function
    | Some image -> Ok image
    | None ->
        let* _ = mutation Process.Inherit (command Build) in
        Result.bind
          (inspect_image ~initial:false (command Built_inspect))
          present
  in
  (* Returns the container and whether it was created. *)
  let ensure_container volumes (image : Podman.image) = function
    | Some container -> Ok (container, false)
    | None ->
        (* Podman would create the container without capabilities the image's
           label excludes; refuse before creating anything. *)
        let* () =
          match Container_runtime.unapplied_capabilities loaded image with
          | None -> Ok ()
          | Some message -> fail (Conflict message)
        in
        (* Podman would create a missing named volume itself, without
           ownership labels; create each one first and verify it. *)
        let* () =
          List.fold_left
            (fun acc (name, presence) ->
              let* () = acc in
              match presence with
              | Podman.Present _ -> Ok ()
              | Podman.Absent ->
                  let* _ =
                    mutation Process.Capture
                      (List.assoc name plan.Assemble_plan.volumes)
                  in
                  Ok ())
            (Ok ()) volumes
        in
        let* () =
          if List.for_all (fun (_, p) -> p <> Podman.Absent) volumes then Ok ()
          else
            match Container_runtime.inspect_owned_volumes ~run:read loaded with
            | Ok after ->
                if List.exists (fun (_, p) -> p = Podman.Absent) after then
                  fail (Runtime "Volume missing after creation")
                else Ok ()
            | Error (Container_runtime.Conflict e) -> fail (Conflict e)
            | Error (Container_runtime.Podman e) -> fail (Podman e)
        in
        Option.iter warn (Assemble_plan.unprotected_git loaded);
        let* r =
          match
            mutation Process.Capture (command ~image_id:image.id Create)
          with
          | Error ({ cause = Runtime message; _ } as e)
            when loaded.effective.network.mode = Some Config.Pasta ->
              Error { e with cause = Runtime (message ^ "\n" ^ pasta_hint) }
          | result -> result
        in
        let* id = created_id r in
        let* container =
          inspect_after_mutation ~image ~id ~running:false
            (command ~container_id:id Created_inspect)
        in
        Ok (container, true)
  in
  (* Returns the container and whether it was started. *)
  let ensure_running image (container : Podman.container) =
    if container.state = "running" then Ok (container, false)
    else
      let id = container.id in
      let* _ = mutation Process.Capture (command ~container_id:id Start) in
      let* container =
        inspect_after_mutation ~image ~id ~running:true
          (command ~container_id:id Started_inspect)
      in
      Ok (container, true)
  in
  let* () = availability (command Availability) in
  (* Podman must be able to apply every configured limit; none is dropped. *)
  let* () =
    match Container_runtime.check_resources ~run:read loaded with
    | Ok [] -> Ok ()
    | Ok problems -> fail (Planning (String.concat "; " problems))
    | Error e -> fail (Podman e)
  in
  let* image = inspect_image ~initial:true (command Image_inspect) in
  let* container =
    inspect_container ~initial:true (command Container_inspect)
  in
  let moved = !image_moved <> None || !container_moved <> None in
  (* A container that is about to be replaced need not fit the image. *)
  let* () = if moved then Ok () else ready image container in
  (* Every configured named volume must be missing or owned, whether or not a
     container will be created. *)
  let* volumes =
    match Container_runtime.inspect_owned_volumes ~run:read loaded with
    | Ok volumes -> Ok volumes
    | Error (Container_runtime.Conflict e) -> fail (Conflict e)
    | Error (Container_runtime.Podman e) -> fail (Podman e)
  in
  (* Podman reports a missing secret only when creating the container, after
     a build, and a missing image mount source only when starting it; check
     both before building anything. *)
  let* () =
    if Option.is_some container && not moved then Ok ()
    else
      match
        Result.bind (Container_runtime.check_secrets ~run:read loaded)
          (fun () -> Container_runtime.check_image_sources ~run:read loaded)
      with
      | Ok () -> Ok ()
      | Error (Container_runtime.Conflict e) -> fail (Conflict e)
      | Error (Container_runtime.Podman e) -> fail (Podman e)
  in
  let* () = check_moved_image_users image container in
  let* image, container =
    if moved then replace_moved image else Ok (image, container)
  in
  let* image = ensure_image image in
  (* A container that an earlier run created but never started still owes
     post_create. *)
  let fresh =
    match container with
    | Some (c : Podman.container) -> Container_runtime.never_started c.state
    | None -> true
  in
  let* container, created = ensure_container volumes image container in
  let* container, started = ensure_running image container in
  let outcome =
    { image_id = image.id; container_id = container.id; created; started }
  in
  let* () =
    match on_ready outcome with Ok () -> Ok () | Error cause -> fail cause
  in
  on_image image;
  (* Hooks run in the verified running container: post_create on its first
     start, then post_start after any start. *)
  let run_hook name =
    match Hook.run ?run:hook loaded ~container_id:container.id name with
    | Ok () -> Ok ()
    | Error failure -> fail (Hook failure)
  in
  let* () = if fresh then run_hook Hook.Post_create else Ok () in
  let* () = if started then run_hook Hook.Post_start else Ok () in
  Ok outcome
