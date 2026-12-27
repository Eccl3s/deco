(** Deco configuration model.

    This module defines the OCaml representation of the subset of
    [.deco/config.toml] supported by Deco, as specified in
    [specs/deco-config.md]. It defines the configuration types used by the
    decoder, partial pure validator, and default resolver. These decoded types
    retain omissions; [Effective] represents default-filled values. Remaining
    semantic and runtime validation and serialisation are deferred.

    Conventions:

    - Required TOML values are plain fields. Optional values are ['a option],
      where [None] means the key was omitted from the file.
    - Top-level tables that may be omitted entirely are ['a option] fields.
    - Key/value tables are association lists; table entry order has no semantic
      meaning.
    - Closed sets of string values are variant types.
    - No default values are resolved here; [None] always means "omitted".

    Tables from the v1 specification that the current commands do not need are
    intentionally not modelled yet: named-volume behaviour for
    [[mounts.volumes]] entries of type ["volume"], which are decoded but not
    applied. Future parsing must reject deferred features rather than silently
    ignore them. Generated templates will explicitly select ["keep-id"] with
    account ["dev"]; omitted user configuration retains the v1 ["image"]
    default. *)

(** User identity strategy from [[user.mode]]. *)
type user_mode =
  | Keep_id  (** TOML ["keep-id"]: map host UID/GID into the container. *)
  | Image  (** TOML ["image"]: use the user configured by the image. *)
  | Root  (** TOML ["root"]: run as UID and GID 0. *)

(** A UID or GID value from [[user]]: the literal ["host"] or an integer. *)
type id_source =
  | Host  (** TOML ["host"]: resolved from the current host user at runtime. *)
  | Id of int  (** An explicit integer UID/GID. *)

(** SELinux relabel policy from [[mounts.workspace.relabel]]. *)
type relabel =
  | Shared  (** TOML ["shared"]; equivalent to the [:z] mount option. *)
  | Private  (** TOML ["private"]; equivalent to the [:Z] mount option. *)
  | No_relabel  (** TOML ["none"]: do not request SELinux relabeling. *)

(** Container network mode from [[network.mode]]. *)
type network_mode =
  | Bridge  (** TOML ["bridge"]: an engine-managed network namespace. *)
  | Host_network  (** TOML ["host"]: share the host network namespace. *)
  | Pasta  (** TOML ["pasta"]: Podman's pasta user-mode networking. *)

(** Transport protocol of a published port. *)
type protocol = Tcp  (** TOML ["tcp"]. *) | Udp  (** TOML ["udp"]. *)

type port = {
  host : int;  (** Required host port to listen on. *)
  container : int;  (** Required port inside the container. *)
  protocol : protocol option;  (** Default [Tcp]. *)
  bind : string option;
      (** Host address to listen on, as an IP literal; default ["127.0.0.1"]. *)
}
(** One [[[network.ports]]] entry. *)

type project = {
  name : string;
      (** Required stable project identifier; engine resource names derive from
          it. *)
  description : string option;  (** Optional human-readable description. *)
}
(** The [[project]] table: project metadata. Required at the top level. *)

type image = {
  name : string option;
      (** Image repository name; default [<project.name>-dev-image]. *)
  tag : string option;  (** Image tag; default ["latest"]. *)
  max_age : string option;
      (** Age after which the image is stale, as written; default ["30d"]. *)
}
(** The [[image]] table: name and age limit of the locally built image. *)

type build = {
  context : string option;
      (** Host build context directory; default [".deco/build"]. *)
  containerfile : string option;
      (** Containerfile path; default ["Containerfile"], resolved against
          [context]. *)
  target : string option;
      (** Named multi-stage build target; none by default. *)
  pull : bool option;  (** Request newer base images; default [false]. *)
  no_cache : bool option;
      (** Disable reuse of cached build layers; default [false]. *)
  args : (string * string) list;
      (** [[build.args]] entries; empty by default. *)
}
(** The [[build]] table together with its [[build.args]] sub-table. *)

type user = {
  name : string option;
      (** Account name; required for [Keep_id]; must be omitted for [Image]. *)
  mode : user_mode option;  (** Identity strategy; default [Image]. *)
  uid : id_source option;
      (** UID for the generated [USER_UID] build arg and runtime identity. *)
  gid : id_source option;
      (** GID for the generated [USER_GID] build arg and runtime identity. *)
}
(** The [[user]] table: identity used for [deco exec] and [deco shell]. Omitted
    UID/GID values default to [Host] for [Keep_id]. *)

type namespaces = {
  pid : string option;  (** Passed as [--pid]. *)
  ipc : string option;  (** Passed as [--ipc]. *)
  uts : string option;  (** Passed as [--uts]. *)
  cgroup : string option;  (** Passed as [--cgroupns]. *)
  user : string option;
      (** Passed as [--userns]; must be omitted in [Keep_id] mode, which sets
          the user namespace itself. *)
}
(** The [[container.namespaces]] table. Each mode is passed literally to Podman;
    [None] passes no flag, so Podman's default applies. *)

type resources = {
  cpus : float option;
      (** Passed as [--cpus]; written as an integer or a float. *)
  memory : string option;  (** Passed as [--memory], as written. *)
  memory_swap : string option;  (** Passed as [--memory-swap], as written. *)
  pids : int option;  (** Passed as [--pids-limit]. *)
}
(** The [[container.resources]] table. [None] passes no flag, so Podman's
    default applies. *)

(** Exposure of a Podman secret, from [[container.secrets.type]]. *)
type secret_type =
  | Secret_mount  (** TOML ["mount"]: a file in the container. *)
  | Secret_env  (** TOML ["env"]: an environment variable. *)

type secret = {
  name : string;  (** Required existing Podman secret name. *)
  kind : secret_type option;  (** TOML [type]; default [Secret_mount]. *)
  target : string option;
      (** Mount path or target name, or variable name; Podman's default when
          omitted. *)
  uid : int option;  (** Mount secrets only. *)
  gid : int option;  (** Mount secrets only. *)
  mode : string option;  (** Mount secrets only: 3 or 4 octal digits. *)
}
(** One [[[container.secrets]]] entry. Deco never reads secret contents. *)

type container = {
  name : string option;
      (** Container name; default [<project.name>-dev-container]. *)
  workdir : string option;
      (** Absolute container working directory for exec and shell. *)
  shell : string option;
      (** Executable used to run commands; default ["sh"]. *)
  privileged : bool option;  (** Privileged mode; default [false]. *)
  devices : string list option;
      (** Host devices, as [HOST_PATH[:CONTAINER_PATH[:PERMISSIONS]]]. *)
  cap_add : string list option;  (** Linux capabilities to add. *)
  cap_drop : string list option;  (** Linux capabilities to drop. *)
  security_options : string list option;
      (** Values passed to [podman create --security-opt]. *)
  env_files : string list option;
      (** Host env file paths, as written, passed to [--env-file]. *)
  environment : (string * string) list option;
      (** [[container.environment]] variables in configured order. Values are
          literal and may be secrets. *)
  namespaces : namespaces option;
      (** [[container.namespaces]]; [None] when omitted. *)
  secrets : secret list option;
      (** [[[container.secrets]]] entries in configured order. *)
  resources : resources option;
      (** [[container.resources]]; [None] when omitted. *)
}
(** The [[container]] table. *)

type workspace = {
  source : string option;  (** Host directory to mount; default ["."]. *)
  target : string;  (** Required absolute container mount point. *)
  relabel : relabel option;
      (** SELinux relabel policy; default [No_relabel]. *)
  protect_git : bool option;
      (** Whether to mount the project's [.git] directory read-only; default
          [true]. *)
}
(** The [[mounts.workspace]] table: bind mount of the project workspace into the
    container. *)

type network = {
  mode : network_mode option;
      (** Network mode; when omitted, Deco passes no [--network] and Podman's
          default applies (a deviation from the v1 ["bridge"] default). *)
  dns : string list option;
      (** DNS server addresses, as IP literals, in configured order. *)
  ports : port list option;
      (** [[[network.ports]]] entries in configured order. *)
}
(** The [[network]] table. *)

(** Mount type from [[mounts.volumes.type]]. *)
type mount_type =
  | Bind_mount  (** TOML ["bind"], the default: a host file or directory. *)
  | Volume_mount
      (** TOML ["volume"]: a named volume; decoded and validated but not applied
          in this version. *)
  | Image_mount  (** TOML ["image"]: the content of a local image. *)
  | Tmpfs_mount  (** TOML ["tmpfs"]: an in-memory filesystem. *)
  | Devpts_mount  (** TOML ["devpts"]: a pseudo-terminal filesystem. *)

type volume = {
  source : string option;
      (** Host path, volume name or image reference; required by [bind],
          [volume] and [image], rejected otherwise. *)
  target : string;  (** Required absolute container path. *)
  kind : mount_type option;  (** TOML [type]; default [Bind_mount]. *)
  readonly : bool option;  (** Default [true] for [image], [false] otherwise. *)
  relabel : relabel option;  (** [bind] only; default [No_relabel]. *)
  subpath : string option;  (** [image] only: an absolute path in the image. *)
  size : int option;  (** [tmpfs] only: size in bytes. *)
  mode : string option;  (** [tmpfs] and [devpts]: 1-4 octal digits. *)
  uid : int option;  (** [devpts] only. *)
  gid : int option;  (** [devpts] only. *)
  max : int option;  (** [devpts] only: maximum pseudo-terminals. *)
  chown : bool option;  (** [tmpfs] only: chown to the container user. *)
}
(** One [[[mounts.volumes]]] entry. *)

type mounts = {
  workspace : workspace option;
      (** [[mounts.workspace]]; [None] when not configured. *)
  volumes : volume list option;
      (** [[[mounts.volumes]]] entries in configured order. *)
}
(** The [[mounts]] table. *)

type hooks = {
  post_create : string option;
      (** Runs once after each container creation, before [post_start]. *)
  post_start : string option;
      (** Runs after every container start that Deco performs. *)
  pre_enter : string option;  (** Runs immediately before [deco shell] entry. *)
  pre_stop : string option;
      (** Runs before Deco stops or removes a running container. *)
}
(** The [[hooks]] table: lifecycle commands run inside the container through
    [<container.shell> -c <command>]. Every key is optional. *)

type t = {
  project : project;  (** Required: the [[project]] table must be present. *)
  image : image option;  (** [[image]]; [None] when omitted. *)
  build : build option;  (** [[build]]; [None] means all build defaults. *)
  user : user option;  (** [[user]]; [None] is equivalent to mode ["image"]. *)
  container : container option;  (** [[container]]; [None] when omitted. *)
  network : network option;  (** [[network]]; [None] when omitted. *)
  mounts : mounts option;  (** [[mounts]]; [None] when omitted. *)
  hooks : hooks option;  (** [[hooks]]; [None] when omitted. *)
  actions : (string * string) list option;
      (** [[actions]]: action name and command pairs in file order; [None] when
          omitted. *)
}
(** The top-level configuration, mirroring [.deco/config.toml]. *)
