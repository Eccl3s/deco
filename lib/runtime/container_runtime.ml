let settings_message =
  "Container settings differ from the configuration; run deco refresh"

let incompatibilities ?(selinux_enabled = true) (loaded : Config_loader.t)
    (image : Podman.image) (c : Podman.container) =
  let expected = loaded.effective in
  let failures = ref [] in
  let check b message = if not b then failures := message :: !failures in
  check (c.image_id = image.id) "Container image differs";
  if Config.Effective.private_pid expected.container.namespaces then
    check c.init "Container init is disabled"
  else check (not c.init) "Container init is enabled";
  check
    (c.workdir = Option.value ~default:image.workdir expected.container.workdir)
    "Working directory differs";
  (match loaded.identity with
  | User_identity.Image ->
      (* A configured user namespace is passed literally, and inspect reports
         modes such as auto in their own forms, so it is compared through the
         create-settings digest instead. *)
      check
        (c.user = image.user
        && (Option.is_some expected.container.namespaces.user
           || c.userns = "" || c.userns = "private" || c.userns = "host"))
        "Image user strategy differs"
  | Root -> check (c.user = User_identity.root_user) "Container user differs"
  | Keep_id { name; container; _ } ->
      check (c.user = name) "Container user differs";
      let prefix = "keep-id:" in
      let actual =
        if String.starts_with ~prefix c.userns then
          String.sub c.userns (String.length prefix)
            (String.length c.userns - String.length prefix)
          |> String.split_on_char ',' |> List.sort compare
        else []
      in
      let wanted =
        List.sort compare
          [
            "uid=" ^ string_of_int container.uid;
            "gid=" ^ string_of_int container.gid;
          ]
      in
      check (actual = wanted)
        "User namespace mapping differs or cannot be verified");
  let expected_label = User_identity.labelled_ids loaded.identity in
  check
    (Ownership.identity c.labels = Ok expected_label)
    (if Option.is_none expected_label then "Unexpected identity label"
     else "Identity label differs");
  (match (expected.mounts.workspace, loaded.host_paths.workspace_source) with
  | None, None ->
      (* Configured mounts are compared through the create-settings digest;
         Podman reports devpts mounts as bind mounts too. *)
      let rec trim s =
        let n = String.length s in
        if n > 1 && s.[n - 1] = '/' then trim (String.sub s 0 (n - 1)) else s
      in
      let configured =
        List.map
          (fun (v : Config.Effective.volume) -> trim v.target)
          expected.mounts.volumes
      in
      check
        (not
           (List.exists
              (fun (m : Podman.mount) ->
                m.kind = "bind"
                && not (List.mem (trim m.destination) configured))
              c.mounts))
        "Unexpected bind mount"
  | Some w, Some source -> (
      let matches =
        List.filter
          (fun (m : Podman.mount) -> m.destination = w.target)
          c.mounts
      in
      match matches with
      | [ m ] ->
          check (m.kind = "bind" && m.source = source) "Workspace mount differs";
          let has x = List.mem x m.options in
          check
            (match w.relabel with
            | Config.Shared ->
                has "z" || ((not selinux_enabled) && not (has "Z"))
            | Private -> has "Z" || ((not selinux_enabled) && not (has "z"))
            | No_relabel -> not (has "z" || has "Z"))
            "Mount relabel policy differs or cannot be verified"
      | _ -> check false "Workspace mount missing or duplicated")
  | _ -> check false "Workspace paths disagree");
  (* A container created before the label existed was created with every
     setting that contributes to the digest unset. *)
  (match
     List.filter_map
       (fun (k, v) -> if k = Create_settings.label then Some v else None)
       c.labels
   with
  | [] ->
      check
        (Create_settings.of_loaded loaded = Create_settings.digest [])
        settings_message
  | [ recorded ] ->
      check (recorded = Create_settings.of_loaded loaded) settings_message
  | _ -> check false "Create-settings label is duplicated");
  List.rev !failures

let shell_label = "dev.deco.shell"
let capabilities_label = "io.containers.capabilities"

(* Podman accepts names in any case, with or without the CAP_ prefix, but does
   not trim spaces. *)
let capability_name name =
  let name = String.uppercase_ascii name in
  if String.starts_with ~prefix:"CAP_" name then
    String.sub name 4 (String.length name - 4)
  else name

let unapplied_capabilities (loaded : Config_loader.t) (image : Podman.image) =
  match
    ( loaded.effective.container.cap_add,
      List.assoc_opt capabilities_label image.labels )
  with
  | [], _ | _, None -> None
  | cap_add, Some value -> (
      let allowed =
        List.filter_map
          (fun name -> if name = "" then None else Some (capability_name name))
          (String.split_on_char ',' value)
      in
      match
        List.filter
          (fun name -> not (List.mem (capability_name name) allowed))
          cap_add
      with
      | [] -> None
      | missing ->
          let text = Terminal_text.escape in
          let list names =
            if names = [] then "none"
            else String.concat ", " (List.map text names)
          in
          Some
            (Printf.sprintf
               "Image %s sets %s, which limits containers to these \
                capabilities: %s\n\
               \  Podman does not apply container.cap_add entries outside it: %s\n\
               \  Remove them from container.cap_add, or build from an image \
                without that label."
               (text (Config.Effective.image_reference loaded.effective.image))
               capabilities_label (list allowed) (list missing)))

let hook_incompatibilities (loaded : Config_loader.t) (c : Podman.container) =
  let failures = ref [] in
  let check b message = if not b then failures := message :: !failures in
  (match loaded.identity with
  | User_identity.Image -> ()
  | Root -> check (c.user = User_identity.root_user) "Container user differs"
  | Keep_id { name; _ } -> check (c.user = name) "Container user differs");
  Option.iter
    (fun ids ->
      check
        (Ownership.identity c.labels = Ok (Some ids))
        "Identity label differs")
    (User_identity.labelled_ids loaded.identity);
  Option.iter
    (fun workdir -> check (c.workdir = workdir) "Working directory differs")
    loaded.effective.container.workdir;
  (* Containers created before the label existed are not compared. *)
  (match
     List.filter_map
       (fun (k, v) -> if k = shell_label then Some v else None)
       c.labels
   with
  | [] -> ()
  | [ shell ] ->
      check (shell = loaded.effective.container.shell) "Container shell differs"
  | _ -> check false "Shell label is duplicated");
  List.rev !failures

let compatibility ?selinux_enabled loaded image c =
  match incompatibilities ?selinux_enabled loaded image c with
  | [] -> Ok ()
  | xs -> Error (String.concat "; " xs)

type error = Podman of Podman.error | Conflict of string
type environment = { image : Podman.image; container : Podman.container }

let selinux_enabled text =
  try
    let open Yojson.Basic.Util in
    match
      Yojson.Basic.from_string text
      |> member "host" |> member "security" |> member "selinuxEnabled"
    with
    | `Bool enabled -> enabled
    | _ -> true
  with Yojson.Json_error _ | Yojson.Basic.Util.Type_error _ -> true

let availability ?run () = Result.map selinux_enabled (Podman.info ?run ())

let supported_state state =
  List.mem state [ "running"; "created"; "configured"; "exited"; "stopped" ]

let never_started state = List.mem state [ "created"; "configured" ]

let local_selinux ?(root = "/sys/fs/selinux") () =
  try
    ignore (Unix.stat root);
    let value =
      In_channel.with_open_bin
        (Filename.concat root "enforce")
        In_channel.input_all
      |> String.trim
    in
    if value = "0" || value = "1" then Some true else None
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Some false
  | Unix.Unix_error _ | Sys_error _ -> None

let make_selinux_resolver ?(run = fun argv -> Process.run argv)
    ?(probe = fun () -> local_selinux ()) () =
  let cached = ref None in
  fun () ->
    match !cached with
    | Some result -> result
    | None ->
        let result =
          match probe () with
          | Some enabled -> Ok enabled
          | None -> availability ~run ()
        in
        cached := Some result;
        result

let check_compatibility ~selinux loaded image container =
  let strict = compatibility loaded image container in
  let relaxed = compatibility ~selinux_enabled:false loaded image container in
  (* SELinux is resolved whenever it changes the outcome, including when the
     container is incompatible anyway: it decides whether the relabel mismatch
     belongs in the reported list. *)
  let result =
    if strict = relaxed then Ok strict
    else
      match selinux () with
      | Error e -> Error (Podman e)
      | Ok enabled -> Ok (if enabled then strict else relaxed)
  in
  match result with
  | Error e -> Error e
  | Ok (Ok ()) -> Ok ()
  | Ok (Error e) -> Error (Conflict e)

let preflight ?run ?read_many commands =
  let base = Option.value ~default:(fun argv -> Process.run argv) run in
  let batch =
    match (read_many, run) with
    | Some batch, _ -> Some batch
    | None, Some _ -> None
    | None, None -> Some (fun commands -> Process.run_many commands)
  in
  match batch with
  | None -> Ok base
  | Some batch ->
      let results = batch commands in
      if List.length results <> List.length commands then
        Error
          (Podman.Invalid_response
             {
               operation = "preflight";
               message = "Batch result count does not match command count";
             })
      else
        let remaining = ref (List.combine commands results) in
        Ok
          (fun argv ->
            match List.assoc_opt argv !remaining with
            | None -> base argv
            | Some result ->
                remaining := List.remove_assoc argv !remaining;
                result)

(* A failed read is ambiguous: ask Podman whether it is reachable at all, so an
   unavailable Podman is reported as such rather than as a command failure. *)
let classify ~run = function
  | Ok x -> Ok x
  | Error (Podman.Runtime _ as original) -> (
      match Podman.info ~run () with
      | Error e -> Error (Podman e)
      | Ok _ -> Error (Podman original))
  | Error e -> Error (Podman e)

type resource = Image of string | Container of string | Volume of string

let check_secrets ?run (loaded : Config_loader.t) =
  let names =
    List.sort_uniq String.compare
      (List.map
         (fun (s : Config.Effective.secret) -> s.name)
         loaded.effective.container.secrets)
  in
  let rec missing acc = function
    | [] -> Ok (List.rev acc)
    | name :: rest -> (
        match Podman.secret_exists ?run name with
        | Error e -> Error (Podman e)
        | Ok true -> missing acc rest
        | Ok false -> missing (name :: acc) rest)
  in
  match missing [] names with
  | Error e -> Error e
  | Ok [] -> Ok ()
  | Ok [ name ] ->
      Error
        (Conflict
           ("Secret " ^ Terminal_text.escape name
          ^ " does not exist; create it with podman secret create"))
  | Ok names ->
      Error
        (Conflict
           ("Secrets "
           ^ String.concat ", " (List.map Terminal_text.escape names)
           ^ " do not exist; create them with podman secret create"))

let image_mount_sources (loaded : Config_loader.t) =
  let e = loaded.effective in
  let reference = Config.Effective.image_reference e.image in
  (* The project image, however it is written, is built when missing. *)
  let project =
    [ reference; "localhost/" ^ reference ]
    @
    if e.image.tag = "latest" then [ e.image.name; "localhost/" ^ e.image.name ]
    else []
  in
  List.sort_uniq String.compare
    (List.filter_map
       (fun (v : Config.Effective.volume) ->
         match (v.kind, v.source) with
         | Config.Image_mount, Some source when not (List.mem source project) ->
             Some source
         | _ -> None)
       e.mounts.volumes)

let check_image_sources ?run (loaded : Config_loader.t) =
  let rec missing acc = function
    | [] -> Ok (List.rev acc)
    | name :: rest -> (
        match Podman.image_exists ?run name with
        | Error e -> Error (Podman e)
        | Ok true -> missing acc rest
        | Ok false -> missing (name :: acc) rest)
  in
  match missing [] (image_mount_sources loaded) with
  | Error e -> Error e
  | Ok [] -> Ok ()
  | Ok [ name ] ->
      Error
        (Conflict
           ("Image " ^ Terminal_text.escape name
          ^ " does not exist locally; pull or build it, since Deco does not \
             pull mount sources"))
  | Ok names ->
      Error
        (Conflict
           ("Images "
           ^ String.concat ", " (List.map Terminal_text.escape names)
           ^ " do not exist locally; pull or build them, since Deco does not \
              pull mount sources"))

let resource_problems (host : Podman.host_resources)
    (r : Config.Effective.resources) =
  let path key = "container.resources." ^ key in
  let configured = Config.Effective.configured_resources r in
  if host.rootless = Some true && host.cgroup_version = Some "v1" then
    List.map
      (fun (key, _) ->
        path key ^ " cannot be applied by rootless Podman on cgroups v1")
      configured
  else
    List.filter_map
      (fun (key, _) ->
        let controller =
          match key with
          | "cpus" -> "cpu"
          | "memory" | "memory_swap" -> "memory"
          | _ -> "pids"
        in
        match host.controllers with
        | Some controllers when List.mem controller controllers -> None
        | Some _ ->
            Some
              (path key ^ " requires the " ^ controller
             ^ " cgroup controller, which Podman cannot use on this host")
        | None ->
            Some
              (path key ^ " requires the " ^ controller
             ^ " cgroup controller, which Podman did not report"))
      configured
    @
    match (r.cpus, host.cpus) with
    | Some cpus, Some online when cpus > float_of_int online ->
        [
          Printf.sprintf "%s is %s, more than the host's %d online CPUs"
            (path "cpus")
            (Config.Effective.cpus_value cpus)
            online;
        ]
    | _ -> []

let check_resources ?run (loaded : Config_loader.t) =
  let resources = loaded.effective.container.resources in
  if Config.Effective.configured_resources resources = [] then Ok []
  else
    Result.map
      (fun text -> resource_problems (Podman.host_resources text) resources)
      (Podman.info ?run ())

let describe_conflict ?old_root resource conflicts =
  let kind, reference =
    match resource with
    | Image r -> (`Image, r)
    | Container r -> (`Container, r)
    | Volume r -> (`Volume, r)
  in
  Conflict (Ownership.describe ?old_root ~kind ~reference conflicts)

let verify_labels (loaded : Config_loader.t) resource labels =
  match resource with
  | Volume _ -> Ownership.verify_volume labels
  | Image _ | Container _ ->
      Ownership.verify ~project:loaded.effective.project.name
        ~project_root:loaded.project.root labels

(* This project is a copy of one whose root still exists: every configured
   resource that copy left is reported at once, with each config key to
   change. [None] when the inspections fail or find no such resource. The
   resources are inspected by their configured names even when the caller
   selected one by ID: the copy shares names, not IDs, and the ID a caller
   holds names the resource found under the configured name. *)
let copy_conflict ~run ~root_gone (loaded : Config_loader.t) =
  let project = loaded.effective.project.name
  and project_root = loaded.project.root in
  let image_reference = Config.Effective.image_reference loaded.effective.image
  and container_reference = loaded.effective.container.name in
  let copy kind reference labels =
    match Ownership.moved ~project ~project_root labels with
    | Some root when not (root_gone root) -> Some (kind, reference, root)
    | Some _ | None -> None
  in
  match
    ( Podman.inspect_container ~run container_reference,
      Podman.inspect_image ~run image_reference )
  with
  | Ok container, Ok image -> (
      let copies =
        List.filter_map Fun.id
          [
            (match container with
            | Podman.Present (c : Podman.container) ->
                copy `Container container_reference c.labels
            | Absent -> None);
            (match image with
            | Podman.Present (i : Podman.image) ->
                copy `Image image_reference i.labels
            | Absent -> None);
          ]
      in
      let explicit = function
        | `Container ->
            Option.is_some
              (Option.bind loaded.source.container (fun c -> c.Config.name))
        | `Image ->
            Option.is_some
              (Option.bind loaded.source.image (fun i -> i.Config.name))
      in
      let key = function
        | `Container -> "[container].name"
        | `Image -> "[image].name"
      in
      match copies with
      | [] -> None
      | _ ->
          let kinds = List.map (fun (kind, _, _) -> kind) copies in
          Some
            (Ownership.describe_copy ~copies
               ~keys:
                 ("[project].name" :: List.map key (List.filter explicit kinds))
               ~derived:(List.filter (fun k -> not (explicit k)) kinds)
               ~volumes:(Config.Effective.named_volumes loaded.effective)))
  | _ -> None

(* A moved resource whose old root is not confirmed gone: with [run], the
   whole copy is described; otherwise this resource alone. *)
let present_conflict ?run ~root_gone loaded resource conflicts =
  match Option.bind run (fun run -> copy_conflict ~run ~root_gone loaded) with
  | Some message -> Conflict message
  | None -> describe_conflict ~old_root:`Present resource conflicts

(* The one classification behind [verify_ownership] and
   [verify_ownership_or_moved]: owned; left by a moved copy whose old root
   [root_gone] confirms is gone, with the conflicts that would describe it; or
   refused, with its conflict. Without [root_gone] a moved resource is refused
   and described as [`Unchecked]. *)
type classified =
  | Owned
  | Moved_gone of string * Ownership.conflict list
  | Refused of error

let classify_ownership ?run ?root_gone (loaded : Config_loader.t) resource
    labels =
  match verify_labels loaded resource labels with
  | Ok () -> Owned
  | Error conflicts -> (
      match
        ( root_gone,
          Ownership.moved ~project:loaded.effective.project.name
            ~project_root:loaded.project.root labels )
      with
      | Some gone, Some root ->
          if gone root then Moved_gone (root, conflicts)
          else
            Refused
              (present_conflict ?run ~root_gone:gone loaded resource conflicts)
      | None, _ | _, None -> Refused (describe_conflict resource conflicts))

let verify_ownership ?run ?root_gone loaded resource labels =
  match classify_ownership ?run ?root_gone loaded resource labels with
  | Owned -> Ok ()
  (* The recovery for a moved resource depends on whether its old root is
     gone. *)
  | Moved_gone (_, conflicts) ->
      Error (describe_conflict ~old_root:`Gone resource conflicts)
  | Refused e -> Error e

let inspect ?run ?read_many ?(probe = fun () -> local_selinux ()) ?selinux
    ?container_id ?(root_gone = Ownership.root_gone) (loaded : Config_loader.t)
    =
  let injected_run = run in
  let run = Option.value ~default:(fun argv -> Process.run argv) run in
  let ( let* ) r f = match r with Ok x -> f x | Error e -> Error e in
  let wrap result = classify ~run result in
  let image_reference =
    Config.Effective.image_reference loaded.effective.image
  in
  let container_reference =
    Option.value ~default:loaded.effective.container.name container_id
  in
  let image_command = Podman_command.inspect "image" image_reference in
  let container_command =
    Podman_command.inspect "container" container_reference
  in
  let* run =
    wrap
      (preflight ?run:injected_run ?read_many
         [ Podman_command.version; image_command; container_command ])
  in
  let* () = wrap (Podman.available ~run ()) in
  let* image = wrap (Podman.inspect_image ~run image_reference) in
  let* image =
    match image with
    | Podman.Absent ->
        Error (Conflict "Configured image is missing; run deco assemble")
    | Present i -> Ok i
  in
  let* container = wrap (Podman.inspect_container ~run container_reference) in
  (* The container's ownership is checked first: it is what the caller acts
     on, and after a move, when both carry the old root, its message is the
     one that says how to stop it. *)
  let* () =
    match container with
    | Podman.Present c ->
        verify_ownership ~run ~root_gone loaded (Container container_reference)
          c.labels
    | Absent -> Ok ()
  in
  let* () =
    verify_ownership ~run ~root_gone loaded (Image image_reference) image.labels
  in
  let* container =
    match container with
    | Podman.Absent ->
        Error (Conflict "Container is missing; run deco assemble")
    | Present c -> Ok c
  in
  let selinux =
    match selinux with
    | Some resolve -> resolve
    | None -> make_selinux_resolver ~run ~probe ()
  in
  let* () = check_compatibility ~selinux loaded image container in
  if supported_state container.state then Ok { image; container }
  else Error (Conflict "Unsupported container state")

type 'a removable = { resource : 'a; moved_from : string option }

(* Owned is [Ok None]. With [root_gone], a resource left by a moved copy whose
   old root is gone is [Ok (Some old_root)]; one whose old root is not
   confirmed gone (it exists, or [lstat] failed otherwise) is a conflict that
   says so. *)
let verify_ownership_or_moved ?run ?root_gone ?(accept = true) loaded resource
    labels =
  match classify_ownership ?run ?root_gone loaded resource labels with
  | Owned -> Ok None
  | Moved_gone (old_root, _) when accept -> Ok (Some old_root)
  | Moved_gone (_, conflicts) ->
      Error (describe_conflict ~old_root:`Gone_untrusted resource conflicts)
  | Refused e -> Error e

let present ~run ?root_gone ?accept loaded resource labels value =
  Result.map
    (fun moved_from -> Podman.Present { resource = value; moved_from })
    (verify_ownership_or_moved ~run ?root_gone ?accept loaded resource labels)

let inspect_removable_container ?(run = fun argv -> Process.run argv)
    ?container_id ?root_gone ?accept (loaded : Config_loader.t) =
  let reference =
    Option.value ~default:loaded.effective.container.name container_id
  in
  match Podman.inspect_container ~run reference with
  | Error _ as e -> classify ~run e
  | Ok Podman.Absent -> Ok Podman.Absent
  | Ok (Podman.Present (container : Podman.container)) ->
      present ~run ?root_gone ?accept loaded (Container reference)
        container.labels container

let inspect_removable_image ?(run = fun argv -> Process.run argv) ?image_id
    ?root_gone ?accept (loaded : Config_loader.t) =
  let reference =
    Option.value
      ~default:(Config.Effective.image_reference loaded.effective.image)
      image_id
  in
  match Podman.inspect_image ~run reference with
  | Error _ as e -> classify ~run e
  | Ok Podman.Absent -> Ok Podman.Absent
  | Ok (Podman.Present (image : Podman.image)) ->
      present ~run ?root_gone ?accept loaded (Image reference) image.labels
        image

let owned = function
  | Podman.Absent -> Podman.Absent
  | Podman.Present { resource; moved_from = _ } -> Podman.Present resource

let inspect_owned_container ?run ?container_id loaded =
  Result.map owned (inspect_removable_container ?run ?container_id loaded)

let inspect_owned_image ?run ?image_id loaded =
  Result.map owned (inspect_removable_image ?run ?image_id loaded)

let inspect_owned_volumes ?(run = fun argv -> Process.run argv)
    (loaded : Config_loader.t) =
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | name :: rest -> (
        match Podman.inspect_volume ~run name with
        | Error _ as e -> classify ~run e
        | Ok Podman.Absent -> go ((name, Podman.Absent) :: acc) rest
        | Ok (Podman.Present (volume : Podman.volume) as found) -> (
            match verify_ownership loaded (Volume name) volume.labels with
            | Error e -> Error e
            | Ok () -> go ((name, found) :: acc) rest))
  in
  go [] (Config.Effective.named_volumes loaded.effective)

let check_volume_users ?(run = fun argv -> Process.run argv) ~except names =
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | name :: rest -> (
        match Podman.volume_users ~run name with
        | Error e -> Error (Podman e)
        | Ok users -> (
            match
              List.filter
                (fun (c : Podman.container_summary) ->
                  not (List.mem c.id except))
                users
              |> List.sort (fun (a : Podman.container_summary) b ->
                  String.compare a.id b.id)
            with
            | [] -> go acc rest
            | others -> go ((name, others) :: acc) rest))
  in
  match go [] names with
  | Error e -> Error e
  | Ok [] -> Ok ()
  | Ok in_use ->
      let text = Terminal_text.escape in
      let container (c : Podman.container_summary) =
        let id = String.sub c.id 0 (min 12 (String.length c.id)) in
        match c.names with
        | name :: _ -> text name ^ " (" ^ text id ^ ")"
        | [] -> text id
      in
      Error
        (Conflict
           (String.concat "\n"
              (List.map
                 (fun (name, users) ->
                   "Volume " ^ text name ^ " is used by "
                   ^ (match users with
                     | [ _ ] -> "another container: "
                     | _ -> "other containers: ")
                   ^ String.concat ", " (List.map container users))
                 in_use
              @ [
                  "  Deco does not remove a volume another container uses; \
                   remove those containers first.";
                ])))
