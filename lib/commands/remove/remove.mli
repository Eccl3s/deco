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

type moved = {
  kind : [ `Container | `Image ];
  name : string;
      (** The configured container name or image reference; not escaped. *)
  old_root : string;  (** The recorded project root, confirmed gone. *)
}
(** A resource left by a moved copy of the project that [force] is about to
    change ([specs/deco-cli.md], Resources left by a moved project). *)

val run :
  ?run:Podman.runner ->
  ?read_many:(string list list -> (Process.result, Process.error) result list) ->
  ?hooks:bool ->
  ?keep_volumes:bool ->
  ?force:bool ->
  ?accept_moved:bool ->
  ?on_dependent:(dependent -> unit) ->
  ?on_moved:(moved -> unit) ->
  ?root_gone:(string -> bool) ->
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

    Every configured named volume must be missing or created by Deco
    ({!Ownership.verify_volume}), whichever project created it. Unless
    [keep_volumes] ([--keep-volumes], default [false]), no container but the
    project container may use an existing one; both are checked before anything
    changes. The existing volumes are then removed after the container and
    before the image, each verified absent, and listed in [volumes_removed].

    Other containers using the existing image are listed after the volumes are
    removed. Without [force] (the default) any of them is {!Image_in_use}. With
    [force], which requires [keep_image] to be false (otherwise {!Planning}),
    each is passed to [on_dependent] and then stopped and removed by ID, in ID
    order, without running hooks, whoever created it. When a stop or removal
    fails because the container has already gone, it is skipped. The listing is
    then repeated, and any container still using the image is {!Image_in_use}.
    [force] never overrides the volume-user check.

    With [accept_moved] (default [force]), the configured container and image
    may also be left by a moved copy of the project, and are then accepted only
    while [root_gone] (default {!Ownership.root_gone}) confirms their old root
    is gone; otherwise they are a {!Conflict} before anything changes. Without
    it, one whose old root is gone is a {!Conflict} that says to trust the
    configuration first ({!Ownership.describe} with [`Gone_untrusted]). Every
    inspection checks the old root again. [on_moved] is called before each moved
    resource changes. A moved container in a state
    {!Container_runtime.supported_state} rejects is a {!Conflict} before it
    changes, as {!Stop.run} treats an owned one; otherwise, if running, it is
    stopped by ID without any hook, and then removed. *)
