type mutation =
  | Stop_container
  | Remove_container
  | Remove_volume
  | Stop_dependent
  | Remove_dependent
  | Remove_image

type outcome = {
  stopped : bool;
  container_removed : bool;
  volumes_removed : string list;
  image_removed : bool;
}

type cause =
  | Planning of string
  | Podman of Podman.error
  | Conflict of string
  | Runtime of string
  | Image_in_use of Podman.container_summary list
  | Hook of Hook.failure

type error = { cause : cause; completed : mutation list }
type dependent = { id : string; names : string list; managed : bool }

let run ?run ?read_many ?(hooks = true) ?(keep_volumes = false) ?(force = false)
    ?(on_dependent = fun _ -> ()) ?hook ?warn loaded ~keep_image =
  let injected_run = run in
  let run = Option.value ~default:(fun argv -> Process.run argv) run in
  let completed = ref [] in
  let fail cause = Error { cause; completed = List.rev !completed } in
  let ( let* ) r f = match r with Ok x -> f x | Error e -> Error e in
  let wrap = function Ok x -> Ok x | Error e -> fail (Podman e) in
  let owned = function
    | Ok x -> Ok x
    | Error (Container_runtime.Podman e) -> fail (Podman e)
    | Error (Container_runtime.Conflict e) -> fail (Conflict e)
  in
  let container ?container_id () =
    owned (Container_runtime.inspect_owned_container ~run ?container_id loaded)
  in
  let image () = owned (Container_runtime.inspect_owned_image ~run loaded) in
  let mutate operation command =
    match run command with
    | Error e -> fail (Runtime (e.operation ^ ": " ^ e.message))
    | Ok r when r.Process.status = Unix.WEXITED 0 ->
        completed := operation :: !completed;
        Ok ()
    | Ok r -> fail (Runtime (Podman.message r))
  in
  let* plan =
    match Remove_plan.make ~hooks ~keep_volumes ~force loaded ~keep_image with
    | Ok p -> Ok p
    | Error e -> fail (Planning e)
  in
  let commands =
    [
      Podman_command.version;
      Podman_command.inspect "container" plan.container_name;
    ]
    @
    match plan.image_reference with
    | None -> []
    | Some reference -> [ Podman_command.inspect "image" reference ]
  in
  let* initial_run =
    wrap (Container_runtime.preflight ?run:injected_run ?read_many commands)
  in
  let* () = wrap (Podman.available ~run:initial_run ()) in
  let* initial_container =
    owned (Container_runtime.inspect_owned_container ~run:initial_run loaded)
  in
  let* initial_image =
    if keep_image then Ok Podman.Absent
    else owned (Container_runtime.inspect_owned_image ~run:initial_run loaded)
  in
  (* Every named volume must be missing or owned; those to remove must not be
     used by any container but the project container, which is removed
     first. *)
  let* existing_volumes =
    owned (Container_runtime.inspect_owned_volumes ~run loaded)
  in
  let volumes_to_remove =
    if keep_volumes then []
    else
      List.filter_map
        (function
          | name, Podman.Present _ -> Some name | _, Podman.Absent -> None)
        existing_volumes
  in
  let* () =
    owned
      (Container_runtime.check_volume_users ~run
         ~except:
           (match initial_container with
           | Podman.Present (c : Podman.container) -> [ c.id ]
           | Absent -> [])
         volumes_to_remove)
  in
  let* stopped, container_removed =
    match initial_container with
    | Podman.Absent -> Ok (false, false)
    | Present c -> (
        let* stopped =
          match
            Stop.run ~run ~container_id:c.id ~check_availability:false ~hooks
              ?hook ?warn loaded
          with
          | Ok outcome ->
              if outcome.Stop.stopped then
                completed := Stop_container :: !completed;
              Ok outcome.stopped
          | Error e ->
              if e.Stop.stop_completed then
                completed := Stop_container :: !completed;
              fail
                (match e.cause with
                | Stop.Planning s -> Planning s
                | Stop.Podman e -> Podman e
                | Stop.Conflict s -> Conflict s
                | Stop.Runtime s -> Runtime s
                | Stop.Hook failure -> Hook failure)
        in
        let* current = container ~container_id:c.id () in
        match current with
        | Podman.Absent -> Ok (stopped, false)
        | Present current -> (
            if current.id <> c.id then
              fail (Conflict "Container ID changed before removal")
            else if
              current.state = "running"
              || not (Container_runtime.supported_state current.state)
            then fail (Conflict "Container is not stopped")
            else
              let* () =
                mutate Remove_container
                  (Command_plan.resolve ~image_id:"" ~container_id:c.id
                     plan.remove_container)
              in
              let* remaining = container ~container_id:c.id () in
              match remaining with
              | Podman.Absent -> Ok (stopped, true)
              | Present _ -> fail (Runtime "Container remains after removal")))
  in
  let* volumes_removed =
    List.fold_left
      (fun acc name ->
        let* removed = acc in
        let* () = mutate Remove_volume (Podman_command.remove_volume name) in
        match Podman.inspect_volume ~run name with
        | Ok Podman.Absent -> Ok (removed @ [ name ])
        | Ok (Podman.Present _) -> fail (Runtime "Volume remains after removal")
        | Error e -> fail (Podman e))
      (Ok []) volumes_to_remove
  in
  let* image_removed =
    match initial_image with
    | Podman.Absent -> Ok false
    | Present i -> (
        let dependents () =
          let* containers = wrap (Podman.list_containers ~run ()) in
          Ok
            (List.filter
               (fun (c : Podman.container_summary) -> c.image_id = i.id)
               containers
            |> List.sort (fun (a : Podman.container_summary) b ->
                String.compare a.id b.id))
        in
        (* With [force], each dependent is announced, then stopped and removed
           by ID without hooks: its configuration and trust are unknown. One
           that has gone when a command fails is skipped. The listing is
           repeated afterwards, so a dependent that remains or appeared
           meanwhile still retains the image. *)
        let* found = dependents () in
        let* remaining =
          if found = [] || not force then Ok found
          else
            let* () =
              List.fold_left
                (fun acc (c : Podman.container_summary) ->
                  let* () = acc in
                  on_dependent
                    {
                      id = c.id;
                      names = c.names;
                      managed = List.mem ("dev.deco.managed", "true") c.labels;
                    };
                  let unless_gone = function
                    | Ok () -> Ok true
                    | Error e -> (
                        match Podman.container_exists ~run c.id with
                        | Ok false -> Ok false
                        | Ok true | Error _ -> Error e)
                  in
                  let* present =
                    unless_gone
                      (mutate Stop_dependent (Podman_command.stop c.id))
                  in
                  if not present then Ok ()
                  else
                    let* _ =
                      unless_gone
                        (mutate Remove_dependent
                           (Podman_command.remove_container c.id))
                    in
                    Ok ())
                (Ok ()) found
            in
            dependents ()
        in
        if remaining <> [] then fail (Image_in_use remaining)
        else
          let* current = image () in
          match current with
          | Podman.Absent -> Ok false
          | Present current -> (
              if current.id <> i.id then
                fail (Conflict "Image ID changed before removal")
              else
                let command = Option.get plan.remove_image in
                let* () =
                  mutate Remove_image
                    (Command_plan.resolve ~image_id:i.id ~container_id:""
                       command)
                in
                let* remaining = wrap (Podman.inspect_image ~run i.id) in
                match remaining with
                | Podman.Absent -> Ok true
                | Present _ -> fail (Runtime "Image remains after removal")))
  in
  Ok { stopped; container_removed; volumes_removed; image_removed }
