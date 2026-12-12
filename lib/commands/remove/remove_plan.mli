type t = private {
  container_name : string;
  image_reference : string option;
  stop : Command_plan.argument list;
  remove_container : Command_plan.argument list;
  remove_image : Command_plan.argument list option;
  volumes : string list;
      (** {!Config.Effective.named_volumes}, each inspected and required to be
          missing or owned, even with [keep_volumes]. *)
  keep_volumes : bool;  (** [--keep-volumes]. *)
  force : bool;
      (** [--force]: stop and remove the containers that still use the image, by
          ID, before removing it. *)
  remove_volumes : Command_plan.argument list list;
      (** The [podman volume rm] command for each of [volumes], run for those
          that exist after the container is removed and before the image; empty
          with [keep_volumes]. *)
  pre_stop : string option;
      (** The rendered [pre_stop] step; [None] when it is not set or hooks are
          disabled. *)
}
(** Pure removal planning; performs no Podman calls or filesystem access. *)

val force_with_keep_image : string
(** The usage error for [--force] with [--keep-image], without a ["deco: "]
    prefix. *)

val make :
  ?hooks:bool ->
  ?keep_volumes:bool ->
  ?force:bool ->
  Config_loader.t ->
  keep_image:bool ->
  (t, string) result
(** Omit image operations entirely when keeping the image, and volume removal
    when [keep_volumes] (default [false], [--keep-volumes]). Reject NUL bytes in
    included references and literals. [hooks] (default [true]) is false for
    [--no-hooks]. [force] (default [false]) with [keep_image] is the error
    {!force_with_keep_image}. *)

val render : t -> string
(** Describe the [pre_stop] hook, conditional shutdown/removal, named volume
    checks and removal, dependency refusal or forced dependent removal, and
    verification. Current resource state and dependent containers are not
    queried. *)
