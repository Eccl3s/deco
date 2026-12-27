(** TOML decoding without defaults or semantic validation. Every setting is
    either decoded or an error; none is silently ignored. *)

type error =
  | Syntax_error of { message : string; location : (int * int) option }
  | Schema_error of Diagnostic.t

val from_string : string -> (Config_types.t, error list) result
(** Collect independent schema errors, sorted by path. Syntax errors stop
    decoding. Known parser failures are returned as syntax errors; unexpected
    programming exceptions are not suppressed. *)

val error_to_string : error -> string

val project_name : string -> string option
(** The [project.name] string, if the input is syntactically valid TOML and has
    one. Unlike {!from_string} this ignores every other key, so a configuration
    with schema errors can still be identified. *)
