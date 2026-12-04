(** Candidates for shell completion. Completion must never report errors, so
    every failure gives no candidates. No printing. *)

val project_names : ?run:Podman.runner -> unit -> string list
(** The [dev.deco.project] labels of managed containers, running or not, sorted
    and without duplicates, from a single Podman query. Containers without an
    absolute [dev.deco.project-root] label are ignored, because
    {!Named_project.load} cannot select them. The roots themselves are not
    checked, so selecting a name can still fail, for example when its root was
    deleted.

    Any container can carry arbitrary label text, which would be inserted into a
    command line, so labels that are not valid project names
    ({!Config.Validate.valid_name}) are ignored. *)
