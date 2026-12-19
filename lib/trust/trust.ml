type state = Trusted | Changed | Untrusted
type earlier = { root : string; trusted_at : float }

type status = {
  state : state;
  root : string;
  deco_dir : string;
  digest : Trust_digest.t;
  trusted_at : float option;
  changes : (string * Trust_digest.change) list;
  earlier : earlier option;
  warnings : string list;
}

type error = Digest of Trust_digest.error | Store of string

let store_dir = function
  | Some dir -> Ok dir
  | None -> Result.map_error (fun m -> Store m) (Trust_store.dir ())

let digest (loaded : Config_loader.t) =
  let deco_dir = Filename.concat loaded.project.Project.root ".deco" in
  match
    ( (try Ok (Unix.realpath deco_dir)
       with Unix.Unix_error (error, _, _) ->
         Error
           (Trust_digest.Filesystem (deco_dir ^ ": " ^ Unix.error_message error))),
      Trust_digest.compute ~deco_dir
        ~config:(loaded.project.Project.config_path, loaded.contents)
        ~containerfile:loaded.host_paths.Host_paths.containerfile )
  with
  | Error error, _ | _, Error error -> Error (Digest error)
  | Ok deco_dir, Ok digest -> Ok (deco_dir, digest)

let ( let* ) = Result.bind

(* The most recent approval of [digest] recorded for another root that is
   confirmed gone: the project was probably moved from there. *)
let find_earlier ~dir ~root_gone ~root digest =
  Trust_store.records ~dir
  |> List.filter_map (fun (r : Trust_store.record) ->
      if r.project_root = root then None
      else
        match
          List.find_opt
            (fun (a : Trust_store.approval) -> a.digest = digest)
            r.approved
        with
        | Some a when root_gone r.project_root ->
            Some
              ({ root = r.project_root; trusted_at = a.trusted_at } : earlier)
        | Some _ | None -> None)
  |> List.fold_left
       (fun (best : earlier option) (e : earlier) ->
         match best with
         | Some b when b.trusted_at >= e.trusted_at -> best
         | _ -> Some e)
       None

let check ?store_dir:dir ?(root_gone = Ownership.root_gone)
    (loaded : Config_loader.t) =
  let root = loaded.project.Project.root in
  let* dir = store_dir dir in
  let* deco_dir, digest = digest loaded in
  let record, warning = Trust_store.read ~dir ~root in
  let warnings = Option.to_list warning in
  let status state trusted_at changes =
    let earlier =
      match state with
      | Trusted | Changed -> None
      | Untrusted -> find_earlier ~dir ~root_gone ~root digest.digest
    in
    Ok { state; root; deco_dir; digest; trusted_at; changes; earlier; warnings }
  in
  let approved =
    match record with Some record -> record.Trust_store.approved | None -> []
  in
  match
    List.find_opt
      (fun (a : Trust_store.approval) -> a.digest = digest.digest)
      approved
  with
  | Some approval -> status Trusted (Some approval.trusted_at) []
  | None -> (
      match (record, approved) with
      | None, _ -> status Untrusted None []
      | Some _, [] -> status Changed None []
      | Some _, latest :: _ ->
          status Changed (Some latest.trusted_at)
            (Trust_digest.diff ~approved:latest.entries ~current:digest.entries)
      )

let approve ?store_dir:dir ~deco_version ~now (loaded : Config_loader.t) =
  let* dir = store_dir dir in
  let* _, digest = digest loaded in
  Result.map_error
    (fun message -> Store message)
    (Trust_store.approve ~dir ~root:loaded.project.Project.root
       ~name:loaded.effective.project.name ~deco_version ~now digest)

let describe_earlier ~now (e : earlier) =
  Terminal_text.escape e.root
  ^ ", "
  ^ Timestamp.to_human ~now e.trusted_at
  ^ "; that location no longer exists"

let state_to_string = function
  | Trusted -> "trusted"
  | Changed -> "changed"
  | Untrusted -> "untrusted"

let render_changes changes =
  List.map
    (fun (path, change) ->
      Printf.sprintf "  %-8s  %s"
        (Trust_digest.change_to_string change)
        (Terminal_text.escape path))
    changes

let failure_message ?(force = false) ?(volumes = false) ~command status =
  let root = Terminal_text.escape status.root in
  let headline =
    match status.state with
    | Changed ->
        Printf.sprintf "configuration for %s has changed since it was trusted"
          root
    | Trusted | Untrusted ->
        Printf.sprintf "configuration for %s is not trusted" root
  in
  let earlier =
    match status.earlier with
    | None -> []
    | Some e ->
        [
          Printf.sprintf
            "The same configuration was approved at %s, which no longer \
             exists; if the project was moved, approve it here."
            (Terminal_text.escape e.root);
        ]
  in
  let hints =
    "Run 'deco trust' to review and approve it."
    ::
    (match command with
    | "remove" when force ->
        [
          "'deco remove --force' requires trust; --no-hooks does not waive it.";
        ]
    (* The project was probably moved: remove would refuse what the old
       location left until the configuration is trusted. *)
    | "remove" when Option.is_some status.earlier -> []
    | "remove" when volumes ->
        [
          "Or run 'deco remove --no-hooks --keep-volumes' to remove the \
           container and image without running hooks; removing named volumes \
           requires trust.";
        ]
    | "stop" | "remove" ->
        [
          Printf.sprintf
            "Or run 'deco %s --no-hooks' to %s without running hooks." command
            command;
        ]
    | _ -> [])
  in
  String.concat ""
    (List.map
       (fun line -> line ^ "\n")
       ((("deco: " ^ headline) :: render_changes status.changes)
       @ earlier @ hints))

let no_hooks_warning status =
  Printf.sprintf
    "deco: proceeding without hooks for configuration that is not trusted \
     (%s): %s; pre_stop is skipped.\n"
    (state_to_string status.state)
    (Terminal_text.escape status.root)

let dry_run_note ~command =
  Printf.sprintf
    "Note: configuration is not trusted; 'deco %s' would fail with exit code 5.\n"
    command

let error_to_string = function
  | Digest error -> Trust_digest.error_to_string error
  | Store message -> message
