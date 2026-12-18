(** Listing of Deco-managed containers for [deco list].

    Labels are reported as recorded: no ownership verification is performed, so
    an entry is not proof that Deco created the container. *)

type entry = {
  project : string option;  (** [dev.deco.project], if present. *)
  project_root : string option;  (** [dev.deco.project-root], if present. *)
  container : string option;  (** The container's first Podman name. *)
  container_id : string;  (** Full container ID. *)
  state : string;  (** Podman's state as reported, not normalised. *)
  image : string option;  (** Image reference recorded at creation. *)
  image_id : string option;  (** Full image ID. *)
  root_gone : bool option;
      (** {!Ownership.root_gone} of [project_root]: [Some true] when it is an
          absolute path confirmed gone, as after the project was moved or
          deleted; [Some false] when it exists or cannot be checked; [None]
          without an absolute project root, or before {!check_root}. *)
}

val of_container : Podman.listed_container -> entry
(** The entry's labels and state, with [root_gone] [None]: it reads nothing from
    the host. *)

val check_root : root_gone:(string -> bool) -> entry -> entry
(** Set [root_gone] with [root_gone]. *)

val sort : entry list -> entry list
(** Order by project, then container name, then container ID. Comparison is
    byte-wise and missing values sort after present ones. *)

val render_human : entry list -> string
(** A bordered table of project, container, state, image and project root, or a
    one-line message when there are no entries. Missing and empty values are
    shown as ["-"]. A project root confirmed gone is followed by [" (missing)"],
    and the table by one line explaining it and suggesting [deco assemble] from
    the project's new location, or else [podman rm]. Control characters, invalid
    UTF-8 and bidirectional formatting characters are escaped, so values cannot
    inject terminal sequences. The output never contains ANSI styling and ends
    with a newline. *)

val render_json : entry list -> string
(** A JSON array of entries followed by one newline. Missing values are [null].
*)

val run :
  ?run:Podman.runner ->
  ?root_gone:(string -> bool) ->
  unit ->
  (entry list, Podman.error) result
(** Check that Podman is available, then list managed containers sorted with
    {!sort}, each checked with {!check_root} using [root_gone] (default
    {!Ownership.root_gone}). No printing or exit-code mapping. *)
