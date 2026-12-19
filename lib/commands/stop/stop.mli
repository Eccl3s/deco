type outcome = {
  container_id : string;
  stopped : bool;  (** A stop was performed and verified. *)
  moved_from : string option;
      (** [Some old_root] when the container was left by a moved copy of the
          project whose old root is gone. *)
}

type cause =
  | Planning of string
  | Podman of Podman.error
  | Conflict of string
  | Runtime of string
  | Hook of Hook.failure
      (** [pre_stop] failed; the container was not stopped. *)

type error = { cause : cause; stop_completed : bool }
(** [stop_completed] records successful Podman stop, even if verification fails.
*)

val run :
  ?run:Podman.runner ->
  ?read_many:(string list list -> (Process.result, Process.error) result list) ->
  ?container_id:string ->
  ?check_availability:bool ->
  ?hooks:bool ->
  ?root_gone:(string -> bool) ->
  ?hook:Hook.runner ->
  ?warn:(string -> unit) ->
  Config_loader.t ->
  (outcome, error) result
(** Stop only an owned running container, by inspected ID, or one left by a
    moved copy of the project while [root_gone] (default {!Ownership.root_gone})
    confirms its old root is gone ([specs/deco-cli.md], Resources left by a
    moved project); it is checked at every inspection. No hook runs in a moved
    container, because it was created from the old copy's configuration.
    [container_id] selects an explicit ID instead of the configured name. Before
    stopping a running container, run [pre_stop] with [hook] unless [hooks]
    (default [true]) is false; a failure prevents the stop. When the container
    cannot run the hook as configured
    ({!Container_runtime.hook_incompatibilities}), the hook is skipped and
    [warn] receives the reason. An already stopped container runs no hook. No
    printing, exit mapping, or signal handling; callers may supply a
    signal-aware runner. [check_availability] defaults to [true]; callers may
    set it to [false] after checking the same runtime within the current
    operation. [read_many] batches initial availability and inspection only; it
    is unused when [check_availability] is false. Ownership, state, and
    post-stop verification always run. *)
