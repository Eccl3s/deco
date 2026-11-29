(** The review [deco trust] prints before asking for approval
    ([specs/deco-trust.md] §7): the trust state, what changed, and a summary of
    the security-relevant settings this version of Deco applies. Pure; nothing
    is read or printed. *)

val render : now:float -> Trust.status -> Config_loader.t -> string
(** Sections for the project and its trust state, changed entries (only when
    there are some), the build, image, container, security options, configured
    namespace modes, configured resource limits (unflagged), environment,
    secrets, network, published ports, mounts, hooks and actions, and the
    planned settings that are accepted but not applied, in that order. A build
    context outside the canonical [.deco/] directory ([status.deco_dir]) and a
    workspace source outside the project root are flagged, and so are a [.git]
    left writable by [protect_git = false] or because it is not a directory,
    privileged mode, host networking, ports bound to a non-loopback address,
    namespace modes [host], [container:<id>] and [ns:<path>], and any devices,
    added capabilities or security options; dropped capabilities and DNS servers
    are listed unflagged, and an unset network mode is shown as
    [Podman default]. Build arguments and environment variables are listed by
    name only, never with their values. Env files are listed by canonical path,
    one per line, and those outside the project root are flagged; their contents
    are never read. Secrets are listed by name, type and target, unflagged;
    their contents are never read. Every [[[mounts.volumes]]] entry follows the
    workspace protection states, one per line with its canonical bind source,
    image or volume name; a bind mount outside the project root is flagged,
    noting when it is read-write, and other mounts are listed unflagged. Every
    configured hook command is shown in full, in execution order, and so is
    every action command, sorted by name. Planned settings are listed with their
    values from the parsed configuration bytes. Every value is escaped with
    {!Terminal_text.escape}; the output has no styling and ends with a newline.
    Times use {!Timestamp.to_human} relative to [now]. *)
