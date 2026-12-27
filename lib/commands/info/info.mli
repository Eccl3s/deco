(** The report behind [deco info]: the project's resolved configuration and the
    state of its Podman resources, gathered with read-only queries. Nothing here
    mutates resources or prints. Reporting a resource as owned or compatible is
    informational only; commands that use it verify it again. *)

type project = {
  name : string;
  description : string option;
  root : string;  (** Canonical project root. *)
  config : string;  (** Path of [.deco/config.toml]. *)
}

type podman = {
  available : bool;
  version : string option;  (** [None] when Podman is unavailable. *)
}

type moved = {
  root : string;  (** The old project root recorded in the labels. *)
  gone : bool;
      (** Whether the old root is confirmed gone ({!Ownership.root_gone});
          [false] when it exists or cannot be checked. *)
}
(** Where a moved copy of the project left a resource ([specs/deco-cli.md],
    Resources left by a moved project). *)

type image = {
  name : string;
  tag : string;
  id : string option;  (** Full ID; [None] when the image does not exist. *)
  exists : bool option;  (** [None] when Podman is unavailable. *)
  created : float option;
      (** Seconds since the epoch; [None] when absent or unparseable. *)
  age : Image_age.t;
      (** When Deco last built the image and whether it is stale, whoever owns
          it; [Unknown] also when the image does not exist or Podman is
          unavailable. *)
  owned : bool option;
      (** Whether the project's ownership labels are present; [None] when the
          image does not exist or Podman is unavailable. *)
  moved_from : moved option;
      (** [Some] when the image was left by a moved copy of the project. *)
}

type container = {
  name : string;
  id : string option;
  exists : bool option;
  state : string option;
      (** [running], [stopped], [paused] or [unknown]; see {!state_of_podman}.
      *)
  podman_state : string option;  (** The state exactly as Podman reports it. *)
  created : float option;
  owned : bool option;
  moved_from : moved option;
      (** [Some] when the container was left by a moved copy of the project. *)
  compatible : bool option;
      (** Evaluated only when the image and container both exist and are owned.
      *)
  incompatibilities : string list;
      (** Each mismatch; empty when compatible or not evaluated. *)
}

type runtime = {
  user_mode : string;  (** [image], [root] or [keep-id]. *)
  workdir : string option;
      (** The configured workdir, else the inspected image's, else [None]. *)
  shell : string;
}

type security = {
  privileged : bool;
  devices : string list;
  cap_add : string list;
  cap_drop : string list;
  security_options : string list;
}
(** The configured container security options: the values passed to
    [podman create], in configured order and empty when omitted. They are not
    read from the existing container, which may differ until it is refreshed;
    {!container.compatible} reports that. *)

type namespaces = Config.Effective.namespaces
(** The configured [[container.namespaces]] modes as written, [None] when unset
    so Podman's default applies. Like {!security} they come from the
    configuration rather than the existing container. *)

type resources = Config.Effective.resources
(** The configured [[container.resources]] limits, [None] when unset so Podman's
    default applies. Like {!security} they come from the configuration rather
    than the existing container. *)

type secret = {
  name : string;
  kind : string;  (** [mount] or [env]; reported as JSON [type]. *)
  target : string option;  (** [None] when unset, so Podman's default applies. *)
}
(** A configured [[[container.secrets]]] entry. [uid], [gid] and [mode] are not
    reported, and secret contents are never read. *)

type environment = {
  variables : string list;
      (** Configured [[container.environment]] names, sorted; values are never
          reported. *)
  env_files : string list;
      (** Canonical [container.env_files] paths, in configured order; their
          contents are never read. *)
}
(** The configured container environment, like {!security} taken from the
    configuration rather than the existing container. *)

type protection = {
  deco : string;  (** [protected] or [not-applicable]. *)
  git : string;
      (** [protected], [unprotected], [disabled] or [not-applicable]. *)
}
(** The workspace protection applied when the container is created
    ([specs/deco-cli.md], Workspace protection), determined from the host
    filesystem. *)

type network = {
  mode : string option;
      (** The configured [network.mode]: [bridge], [host] or [pasta]; [None]
          when unset, so Podman's default applies. *)
  dns : string list;
      (** The configured [network.dns] addresses, in configured order. *)
}
(** The configured network, like {!security} taken from the configuration rather
    than the existing container. *)

type mount = {
  source : string;
      (** The canonical host path of a bind mount, the image of an image mount,
          or ["-"] for source-less mounts such as [tmpfs] and [devpts]. *)
  target : string;
  kind : string;  (** Mount type: [bind], [image], [tmpfs] or [devpts]. *)
  readonly : bool;
  relabel : string;  (** [shared], [private] or [none]. *)
  protected : bool;
      (** [true] for the read-only mounts workspace protection adds after the
          workspace mount. *)
}
(** A mount Deco applies when it creates the container: the workspace, its
    protection mounts, then each [[[mounts.volumes]]] entry in configured order.
*)

type volume = {
  name : string;
  exists : bool option;  (** [None] when Podman is unavailable. *)
  owned : bool option;
      (** Whether the project's ownership labels are present; [None] when the
          volume does not exist or Podman is unavailable. *)
}
(** A distinct named volume configured by a [type = "volume"] entry, sorted by
    name ({!Config.Effective.named_volumes}). *)

type port = {
  host : int;
  container : int;
  protocol : string;  (** [tcp] or [udp]. *)
  bind : string;  (** The host address as configured, without brackets. *)
}
(** A configured [[[network.ports]]] entry with its defaults applied, like
    {!security} taken from the configuration rather than the container. *)

type trust = {
  state : string;  (** [trusted], [changed] or [untrusted]. *)
  digest : string;  (** The current trust digest. *)
  trusted_at : float option;
      (** The matching approval's time when [trusted], the most recent
          approval's when [changed], and [None] when [untrusted]. *)
  changed : (string * string) list;
      (** Path and [added], [modified] or [removed] for each entry that differs
          from the most recent approval; empty unless [changed]. *)
  earlier : Trust.earlier option;
      (** An approval of the current digest at another root that no longer
          exists ({!Trust.status.earlier}); [None] unless [untrusted]. *)
}
(** The project's trust state ([specs/deco-trust.md] §8). *)

type report = {
  project : project;
  trust : trust option;
      (** [None] when the trust state could not be determined. *)
  podman : podman;
  image : image;
  container : container;
  runtime : runtime;
  security : security;
  namespaces : namespaces;
  resources : resources;
  secrets : secret list;
  environment : environment;
  protection : protection;
  mounts : mount list;
  volumes : volume list;
  network : network;
  ports : port list;
  hooks : string list;
  actions : string list;
}
(** [hooks] names the configured lifecycle hooks in execution order:
    [post_create], [post_start], [pre_enter], [pre_stop]. [actions] names the
    configured actions sorted by name. [ports] lists the published ports in
    configured order. *)

val state_of_podman : string -> string
(** Simplify a Podman state: [running] stays [running]; [created], [configured],
    [exited] and [stopped] are [stopped]; [paused] stays [paused]; anything else
    is [unknown]. *)

val collect :
  ?now:(unit -> float) ->
  ?run:Podman.runner ->
  ?read_many:(string list list -> (Process.result, Process.error) result list) ->
  ?probe:(unit -> bool option) ->
  ?root_gone:(string -> bool) ->
  trust:Trust.status option ->
  Config_loader.t ->
  (report * string option, Podman.error) result
(** Build the report. Podman's version, the image and container inspections and
    one inspection per named volume are batched like
    {!Container_runtime.preflight}; SELinux is detected only when it decides a
    mismatch, using [probe] for local status. When Podman is unavailable the
    result is still [Ok], with every Podman-derived field unknown and the reason
    alongside. Any other Podman failure is [Error]. [trust] is the
    {!Trust.check} result computed by the caller, so collecting reads nothing
    but Podman, except that [root_gone] (default {!Ownership.root_gone}) checks
    the old root of a resource left by a moved copy of the project; [None]
    reports the trust state as unknown. [now] (default [Unix.gettimeofday])
    decides whether the image is stale. *)

val render_json : report -> string
(** The spec's JSON shape, followed by one newline. Every field is present:
    unknown values are [null] and timestamps are UTC RFC 3339 with second
    precision. [trust] is [null] when unknown, and so is [network.mode] when no
    mode is configured. The top-level [dns] repeats [network.dns]. Each
    [resources] key is [null] when unset; [cpus] is an integer when whole. *)

val render_human : now:float -> ignored:string list list -> report -> string
(** Labelled sections in the spec's order: Project, Trust, Podman, Image,
    Container, Runtime, Security, Namespaces, Environment, Secrets, Resources,
    Mounts, Volumes, Network, Ports, Hooks and Actions. Changed trust entries
    are listed under the Trust section. Unknown values are ["-"], booleans are
    [yes] or [no], timestamps are UTC with their age relative to [now] (see
    {!Timestamp.to_human}), each incompatibility is listed, and an empty
    collection is [none]. A non-empty [ignored] list of setting paths ends the
    report as in [deco validate]. Every value is escaped with
    {!Terminal_text.escape}; the output has no styling and ends with a newline.
*)
