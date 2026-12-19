(** The trust state of a loaded project ([specs/deco-trust.md] §5), and the
    messages commands print about it. Computing the state reads the project's
    [.deco/] directory and the trust store; only {!approve} writes, and nothing
    is printed. *)

type state =
  | Trusted  (** The current digest matches an approval. *)
  | Changed  (** A record exists, but no approval matches. *)
  | Untrusted  (** No usable record exists. *)

type earlier = {
  root : string;  (** The other project root, confirmed gone. *)
  trusted_at : float;  (** When it approved the current digest. *)
}
(** An approval of the current digest recorded for another root that no longer
    exists, as after the project was moved ([specs/deco-trust.md] §5). It is
    informational: it never makes the configuration trusted. *)

type status = {
  state : state;
  root : string;  (** Canonical project root. *)
  deco_dir : string;
      (** Canonical [.deco/] directory: the one the digest walked, resolved when
          [.deco] is a symlink. *)
  digest : Trust_digest.t;  (** The current trust digest. *)
  trusted_at : float option;
      (** The matching approval's time when [Trusted], the most recent
          approval's when [Changed], and [None] when [Untrusted]. *)
  changes : (string * Trust_digest.change) list;
      (** Entries that differ from the most recent approval; empty unless
          [Changed]. *)
  earlier : earlier option;
      (** When [Untrusted], the most recent approval of the current digest
          recorded for another root that [root_gone] confirms is gone. *)
  warnings : string list;  (** Why an unusable record was ignored. *)
}

type error =
  | Digest of Trust_digest.error
  | Store of string  (** The trust store could not be located or written. *)

val check :
  ?store_dir:string ->
  ?root_gone:(string -> bool) ->
  Config_loader.t ->
  (status, error) result
(** Digest [.deco/] using the loaded configuration bytes and the resolved
    Containerfile, then compare it with the project's record in [store_dir]
    (default {!Trust_store.dir}). When the result is [Untrusted], every record
    in the store ({!Trust_store.records}) is also searched for [earlier], with
    [root_gone] (default {!Ownership.root_gone}) checking each other root that
    approved the digest. *)

val approve :
  ?store_dir:string ->
  deco_version:string ->
  now:float ->
  Config_loader.t ->
  (unit, error) result
(** Digest [.deco/] as {!check} does and record an approval of it in [store_dir]
    (default {!Trust_store.dir}) with {!Trust_store.approve}. No review is
    shown; [deco init] uses this for the configuration it has just written. *)

val describe_earlier : now:float -> earlier -> string
(** The escaped root, the approval time ({!Timestamp.to_human}) and a note that
    the location no longer exists, for a ["Prior approval"] field. *)

val state_to_string : state -> string
(** [trusted], [changed] or [untrusted]. *)

val render_changes : (string * Trust_digest.change) list -> string list
(** One line per change, such as ["  modified  config.toml"], with paths escaped
    by {!Terminal_text.escape}. *)

val failure_message :
  ?force:bool -> ?volumes:bool -> command:string -> status -> string
(** The stderr message for a [command] refused because [status] is not
    [Trusted]: the state, the escaped root, any changes, and the instruction to
    run [deco trust]. For [stop] and [remove] it also mentions [--no-hooks]; for
    [remove] with [force] ([--force], default [false]) it says instead that
    [--no-hooks] does not waive trust for [--force]. For [remove] with [volumes]
    (it would remove named volumes, default [false]) and without [force], it
    suggests [--no-hooks --keep-volumes] instead, and says that removing named
    volumes requires trust. For [remove] with [status.earlier] (the project was
    probably moved), [--no-hooks] is not mentioned, because [remove] accepts
    what the old location left only with trust. With [status.earlier], a line
    before the instructions says the same configuration was approved at that
    escaped root, which no longer exists. Each line ends with a newline; the
    first starts with ["deco: "]. *)

val no_hooks_warning : status -> string
(** The stderr warning for [stop] or [remove] with [--no-hooks] when the
    configuration is not trusted: it names the trust state and root and says
    that [pre_stop] is skipped. Ends with a newline. *)

val dry_run_note : command:string -> string
(** The stderr note for a dry run of [command] when the configuration is not
    trusted, ending with a newline. *)

val error_to_string : error -> string
