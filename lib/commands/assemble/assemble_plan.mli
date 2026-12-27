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
      (** Pure planning from a successfully loaded configuration; no runtime
          queries. *)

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

type t = private {
  image_name : string;
  container_name : string;
  build : argument list;
  uncached_build : argument list;
      (** [build] with [--no-cache] and [--pull=newer] whatever [[build]]
          configures, so that packages are updated; [refresh] uses it for a
          stale image. *)
  create : argument list;
  steps : step list;
  secrets : string list;
      (** Configured secret names, sorted and without duplicates: those checked
          with [podman secret exists] before a container is created. *)
  image_sources : string list;
      (** {!Container_runtime.image_mount_sources}: images checked with
          [podman image exists] before a container is created. *)
  volumes : (string * string list) list;
      (** Each {!Config.Effective.named_volumes} entry with the
          [podman volume create] command, carrying only
          {!Ownership.volume_labels}, that creates it when it is missing just
          before the container is created. Every configured volume is inspected,
          and must be absent or created by Deco ({!Ownership.verify_volume}), on
          every run. *)
  resources : (string * string) list;
      (** {!Config.Effective.configured_resources}: checked against
          [podman info] on every run, before anything is inspected or built. The
          [create] command carries their {!Config.Effective.resource_flags}. *)
  post_create : argument list option;
      (** The configured [post_create] hook; [None] when it is not set. *)
  post_start : argument list option;
      (** The configured [post_start] hook; [None] when it is not set. *)
}

type error = string

val make : Config_loader.t -> (t, error) result
(** The create command mounts each {!Host_paths.protected_path} read-only with
    [--mount type=bind,...,ro=true] after the workspace [--volume], without
    relabelling. Protected paths containing commas are an error. *)

val unprotected_git : Config_loader.t -> string option
(** The warning, without the [deco:] prefix, that [assemble] and [refresh] write
    to stderr whenever they create a container (and their dry runs write) while
    [.git] is not a directory, so its Git directory is not protected; [None]
    otherwise. It suggests a read-only [[mounts.volumes]] bind of the Git
    directory and names the [protect_git = false] opt-out. The path is escaped
    for the terminal. *)

val resolve :
  ?now:(unit -> float) ->
  image_id:string ->
  container_id:string ->
  argument list ->
  string list
(** {!Command_plan.resolve}. *)

val render_command : argument list -> string

(* POSIX shell representation; symbolic IDs are explicitly marked placeholders. *)
val render_multiline : argument list -> string
(** Indented POSIX shell command with continuations between argument groups. *)

val describe_resources : (string * string) list -> string
(** The configured limits for a preview, each with the cgroup controller it
    needs, e.g. ["cpus = 2, needing the cpu cgroup controller"], joined with
    [", "]. *)

val render : t -> string
(** The ordered workflow: the resource limit check when limits are configured,
    inspection (including named volume ownership), build, named volume creation,
    create and start, then the configured [post_create] (on a container's first
    start) and [post_start] (after a creation or start) hooks. *)
