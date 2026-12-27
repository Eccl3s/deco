type mutation =
  | Stop_container
  | Remove_container
  | Remove_volume
  | Build_image
  | Create_volume
  | Create_container
  | Start_container

type outcome = {
  stopped : bool;  (** The old container was running and was stopped. *)
  container_removed : bool;  (** An old container existed and was removed. *)
  image_rebuilt : bool;  (** [false] only with [keep_image]. *)
  image_id : string;
  container_id : string;  (** The replacement container. *)
}

type cause =
  | Planning of string
  | Podman of Podman.error
  | Conflict of string
  | Runtime of string
  | Container_appeared
      (** A container with the configured name appeared after the old one was
          removed, so no replacement was created. The appeared container was
          left in place, and may have been started. *)
  | Hook of Hook.failure
      (** A hook failed. A failed [pre_stop] leaves the old container running
          and unchanged. A failed [post_create] or [post_start] leaves the
          replacement running; [completed] then includes [Remove_container] when
          an old container was removed: a partial refresh. *)

type error = { cause : cause; completed : mutation list }
(** [completed] lists successful mutations in order. Unless the cause is
    [Container_appeared], a list containing [Remove_container] but not
    [Start_container] means the old container is gone and no replacement is
    running: a partial refresh that is never rolled back. *)

(** Stages reported in order as they complete, so callers can show progress
    while the refresh runs. Nothing is reported after a failure. *)
type progress =
  | Image_rebuilt  (** The image was rebuilt and verified. *)
  | Image_kept  (** [keep_image]: the existing image is used. *)
  | Container_removed of { stopped : bool }
      (** The old container was removed; [stopped] if it had been running. *)
  | No_container  (** There was no old container to remove. *)
  | Volumes_removed of string list
      (** With [volumes], the named volumes that existed were removed, after the
          old container. *)
  | Container_started  (** The replacement was created and started. *)

val run :
  ?now:(unit -> float) ->
  ?execute:Assemble.runner ->
  ?read_many:(string list list -> (Process.result, Process.error) result list) ->
  ?probe:(unit -> bool option) ->
  ?hook:Hook.runner ->
  ?warn:(string -> unit) ->
  ?progress:(progress -> unit) ->
  ?volumes:bool ->
  ?root_gone:(string -> bool) ->
  ?on_moved:(Remove.moved -> unit) ->
  Config_loader.t ->
  keep_image:bool ->
  (outcome, error) result
(** Refresh a successfully loaded project. [now] also dates the build, as in
    {!Assemble.run}. Before any mutation, check Podman availability, verify
    ownership of an existing container and image, and with [keep_image] require
    the image to exist. Then rebuild the image unless [keep_image] (the build
    inherits the terminal) while the old container keeps running, so a failed
    build changes no container. An image that is stale at [now] is rebuilt with
    {!Refresh_plan.t.stale_build}, when there is one. Then stop and remove the
    old container (via {!Remove.run}, which runs [pre_stop] with [hook] and
    passes skip warnings to [warn]) and create and start the replacement (via
    {!Assemble.run}, which passes its unprotected Git directory warning to
    [warn] and then runs [post_create] and [post_start]), failing with
    [Container_appeared], before any hook, if assemble reused a container
    instead of creating one. [read_many] batches the initial inspections only.
    [progress] is called as each stage completes; [Container_started] comes
    before the replacement's hooks. The previous image is left in place, and no
    output is written.

    A container or image left by a moved copy of the project is accepted while
    [root_gone] (default {!Ownership.root_gone}) confirms its old root is gone,
    and replaced like an owned one: the moved container is removed by
    {!Remove.run} with [accept_moved], stopped without hooks, and [on_moved] is
    called before it changes. With [keep_image], a moved image is a [Conflict]
    before any change, because the replacement must not use it.

    Configured resource limits are checked with
    {!Container_runtime.check_resources} right after the availability check; a
    limit Podman cannot apply fails with [Planning], naming each one, before
    anything is built or removed.

    Every configured named volume must be missing or owned, checked before
    anything changes. With [volumes] ([--volumes], default [false]), each
    existing one must not be used by any container but the old project
    container, also checked before anything changes; after the old container is
    removed, each is removed and its absence verified ([Volumes_removed]).
    Assemble then creates the missing volumes ([Create_volume]) before the
    replacement. *)
