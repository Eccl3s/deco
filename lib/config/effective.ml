type project = Config_types.project
type image = { name : string; tag : string }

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

type mounts = { workspace : workspace option }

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
