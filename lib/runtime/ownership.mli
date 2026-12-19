type conflict = { label : string; expected : string; actual : string list }
(** [actual] preserves all observed values: empty means missing, a singleton
    means mismatched, and multiple values mean duplicated. *)

val labels : project:string -> project_root:string -> (string * string) list
(** The ownership labels every image and container Deco creates carries, in
    order: [dev.deco.managed], [dev.deco.project] and [dev.deco.project-root].
*)

val volume_labels : (string * string) list
(** The labels Deco gives the named volumes it creates: only [dev.deco.managed].
    A volume belongs to no project or root, so projects may share one and a
    moved project keeps its volumes. *)

val verify_volume : Podman.labels -> (unit, conflict list) result
(** Whether a named volume was created by Deco: its only ownership check is
    {!volume_labels}. Other labels, including the project labels older Deco
    versions added, are ignored. *)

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

val not_gone : string -> string
(** The sentence, without indentation or a trailing newline, saying that Deco
    does not change a moved resource because its old root still exists or cannot
    be checked. It names no command, because [stop] and [remove --force] both
    use it. The root is escaped. *)

val describe :
  ?old_root:[ `Unchecked | `Gone | `Gone_untrusted | `Present ] ->
  kind:[ `Image | `Container | `Volume ] ->
  reference:string ->
  conflict list ->
  string
(** Explain why a resource is not owned, for an error message. The first line
    names the resource by [reference] and says what owns it: something other
    than Deco, another Deco project, or a project with the same name at another
    root (a moved project looks like this). Then one line per conflicting label
    with its expected and found values, then a recovery hint.

    For a resource left by a moved copy of the project ({!moved}), [old_root]
    says what is known about its old root:
    - [`Unchecked] (the default): the hint suggests [deco assemble] on condition
      that the old copy is gone, because the resource may belong to a live
      project, or else a different name.
    - [`Gone]: the old root is confirmed gone, and the whole message is two
      lines: the resource was left by this project at its old root, which no
      longer exists, then [deco assemble] to replace it and, for a container,
      [deco stop --no-hooks] to stop it. No label details are shown.
    - [`Gone_untrusted]: the old root is confirmed gone, but the command accepts
      the resource only with trust ([remove --no-hooks] on untrusted
      configuration): the second line is [deco trust], then [deco assemble] or
      [deco remove].
    - [`Present]: a command refused it because the old root still exists or
      cannot be checked; the hint is {!not_gone}, then a different name.

    All values are escaped with {!Terminal_text.escape}. Lines are separated by
    ["\n"] with no trailing newline. *)

val describe_copy :
  copies:([ `Container | `Image ] * string * string) list ->
  keys:string list ->
  derived:[ `Container | `Image ] list ->
  volumes:string list ->
  string
(** Explain that this project is a copy of one that still uses its names: each
    of [copies] (kind, reference, old root; non-empty) was left by a copy of
    this project whose old root still exists or cannot be checked. The second
    line says to set [keys] (config keys such as ["[project].name"]) in
    [.deco/config.toml], noting the kinds in [derived], whose default names
    follow [[project].name]. When [volumes], the configured named volumes, is
    not empty, a line says the copies would still share them. The last line
    suggests removing the old copy with [deco remove], with [--keep-volumes]
    when [volumes] is not empty, because this copy uses the same volumes, and
    then running the command again. All values are escaped with
    {!Terminal_text.escape}; no trailing newline. *)

type identity = User_identity.ids = { uid : int; gid : int }

val identity_label : identity -> string * string
(** The [dev.deco.user-identity] label recording [identity], in the
    [uid:<uid>,gid:<gid>] form {!identity} parses. *)

val identity : Podman.labels -> (identity option, string) result
(** Missing identity is [Ok None]; malformed or duplicate identity labels fail.
*)
