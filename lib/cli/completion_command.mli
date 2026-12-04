(** [deco completion SHELL] ([specs/deco-cli.md] §[deco completion]). Prints a
    completion script without selecting a project, reading configuration or
    running Podman. *)

val command : int Cmdliner.Cmd.t
