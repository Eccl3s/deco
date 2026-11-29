(** The create-settings digest: a hash of the create-time settings a container
    was created with, recorded in the {!label} label so that a later change to
    any of them makes the container incompatible. Settings that inspect data
    cannot report reliably (merged environments, defaulted capabilities) are
    compared only through this digest. Env file contents are not part of it, so
    editing an env file does not make a container incompatible. Only the digest
    is recorded, never the values, which may be secrets. *)

val label : string
(** ["dev.deco.create-digest"]. *)

val fields : Config_loader.t -> (string * string) list
(** The canonical create-time settings as [(key, value)] pairs with unique keys.
    A setting contributes a pair only when it adds something to [podman create];
    a setting that leaves the command as Deco 0.3.0 would have built it
    contributes nothing. A container created without {!label} is therefore
    equivalent to one whose settings are all at those values, and adding a
    setting does not change the digest of configurations that leave it unset.

    Contributing settings: [container.privileged] (["true"], only when enabled)
    and the non-empty [container.devices], [container.cap_add],
    [container.cap_drop], [container.security_options] and [container.env_files]
    lists and [container.environment] table, each as its values in configured
    order, each value prefixed with its length as a 64-bit big-endian integer so
    distinct lists cannot share a value. Env files are their canonical host
    paths; the environment is each name followed by its value.

    [network.mode] contributes its name (["bridge"], ["host"] or ["pasta"]) only
    when it is set, since an unset mode passes no [--network], and the non-empty
    [network.dns] list contributes its addresses in configured order,
    length-prefixed like the lists above. Configuring any mode, even Podman's
    own default, therefore makes a container created without it incompatible.
    The non-empty [network.ports] list contributes each port's
    {!Config.Effective.publish_value} ([BIND:HOST:CONTAINER/PROTOCOL], with
    defaults applied) in configured order, length-prefixed, so writing a default
    explicitly does not change the digest but reordering ports does.

    The non-empty [container.secrets] list contributes each entry's
    {!Config.Effective.secret_value} (name and options, never contents) in
    configured order, length-prefixed, so replacing a secret's value with
    [podman secret create --replace] does not change the digest.

    Each configured [container.namespaces] mode contributes
    [container.namespaces.<key>] with the mode as written, so setting a mode,
    even to Podman's default, makes a container created without it incompatible.

    Each configured [container.resources] limit contributes
    [container.resources.<key>] with its
    {!Config.Effective.configured_resources} value: [cpus] as
    {!Config.Effective.cpus_value}, so [2] and [2.0] agree, and sizes as
    written, so ["4g"] and ["4096m"] differ.

    The non-empty [mounts.volumes] list contributes each entry's
    {!Config.Effective.mount_value}, with bind mounts' canonical sources, in
    configured order, length-prefixed. [host_paths.volume_sources] must be
    aligned with the volumes, as {!Config_loader} guarantees.

    [mounts.protected] contributes the {!Host_paths.protected_path} list, each
    source followed by its target, whenever it is non-empty. Since [.deco/] is
    protected for every workspace that contains the project root, a container
    created without protection, including one created before this field existed,
    is incompatible with any such configuration, and so is one created before a
    protected [.git] existed. *)

val digest : (string * string) list -> string
(** [blake2b-256:] followed by lowercase hexadecimal, over the pairs sorted by
    key, each key and value length-prefixed so distinct lists cannot collide.
    Order does not matter. Raises [Invalid_argument] on duplicate keys. *)

val of_loaded : Config_loader.t -> string
(** [digest (fields loaded)]. *)
