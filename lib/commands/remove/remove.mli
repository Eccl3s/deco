type mutation =
  | Stop_container
  | Remove_container
  | Remove_volume
  | Stop_dependent  (** [--force] stopped a container using the image. *)
  | Remove_dependent  (** [--force] removed a container using the image. *)
  | Remove_image

type outcome = {
  stopped : bool;
  container_removed : bool;
  volumes_removed : string list;
  image_removed : bool;
}

type cause =
  | Planning of string
  | Podman of Podman.error
  | Conflict of string
  | Runtime of string
  | Image_in_use of Podman.container_summary list
      (** Containers still use the image: without [force] the dependents found,
          with [force] those that remain after removing them. The image is
          retained. *)
  | Hook of Hook.failure
      (** [pre_stop] failed; nothing was stopped or removed. *)

type error = { cause : cause; completed : mutation list }
(** Completed mutations are ordered successful commands, not verified outcomes.
*)

type dependent = {
  id : string;  (** Full container ID. *)
  names : string list;  (** As Podman reports them; not escaped. *)
  managed : bool;  (** Labelled [dev.deco.managed=true]. *)
}
(** A container using the project image that [force] is about to stop and
    remove. *)

val run :
  ?run:Podman.runner ->
  ?read_many:(string list list -> (Process.result, Process.error) result list) ->
  ?hooks:bool ->
  ?keep_volumes:bool ->
  ?force:bool ->
  ?on_dependent:(dependent -> unit) ->
  ?hook:Hook.runner ->
  ?warn:(string -> unit) ->
  Config_loader.t ->
  keep_image:bool ->
  (outcome, error) result
(** Ownership-only removal by inspected IDs. A running container is stopped with
    {!Stop.run}, which runs [pre_stop] unless [hooks] is false; a failed hook
    prevents the removal. No rollback or output. [read_many] batches initial
    version and selected resource inspections only. All later reads and
    mutations remain sequential and fresh.

    Every configured named volume must be missing or owned. Unless
    [keep_volumes] ([--keep-volumes], default [false]), no container but the
    project container may use an existing one; both are checked before anything
    changes. The existing volumes are then removed after the container and
    before the image, each verified absent, and listed in [volumes_removed].

    Other containers using the existing image are listed after the volumes are
    removed. Without [force] (the default) any of them is {!Image_in_use}. With
    [force], which requires [keep_image] to be false (otherwise {!Planning}),
    each is passed to [on_dependent] and then stopped and removed by ID, in ID
    order, without running hooks, whoever created it. When a stop or removal
    fails because the container has already gone, it is skipped. Named volumes
    are not affected by [force]. The listing is then repeated, and any container
    still using the image is {!Image_in_use}. *)
