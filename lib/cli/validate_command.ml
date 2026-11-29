module Term = Cmdliner.Term
module Cmd = Cmdliner.Cmd

let exits = Cli_common.exits
let project = Cli_common.project

let validate selection =
  match Cli_common.load_project selection with
  | Error code -> code
  | Ok loaded -> (
      let path = loaded.Deco.Config_loader.project.Deco.Project.config_path in
      let report () =
        Printf.printf "Configuration valid: %s\n" path;
        if loaded.Deco.Config_loader.ignored_paths <> [] then (
          print_endline "Ignored planned settings (not applied yet):";
          List.iter
            (fun path ->
              Printf.printf "  %s\n"
                (Deco.Terminal_text.escape (String.concat "." path)))
            loaded.Deco.Config_loader.ignored_paths)
      in
      (* Resource limits also depend on what Podman can apply; the check runs
         nothing when none is configured. *)
      match Deco.Container_runtime.check_resources loaded with
      | Ok [] ->
          report ();
          0
      | Ok problems ->
          Printf.eprintf "Invalid configuration: %s\n\n" path;
          List.iter (fun problem -> prerr_endline ("  " ^ problem)) problems;
          2
      | Error (Deco.Podman.Unavailable reason) ->
          report ();
          prerr_endline
            ("deco: Resource limits were not checked against Podman: " ^ reason);
          0
      | Error
          ( Deco.Podman.Runtime { operation; message }
          | Deco.Podman.Invalid_response { operation; message } ) ->
          prerr_endline ("deco: " ^ operation ^ ": " ^ message);
          1)

let command =
  Cmd.v
    (Cmd.info "validate" ~exits ~doc:"Validate a project's configuration."
       ~man:
         [
           `P
             "Checks configuration, defaults, host paths and identity. When \
              $(b,[container.resources]) sets a limit, also asks Podman \
              whether it can apply each one; when Podman is unavailable that \
              check is skipped with a note on stderr. Runtime compatibility, \
              namespace feasibility and image account checks remain deferred; \
              this is not full v1 validation conformance.";
         ])
    Term.(const validate $ project)
