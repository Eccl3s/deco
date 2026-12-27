type t = private {
  container_name : string;
  image_reference : string;
  keep_image : bool;
  stop : Command_plan.argument list;
  remove_container : Command_plan.argument list;
  build : Command_plan.argument list option;
      (** [None] when keeping the image. *)
  stale_build : Command_plan.argument list option;
      (** {!Assemble_plan.t.uncached_build}, run instead of [build] when the
          existing image is stale: a cached build would make the image new
          without updating its packages. [None] when keeping the image, when
          [image.max_age] is off, or when [build] already does the same. *)
  create : Command_plan.argument list;
  start : Command_plan.argument list;
  secrets : string list;
      (** Configured secret names, checked with [podman secret exists] before
          anything is built or removed. *)
  image_sources : string list;
      (** Images used by image mounts, checked with [podman image exists] at the
          same point. *)
  volumes : string list;
      (** {!Config.Effective.named_volumes}: inspected at the same point, each
          one missing or owned. *)
  resources : (string * string) list;
      (** {!Assemble_plan.t.resources}: checked against [podman info] at the
          same point, before anything is built or removed. *)
  recreate_volumes : bool;  (** [--volumes]. *)
  remove_volumes : Command_plan.argument list list;
      (** With [--volumes], the [podman volume rm] command for each configured
          volume, run for those that exist after the old container is removed;
          empty otherwise. *)
  create_volumes : Command_plan.argument list list;
      (** The {!Assemble_plan.t.volumes} commands, run for each missing volume
          before the replacement is created. *)
  pre_stop : string option;
      (** The rendered [pre_stop] step from {!Remove_plan}; [None] when unset.
      *)
  post_create : Command_plan.argument list option;
      (** The configured [post_create] hook from {!Assemble_plan}. *)
  post_start : Command_plan.argument list option;
      (** The configured [post_start] hook from {!Assemble_plan}. *)
}
(** Pure refresh planning; performs no Podman calls or filesystem access.
    Commands are taken from {!Assemble_plan} and {!Remove_plan} so refresh
    builds, creates, stops, and removes exactly as those commands do. *)

val make :
  ?volumes:bool -> Config_loader.t -> keep_image:bool -> (t, string) result
(** Plan a refresh. [keep_image] omits the rebuild and requires the configured
    image to exist at run time. [volumes] (default [false], [--volumes]) removes
    the existing named volumes after the old container, so they are recreated
    empty. Errors from the underlying planners, such as NUL bytes in arguments,
    are returned unchanged. *)

val render : t -> string
(** Describe the complete ordered operation, including the [pre_stop] hook
    before the stop and the [post_create] and [post_start] hooks after the
    replacement starts, marking conditional and destructive steps. Current
    resource state is not queried; resource IDs are shown as placeholders. *)
