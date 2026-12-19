(** Read-only runtime checks shared by lifecycle commands. *)
type error = Podman of Podman.error | Conflict of string

type environment = { image : Podman.image; container : Podman.container }

val incompatibilities :
  ?selinux_enabled:bool ->
  Config_loader.t ->
  Podman.image ->
  Podman.container ->
  string list
(** Every way the container differs from the loaded configuration and the image,
    in a fixed order; empty when compatible. Ownership is not checked. The
    container must run Podman's init unless [container.namespaces.pid] shares a
    PID namespace (see {!Config.Effective.private_pid}), in which case it must
    not. [selinux_enabled] (default [true]) decides whether a missing relabel
    option can be verified. Settings that inspect data cannot report reliably
    are compared through the {!Create_settings.label} digest, reported last as
    one message that names [deco refresh]; a container without the label is
    treated as created with all of them unset, and a duplicated label is
    reported. In image mode the container's user namespace must be Podman's
    default unless [container.namespaces.user] is configured, in which case only
    the digest compares it. *)

val shell_label : string
(** ["dev.deco.shell"]: the [container.shell] a container was created with,
    recorded so hooks are not run with a shell the container may not have. *)

val capabilities_label : string
(** ["io.containers.capabilities"]: an image label with which Podman replaces
    its default capability set. Podman then leaves [--cap-add] entries outside
    the label's list out of the bounding set, so a root process silently lacks
    them and a non-root process fails to start. *)

val image_mount_sources : Config_loader.t -> string list
(** The sources of the applied image mounts, sorted and without duplicates,
    leaving out the project image, which [assemble] and [refresh] build when it
    is missing. The project image is matched as written, with or without a
    [localhost/] prefix, and without its tag when the tag is [latest]. *)

val resource_problems :
  Podman.host_resources -> Config.Effective.resources -> string list
(** Every configured limit Podman cannot apply on this host, one message per
    problem naming the [container.resources] key: under rootless Podman on
    cgroups v1 every limit; otherwise each limit whose cgroup controller ([cpu]
    for [cpus], [memory] for [memory] and [memory_swap], [pids] for [pids]) is
    not reported, failing closed when the controllers are unknown; and [cpus]
    above the host's online CPU count when that is known. Empty when every limit
    can be applied. *)

val check_resources :
  ?run:Podman.runner -> Config_loader.t -> (string list, Podman.error) result
(** {!resource_problems} for the configured limits, from [podman info]. Runs
    nothing and returns [Ok []] when no limit is configured. A non-empty list is
    a validation error: commands must stop before building or creating anything,
    and never drop a limit. *)

val check_image_sources :
  ?run:Podman.runner -> Config_loader.t -> (unit, error) result
(** Check with {!Podman.image_exists} that every {!image_mount_sources} entry
    exists locally. No command runs when there is none. Missing images are one
    [Conflict] naming them, escaped. *)

val check_secrets :
  ?run:Podman.runner -> Config_loader.t -> (unit, error) result
(** Check with {!Podman.secret_exists} that every configured
    [[[container.secrets]]] name exists, each name once, in sorted order. No
    command runs when no secret is configured. Missing secrets are one
    [Conflict] naming them, escaped, and suggesting [podman secret create]. *)

val unapplied_capabilities : Config_loader.t -> Podman.image -> string option
(** [Some message] when the image carries {!capabilities_label} and
    [container.cap_add] has entries outside its comma-separated list, so Podman
    would not apply them; [None] otherwise. Names are compared as Podman does:
    case-insensitively and ignoring a [CAP_] prefix. An empty label allows no
    capabilities. The message names the image, the label's list and the
    unapplied entries, escaped with {!Terminal_text.escape}, and suggests how to
    fix it; its lines are separated by ["\n"] with no trailing newline. *)

val hook_incompatibilities : Config_loader.t -> Podman.container -> string list
(** The ways the container differs from the loaded configuration that matter for
    running a hook in it with the configured user, workdir and shell: the
    keep-id user and identity label, an explicitly configured workdir, and the
    shell recorded in {!shell_label} (not compared when the label is absent, as
    on containers created before it existed). Unlike {!incompatibilities}, the
    image and init are not compared, so a container whose image was rebuilt
    since it was created can still run hooks. *)

val compatibility :
  ?selinux_enabled:bool ->
  Config_loader.t ->
  Podman.image ->
  Podman.container ->
  (unit, string) result
(** {!incompatibilities} as a result, joining the messages with ["; "]. *)

val selinux_enabled : string -> bool
(** Conservatively assume SELinux is enabled when detection fails. *)

val availability : ?run:Podman.runner -> unit -> (bool, Podman.error) result
(** Check Podman and return its SELinux setting. *)

type resource =
  | Image of string
  | Container of string
  | Volume of string
      (** A resource and the reference used to select it: the configured
          [name:tag] or name, a supplied ID, or a named volume's name. *)

val verify_ownership :
  ?run:Podman.runner ->
  ?root_gone:(string -> bool) ->
  Config_loader.t ->
  resource ->
  Podman.labels ->
  (unit, error) result
(** Check that [labels] carry the loaded project's ownership labels, or for a
    [Volume] only {!Ownership.volume_labels} ({!Ownership.verify_volume}).
    Otherwise fail with a [Conflict] whose message comes from
    {!Ownership.describe} and names the resource by its reference. For a
    resource left by a moved copy of the project, [root_gone], when given,
    decides whether it is described as [`Gone] or [`Present]; without it the
    check reads nothing from the host and the description is [`Unchecked]. When
    the old root is present and [run] is given, the configured container and
    image are inspected with it, and every one left by a copy of this project
    whose root still exists is reported in one message
    ({!Ownership.describe_copy}), with the config keys to change: this project
    is a copy next to the original. If those inspections fail, the message
    describes this resource alone. The single ownership check used before any
    lifecycle operation. *)

val inspect :
  ?run:Podman.runner ->
  ?read_many:(string list list -> (Process.result, Process.error) result list) ->
  ?probe:(unit -> bool option) ->
  ?selinux:(unit -> (bool, Podman.error) result) ->
  ?container_id:string ->
  ?root_gone:(string -> bool) ->
  Config_loader.t ->
  (environment, error) result
(** Require existing owned, compatible resources in an assemble-supported state.
    When supplied, [container_id] selects the container by ID instead of its
    configured name; the image is still selected from project configuration. A
    resource left by a moved copy of the project is a [Conflict] described with
    [root_gone] (default {!Ownership.root_gone}), so a confirmed-gone old root
    gets the short recovery message. SELinux detection is lazy. [probe] supplies
    local status; [selinux] overrides the complete detection operation, allowing
    invocation-scoped caching. Never mutate resources or print output. *)

val never_started : string -> bool
(** Whether a container in this Podman state has never been started ([created]
    or [configured]). Such a container still owes its [post_create] hook, even
    when an earlier run created it. *)

val supported_state : string -> bool
(** Whether assemble and existing-environment inspection support this state. *)

val local_selinux : ?root:string -> unit -> bool option
(** Read local sysfs: permissive and enforcing both mean enabled; uncertain
    results return [None]. [root] defaults to [/sys/fs/selinux]. *)

val make_selinux_resolver :
  ?run:Podman.runner ->
  ?probe:(unit -> bool option) ->
  unit ->
  unit ->
  (bool, Podman.error) result

val check_compatibility :
  selinux:(unit -> (bool, Podman.error) result) ->
  Config_loader.t ->
  Podman.image ->
  Podman.container ->
  (unit, error) result
(** {!compatibility} as a [Conflict], calling [selinux] only when the result
    with SELinux enabled differs from the result with it disabled: whether the
    container is compatible, or which mismatches are reported, then depends on
    it. The reported list therefore never includes a relabel mismatch that only
    an SELinux host would have. A failed [selinux] is [Podman]. *)

val inspect_owned_container :
  ?run:Podman.runner ->
  ?container_id:string ->
  Config_loader.t ->
  (Podman.container Podman.presence, error) result
(** Inspect by configured name or supplied ID and verify project ownership.
    Preserve absence; do not check availability, image, compatibility, or
    SELinux. *)

val inspect_owned_image :
  ?run:Podman.runner ->
  ?image_id:string ->
  Config_loader.t ->
  (Podman.image Podman.presence, error) result
(** Inspect the configured image or supplied [image_id], preserving absence and
    verifying project ownership without environment compatibility checks. *)

val preflight :
  ?run:Podman.runner ->
  ?read_many:(string list list -> (Process.result, Process.error) result list) ->
  string list list ->
  (Podman.runner, Podman.error) result
(** Prefetch independent reads when batching is enabled. Results are consumed
    once; injected single runners retain sequential fail-fast execution. *)

val inspect_owned_volumes :
  ?run:Podman.runner ->
  Config_loader.t ->
  ((string * Podman.volume Podman.presence) list, error) result
(** Inspect every {!Config.Effective.named_volumes} entry in order and verify
    that each one that exists was created by Deco ({!Ownership.verify_volume}),
    stopping at the first failure. Any project may use such a volume. An unowned
    volume is a [Conflict] from {!verify_ownership} that names it. No command
    runs when no named volume is configured. Nothing is changed. *)

val verify_ownership_or_moved :
  ?run:Podman.runner ->
  ?root_gone:(string -> bool) ->
  ?accept:bool ->
  Config_loader.t ->
  resource ->
  Podman.labels ->
  (string option, error) result
(** {!verify_ownership}, returning [Ok None] for an owned resource. With
    [root_gone], a container or image left by a moved copy of the project
    ({!Ownership.moved}) is [Ok (Some old_root)] when [root_gone] confirms its
    old root is gone, and otherwise a [Conflict] that says the old root is not
    confirmed gone, reporting the whole copy when [run] is given, as
    {!verify_ownership} does. With [accept] [false] (default [true]), one whose
    old root is gone is a [Conflict] instead, described with [`Gone_untrusted]:
    the caller accepts it only with trust. *)

type 'a removable = {
  resource : 'a;
  moved_from : string option;
      (** [Some old_root] for a resource left by a moved copy of the project
          whose old root is gone ({!Ownership.moved}); [None] when owned. *)
}

val inspect_removable_container :
  ?run:Podman.runner ->
  ?container_id:string ->
  ?root_gone:(string -> bool) ->
  ?accept:bool ->
  Config_loader.t ->
  (Podman.container removable Podman.presence, error) result
(** {!inspect_owned_container}, except that with [root_gone] (normally
    {!Ownership.root_gone}) a container left by a moved copy of the project is
    accepted when [root_gone] confirms its old root is gone
    ([specs/deco-cli.md], Resources left by a moved project). When it does not,
    the [Conflict]'s hint says the old root is not confirmed gone
    ({!Ownership.describe} with [`Present]). [accept] is passed to
    {!verify_ownership_or_moved}. Without [root_gone] it behaves exactly like
    {!inspect_owned_container}. *)

val inspect_removable_image :
  ?run:Podman.runner ->
  ?image_id:string ->
  ?root_gone:(string -> bool) ->
  ?accept:bool ->
  Config_loader.t ->
  (Podman.image removable Podman.presence, error) result
(** {!inspect_owned_image}, accepting a moved image like
    {!inspect_removable_container}. *)

val check_volume_users :
  ?run:Podman.runner ->
  except:string list ->
  string list ->
  (unit, error) result
(** Check with {!Podman.volume_users} that no container other than those whose
    full IDs are in [except] (the project container) uses any of the named
    volumes. Otherwise fail with one [Conflict] naming, for each volume in use,
    the volume and its other containers (name and short ID, escaped), followed
    by a hint. *)
