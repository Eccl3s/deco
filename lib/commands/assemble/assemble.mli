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
  ?execute:runner ->
  ?read_many:(string list list -> (Process.result, Process.error) result list) ->
  ?probe:(unit -> bool option) ->
  ?hook:Hook.runner ->
  ?warn:(string -> unit) ->
  ?on_ready:(outcome -> (unit, cause) result) ->
  Config_loader.t ->
  (outcome, error) result
(** Inspect, build the missing image, create the missing container and start it,
    verifying each step. Right after the availability check, on every run,
    configured resource limits are checked with
    {!Container_runtime.check_resources}; any limit Podman cannot apply fails
    with [Planning], naming each one, before anything is inspected, built or
    created. Every configured named volume is inspected on each run and must be
    missing or owned ([Conflict] otherwise, before any change); just before a
    container is created, each missing one is created with
    {!Assemble_plan.t.volumes} and verified. [on_ready] is called once the
    container is verified running, before any hook; an error from it fails the
    run with that cause and runs no hook. Then a container on its first start
    (created by this run, or created earlier but never started) runs
    [post_create], and a created or started container runs [post_start], with
    [hook]; an already running container runs no hook. A failed hook stops later
    hooks and leaves the container running. Just before creating a container,
    the {!Assemble_plan.unprotected_git} warning, if any, is passed to [warn].
    When [network.mode] is [pasta] and [podman create] fails, the [Runtime]
    message ends with {!pasta_hint} on its own lines; Deco never retries with
    another mode. *)

val pasta_hint : string
(** Indented lines explaining that pasta networking needs Podman 4.4 or later
    with passt installed, and how to choose another mode. *)
