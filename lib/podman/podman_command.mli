val info : string list
(** Shared read-only command construction for execution and previews. *)

val exists : string -> string -> string list
val inspect : string -> string -> string list
val start : string -> string list

val exec :
  ?interactive:bool ->
  tty:bool ->
  user:string option ->
  workdir:string option ->
  container:string ->
  string list ->
  string list
(** Construct an exec argument vector without evaluating command arguments.
    [interactive] (default [true]) keeps stdin attached with [--interactive]. *)

val version : string list

val version_json : string list
(** [podman version] as JSON, for reading the client version. *)

val stop : string -> string list
(** Stop the selected local container using Podman's default timeout. *)

val remove_container : string -> string list
(** Remove one container without force or volume removal. *)

val remove_image : string -> string list
(** Remove one image without force or pruning dangling parents. *)

val create_volume : labels:(string * string) list -> string -> string list
(** Create one named volume with a [--label KEY=VALUE] per label, in order. *)

val remove_volume : string -> string list
(** Remove one named volume without [--force], so Podman refuses a volume in
    use. *)

val list_volume_users : string -> string list
(** List every container, running or not, with full IDs, that mounts the named
    volume. *)

val list_containers : string list

val list_managed_containers : string list
(** List every local container labelled [dev.deco.managed=true], running or not,
    with full IDs. *)
