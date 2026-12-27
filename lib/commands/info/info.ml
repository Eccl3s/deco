type project = {
  name : string;
  description : string option;
  root : string;
  config : string;
}

type podman = { available : bool; version : string option }
type moved = { root : string; gone : bool }

type image = {
  name : string;
  tag : string;
  id : string option;
  exists : bool option;
  created : float option;
  age : Image_age.t;
  owned : bool option;
  moved_from : moved option;
}

type container = {
  name : string;
  id : string option;
  exists : bool option;
  state : string option;
  podman_state : string option;
  created : float option;
  owned : bool option;
  moved_from : moved option;
  compatible : bool option;
  incompatibilities : string list;
}

type runtime = { user_mode : string; workdir : string option; shell : string }

type security = {
  privileged : bool;
  devices : string list;
  cap_add : string list;
  cap_drop : string list;
  security_options : string list;
}

type namespaces = Config.Effective.namespaces
type resources = Config.Effective.resources
type secret = { name : string; kind : string; target : string option }
type environment = { variables : string list; env_files : string list }
type protection = { deco : string; git : string }
type network = { mode : string option; dns : string list }

type mount = {
  source : string;
  target : string;
  kind : string;
  readonly : bool;
  relabel : string;
  protected : bool;
}

type volume = { name : string; exists : bool option; owned : bool option }
type port = { host : int; container : int; protocol : string; bind : string }

type trust = {
  state : string;
  digest : string;
  trusted_at : float option;
  changed : (string * string) list;
  earlier : Trust.earlier option;
}

type report = {
  project : project;
  trust : trust option;
  podman : podman;
  image : image;
  container : container;
  runtime : runtime;
  security : security;
  namespaces : namespaces;
  resources : resources;
  secrets : secret list;
  environment : environment;
  protection : protection;
  mounts : mount list;
  volumes : volume list;
  network : network;
  ports : port list;
  hooks : string list;
  actions : string list;
}

let state_of_podman = function
  | "running" -> "running"
  | "created" | "configured" | "exited" | "stopped" -> "stopped"
  | "paused" -> "paused"
  | _ -> "unknown"

(* What Podman told us. [None] for a resource means it does not exist. *)
type observed = {
  version : string;
  image : Podman.image option;
  container : Podman.container option;
  volumes : (string * Podman.volume option) list;
  incompatibilities : string list option;
}

let ( let* ) = Result.bind

let observe ~run ~probe (loaded : Config_loader.t) =
  let reference = Config.Effective.image_reference loaded.effective.image in
  let container_name = loaded.effective.container.name in
  let owned labels =
    Result.is_ok
      (Ownership.verify ~project:loaded.effective.project.name
         ~project_root:loaded.project.root labels)
  in
  let present = function Podman.Absent -> None | Present x -> Some x in
  let* version = Podman.version ~run () in
  let* image = Podman.inspect_image ~run reference in
  let* container = Podman.inspect_container ~run container_name in
  let image = present image and container = present container in
  let* volumes =
    List.fold_left
      (fun acc name ->
        let* acc = acc in
        let* volume = Podman.inspect_volume ~run name in
        Ok ((name, present volume) :: acc))
      (Ok [])
      (Config.Effective.named_volumes loaded.effective)
  in
  let volumes = List.rev volumes in
  let* incompatibilities =
    match (image, container) with
    | Some i, Some c when owned i.labels && owned c.labels ->
        let strict = Container_runtime.incompatibilities loaded i c in
        let relaxed =
          Container_runtime.incompatibilities ~selinux_enabled:false loaded i c
        in
        if strict = relaxed then Ok (Some strict)
        else
          let* enabled =
            Container_runtime.make_selinux_resolver ~run ~probe () ()
          in
          Ok (Some (if enabled then strict else relaxed))
    | _ -> Ok None
  in
  Ok ({ version; image; container; volumes; incompatibilities }, owned)

let build ~now ~root_gone ~trust (loaded : Config_loader.t) observed =
  let e = loaded.effective in
  let moved labels =
    Option.map
      (fun root -> { root; gone = root_gone root })
      (Ownership.moved ~project:e.project.name ~project_root:loaded.project.root
         labels)
  in
  let created t = Option.bind t Timestamp.parse in
  let image_workdir =
    match observed with
    | Some ({ image = Some i; _ }, _) when i.Podman.workdir <> "" ->
        Some i.workdir
    | _ -> None
  in
  let image : image =
    let base =
      {
        name = e.image.name;
        tag = e.image.tag;
        id = None;
        exists = None;
        created = None;
        age = Image_age.Unknown;
        owned = None;
        moved_from = None;
      }
    in
    match observed with
    | None -> base
    | Some ({ image = None; _ }, _) -> { base with exists = Some false }
    | Some ({ image = Some i; _ }, owned) ->
        {
          base with
          id = Some i.id;
          exists = Some true;
          created = created i.created;
          age =
            Image_age.of_labels ~now:(now ()) ~max_age:e.image.max_age i.labels;
          owned = Some (owned i.labels);
          moved_from = moved i.labels;
        }
  in
  let container : container =
    let base =
      {
        name = e.container.name;
        id = None;
        exists = None;
        state = None;
        podman_state = None;
        created = None;
        owned = None;
        moved_from = None;
        compatible = None;
        incompatibilities = [];
      }
    in
    match observed with
    | None -> base
    | Some ({ container = None; _ }, _) -> { base with exists = Some false }
    | Some ({ container = Some c; incompatibilities; _ }, owned) ->
        {
          base with
          id = Some c.id;
          exists = Some true;
          state = Some (state_of_podman c.state);
          podman_state = Some c.state;
          created = created c.created;
          owned = Some (owned c.labels);
          moved_from = moved c.labels;
          compatible = Option.map (fun xs -> xs = []) incompatibilities;
          incompatibilities = Option.value ~default:[] incompatibilities;
        }
  in
  let mounts =
    match e.mounts.workspace with
    | None -> []
    | Some w ->
        [
          {
            source =
              Option.value ~default:w.source loaded.host_paths.workspace_source;
            target = w.target;
            kind = "bind";
            readonly = false;
            relabel =
              (match w.relabel with
              | Config.Shared -> "shared"
              | Private -> "private"
              | No_relabel -> "none");
            protected = false;
          };
        ]
        @ List.map
            (fun (p : Host_paths.protected_path) ->
              {
                source = p.source;
                target = p.target;
                kind = "bind";
                readonly = true;
                relabel = "none";
                protected = true;
              })
            loaded.host_paths.protected
  in
  (* Additional mounts follow, in configured order. A bind mount reports its
     canonical source, an image mount the image, and the others none. *)
  let mounts =
    mounts
    @
    if
      List.length e.mounts.volumes
      <> List.length loaded.host_paths.volume_sources
    then []
    else
      List.map2
        (fun (v : Config.Effective.volume) source ->
          {
            source =
              (match (source, v.source) with
              | Some canonical, _ -> canonical
              | None, Some configured -> configured
              | None, None -> "-");
            target = v.target;
            kind = Config.Effective.mount_type_name v.kind;
            readonly = v.readonly;
            relabel =
              (match v.relabel with
              | Config.Shared -> "shared"
              | Private -> "private"
              | No_relabel -> "none");
            protected = false;
          })
        e.mounts.volumes loaded.host_paths.volume_sources
  in
  let protection_state = function
    | Host_paths.Protected -> "protected"
    | Unprotected -> "unprotected"
    | Disabled -> "disabled"
    | Not_applicable -> "not-applicable"
  in
  {
    project =
      {
        name = e.project.name;
        description = e.project.description;
        root = loaded.project.root;
        config = loaded.project.config_path;
      };
    trust =
      Option.map
        (fun (status : Trust.status) ->
          {
            state = Trust.state_to_string status.state;
            digest = status.digest.digest;
            trusted_at = status.trusted_at;
            changed =
              List.map
                (fun (path, change) ->
                  (path, Trust_digest.change_to_string change))
                status.changes;
            earlier = status.earlier;
          })
        trust;
    podman =
      {
        available = Option.is_some observed;
        version = Option.map (fun (o, _) -> o.version) observed;
      };
    image;
    container;
    runtime =
      {
        user_mode =
          (match loaded.identity with
          | User_identity.Image -> "image"
          | Root -> "root"
          | Keep_id _ -> "keep-id");
        workdir =
          (match e.container.workdir with
          | Some w -> Some w
          | None -> image_workdir);
        shell = e.container.shell;
      };
    security =
      {
        privileged = e.container.privileged;
        devices = e.container.devices;
        cap_add = e.container.cap_add;
        cap_drop = e.container.cap_drop;
        security_options = e.container.security_options;
      };
    namespaces = e.container.namespaces;
    resources = e.container.resources;
    secrets =
      List.map
        (fun (s : Config.Effective.secret) ->
          {
            name = s.name;
            kind = Config.Effective.secret_type_name s.kind;
            target = s.target;
          })
        e.container.secrets;
    environment =
      {
        variables =
          List.sort_uniq String.compare (List.map fst e.container.environment);
        env_files = loaded.host_paths.env_files;
      };
    protection =
      {
        deco = protection_state loaded.host_paths.deco_protection;
        git = protection_state loaded.host_paths.git_protection;
      };
    mounts;
    volumes =
      (match observed with
      | None ->
          List.map
            (fun name -> { name; exists = None; owned = None })
            (Config.Effective.named_volumes e)
      | Some ({ volumes; _ }, owned) ->
          List.map
            (fun (name, volume) ->
              match volume with
              | None -> { name; exists = Some false; owned = None }
              | Some (v : Podman.volume) ->
                  {
                    name;
                    exists = Some true;
                    owned =
                      Some (Result.is_ok (Ownership.verify_volume v.labels));
                  })
            volumes);
    network =
      {
        mode = Option.map Config.Effective.network_mode_name e.network.mode;
        dns = e.network.dns;
      };
    ports =
      List.map
        (fun (p : Config.Effective.port) ->
          {
            host = p.host;
            container = p.container;
            protocol = Config.Effective.protocol_name p.protocol;
            bind = p.bind;
          })
        e.network.ports;
    hooks = List.map fst (Config.Effective.configured_hooks e.hooks);
    actions = List.map fst e.actions;
  }

let collect ?(now = Unix.gettimeofday) ?run ?read_many
    ?(probe = fun () -> Container_runtime.local_selinux ())
    ?(root_gone = Ownership.root_gone) ~trust (loaded : Config_loader.t) =
  let reference = Config.Effective.image_reference loaded.effective.image in
  let base = Option.value ~default:(fun argv -> Process.run argv) run in
  let result =
    let* run =
      Container_runtime.preflight ?run ?read_many
        ([
           Podman_command.version_json;
           Podman_command.inspect "image" reference;
           Podman_command.inspect "container" loaded.effective.container.name;
         ]
        @ List.map
            (Podman_command.inspect "volume")
            (Config.Effective.named_volumes loaded.effective))
    in
    match observe ~run ~probe loaded with
    | Error (Podman.Runtime _ as original) -> (
        (* A failed query may mean Podman stopped being usable. *)
        match Podman.available ~run:base () with
        | Error e -> Error e
        | Ok () -> Error original)
    | other -> other
  in
  match result with
  | Ok observed -> Ok (build ~now ~root_gone ~trust loaded (Some observed), None)
  | Error (Podman.Unavailable reason) ->
      Ok (build ~now ~root_gone ~trust loaded None, Some reason)
  | Error e -> Error e

let render_json (r : report) =
  let str s = `String s in
  let opt f = function None -> `Null | Some x -> f x in
  let bool b = `Bool b in
  let time t = `String (Timestamp.to_rfc3339 t) in
  let strings xs = `List (List.map str xs) in
  let moved_json =
    opt (fun m -> `Assoc [ ("root", str m.root); ("gone", bool m.gone) ])
  in
  let built_at, stale =
    match r.image.age with
    | Image_age.Unknown -> (None, None)
    | Built { at; stale; _ } -> (Some at, Some stale)
  in
  let json =
    `Assoc
      [
        ( "project",
          `Assoc
            [
              ("name", str r.project.name);
              ("description", opt str r.project.description);
              ("root", str r.project.root);
              ("config", str r.project.config);
            ] );
        ( "trust",
          opt
            (fun t ->
              `Assoc
                [
                  ("state", str t.state);
                  ("digest", str t.digest);
                  ("trusted_at", opt time t.trusted_at);
                  ( "changed",
                    `List
                      (List.map
                         (fun (path, change) ->
                           `Assoc [ ("path", str path); ("change", str change) ])
                         t.changed) );
                  ( "earlier_approval",
                    opt
                      (fun (e : Trust.earlier) ->
                        `Assoc
                          [
                            ("root", str e.root);
                            ("trusted_at", time e.trusted_at);
                          ])
                      t.earlier );
                ])
            r.trust );
        ( "podman",
          `Assoc
            [
              ("available", bool r.podman.available);
              ("version", opt str r.podman.version);
            ] );
        ( "image",
          `Assoc
            [
              ("name", str r.image.name);
              ("tag", str r.image.tag);
              ("id", opt str r.image.id);
              ("exists", opt bool r.image.exists);
              ("created", opt time r.image.created);
              ("built_at", opt time built_at);
              ("stale", opt bool stale);
              ("owned", opt bool r.image.owned);
              ("moved_from", moved_json r.image.moved_from);
            ] );
        ( "container",
          `Assoc
            [
              ("name", str r.container.name);
              ("id", opt str r.container.id);
              ("exists", opt bool r.container.exists);
              ("state", opt str r.container.state);
              ("podman_state", opt str r.container.podman_state);
              ("created", opt time r.container.created);
              ("owned", opt bool r.container.owned);
              ("moved_from", moved_json r.container.moved_from);
              ("compatible", opt bool r.container.compatible);
              ("incompatibilities", strings r.container.incompatibilities);
            ] );
        ( "runtime",
          `Assoc
            [
              ("user_mode", str r.runtime.user_mode);
              ("workdir", opt str r.runtime.workdir);
              ("shell", str r.runtime.shell);
            ] );
        ( "security",
          `Assoc
            [
              ("privileged", bool r.security.privileged);
              ("devices", strings r.security.devices);
              ("cap_add", strings r.security.cap_add);
              ("cap_drop", strings r.security.cap_drop);
              ("security_options", strings r.security.security_options);
            ] );
        ( "namespaces",
          let n = r.namespaces in
          `Assoc
            [
              ("pid", opt str n.pid);
              ("ipc", opt str n.ipc);
              ("uts", opt str n.uts);
              ("cgroup", opt str n.cgroup);
              ("user", opt str n.user);
            ] );
        ( "environment",
          `Assoc
            [
              ("variables", strings r.environment.variables);
              ("env_files", strings r.environment.env_files);
            ] );
        ( "secrets",
          `List
            (List.map
               (fun (s : secret) ->
                 `Assoc
                   [
                     ("name", str s.name);
                     ("type", str s.kind);
                     ("target", opt str s.target);
                   ])
               r.secrets) );
        ( "resources",
          let (l : resources) = r.resources in
          let cpus c =
            if Float.is_integer c && Float.abs c < 1e15 then
              `Int (int_of_float c)
            else `Float c
          in
          `Assoc
            [
              ("cpus", opt cpus l.cpus);
              ("memory", opt str l.memory);
              ("memory_swap", opt str l.memory_swap);
              ("pids", opt (fun n -> `Int n) l.pids);
            ] );
        ( "protection",
          `Assoc
            [ ("deco", str r.protection.deco); ("git", str r.protection.git) ]
        );
        ( "mounts",
          `List
            (List.map
               (fun m ->
                 `Assoc
                   [
                     ("source", str m.source);
                     ("target", str m.target);
                     ("type", str m.kind);
                     ("readonly", bool m.readonly);
                     ("relabel", str m.relabel);
                     ("protected", bool m.protected);
                   ])
               r.mounts) );
        ( "volumes",
          `List
            (List.map
               (fun (v : volume) ->
                 `Assoc
                   [
                     ("name", str v.name);
                     ("exists", opt bool v.exists);
                     ("owned", opt bool v.owned);
                   ])
               r.volumes) );
        ( "network",
          `Assoc
            [ ("mode", opt str r.network.mode); ("dns", strings r.network.dns) ]
        );
        ("dns", strings r.network.dns);
        ( "ports",
          `List
            (List.map
               (fun (p : port) ->
                 `Assoc
                   [
                     ("host", `Int p.host);
                     ("container", `Int p.container);
                     ("protocol", str p.protocol);
                     ("bind", str p.bind);
                   ])
               r.ports) );
        ("hooks", strings r.hooks);
        ("actions", strings r.actions);
      ]
  in
  Yojson.Basic.pretty_to_string json ^ "\n"

(* Human output is built as rows first so field values can be aligned to the
   longest label actually used, whatever labels are added later. *)
type row = Field of string * string | Line of string

let render_human ~now ~ignored r =
  let rows = ref [] in
  let add row = rows := row :: !rows in
  let line fmt = Printf.ksprintf (fun s -> add (Line s)) fmt in
  let safe = Terminal_text.escape in
  let section first title =
    if first then line "%s" title else line "\n%s" title
  in
  let field key value = add (Field (key ^ ":", value)) in
  let opt f = function None -> "-" | Some x -> f x in
  let text = opt safe in
  let yes_no b = if b then "yes" else "no" in
  (* Not owned because a moved copy of the project left it: say where, and
     whether that copy is gone. *)
  let owned owned moved =
    match (owned, moved) with
    | Some false, Some m ->
        "no (left by this project at " ^ safe m.root
        ^
        if m.gone then ", which no longer exists; run deco assemble)"
        else ", which still exists or cannot be checked)"
    | _ -> opt yes_no owned
  in
  let time = opt (Timestamp.to_human ~now) in
  let items title render = function
    | [] ->
        section false title;
        line "  none"
    | xs ->
        section false title;
        List.iter (fun x -> line "  %s" (render x)) xs
  in
  section true "Project";
  field "Name" (safe r.project.name);
  field "Description" (text r.project.description);
  field "Root" (safe r.project.root);
  field "Config" (safe r.project.config);
  section false "Trust";
  (match r.trust with
  | None ->
      field "State" "-";
      field "Digest" "-";
      field "Approved" "-"
  | Some t ->
      field "State" (safe t.state);
      field "Digest" (safe t.digest);
      field "Approved" (time t.trusted_at);
      Option.iter
        (fun e -> field "Prior approval" (Trust.describe_earlier ~now e))
        t.earlier;
      List.iter
        (fun (path, change) -> line "    - %s %s" (safe change) (safe path))
        t.changed);
  section false "Podman";
  field "Available" (yes_no r.podman.available);
  field "Version" (text r.podman.version);
  section false "Image";
  field "Name" (safe r.image.name);
  field "Tag" (safe r.image.tag);
  field "ID" (text r.image.id);
  field "Exists" (opt yes_no r.image.exists);
  field "Created" (time r.image.created);
  field "Built"
    (match r.image.age with
    | Image_age.Unknown -> "-"
    | Built { at; stale; _ } ->
        Timestamp.to_human ~now at
        ^
        (* Refresh may refuse an image the project does not own. *)
        if not stale then ""
        else if r.image.owned = Some true then ", stale; run deco refresh"
        else ", stale");
  field "Owned" (owned r.image.owned r.image.moved_from);
  section false "Container";
  field "Name" (safe r.container.name);
  field "ID" (text r.container.id);
  field "Exists" (opt yes_no r.container.exists);
  field "State"
    (match (r.container.state, r.container.podman_state) with
    | Some state, Some podman when state <> podman ->
        safe state ^ " (" ^ safe podman ^ ")"
    | Some state, _ -> safe state
    | None, _ -> "-");
  field "Created" (time r.container.created);
  field "Owned" (owned r.container.owned r.container.moved_from);
  field "Compatible" (opt yes_no r.container.compatible);
  List.iter (fun x -> line "    - %s" (safe x)) r.container.incompatibilities;
  section false "Runtime";
  field "User mode" (safe r.runtime.user_mode);
  field "Workdir" (text r.runtime.workdir);
  field "Shell" (safe r.runtime.shell);
  section false "Security";
  let list = function
    | [] -> "none"
    | xs -> String.concat ", " (List.map safe xs)
  in
  field "Privileged" (yes_no r.security.privileged);
  field "Devices" (list r.security.devices);
  field "Cap add" (list r.security.cap_add);
  field "Cap drop" (list r.security.cap_drop);
  field "Options" (list r.security.security_options);
  section false "Namespaces";
  field "PID" (text r.namespaces.pid);
  field "IPC" (text r.namespaces.ipc);
  field "UTS" (text r.namespaces.uts);
  field "Cgroup" (text r.namespaces.cgroup);
  field "User" (text r.namespaces.user);
  section false "Environment";
  field "Variables" (list r.environment.variables);
  field "Env files" (list r.environment.env_files);
  items "Secrets"
    (fun (s : secret) ->
      safe s.name ^ " (" ^ safe s.kind
      ^ (match s.target with Some t -> ", " ^ safe t | None -> "")
      ^ ")")
    r.secrets;
  section false "Resources";
  field "CPUs" (opt Config.Effective.cpus_value r.resources.cpus);
  field "Memory" (text r.resources.memory);
  field "Memory+swap" (text r.resources.memory_swap);
  field "PIDs" (opt string_of_int r.resources.pids);
  section false "Mounts";
  field ".deco" (safe r.protection.deco);
  field ".git" (safe r.protection.git);
  (match r.mounts with
  | [] -> line "  none"
  | mounts ->
      List.iter
        (fun m ->
          line "  %s -> %s (%s, %s, relabel %s%s)" (safe m.source)
            (safe m.target) (safe m.kind)
            (if m.readonly then "read-only" else "read-write")
            (safe m.relabel)
            (if m.protected then ", protected" else ""))
        mounts);
  items "Volumes"
    (fun (v : volume) ->
      safe v.name ^ " ("
      ^ (match (v.exists, v.owned) with
        | None, _ -> "-"
        | Some false, _ -> "missing"
        | Some true, Some false -> "exists, not owned"
        | Some true, _ -> "exists, owned")
      ^ ")")
    r.volumes;
  section false "Network";
  field "Mode"
    (match r.network.mode with Some m -> safe m | None -> "Podman default");
  field "DNS" (list r.network.dns);
  items "Ports"
    (fun (p : port) ->
      (* An IPv6 bind is bracketed so the port is not read as part of it. *)
      let bind =
        if String.contains p.bind ':' then "[" ^ p.bind ^ "]" else p.bind
      in
      Printf.sprintf "%s:%d -> %d/%s" (safe bind) p.host p.container
        (safe p.protocol))
    r.ports;
  items "Hooks" safe r.hooks;
  items "Actions" safe r.actions;
  if ignored <> [] then (
    line "\nIgnored planned settings (not applied yet):";
    List.iter (fun path -> line "  %s" (safe (String.concat "." path))) ignored);
  let rows = List.rev !rows in
  let width =
    List.fold_left
      (fun w -> function
        | Field (k, _) -> max w (String.length k) | Line _ -> w)
      0 rows
  in
  let b = Buffer.create 1024 in
  List.iter
    (function
      | Field (k, v) -> Printf.bprintf b "  %-*s %s\n" width k v
      | Line s -> Printf.bprintf b "%s\n" s)
    rows;
  Buffer.contents b
