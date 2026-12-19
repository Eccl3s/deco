let render ~now (status : Trust.status) (loaded : Config_loader.t) =
  let buffer = Buffer.create 1024 in
  let line fmt =
    Printf.ksprintf
      (fun s ->
        Buffer.add_string buffer s;
        Buffer.add_char buffer '\n')
      fmt
  in
  let safe = Terminal_text.escape in
  let section first title =
    if first then line "%s" title else line "\n%s" title
  in
  let field key value = line "  %-15s %s" (key ^ ":") value in
  let yes_no b = if b then "yes" else "no" in
  let flag flagged note value =
    if flagged then value ^ "  [" ^ note ^ "]" else value
  in
  let within ~dir path =
    path = dir || Trust_digest.relative_to ~dir path <> None
  in
  let effective = loaded.effective in
  let root = status.root in
  section true "Project";
  field "Name" (safe effective.project.name);
  field "Root" (safe root);
  field "Trust state"
    (Trust.state_to_string status.state
    ^
    match (status.state, status.trusted_at) with
    | Trust.Changed, Some time ->
        " (last approved " ^ Timestamp.to_human ~now time ^ ")"
    | (Trust.Trusted | Trust.Changed | Trust.Untrusted), _ -> "");
  Option.iter
    (fun e -> field "Prior approval" (Trust.describe_earlier ~now e))
    status.earlier;
  if status.changes <> [] then (
    section false "Changed since the last approval";
    List.iter (line "%s") (Trust.render_changes status.changes));
  let build = effective.build in
  let host = loaded.host_paths in
  section false "Build";
  field "Context"
    (flag
       (not (within ~dir:status.deco_dir host.build_context))
       "outside .deco/" (safe host.build_context));
  field "Containerfile" (safe host.containerfile);
  field "Target" (match build.target with Some t -> safe t | None -> "-");
  field "Pull" (yes_no build.pull);
  field "No cache" (yes_no build.no_cache);
  field "Build args"
    (match build.args with
    | [] -> "none"
    | args -> String.concat ", " (List.map (fun (name, _) -> safe name) args));
  section false "Image";
  field "Reference" (safe (Config.Effective.image_reference effective.image));
  section false "Container";
  field "Name" (safe effective.container.name);
  field "Shell" (safe effective.container.shell);
  field "Workdir"
    (match effective.container.workdir with Some w -> safe w | None -> "-");
  field "User mode"
    (match effective.user.mode with
    | Config.Keep_id -> "keep-id"
    | Config.Image -> "image"
    | Config.Root -> "root");
  (* Everything here except dropped capabilities can weaken isolation, so it is
     flagged whenever it is set. *)
  let container = effective.container in
  let list note = function
    | [] -> "none"
    | values -> flag true note (String.concat ", " (List.map safe values))
  in
  section false "Security";
  field "Privileged"
    (flag container.privileged "weakens isolation"
       (yes_no container.privileged));
  field "Devices" (list "host devices" container.devices);
  field "Cap add" (list "adds capabilities" container.cap_add);
  field "Cap drop"
    (match container.cap_drop with
    | [] -> "none"
    | values -> String.concat ", " (List.map safe values));
  field "Options" (list "changes confinement" container.security_options);
  (* host, container:<id> and ns:<path> join a namespace outside the
     container; other modes, such as private or nomap, do not. *)
  section false "Namespaces";
  (match Config.Effective.configured_namespaces container.namespaces with
  | [] -> line "  none"
  | modes ->
      List.iter
        (fun (key, mode) ->
          let label =
            match key with
            | "pid" -> "PID"
            | "ipc" -> "IPC"
            | "uts" -> "UTS"
            | "cgroup" -> "Cgroup"
            | _ -> "User"
          in
          field label
            (flag
               (mode = "host"
               || String.starts_with ~prefix:"container:" mode
               || String.starts_with ~prefix:"ns:" mode)
               "joins a namespace outside the container" (safe mode)))
        modes);
  (* Limits restrict the container rather than weaken its isolation, so none
     is flagged. *)
  section false "Resources";
  (match Config.Effective.configured_resources container.resources with
  | [] -> line "  none"
  | limits ->
      List.iter
        (fun (key, value) ->
          field
            (match key with
            | "cpus" -> "CPUs"
            | "memory" -> "Memory"
            | "memory_swap" -> "Memory+swap"
            | _ -> "PIDs")
            (safe value))
        limits);
  (* Names and paths only: values may be secrets, and env file contents are
     not part of the trust digest. *)
  section false "Environment";
  field "Variables"
    (match container.environment with
    | [] -> "none"
    | variables ->
        String.concat ", "
          (List.map safe
             (List.sort_uniq String.compare (List.map fst variables))));
  (match host.env_files with
  | [] -> field "Env files" "none"
  | files ->
      List.iteri
        (fun index file ->
          let value =
            flag (not (within ~dir:root file)) "outside the project" (safe file)
          in
          if index = 0 then field "Env files" value
          else line "  %-15s %s" "" value)
        files);
  (* Names and targets only: Deco never reads a secret's contents, and a
     secret exposes only what its owner stored in Podman. *)
  section false "Secrets";
  (match container.secrets with
  | [] -> line "  none"
  | secrets ->
      List.iter
        (fun (s : Config.Effective.secret) ->
          line "  %s (%s%s)" (safe s.name)
            (Config.Effective.secret_type_name s.kind)
            (match s.target with Some t -> ", " ^ safe t | None -> ""))
        secrets);
  (* Host networking shares the host's network namespace, so it is flagged. *)
  section false "Network";
  field "Mode"
    (match effective.network.mode with
    | None -> "Podman default"
    | Some mode ->
        flag
          (mode = Config.Host_network)
          "removes network isolation"
          (Config.Effective.network_mode_name mode));
  field "DNS"
    (match effective.network.dns with
    | [] -> "none"
    | servers -> String.concat ", " (List.map safe servers));
  (* A port bound to anything but loopback accepts connections from other
     hosts. *)
  section false "Ports";
  (match effective.network.ports with
  | [] -> line "  none"
  | ports ->
      List.iter
        (fun (port : Config.Effective.port) ->
          let bind =
            if String.contains port.bind ':' then "[" ^ port.bind ^ "]"
            else port.bind
          in
          line "  %s"
            (flag
               (not (Config.Ip_literal.is_loopback port.bind))
               "reachable from the network"
               (Printf.sprintf "%s:%d -> %d/%s" (safe bind) port.host
                  port.container
                  (Config.Effective.protocol_name port.protocol))))
        ports);
  section false "Mounts";
  (match (effective.mounts.workspace, host.workspace_source) with
  | Some workspace, Some source ->
      field "Workspace"
        (flag
           (not (within ~dir:root source))
           "outside the project"
           (safe source ^ " -> " ^ safe workspace.target ^ " (read-write)"))
  | Some _, None | None, _ -> field "Workspace" "none");
  (* Workspace protection keeps the container from changing .deco/ and Git's
     hooks and configuration; anything that leaves .git writable is flagged. *)
  let state = function
    | Host_paths.Protected -> "protected"
    | Unprotected -> flag true ".git is not a directory" "unprotected"
    | Disabled -> flag true "protect_git = false" "disabled"
    | Not_applicable -> "not-applicable"
  in
  field "Protect .deco" (state host.deco_protection);
  field "Protect .git" (state host.git_protection);
  (* A bind mount exposes host files to the container; one outside the
     project is flagged, and more so when the container can write to it. *)
  let volume (v : Config.Effective.volume) source =
    let shown =
      match (source, v.source) with
      | Some canonical, _ -> canonical
      | None, Some configured -> configured
      | None, None -> "-"
    in
    let note =
      match (v.kind, source) with
      | Config.Bind_mount, Some canonical when not (within ~dir:root canonical)
        ->
          Some
            (if v.readonly then "outside the project"
             else "outside the project, read-write")
      | _ -> None
    in
    flag (Option.is_some note)
      (Option.value ~default:"" note)
      (safe shown ^ " -> " ^ safe v.target ^ " ("
      ^ Config.Effective.mount_type_name v.kind
      ^ (if v.readonly then ", read-only" else ", read-write")
      ^ ")")
  in
  (match
     if List.length effective.mounts.volumes = List.length host.volume_sources
     then List.map2 volume effective.mounts.volumes host.volume_sources
     else []
   with
  | [] -> field "Volumes" "none"
  | lines ->
      List.iteri
        (fun index value ->
          if index = 0 then field "Volumes" value
          else line "  %-15s %s" "" value)
        lines);
  section false "Hooks";
  (match Config.Effective.configured_hooks effective.hooks with
  | [] -> line "  none"
  | hooks ->
      List.iter
        (fun (name, command) -> line "  %s = %s" name (safe command))
        hooks);
  section false "Actions";
  (match effective.actions with
  | [] -> line "  none"
  | actions ->
      List.iter
        (fun (name, command) -> line "  %s = %s" (safe name) (safe command))
        actions);
  section false "Planned settings (accepted, not applied by this version)";
  (match Config.Decode.planned_settings loaded.contents with
  | [] -> line "  none"
  | settings ->
      List.iter
        (fun (path, value) ->
          line "  %s = %s" (safe (String.concat "." path)) (safe value))
        settings);
  Buffer.contents buffer
