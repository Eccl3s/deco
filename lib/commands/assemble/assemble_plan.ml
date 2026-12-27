type operation =
  | Availability
  | Image_inspect
  | Container_inspect
  | Build
  | Built_inspect
  | Create
  | Created_inspect
  | Start
  | Started_inspect

type argument = Command_plan.argument =
  | Literal of string
  | Redacted of { shown : string; actual : string }
  | Image_id
  | Container_id
  | Built_at

type step = {
  operation : operation;
  condition : string option;
  command : argument list;
}

type t = {
  image_name : string;
  container_name : string;
  build : argument list;
  uncached_build : argument list;
  create : argument list;
  steps : step list;
  secrets : string list;
  image_sources : string list;
  volumes : (string * string list) list;
  resources : (string * string) list;
  post_create : argument list option;
  post_start : argument list option;
}

type error = string

let literals xs = List.map (fun s -> Literal s) xs
let quote = Command_plan.quote
let resolve = Command_plan.resolve
let render_command = Command_plan.render_command
let render_multiline = Command_plan.render_multiline

let resource_controller = function
  | "cpus" -> "cpu"
  | "memory" | "memory_swap" -> "memory"
  | _ -> "pids"

let describe_resources limits =
  String.concat ", "
    (List.map
       (fun (key, value) ->
         key ^ " = " ^ Terminal_text.escape value ^ ", needing the "
         ^ resource_controller key ^ " cgroup controller")
       limits)

let render t =
  let command operation =
    (List.find (fun step -> step.operation = operation) t.steps).command
  in
  let hook name condition =
    Option.map (fun command -> Hook.render_step ~condition name command ^ "\n")
  in
  let moved =
    "\n\
    \   A container or image this project left at another root that no longer \
     exists is removed before building, keeping its volumes, and then created \
     again. If only the image was left there, the existing container is \
     removed too, to be recreated from the rebuilt image; an image another \
     container uses stops assemble before anything changes."
  in
  let steps =
    (match t.resources with
      | [] -> []
      | limits ->
          [
            "Check that Podman can apply each configured resource limit ("
            ^ describe_resources limits
            ^ "); one it cannot apply stops assemble.\n\n    "
            ^ render_command (literals Podman_command.info)
            ^ "\n";
          ])
    @ [
        (match (t.secrets, t.image_sources) with
        | [], [] ->
            "Check for an existing Deco project environment." ^ moved ^ "\n"
        | secrets, images ->
            "Check for an existing Deco project environment." ^ moved
            ^ "\n   If the container is missing, check that each "
            ^ (match (secrets, images) with
              | _ :: _, [] -> "configured Podman secret exists"
              | [], _ -> "image used by an image mount exists locally"
              | _ ->
                  "configured Podman secret and each image used by an image \
                   mount exists")
            ^ " before building; a missing one stops assemble.\n\n"
            ^ String.concat "\n"
                (List.map
                   (fun (kind, name) ->
                     "    "
                     ^ render_command
                         (literals (Podman_command.exists kind name)))
                   (List.map (fun n -> ("secret", n)) secrets
                   @ List.map (fun n -> ("image", n)) images))
            ^ "\n");
      ]
    @ (match t.volumes with
      | [] -> []
      | volumes ->
          [
            "Check that each configured named volume is missing or was created \
             by Deco; any other stops assemble.\n\n"
            ^ String.concat "\n"
                (List.map
                   (fun (name, _) ->
                     "    "
                     ^ render_command
                         (literals (Podman_command.inspect "volume" name)))
                   volumes)
            ^ "\n";
          ])
    @ [
        "Build image " ^ t.image_name ^ " if missing.\n\n"
        ^ render_multiline (command Build)
        ^ "\n";
      ]
    @ (match t.volumes with
      | [] -> []
      | volumes ->
          [
            "If container " ^ t.container_name
            ^ " is missing, first create each missing named volume with this \
               project's ownership labels.\n\n"
            ^ String.concat "\n"
                (List.map
                   (fun (_, command) -> render_multiline (literals command))
                   volumes)
            ^ "\n";
          ])
    @ [
        "Create container " ^ t.container_name ^ " if missing"
        ^ (if
             List.exists
               (function
                 | Literal arg -> String.starts_with ~prefix:"--cap-add=" arg
                 | Redacted _ | Image_id | Container_id | Built_at -> false)
               (command Create)
           then
             ", after checking that the image's "
             ^ Container_runtime.capabilities_label
             ^ " label, if it has one, allows every --cap-add entry"
           else "")
        ^ ".\n\n"
        ^ render_multiline (command Create)
        ^ "\n";
        "Start " ^ t.container_name ^ " if needed.\n";
      ]
    @ Option.to_list
        (hook Hook.Post_create
           "If the container is new or had never been started" t.post_create)
    @ Option.to_list
        (hook Hook.Post_start "If the container was created or started"
           t.post_start)
  in
  "Assemble preview\nNo commands will be run.\n\n"
  ^ Command_plan.render_steps steps
  ^ (if Option.is_some t.post_create || Option.is_some t.post_start then
       "An already running container runs no hook. A failed hook leaves the \
        container running.\n\n"
     else "")
  ^ "<image-id> and <build-time> are resolved when assembling the environment.\n"

let unprotected_git (loaded : Config_loader.t) =
  match loaded.host_paths.git_protection with
  | Host_paths.Unprotected ->
      Some
        (Terminal_text.escape (Filename.concat loaded.project.root ".git")
        ^ " is not a directory, so the Git directory it names is not mounted \
           read-only and code in the container can change it if the workspace \
           contains it. If it does, protect it with a read-only bind entry in \
           [[mounts.volumes]] whose source is that directory, or set \
           mounts.workspace.protect_git = false to accept this.")
  | Protected | Disabled | Not_applicable -> None

let make (loaded : Config_loader.t) =
  let c = loaded.effective and paths = loaded.host_paths in
  let image = Config.Effective.image_reference c.image in
  let label_args labels =
    List.concat_map (fun (k, v) -> [ "--label"; k ^ "=" ^ v ]) labels
  in
  let labels =
    Ownership.labels ~project:c.project.name ~project_root:loaded.project.root
  in
  let user_build, user_create =
    match loaded.identity with
    | User_identity.Image -> ([], [])
    | Root -> ([], [ "--user"; User_identity.root_user ])
    | Keep_id { name; container; _ } ->
        ( [
            ("USER_NAME", name);
            ("USER_UID", string_of_int container.uid);
            ("USER_GID", string_of_int container.gid);
          ],
          [
            Printf.sprintf "--userns=keep-id:uid=%d,gid=%d" container.uid
              container.gid;
            "--user";
            name;
          ] )
  in
  let identity =
    User_identity.labelled_ids loaded.identity
    |> Option.map Ownership.identity_label
    |> Option.to_list
  in
  let build_command ~pull ~no_cache =
    literals
      ([
         "podman";
         "--remote=false";
         "build";
         "--file";
         paths.containerfile;
         "--tag";
         image;
         (if pull then "--pull=newer" else "--pull=missing");
       ]
      @ (if no_cache then [ "--no-cache" ] else [])
      @ (match c.build.target with
        | None -> []
        | Some target -> [ "--target"; target ])
      @ label_args labels)
    @ [ Literal "--label"; Built_at ]
    @ literals
        (List.concat_map
           (fun (k, v) -> [ "--build-arg"; k ^ "=" ^ v ])
           (List.sort compare (c.build.args @ user_build))
        @ [ "--"; paths.build_context ])
  in
  let build = build_command ~pull:c.build.pull ~no_cache:c.build.no_cache in
  let mount =
    match (c.mounts.workspace, paths.workspace_source) with
    | None, None -> Ok []
    | Some w, Some source ->
        if String.contains source ':' || String.contains w.target ':' then
          Error "Workspace mount paths cannot contain colons"
        else if
          List.exists
            (fun (p : Host_paths.protected_path) ->
              String.contains p.source ',' || String.contains p.target ',')
            paths.protected
        then Error "Protected workspace paths cannot contain commas"
        else
          Ok
            ([
               "--volume";
               (source ^ ":" ^ w.target
               ^
               match w.relabel with
               | Config.Shared -> ":z"
               | Private -> ":Z"
               | No_relabel -> "");
             ]
            (* After the workspace, so they cover it; never relabelled, since
               the workspace relabel already covers their content. *)
            @ List.concat_map
                (fun (p : Host_paths.protected_path) ->
                  [
                    "--mount";
                    "type=bind,source=" ^ p.source ^ ",destination=" ^ p.target
                    ^ ",ro=true";
                  ])
                paths.protected)
    | _ -> Error "Workspace configuration and resolved paths disagree"
  in
  (* After the workspace and its protection mounts, in configured order; bind
     mounts use their canonical sources, which may differ from the configured
     ones that validation checked. *)
  let mount =
    Result.bind mount (fun workspace ->
        if List.length c.mounts.volumes <> List.length paths.volume_sources then
          Error "Mount configuration and resolved paths disagree"
        else if
          List.exists
            (function Some s -> String.contains s ',' | None -> false)
            paths.volume_sources
        then Error "Bind mount sources cannot contain commas"
        else
          Ok
            (workspace
            @ List.concat
                (List.map2
                   (fun volume source ->
                     [ "--mount"; Config.Effective.mount_value volume ~source ])
                   c.mounts.volumes paths.volume_sources)))
  in
  match mount with
  | Error e -> Error e
  | Ok mount ->
      let create =
        literals
          ([ "podman"; "--remote=false"; "create"; "--name"; c.container.name ]
          (* Podman refuses --init in a shared PID namespace, where the
             container's process cannot be PID 1. *)
          @ (if Config.Effective.private_pid c.container.namespaces then
               [ "--init" ]
             else [])
          @ [ "--pull=never" ]
          @ label_args
              (labels @ identity
              @ [
                  (Container_runtime.shell_label, c.container.shell);
                  (Create_settings.label, Create_settings.of_loaded loaded);
                ])
          @ user_create
          @ (if c.container.privileged then [ "--privileged" ] else [])
          @ List.concat_map
              (fun (flag, values) -> List.map (fun v -> flag ^ "=" ^ v) values)
              [
                ("--device", c.container.devices);
                ("--cap-add", c.container.cap_add);
                ("--cap-drop", c.container.cap_drop);
                ("--security-opt", c.container.security_options);
                ("--pid", Option.to_list c.container.namespaces.pid);
                ("--ipc", Option.to_list c.container.namespaces.ipc);
                ("--uts", Option.to_list c.container.namespaces.uts);
                ("--cgroupns", Option.to_list c.container.namespaces.cgroup);
                (* Validation rejects this in keep-id mode, whose own --userns
                   is in user_create. *)
                ("--userns", Option.to_list c.container.namespaces.user);
                (* Names and options only; Podman supplies the contents. *)
                ( "--secret",
                  List.map Config.Effective.secret_value c.container.secrets );
                ( "--network",
                  Option.to_list
                    (Option.map Config.Effective.network_mode_name
                       c.network.mode) );
                ("--dns", c.network.dns);
                ( "--publish",
                  List.map Config.Effective.publish_value c.network.ports );
              ]
          @ Config.Effective.resource_flags c.container.resources
          @ List.concat_map (fun path -> [ "--env-file"; path ]) paths.env_files
          )
        (* Values are never displayed; --env overrides --env-file in Podman
           whatever their order. *)
        @ List.concat_map
            (fun (name, value) ->
              [
                Literal "--env";
                Redacted
                  { shown = name ^ "=<hidden>"; actual = name ^ "=" ^ value };
              ])
            c.container.environment
        @ literals
            ((match c.container.workdir with
               | None -> []
               | Some w -> [ "--workdir"; w ])
            @ mount @ [ "--" ])
        @ [ Image_id ]
      in
      let roles =
        [
          Availability;
          Image_inspect;
          Container_inspect;
          Build;
          Built_inspect;
          Create;
          Created_inspect;
          Start;
          Started_inspect;
        ]
      in
      let step ?condition command =
        { operation = Availability; condition; command }
      in
      let steps =
        [
          step (literals Podman_command.version);
          step (literals (Podman_command.inspect "image" image));
          step (literals (Podman_command.inspect "container" c.container.name));
          step
            ~condition:
              ("After ownership and compatibility checks pass, if image "
             ^ quote image ^ " is missing")
            build;
          step ~condition:"After building the missing image"
            (literals (Podman_command.inspect "image" image));
          step
            ~condition:
              ("After ownership and compatibility checks pass, if container "
             ^ quote c.container.name ^ " is missing")
            create;
          step ~condition:"After creating the missing container"
            (literals
               [ "podman"; "--remote=false"; "container"; "inspect"; "--" ]
            @ [ Container_id ]);
          step
            ~condition:
              ("After ownership and compatibility checks pass, if container "
             ^ quote c.container.name ^ " is new or stopped")
            (literals [ "podman"; "--remote=false"; "start"; "--" ]
            @ [ Container_id ]);
          step ~condition:"After starting the container"
            (literals
               [ "podman"; "--remote=false"; "container"; "inspect"; "--" ]
            @ [ Container_id ]);
        ]
      in
      assert (List.length roles = List.length steps);
      let steps =
        List.map2 (fun operation step -> { step with operation }) roles steps
      in
      let volumes =
        List.map
          (fun name ->
            ( name,
              Podman_command.create_volume ~labels:Ownership.volume_labels name
            ))
          (Config.Effective.named_volumes c)
      in
      if
        List.exists (fun step -> Command_plan.contains_nul step.command) steps
        || List.exists
             (fun (_, command) -> Command_plan.contains_nul (literals command))
             volumes
      then Error "Command arguments cannot contain NUL bytes"
      else
        Ok
          {
            image_name = image;
            container_name = c.container.name;
            build;
            uncached_build = build_command ~pull:true ~no_cache:true;
            create;
            steps;
            secrets =
              List.sort_uniq String.compare
                (List.map
                   (fun (s : Config.Effective.secret) -> s.name)
                   c.container.secrets);
            image_sources = Container_runtime.image_mount_sources loaded;
            volumes;
            resources =
              Config.Effective.configured_resources c.container.resources;
            post_create = Hook.command loaded Hook.Post_create;
            post_start = Hook.command loaded Hook.Post_start;
          }
