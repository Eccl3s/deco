type runner =
  Process.output -> string list -> (Process.result, Process.error) result
(** Assemble a successfully loaded project. Failures retain managed resources.
*)

type cause =
  | Planning of string
  | Podman of Podman.error
  | Conflict of string
  | Runtime of string
  | Hook of Hook.failure
      (** A hook failed after the container was started; it is left running. *)

type error = { cause : cause; completed : string list }
(** [completed] names each mutation that succeeded before the failure, in order,
    by the first three words of its command; the names below are the ones a
    caller can look for. *)

val stopped_step : string
(** The old container was stopped while replacing what a moved copy left. *)

val container_removed_step : string
(** The old container was removed while replacing what a moved copy left. *)

val image_removed_step : string
(** The old image was removed while replacing what a moved copy left. *)

val volume_created_step : string
(** A named volume was created. *)

val built_step : string
(** The image was built. *)

val created_step : string
(** The container was created. *)

type outcome = {
  image_id : string;
  container_id : string;
  created : bool;
  started : bool;
}

val compatibility :
  ?selinux_enabled:bool ->
  Config_loader.t ->
  Podman.image ->
  Podman.container ->
  (unit, string) result

val run :
  ?now:(unit -> float) ->
  ?execute:runner ->
  ?read_many:(string list list -> (Process.result, Process.error) result list) ->
  ?probe:(unit -> bool option) ->
  ?hook:Hook.runner ->
  ?warn:(string -> unit) ->
  ?on_ready:(outcome -> (unit, cause) result) ->
  ?on_image:(Podman.image -> unit) ->
  ?root_gone:(string -> bool) ->
  ?on_moved:(Remove.moved -> unit) ->
  Config_loader.t ->
  (outcome, error) result
(** Inspect, build the missing image, create the missing container and start it,
    verifying each step. [now] (default [Unix.gettimeofday]) is read just before
    the build, for the {!Image_age.label} label. Right after the availability
    check, on every run, configured resource limits are checked with
    {!Container_runtime.check_resources}; any limit Podman cannot apply fails
    with [Planning], naming each one, before anything is inspected, built or
    created. Every configured named volume is inspected on each run and must be
    missing or owned ([Conflict] otherwise, before any change); just before a
    container is created, each missing one is created with
    {!Assemble_plan.t.volumes} and verified. [on_ready] is called once the
    container is verified running, before any hook; an error from it fails the
    run with that cause and runs no hook. Next, still before any hook,
    [on_image] is called with the image the container uses. Then a container on
    its first start (created by this run, or created earlier but never started)
    runs [post_create], and a created or started container runs [post_start],
    with [hook]; an already running container runs no hook. A failed hook stops
    later hooks and leaves the container running. Just before creating a
    container, the {!Assemble_plan.unprotected_git} warning, if any, is passed
    to [warn]. When [network.mode] is [pasta] and [podman create] fails, the
    [Runtime] message ends with {!pasta_hint} on its own lines; Deco never
    retries with another mode.

    The initial inspections also accept a container or image left by a moved
    copy of the project while [root_gone] (default {!Ownership.root_gone})
    confirms its old root is gone ([specs/deco-cli.md], Resources left by a
    moved project); one whose old root is not confirmed gone is a [Conflict].
    With the volume, secret and image-source checks, before anything changes, a
    moved image used by any container but the project container is a [Conflict]
    naming them. Then, before building, a moved resource is replaced:
    {!Remove.run} with [accept_moved] removes the container, whether moved
    (stopped without hooks) or owned (stopped with [pre_stop]), and the image
    only if it is the moved resource, keeping named volumes and calling
    [on_moved] before each moved resource changes. The run then builds the image
    if it was removed, creates the container and runs [post_create] as for a new
    project. *)

val pasta_hint : string
(** Indented lines explaining that pasta networking needs Podman 4.4 or later
    with passt installed, and how to choose another mode. *)
