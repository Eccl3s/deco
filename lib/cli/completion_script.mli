(** Shell completion scripts, embedded at build time. *)

val bash : string
(** The contents of [completion.bash]. It asks the [deco] being completed for
    candidates, using Cmdliner's completion protocol. *)
