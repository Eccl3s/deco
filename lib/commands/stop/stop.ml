type outcome = {
  container_id : string;
  stopped : bool;
  moved_from : string option;
}

type cause =
  | Planning of string
  | Podman of Podman.error
  | Conflict of string
  | Runtime of string
  | Hook of Hook.failure

type error = { cause : cause; stop_completed : bool }

let run ?run ?read_many ?container_id ?(check_availability = true)
    ?(hooks = true) ?(root_gone = Ownership.root_gone) ?hook
    ?(warn = fun (_ : string) -> ()) loaded =
  let injected_run = run in
  let run = Option.value ~default:(fun argv -> Process.run argv) run in
  let stop_completed = ref false in
  let fail cause = Error { cause; stop_completed = !stop_completed } in
  let ( let* ) r f = match r with Ok x -> f x | Error e -> Error e in
  (* A container left by a moved copy of the project whose old root is gone
     is accepted too, at every inspection. *)
  let inspect ?(run = run) ?container_id () =
    match
      Container_runtime.inspect_removable_container ~run ?container_id
        ~root_gone loaded
    with
    | Ok value -> Ok value
    | Error (Container_runtime.Podman e) -> fail (Podman e)
    | Error (Container_runtime.Conflict e) -> fail (Conflict e)
  in
  let* plan =
    match Stop_plan.make ~hooks loaded with
    | Ok plan -> Ok plan
    | Error e -> fail (Planning e)
  in
  let* initial_run =
    if not check_availability then Ok run
    else
      match
        Container_runtime.preflight ?run:injected_run ?read_many
          [
            Podman_command.version;
            Podman_command.inspect "container"
              (Option.value
                 ~default:loaded.Config_loader.effective.container.name
                 container_id);
          ]
      with
      | Ok reader -> Ok reader
      | Error e -> fail (Podman e)
  in
  let* () =
    match
      if check_availability then Podman.available ~run:initial_run () else Ok ()
    with
    | Ok () -> Ok ()
    | Error e -> fail (Podman e)
  in
  let* initial = inspect ~run:initial_run ?container_id () in
  let* container, moved_from =
    match initial with
    | Podman.Absent -> fail (Conflict "Container is missing")
    | Present { resource; moved_from } -> Ok (resource, moved_from)
  in
  if
    match container_id with
    | Some expected -> expected <> container.id
    | None -> false
  then fail (Conflict "Container ID differs from selected ID")
  else if not (Container_runtime.supported_state container.state) then
    fail (Conflict "Unsupported container state")
  else if container.state <> "running" then
    Ok { container_id = container.id; stopped = false; moved_from }
  else
    let* () =
      (* A moved container was created from the old copy's configuration, so
         this configuration's hook is not run in it. *)
      if
        (not hooks) || moved_from <> None
        || Hook.configured loaded Hook.Pre_stop = None
      then Ok ()
      else
        match Container_runtime.hook_incompatibilities loaded container with
        | [] -> (
            match
              Hook.run ?run:hook loaded ~container_id:container.id Hook.Pre_stop
            with
            | Ok () -> Ok ()
            | Error failure -> fail (Hook failure))
        | reasons ->
            warn
              ("Skipping the pre_stop hook: the container cannot run it as \
                configured (" ^ String.concat "; " reasons ^ ")");
            Ok ()
    in
    let argv =
      Command_plan.resolve ~image_id:"" ~container_id:container.id plan.stop
    in
    let* () =
      match run argv with
      | Error e -> fail (Runtime (e.operation ^ ": " ^ e.message))
      | Ok r when r.Process.status = Unix.WEXITED 0 ->
          stop_completed := true;
          Ok ()
      | Ok r -> fail (Runtime (Podman.message r))
    in
    let* current = inspect ~container_id:container.id () in
    match current with
    | Podman.Absent -> fail (Runtime "Container disappeared after stop")
    | Present { resource = current; _ } ->
        if current.id <> container.id then
          fail (Conflict "Container ID changed after stop")
        else if
          current.state = "running"
          || not (Container_runtime.supported_state current.state)
        then fail (Runtime "Container is not stopped after stop")
        else Ok { container_id = container.id; stopped = true; moved_from }
