type project = Config_types.project
type image = { name : string; tag : string; max_age : int option }

type build = {
  context : string;
  containerfile : string;
  target : string option;
  pull : bool;
  no_cache : bool;
  args : (string * string) list;
}

type user = {
  name : string option;
  mode : Config_types.user_mode;
  uid : Config_types.id_source option;
  gid : Config_types.id_source option;
}

type namespaces = Config_types.namespaces = {
  pid : string option;
  ipc : string option;
  uts : string option;
  cgroup : string option;
  user : string option;
}

type resources = Config_types.resources = {
  cpus : float option;
  memory : string option;
  memory_swap : string option;
  pids : int option;
}

type secret = {
  name : string;
  kind : Config_types.secret_type;
  target : string option;
  uid : int option;
  gid : int option;
  mode : string option;
}

type container = {
  name : string;
  workdir : string option;
  shell : string;
  privileged : bool;
  devices : string list;
  cap_add : string list;
  cap_drop : string list;
  security_options : string list;
  env_files : string list;
  environment : (string * string) list;
  namespaces : namespaces;
  secrets : secret list;
  resources : resources;
}

type workspace = {
  source : string;
  target : string;
  relabel : Config_types.relabel;
  protect_git : bool;
}

type port = {
  host : int;
  container : int;
  protocol : Config_types.protocol;
  bind : string;
}

type network = {
  mode : Config_types.network_mode option;
  dns : string list;
  ports : port list;
}

type volume = {
  index : int;
  source : string option;
  target : string;
  kind : Config_types.mount_type;
  readonly : bool;
  relabel : Config_types.relabel;
  subpath : string option;
  size : int option;
  mode : string option;
  uid : int option;
  gid : int option;
  max : int option;
  chown : bool;
}

type mounts = { workspace : workspace option; volumes : volume list }

type hooks = Config_types.hooks = {
  post_create : string option;
  post_start : string option;
  pre_enter : string option;
  pre_stop : string option;
}

type t = {
  project : project;
  image : image;
  build : build;
  user : user;
  container : container;
  network : network;
  mounts : mounts;
  hooks : hooks;
  actions : (string * string) list;
}

let configured_namespaces (n : namespaces) =
  List.filter_map
    (fun (key, value) -> Option.map (fun value -> (key, value)) value)
    [
      ("pid", n.pid);
      ("ipc", n.ipc);
      ("uts", n.uts);
      ("cgroup", n.cgroup);
      ("user", n.user);
    ]

(* The shortest decimal that reads back as the same float, so 2. is "2" and
   2.5 is "2.5". *)
let cpus_value cpus =
  if Float.is_integer cpus && Float.abs cpus < 1e15 then
    Printf.sprintf "%.0f" cpus
  else
    let rec shortest precision =
      let text = Printf.sprintf "%.*g" precision cpus in
      if precision >= 17 || float_of_string text = cpus then text
      else shortest (precision + 1)
    in
    shortest 1

let configured_resources (r : resources) =
  List.filter_map Fun.id
    [
      Option.map (fun cpus -> ("cpus", cpus_value cpus)) r.cpus;
      Option.map (fun memory -> ("memory", memory)) r.memory;
      Option.map (fun swap -> ("memory_swap", swap)) r.memory_swap;
      Option.map (fun pids -> ("pids", string_of_int pids)) r.pids;
    ]

let resource_flags (r : resources) =
  List.map
    (fun (key, value) ->
      (match key with
        | "cpus" -> "--cpus="
        | "memory" -> "--memory="
        | "memory_swap" -> "--memory-swap="
        | _ -> "--pids-limit=")
      ^ value)
    (configured_resources r)

let private_pid (n : namespaces) =
  match n.pid with None | Some "private" -> true | Some _ -> false

let secret_type_name = function
  | Config_types.Secret_mount -> "mount"
  | Config_types.Secret_env -> "env"

let secret_value (s : secret) =
  String.concat ","
    (s.name
    :: ("type=" ^ secret_type_name s.kind)
    :: List.filter_map Fun.id
         [
           Option.map (fun t -> "target=" ^ t) s.target;
           Option.map (fun n -> "uid=" ^ string_of_int n) s.uid;
           Option.map (fun n -> "gid=" ^ string_of_int n) s.gid;
           Option.map (fun m -> "mode=" ^ m) s.mode;
         ])

let named_volumes (t : t) =
  List.sort_uniq String.compare
    (List.filter_map
       (fun (v : volume) ->
         if v.kind = Config_types.Volume_mount then v.source else None)
       t.mounts.volumes)

let mount_type_name = function
  | Config_types.Bind_mount -> "bind"
  | Config_types.Volume_mount -> "volume"
  | Config_types.Image_mount -> "image"
  | Config_types.Tmpfs_mount -> "tmpfs"
  | Config_types.Devpts_mount -> "devpts"

let mount_value (v : volume) ~source =
  let opt key = Option.map (fun value -> key ^ "=" ^ value) in
  let int key = Option.map (fun n -> key ^ "=" ^ string_of_int n) in
  let flag b text = if b then Some text else None in
  let source = match source with Some s -> Some s | None -> v.source in
  String.concat ","
    (List.filter_map Fun.id
       ([
          Some ("type=" ^ mount_type_name v.kind);
          opt "source" source;
          Some ("destination=" ^ v.target);
        ]
       @
       match v.kind with
       | Config_types.Bind_mount | Volume_mount ->
           [
             flag v.readonly "ro=true";
             (match v.relabel with
             | Config_types.Shared -> Some "relabel=shared"
             | Private -> Some "relabel=private"
             | No_relabel -> None);
           ]
       | Image_mount ->
           [ opt "subpath" v.subpath; flag (not v.readonly) "rw=true" ]
       | Tmpfs_mount ->
           [
             int "tmpfs-size" v.size;
             opt "tmpfs-mode" v.mode;
             flag v.readonly "ro=true";
             flag v.chown "U=true";
           ]
       | Devpts_mount ->
           [
             int "uid" v.uid;
             int "gid" v.gid;
             opt "mode" v.mode;
             int "max" v.max;
           ]))

let network_mode_name = function
  | Config_types.Bridge -> "bridge"
  | Config_types.Host_network -> "host"
  | Config_types.Pasta -> "pasta"

let protocol_name = function
  | Config_types.Tcp -> "tcp"
  | Config_types.Udp -> "udp"

let publish_value (port : port) =
  let bind =
    if String.contains port.bind ':' then "[" ^ port.bind ^ "]" else port.bind
  in
  Printf.sprintf "%s:%d:%d/%s" bind port.host port.container
    (protocol_name port.protocol)

let image_reference (image : image) = image.name ^ ":" ^ image.tag

let configured_hooks (hooks : hooks) =
  List.filter_map
    (fun (name, value) -> Option.map (fun value -> (name, value)) value)
    [
      ("post_create", hooks.post_create);
      ("post_start", hooks.post_start);
      ("pre_enter", hooks.pre_enter);
      ("pre_stop", hooks.pre_stop);
    ]
