type runner = string list -> (Process.result, Process.error) result
(** Read-only Podman operations. No functions print or assign CLI exit codes.

    Process failures are mapped consistently: the availability probes
    ({!available} and {!info}) report any failure as [Unavailable], because
    their purpose is to decide whether Podman is usable. Other operations report
    a failure to launch Podman as [Unavailable] and any other process failure,
    such as capturing output, as [Runtime]. *)

type error =
  | Unavailable of string
  | Runtime of { operation : string; message : string }
  | Invalid_response of { operation : string; message : string }

type 'a presence = Absent | Present of 'a
type labels = (string * string) list

type image = {
  id : string;
  labels : labels;
  user : string;
  workdir : string;
  created : string option;
      (** [Created] exactly as Podman reports it; [None] when absent or [null].
      *)
}

type mount = {
  kind : string;
  source : string;
  destination : string;
  options : string list;
      (** [Mounts[].Options] as reported. For a bind mount, a [z] or [Z] relabel
          option missing there is recovered from [HostConfig.Binds], or failing
          that from the [--volume] arguments of [Config.CreateCommand], since
          Podman 6.2 reports it in neither once the container has been started.
      *)
}

type container = {
  id : string;
  labels : labels;
  state : string;
  image_id : string;
  user : string;
  userns : string;
  workdir : string;
  init : bool;
  mounts : mount list;
  created : string option;
      (** [Created] exactly as Podman reports it; [None] when absent or [null].
      *)
}

type volume = { name : string; labels : labels }
(** A named volume as [podman volume inspect] reports it. *)

val unavailable : Process.error -> error
(** Describe a failure to run Podman at all. A missing program gets a plain
    explanation; other launch failures keep the reason. *)

val available : ?run:runner -> unit -> (unit, error) result

type host_resources = {
  cgroup_version : string option;  (** [host.cgroupVersion], e.g. ["v2"]. *)
  controllers : string list option;
      (** [host.cgroupControllers]: the controllers Podman can use. *)
  cpus : int option;  (** [host.cpus]: the host's online CPU count. *)
  rootless : bool option;  (** [host.security.rootless]. *)
}
(** What [podman info] reports about applying resource limits. Each field is
    [None] when it is missing or has an unexpected type. *)

val host_resources : string -> host_resources
(** Read {!host_resources} from [podman info --format json] output. Never fails:
    unparseable output gives every field [None]. *)

val version : ?run:runner -> unit -> (string, error) result
(** The Podman client version from [podman version --format json]. Like
    {!available}, a failure to run Podman is [Unavailable]; a response without a
    string [Client.Version] is [Invalid_response]. *)

val inspect_image : ?run:runner -> string -> (image presence, error) result

val inspect_container :
  ?run:runner -> string -> (container presence, error) result

val inspect_volume : ?run:runner -> string -> (volume presence, error) result
(** Inspect a named volume, mapped like {!inspect_image}: absence is confirmed
    with [podman volume exists]. *)

val image_exists : ?run:runner -> string -> (bool, error) result
(** Whether a local image with this reference exists, from
    [podman image exists], mapped like {!secret_exists}. Nothing is pulled. *)

val container_exists : ?run:runner -> string -> (bool, error) result
(** Whether a container with this name or ID exists, from
    [podman container exists], mapped like {!secret_exists}. *)

val secret_exists : ?run:runner -> string -> (bool, error) result
(** Whether a Podman secret with this name exists, from [podman secret exists]:
    exit [0] is [true] and [1] is [false]; any other result is [Runtime], and a
    failure to launch Podman is [Unavailable]. The secret's contents are never
    read. *)

val message : Process.result -> string
val decode_image : string -> (image, string) result
val decode_container : string -> (container, string) result
val decode_volume : string -> (volume, string) result

val info : ?run:runner -> unit -> (string, error) result
(** Check availability and return the raw Podman info response. *)

type container_summary = {
  id : string;
  image_id : string;
  names : string list;
  labels : labels;  (** Empty when Podman reports none. *)
}

val list_containers :
  ?run:runner -> unit -> (container_summary list, error) result
(** List all Podman containers with full IDs, including non-running ones.
    Malformed summaries fail instead of omitting possible dependents. *)

val volume_users :
  ?run:runner -> string -> (container_summary list, error) result
(** The containers, running or not, that mount the named volume, from
    [podman container ls --filter volume=NAME], decoded like {!list_containers}.
*)

type listed_container = {
  id : string;  (** Full container ID. *)
  names : string list;
  state : string;  (** Podman's state as reported, such as ["exited"]. *)
  image : string option;
      (** Image reference recorded at creation; [None] when Podman reports none,
          as for rootfs-based containers. *)
  image_id : string option;
      (** Full image ID; [None] when Podman reports none. *)
  labels : labels;
}

val list_managed_containers :
  ?run:runner -> unit -> (listed_container list, error) result
(** List all containers labelled [dev.deco.managed=true], including non-running
    ones. A failure to launch Podman is [Unavailable]; malformed entries,
    including an empty ID, fail the whole listing instead of being omitted. *)
