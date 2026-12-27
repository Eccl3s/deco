type user_mode = Keep_id | Image | Root
type id_source = Host | Id of int
type relabel = Shared | Private | No_relabel
type network_mode = Bridge | Host_network | Pasta
type protocol = Tcp | Udp
type project = { name : string; description : string option }

type image = {
  name : string option;
  tag : string option;
  max_age : string option;
}

type build = {
  context : string option;
  containerfile : string option;
  target : string option;
  pull : bool option;
  no_cache : bool option;
  args : (string * string) list;
}

type user = {
  name : string option;
  mode : user_mode option;
  uid : id_source option;
  gid : id_source option;
}

type namespaces = {
  pid : string option;
  ipc : string option;
  uts : string option;
  cgroup : string option;
  user : string option;
}

type resources = {
  cpus : float option;
  memory : string option;
  memory_swap : string option;
  pids : int option;
}

type secret_type = Secret_mount | Secret_env

type secret = {
  name : string;
  kind : secret_type option;
  target : string option;
  uid : int option;
  gid : int option;
  mode : string option;
}

type container = {
  name : string option;
  workdir : string option;
  shell : string option;
  privileged : bool option;
  devices : string list option;
  cap_add : string list option;
  cap_drop : string list option;
  security_options : string list option;
  env_files : string list option;
  environment : (string * string) list option;
  namespaces : namespaces option;
  secrets : secret list option;
  resources : resources option;
}

type workspace = {
  source : string option;
  target : string;
  relabel : relabel option;
  protect_git : bool option;
}

type port = {
  host : int;
  container : int;
  protocol : protocol option;
  bind : string option;
}

type network = {
  mode : network_mode option;
  dns : string list option;
  ports : port list option;
}

type mount_type =
  | Bind_mount
  | Volume_mount
  | Image_mount
  | Tmpfs_mount
  | Devpts_mount

type volume = {
  source : string option;
  target : string;
  kind : mount_type option;
  readonly : bool option;
  relabel : relabel option;
  subpath : string option;
  size : int option;
  mode : string option;
  uid : int option;
  gid : int option;
  max : int option;
  chown : bool option;
}

type mounts = { workspace : workspace option; volumes : volume list option }

type hooks = {
  post_create : string option;
  post_start : string option;
  pre_enter : string option;
  pre_stop : string option;
}

type t = {
  project : project;
  image : image option;
  build : build option;
  user : user option;
  container : container option;
  network : network option;
  mounts : mounts option;
  hooks : hooks option;
  actions : (string * string) list option;
}
