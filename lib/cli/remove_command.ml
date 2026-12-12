(* Printed before a dependent container is stopped and removed, so the user
   sees each one, and which ones Deco does not manage, before it changes. *)
let announce (dependent : Deco.Remove.dependent) =
  Printf.printf "Stopping and removing container %s%s, which uses the image%s\n"
    dependent.Deco.Remove.id
    (match dependent.Deco.Remove.names with
    | [] -> ""
    | names ->
        " ("
        ^ String.concat ", " (List.map Deco.Terminal_text.escape names)
        ^ ")")
    (if dependent.Deco.Remove.managed then "."
     else " and is not managed by Deco.");
  flush stdout

(* Printed before a resource left by a moved copy of the project changes. *)
let announce_moved (moved : Deco.Remove.moved) =
  let escape = Deco.Terminal_text.escape in
  Printf.printf
    "Removing %s %s left by this project at %s, which no longer exists%s\n"
    (match moved.Deco.Remove.kind with
    | `Container -> "container"
    | `Image -> "image"
    | `Volume -> "volume")
    (escape moved.Deco.Remove.name)
    (escape moved.Deco.Remove.old_root)
    (match moved.Deco.Remove.kind with
    | `Volume -> "; its data is lost."
    | `Container | `Image -> ".");
  flush stdout

let[@warning "-42"] execute selection dry_run keep_image force keep_volumes
    no_hooks =
  let open Config.Effective in
  if force && keep_image then (
    prerr_endline ("deco: " ^ Deco.Remove_plan.force_with_keep_image);
    2)
  else
    match
      Cli_common.load_trusted_project ~no_hooks ~force ~command:"remove"
        ~dry_run selection
    with
    | Error code -> code
    | Ok loaded -> (
        if dry_run then (
          match
            Deco.Remove_plan.make ~hooks:(not no_hooks) ~keep_volumes ~force
              loaded ~keep_image
          with
          | Error message ->
              prerr_endline ("deco: " ^ message);
              2
          | Ok plan ->
              print_string (Deco.Remove_plan.render plan);
              0)
        else
          match
            Deco.Remove.run
              ~read_many:(fun commands ->
                Deco.Process.run_many ~forward_signals:true commands)
              ~run:(fun argv -> Deco.Process.run ~forward_signals:true argv)
              ~hooks:(not no_hooks) ~keep_volumes ~force ~on_dependent:announce
              ~on_moved:announce_moved
              ~warn:(fun message -> prerr_endline ("deco: " ^ message))
              loaded ~keep_image
          with
          | Ok outcome ->
              Printf.printf "%s %s\n"
                (if outcome.Deco.Remove.container_removed then
                   "Removed container"
                 else "Container already absent:")
                loaded.Deco.Config_loader.effective.container.name;
              (match
                 Config.Effective.named_volumes
                   loaded.Deco.Config_loader.effective
               with
              | [] -> ()
              | _ when keep_volumes ->
                  print_endline "Volume removal skipped (--keep-volumes)."
              | names ->
                  List.iter
                    (fun name ->
                      Printf.printf "%s %s\n"
                        (if List.mem name outcome.Deco.Remove.volumes_removed
                         then "Removed volume"
                         else "Volume already absent:")
                        (Deco.Terminal_text.escape name))
                    names);
              if keep_image then
                print_endline "Image removal skipped (--keep-image)."
              else
                Printf.printf "%s %s:%s\n"
                  (if outcome.Deco.Remove.image_removed then "Removed image"
                   else "Image already absent:")
                  loaded.Deco.Config_loader.effective.image.name
                  loaded.Deco.Config_loader.effective.image.tag;
              0
          | Error error ->
              let message, code =
                match error.Deco.Remove.cause with
                | Deco.Remove.Planning e -> (e, 2)
                | Deco.Remove.Conflict e -> (e, 4)
                | Deco.Remove.Runtime e -> (e, 1)
                | Deco.Remove.Hook failure ->
                    ( Deco.Hook.failure_message failure
                      ^ "; nothing was stopped or removed",
                      Deco.Hook.exit_status failure )
                | Deco.Remove.Image_in_use _ ->
                    ("Image is still used by dependent containers:", 4)
                | Deco.Remove.Podman (Deco.Podman.Unavailable e) -> (e, 3)
                | Deco.Remove.Podman
                    ( Deco.Podman.Runtime { operation; message }
                    | Deco.Podman.Invalid_response { operation; message } ) ->
                    (operation ^ ": " ^ message, 1)
              in
              prerr_endline ("deco: " ^ message);
              (match error.Deco.Remove.cause with
              | Deco.Remove.Image_in_use dependents ->
                  List.iter
                    (fun (dependent : Deco.Podman.container_summary) ->
                      prerr_endline
                        ("deco:   " ^ dependent.Deco.Podman.id
                        ^
                        if dependent.Deco.Podman.names = [] then ""
                        else
                          " ("
                          ^ String.concat ", "
                              (List.map Deco.Terminal_text.escape
                                 dependent.Deco.Podman.names)
                          ^ ")"))
                    dependents
              | Deco.Remove.Planning _ | Deco.Remove.Conflict _
              | Deco.Remove.Runtime _ | Deco.Remove.Podman _
              | Deco.Remove.Hook _ ->
                  ());
              List.iter
                (fun mutation ->
                  prerr_endline
                    ("deco: Completed command: "
                    ^
                    match mutation with
                    | Deco.Remove.Stop_container -> "container stop."
                    | Deco.Remove.Remove_container -> "container removal."
                    | Deco.Remove.Remove_volume -> "volume removal."
                    | Deco.Remove.Stop_dependent -> "dependent container stop."
                    | Deco.Remove.Remove_dependent ->
                        "dependent container removal."
                    | Deco.Remove.Remove_image -> "image removal."))
                error.Deco.Remove.completed;
              code)

let command =
  let module Arg = Cmdliner.Arg in
  let module Term = Cmdliner.Term in
  let dry_run =
    Arg.(
      value & flag
      & info [ "d"; "dry-run" ]
          ~doc:
            "Preview removal without invoking Podman, except to locate a \
             $(b,--project).")
  in
  let keep_image =
    Arg.(
      value & flag
      & info [ "keep-image" ]
          ~doc:"Keep the configured image without inspecting it.")
  in
  let force =
    Arg.(
      value & flag
      & info [ "force" ]
          ~doc:
            "Stop and remove every other container that uses the image, \
             including containers Deco does not manage, then remove the image. \
             Also remove the container, image and named volumes this project \
             left at a previous location that no longer exists. No hooks are \
             run for any of these containers. Requires trusted configuration, \
             even with $(b,--no-hooks). Cannot be used with $(b,--keep-image); \
             never removes a volume another container uses.")
  in
  let keep_volumes =
    Arg.(
      value & flag
      & info [ "keep-volumes" ]
          ~doc:"Keep the configured named volumes and their contents.")
  in
  let no_hooks =
    Arg.(
      value & flag
      & info [ "no-hooks" ]
          ~doc:
            "Skip the $(b,pre_stop) hook. The configuration then need not be \
             trusted; a warning is printed when it is not.")
  in
  Cmdliner.Cmd.v
    (Cmdliner.Cmd.info "remove" ~exits:Cli_common.exits
       ~doc:"Remove the owned development container, named volumes and image.")
    Term.(
      const execute $ Cli_common.project $ dry_run $ keep_image $ force
      $ keep_volumes $ no_hooks)
