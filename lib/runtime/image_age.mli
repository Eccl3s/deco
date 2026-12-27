(** The age of a project image, measured from the time Deco last built it.

    Podman's [Created] is not used, because a rebuild served from the layer
    cache can keep it. The age says when the image was last built, not when the
    packages in it were last updated: a cached rebuild makes it new again. *)

val label : string
(** ["dev.deco.built-at"]: the image label recording when the build started. *)

val label_value : float -> string
(** The label's value for a time in seconds since the epoch: UTC RFC 3339 with
    second precision ({!Timestamp.to_rfc3339}). *)

type t =
  | Unknown
      (** The label is missing, as on images built before it existed,
          duplicated, malformed, or later than now. *)
  | Built of { at : float; age : float; stale : bool }
      (** [at] is in seconds since the epoch and [age] in seconds, at least 0.
          [stale] when [age] is more than [max_age]. *)

val of_labels : now:float -> max_age:int option -> (string * string) list -> t
(** The age of an image with these labels. [max_age] is
    {!Config.Effective.image.max_age}; with [None] no image is stale. *)

val warning : t -> string option
(** For a stale image, the warning that suggests [deco refresh], without the
    [deco:] prefix; [None] for any other. *)
