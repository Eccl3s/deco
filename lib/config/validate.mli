type error = Diagnostic.t = { path : string list; message : string }
(** Partial, pure semantic validation. Success does not imply readiness for
    container operations. No defaults are applied and inputs are unchanged.

    Explicit and derived container names are checked. Image repository and tag
    syntax are checked (IPv6 registries are unsupported). UID/GID bounds are
    checked; image mode forbids UID/GID, a restriction beyond the v1
    specification. Host path expansion and filesystem checks are separate. Build
    stages, image accounts, executables, SELinux and runtime compatibility are
    not checked here. *)

val valid_id : int -> bool
(** Check numeric bounds 0-4294967294 only. Inputs must already fit an OCaml
    int. Does not check account existence or namespace mapping feasibility. *)

val valid_name : string -> bool
(** Whether a string is 1-128 ASCII letters, digits, [.], [_] or [-], starting
    with a letter or digit. This is the rule for [project.name] and for
    container names, both configured and derived from the project name. *)

val check : Config_types.t -> (unit, error list) result
(** Collect independent core-rule errors, sorted by path and message. An error
    result is always nonempty. *)

val error_to_string : error -> string

val max_age_seconds : string -> (int option, string) result
(** Parse [image.max_age]: [Ok None] for ["off"], otherwise a positive integer
    without leading zeros followed by [h], [d] or [w], in seconds. [Error] is
    the diagnostic message. *)
