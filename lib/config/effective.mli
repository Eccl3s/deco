(** Default-filled configuration. This is not a fully validated runtime model.
    Paths are unresolved and host identities are symbolic. Optional workdir
    delegates to the image when absent. Values do not retain explicit/defaulted
    provenance; callers needing that distinction must retain the decoded config.
*)

type project = Config_types.project

type image = {
  name : string;
  tag : string;
  max_age : int option;
      (** Seconds after its build at which the image is stale; [None] when
          [image.max_age] is ["off"]. *)
}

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
(** The [[container.resources]] limits; every key [None] when omitted, so no
    flag is passed and Podman's default applies. *)

type secret = {
  name : string;
  kind : Config_types.secret_type;  (** [Secret_mount] when omitted. *)
  target : string option;
  uid : int option;
  gid : int option;
  mode : string option;
}

type container = {
  name : string;
  workdir : string option;
  shell : string;
  privileged : bool;  (** [false] when omitted. *)
  devices : string list;
  cap_add : string list;
  cap_drop : string list;
  security_options : string list;
      (** The lists are empty when omitted and keep their configured order. *)
  env_files : string list;
      (** Host env file paths as written, resolved later against the project
          root. *)
  environment : (string * string) list;
      (** Variables in configured order; values are literal and never shown. *)
  namespaces : namespaces;  (** Every mode [None] when omitted. *)
  secrets : secret list;  (** Configured order; empty when omitted. *)
  resources : resources;  (** Every limit [None] when omitted. *)
}

type workspace = {
  source : string;
  target : string;
  relabel : Config_types.relabel;
  protect_git : bool;
      (** [true] when omitted: the project's [.git] directory is mounted
          read-only. The project's [.deco/] is always protected. *)
}

type port = {
  host : int;
  container : int;
  protocol : Config_types.protocol;  (** [Tcp] when omitted. *)
  bind : string;  (** ["127.0.0.1"] when omitted. *)
}

type network = {
  mode : Config_types.network_mode option;
      (** [None] when omitted: Deco passes no [--network], so Podman's default
          applies. *)
  dns : string list;  (** Empty when omitted; keeps the configured order. *)
  ports : port list;  (** Empty when omitted; keeps the configured order. *)
}

type volume = {
  index : int;
      (** Position in the configured [[[mounts.volumes]]] array, for diagnostics
          such as [mounts.volumes[2].source]. *)
  source : string option;
      (** As configured; bind sources are resolved later by [Host_paths]. For a
          named volume, the volume name. *)
  target : string;
  kind : Config_types.mount_type;
  readonly : bool;
      (** Defaults to [true] for image mounts, [false] otherwise. *)
  relabel : Config_types.relabel;  (** [No_relabel] unless a bind sets it. *)
  subpath : string option;
  size : int option;
  mode : string option;
  uid : int option;
  gid : int option;
  max : int option;
  chown : bool;
}

type mounts = {
  workspace : workspace option;
  volumes : volume list;
      (** The [[[mounts.volumes]]] entries in configured order. *)
}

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
  hooks : hooks;  (** Configured lifecycle hooks; all [None] when omitted. *)
  actions : (string * string) list;
      (** Configured actions as [(name, command)] pairs sorted by name; empty
          when omitted. *)
}

val image_reference : image -> string
(** The configured image as Podman references it when building, inspecting and
    removing it: [name:tag]. The parts are joined as configured, with no
    normalisation; validation has already checked their syntax. *)

val configured_namespaces : namespaces -> (string * string) list
(** The configured namespace modes as [(key, mode)] pairs in the fixed order
    [pid], [ipc], [uts], [cgroup], [user], omitting unset ones. *)

val cpus_value : float -> string
(** [cpus] as passed to Podman: the shortest decimal that reads back as the same
    value, so [2.] is ["2"] and [2.5] is ["2.5"]. *)

val configured_resources : resources -> (string * string) list
(** The configured limits as [(key, value)] pairs in the fixed order [cpus],
    [memory], [memory_swap], [pids], omitting unset ones. [cpus] is rendered
    with {!cpus_value}; sizes are as written. *)

val resource_flags : resources -> string list
(** {!configured_resources} as [podman create] flags: [--cpus=], [--memory=],
    [--memory-swap=] and [--pids-limit=]. *)

val private_pid : namespaces -> bool
(** Whether the container gets its own PID namespace: [pid] is unset or
    ["private"]. Podman refuses [--init] otherwise, since the container's
    process cannot be PID 1 in a shared PID namespace. *)

val secret_type_name : Config_types.secret_type -> string
(** ["mount"] or ["env"]. *)

val secret_value : secret -> string
(** The [podman create --secret] value:
    [NAME,type=TYPE[,target=T][,uid=N][,gid=N][,mode=M]], with only the
    configured options. It names the secret; it never contains its contents. *)

val named_volumes : t -> string list
(** The distinct named volumes configured by [type = "volume"] entries, sorted
    by name: the volumes Deco creates, verifies and removes. *)

val mount_type_name : Config_types.mount_type -> string
(** ["bind"], ["volume"], ["image"], ["tmpfs"] or ["devpts"]. *)

val mount_value : volume -> source:string option -> string
(** The [podman create --mount] value, with only the configured options:
    [type=bind,source=S,destination=T[,ro=true][,relabel=shared|private]],
    [type=volume,source=NAME,destination=T[,ro=true]],
    [type=image,source=I,destination=T[,subpath=P][,rw=true]] (image mounts are
    read-only unless [rw=true]),
    [type=tmpfs,destination=T[,tmpfs-size=N][,tmpfs-mode=M][,ro=true][,U=true]]
    or [type=devpts,destination=T[,uid=N][,gid=N][,mode=M][,max=N]]. [source]
    replaces the configured source, for a bind's canonical host path. *)

val network_mode_name : Config_types.network_mode -> string
(** The TOML spelling of a network mode, which is also the value Podman takes
    for [--network]: ["bridge"], ["host"] or ["pasta"]. *)

val protocol_name : Config_types.protocol -> string
(** ["tcp"] or ["udp"]. *)

val publish_value : port -> string
(** The [podman create --publish] value for a port:
    [BIND:HOST:CONTAINER/PROTOCOL], with an IPv6 bind address in brackets, as in
    ["[::1]:3000:3000/tcp"]. *)

val configured_hooks : hooks -> (string * string) list
(** The configured hooks as [(key, command)] pairs in execution order:
    [post_create], [post_start], [pre_enter], [pre_stop]. *)
