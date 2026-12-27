module Arg = Cmdliner.Arg
module Term = Cmdliner.Term
module Cmd = Cmdliner.Cmd

let exits = Cli_common.exits
let project = Cli_common.project

let assemble selection dry_run =
  let open Deco in
  let open Config_loader in
  let open Config.Effective in
  let open Assemble in
  match
    Cli_common.load_trusted_project ~command:"assemble" ~dry_run selection
  with
  | Error code -> code
  | Ok loaded -> (
      if dry_run then (
        match Deco.Assemble_plan.make loaded with
        | Error e ->
            prerr_endline ("deco: " ^ e);
            2
        | Ok plan ->
            print_string (Deco.Assemble_plan.render plan);
            Option.iter
              (fun warning -> prerr_endline ("deco: " ^ warning))
              (Deco.Assemble_plan.unprotected_git loaded);
            0)
      else
        let image = Config.Effective.image_reference loaded.effective.image in
        let runners = Build_output.runners ~label:"Starting" ~image in
        (* The container is reported as soon as it is running, before the
           output of any hook. *)
        let on_ready outcome =
          runners.Build_output.close true;
          let action =
            if outcome.created then "Created and started"
            else if outcome.started then "Started"
            else "Already running:"
          in
          Printf.printf "%s %s\n%!" action loaded.effective.container.name;
          Ok ()
        in
        let result =
          try
            Deco.Assemble.run ~read_many:runners.Build_output.read_many
              ~execute:runners.Build_output.execute
              ~hook:runners.Build_output.hook
              ~warn:(fun message -> prerr_endline ("deco: " ^ message))
              ~on_ready
              ~on_image:(Cli_common.warn_stale_image loaded)
              ~on_moved:Cli_common.announce_moved loaded
          with e ->
            runners.Build_output.close false;
            raise e
        in
        runners.Build_output.close (Result.is_ok result);
        match result with
        | Ok _ -> 0
        | Error error ->
            let message, code =
              match error.cause with
              | Deco.Assemble.Planning e -> (e, 2)
              | Conflict e -> (e, 4)
              | Runtime e -> (e, 1)
              | Hook failure ->
                  ( Deco.Hook.failure_message failure,
                    Deco.Hook.exit_status failure )
              | Podman (Deco.Podman.Unavailable e) -> (e, 3)
              | Podman
                  ( Deco.Podman.Runtime { operation; message }
                  | Deco.Podman.Invalid_response { operation; message } ) ->
                  (operation ^ ": " ^ message, 1)
            in
            prerr_endline ("deco: " ^ message);
            (match error.cause with
            | Hook _ ->
                prerr_endline
                  ("deco: Container " ^ loaded.effective.container.name
                 ^ " was left running.")
            | Deco.Assemble.Planning _ | Conflict _ | Runtime _ | Podman _ ->
                let did step = List.mem step error.completed in
                (* What a moved copy left, removed before the failure. *)
                (match
                   ( did Deco.Assemble.container_removed_step,
                     did Deco.Assemble.image_removed_step,
                     did Deco.Assemble.stopped_step )
                 with
                | true, true, _ ->
                    prerr_endline
                      "deco: The old container and image were removed."
                | true, false, _ ->
                    prerr_endline "deco: The old container was removed."
                | false, true, _ ->
                    prerr_endline "deco: The old image was removed."
                | false, false, true ->
                    prerr_endline "deco: The old container was stopped."
                | false, false, false -> ());
                if did Deco.Assemble.created_step then
                  prerr_endline
                    ("deco: Container " ^ loaded.effective.container.name
                   ^ " was created but could not be prepared.")
                else if did Deco.Assemble.built_step then
                  prerr_endline
                    "deco: Image build completed; the environment could not be \
                     prepared."
                else if did Deco.Assemble.volume_created_step then
                  prerr_endline
                    "deco: Named volumes were created; the container could not \
                     be created.");
            code)

let command =
  let dry_run =
    Arg.(
      value & flag
      & info [ "d"; "dry-run" ]
          ~doc:
            "Preview the workflow and build/create commands without invoking \
             Podman or writing files. Podman is still queried to locate a \
             $(b,--project).")
  in
  Cmd.v
    (Cmd.info "assemble" ~exits
       ~doc:"Build, create, and start the development container.")
    Term.(const assemble $ project $ dry_run)
