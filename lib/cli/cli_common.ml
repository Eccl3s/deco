module Arg = Cmdliner.Arg
module Cmd = Cmdliner.Cmd

let exits =
  [
    Cmd.Exit.info 0 ~doc:"Success, help, or version output.";
    Cmd.Exit.info 1 ~doc:"Runtime or internal failure.";
    Cmd.Exit.info 2 ~doc:"Invalid command usage or project configuration.";
    Cmd.Exit.info 3 ~doc:"Podman is not installed or not usable.";
    Cmd.Exit.info 4 ~doc:"Resource ownership, compatibility, or state conflict.";
    Cmd.Exit.info 5 ~doc:"Project configuration is not trusted.";
  ]

let completed_string ?context names =
  let complete context ~token =
    names context
    |> List.filter (String.starts_with ~prefix:token)
    |> List.map (fun name -> Arg.Completion.string name)
    |> Result.ok
  in
  Arg.Conv.of_conv Arg.string
    ~completion:(Arg.Completion.make ?context complete)

type selection = Discover | Directory of string | Named of string

let project =
  let module Term = Cmdliner.Term in
  let project_dir =
    Arg.(
      value
      & opt (some dirpath) None
      & info Argv.project_dir.Argv.names ~docv:"PATH"
          ~doc:
            "Select a project directory without parent fallback. Cannot be \
             combined with $(b,--project).")
  in
  let project_name =
    completed_string (fun _ -> Deco.Completion.project_names ())
  in
  let project =
    Arg.(
      value
      & opt (some project_name) None
      & info Argv.project.Argv.names ~docv:"NAME"
          ~doc:
            "Select an assembled project by its configured name, from any \
             directory. The project root is found from the labels of its \
             managed containers, so Podman is required, even with \
             $(b,--dry-run). Cannot be combined with $(b,--project-dir).")
  in
  let select directory name =
    match (directory, name) with
    | Some _, Some _ ->
        Error (`Msg "--project and --project-dir are mutually exclusive")
    | _, Some "" -> Error (`Msg "--project requires a non-empty name")
    | Some directory, None -> Ok (Directory directory)
    | None, Some name -> Ok (Named name)
    | None, None -> Ok Discover
  in
  Term.(term_result ~usage:true (const select $ project_dir $ project))

let report_config_error error =
  Format.eprintf "%a@." Error_report.pp_config_error error;
  Error 2

let load_selected project =
  match project with
  | Error error ->
      prerr_endline ("deco: " ^ Deco.Project.error_to_string error);
      Error 2
  | Ok project -> (
      match Deco.Config_loader.load project with
      | Error error -> report_config_error error
      | Ok loaded -> Ok loaded)

let load_named name =
  let module N = Deco.Named_project in
  let fail code error =
    prerr_endline ("deco: " ^ N.error_to_string error);
    Error code
  in
  match
    N.load
      ~run:(fun argv -> Deco.Process.run ~forward_signals:true argv)
      ~name ()
  with
  | Ok loaded -> Ok loaded
  | Error (N.Config error) -> report_config_error error
  | Error (N.Podman (Deco.Podman.Unavailable _) as error) -> fail 3 error
  | Error
      (N.Podman (Deco.Podman.Runtime _ | Deco.Podman.Invalid_response _) as
       error) ->
      fail 1 error
  | Error
      ((N.No_match _ | N.Ambiguous _ | N.Root _ | N.Name_mismatch _) as error)
    ->
      fail 2 error

let load_project = function
  | Discover -> load_selected (Deco.Project.discover ~start_dir:(Sys.getcwd ()))
  | Directory directory -> load_selected (Deco.Project.select ~directory)
  | Named name -> load_named name

let load_project_quietly selection =
  let load project =
    Option.bind (Result.to_option project) (fun project ->
        Result.to_option (Deco.Config_loader.load project))
  in
  match selection with
  | Discover -> (
      match Sys.getcwd () with
      | start_dir -> load (Deco.Project.discover ~start_dir)
      | exception Sys_error _ -> None)
  | Directory directory -> load (Deco.Project.select ~directory)
  | Named name -> Result.to_option (Deco.Named_project.load ~name ())

(* Printed before a resource left by a moved copy of the project changes. *)
let announce_moved (moved : Deco.Remove.moved) =
  let escape = Deco.Terminal_text.escape in
  Printf.printf
    "Removing %s %s left by this project at %s, which no longer exists.\n"
    (match moved.Deco.Remove.kind with
    | `Container -> "container"
    | `Image -> "image")
    (escape moved.Deco.Remove.name)
    (escape moved.Deco.Remove.old_root);
  flush stdout

let load_project_trust ?(no_hooks = false) ?(force = false)
    ?(keep_volumes = true) ~command ~dry_run selection =
  match load_project selection with
  | Error code -> Error code
  | Ok loaded -> (
      (* [remove --force] changes containers Deco may not have created, and
         [remove] removes named volumes any Deco project may have created, so
         [--no-hooks] does not waive trust for either (specs/deco-trust.md
         §6). *)
      let volumes =
        (not keep_volumes)
        && Config.Effective.named_volumes loaded.Deco.Config_loader.effective
           <> []
      in
      let no_hooks = no_hooks && (not force) && not volumes in
      (* The suggested command keeps volumes whenever any are configured, so
         it works whether or not this one passed --keep-volumes. *)
      let suggest_keep_volumes =
        Config.Effective.named_volumes loaded.Deco.Config_loader.effective <> []
      in
      match Deco.Trust.check loaded with
      | Error error ->
          prerr_endline ("deco: " ^ Deco.Trust.error_to_string error);
          Error 2
      | Ok status -> (
          List.iter
            (fun warning -> prerr_endline ("deco: " ^ warning))
            status.Deco.Trust.warnings;
          match status.Deco.Trust.state with
          | Deco.Trust.Trusted -> Ok (loaded, true)
          | Deco.Trust.Changed | Deco.Trust.Untrusted ->
              if no_hooks then (
                prerr_string (Deco.Trust.no_hooks_warning status);
                Ok (loaded, false))
              else if dry_run then (
                prerr_string (Deco.Trust.dry_run_note ~command);
                Ok (loaded, false))
              else (
                prerr_string
                  (Deco.Trust.failure_message ~force
                     ~volumes:suggest_keep_volumes ~command status);
                Error 5)))

let load_trusted_project ?no_hooks ?force ?keep_volumes ~command ~dry_run
    selection =
  Result.map fst
    (load_project_trust ?no_hooks ?force ?keep_volumes ~command ~dry_run
       selection)

let warn_stale_image loaded (image : Deco.Podman.image) =
  let max_age =
    loaded.Deco.Config_loader.effective.Config.Effective.image
      .Config.Effective.max_age
  in
  let labels = (image.Deco.Podman.labels [@warning "-42"]) in
  Deco.Image_age.of_labels ~now:(Unix.gettimeofday ()) ~max_age labels
  |> Deco.Image_age.warning
  |> Option.iter (fun warning -> prerr_endline ("deco: " ^ warning))

let report_execution_result = function
  | Ok outcome -> (
      match outcome.Deco.Exec.status with
      | Unix.WEXITED code -> code
      | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
          prerr_endline
            "deco: executed process terminated without a normal exit status";
          1)
  | Error error ->
      let message, code =
        match error.Deco.Exec.cause with
        | Deco.Exec.Planning e -> (e, 2)
        | Deco.Exec.Conflict e -> (e, 4)
        | Deco.Exec.Runtime e -> (e, 1)
        | Deco.Exec.Hook failure ->
            (Deco.Hook.failure_message failure, Deco.Hook.exit_status failure)
        | Deco.Exec.Podman (Deco.Podman.Unavailable e) -> (e, 3)
        | Deco.Exec.Podman
            ( Deco.Podman.Runtime { operation; message }
            | Deco.Podman.Invalid_response { operation; message } ) ->
            (operation ^ ": " ^ message, 1)
      in
      prerr_endline ("deco: " ^ message);
      if error.Deco.Exec.started [@warning "-42"] then
        prerr_endline "deco: Container was started and remains available.";
      code

type format = [ `Human | `Json ]

let format ~doc =
  let open Cmdliner.Arg in
  value
  & opt (enum [ ("human", `Human); ("json", `Json) ]) `Human
  & info Argv.format.Argv.names ~docv:"FORMAT" ~doc
