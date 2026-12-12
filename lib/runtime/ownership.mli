type conflict = { label : string; expected : string; actual : string list }
(** [actual] preserves all observed values: empty means missing, a singleton
    means mismatched, and multiple values mean duplicated. *)

val labels : project:string -> project_root:string -> (string * string) list
(** The ownership labels every Deco resource carries, in order:
    [dev.deco.managed], [dev.deco.project] and [dev.deco.project-root]. They are
    the labels Deco gives the named volumes it creates. *)

val verify :
  project:string ->
  project_root:string ->
  Podman.labels ->
  (unit, conflict list) result
(** Pure resource ownership checks. [project_root] must already be canonical. *)

val moved :
  project:string -> project_root:string -> Podman.labels -> string option
(** [Some old_root] when the labels describe a resource left by a moved copy of
    this project ([specs/deco-cli.md], Resources left by a moved project): they
    differ from this project's only in [dev.deco.project-root], which has
    exactly one value, an absolute path without a NUL byte. Otherwise [None],
    including for owned resources. {!describe} uses the same test for its
    moved-project hint. *)

val root_gone : string -> bool
(** Whether [path] is confirmed not to exist: [lstat] fails with [ENOENT] or
    [ENOTDIR]. An existing path, or any other error such as [EACCES], is
    [false]. The only check here that reads the host filesystem. *)

val describe :
  kind:[ `Image | `Container | `Volume ] ->
  reference:string ->
  conflict list ->
  string
(** Explain why a resource is not owned, for an error message. The first line
    names the resource by [reference] and says what owns it: something other
    than Deco, another Deco project, or a project with the same name at another
    root (a moved project looks like this). Then one line per conflicting label
    with its expected and found values, then a recovery hint. Removal is
    suggested only for a moved project, and only on condition that the old copy
    is gone, because the resource may belong to a live project. All values are
    escaped with {!Terminal_text.escape}. Lines are separated by ["\n"] with no
    trailing newline. *)

type identity = User_identity.ids = { uid : int; gid : int }

val identity_label : identity -> string * string
(** The [dev.deco.user-identity] label recording [identity], in the
    [uid:<uid>,gid:<gid>] form {!identity} parses. *)

val identity : Podman.labels -> (identity option, string) result
(** Missing identity is [Ok None]; malformed or duplicate identity labels fail.
*)
