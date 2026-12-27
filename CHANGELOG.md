# Changelog

All notable changes to Deco are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and Deco follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). Before 1.0.0, minor
releases may change behaviour.

## [Unreleased]

### Added

- After the project directory is moved, `deco assemble` and `deco refresh`
  replace the container and image left at the old location, keeping named
  volumes, as long as that location no longer exists. Recovering a moved
  project is `deco trust` followed by `deco assemble`.
- `deco remove` removes resources left by a moved copy of the project without
  `--force` when the configuration is trusted.
- `deco info` shows where a container or image left by a moved copy of the
  project was left, and whether that location still exists (`moved_from` in
  JSON). `deco list` marks project roots that no longer exist as `(missing)`
  (`root_gone` in JSON).
- When a project isn't trusted, the error, the `deco trust` review,
  `deco trust --show` and `deco info` mention an approval of the same
  configuration at a location that no longer exists, as after a move
  (`earlier_approval` in `deco info` JSON). Trust is still required.
- `test/moved_podman.py`, an opt-in live check of moved, moved-back,
  symlinked and copied projects and of a renamed parent directory.
- `deco stop` stops the container left by a moved copy of the project when
  the old location no longer exists, without running hooks in it.
- Images record when they were last built in the `dev.deco.built-at` label.
- `deco assemble`, `deco start` and `deco shell` warn when the image was built
  longer ago than the new `image.max_age` setting, `"30d"` by default, and
  suggest `deco refresh`. `"off"` disables the warning.
- `deco info` shows when the image was last built and whether it is stale
  (`image.built_at` and `image.stale` in JSON).

### Changed

- The `deco trust` review no longer ends with a `Planned settings` section. It
  was always empty, because every supported setting is applied.
- `deco refresh` rebuilds an image older than `image.max_age` without the layer
  cache and with the newest base image, whatever `build.no_cache` and
  `build.pull` are, so that its packages are updated.
- Every `deco refresh` that rebuilds the image produces a new image ID, even
  when all layers are cached, because the build time label changes.
- Commands that refuse a container or image left by a moved copy of the
  project, such as `deco shell`, print a two-line message naming the old
  location and suggesting `deco assemble`, instead of the label details, when
  that location no longer exists. `deco -p NAME` says when the recorded
  location no longer exists and suggests running from the new one.
- `deco remove --no-hooks` on untrusted configuration says to run
  `deco trust` first when it refuses a container or image left at a location
  that no longer exists, and the untrusted error for `deco remove` no longer
  suggests `--no-hooks` after a move. `deco refresh` announces a moved
  container's removal once.
- When the project is a copy of one that still exists, commands report the
  container and image the copies share in one message, with every
  configuration key to change, instead of one resource at a time. The message
  also names the named volumes the copies would still share.
- Named volumes get only the `dev.deco.managed` label, and Deco accepts any
  volume that carries it. Several projects can share a volume, such as a
  package cache, and a moved project keeps its volumes:
  `deco remove --force --keep-volumes` now recovers it without losing data.
  Volumes created by earlier versions keep working.
- Removing named volumes requires trusted configuration:
  `deco remove --no-hooks` on untrusted configuration fails with exit code 5
  when a named volume is configured, unless `--keep-volumes` is given.

## [0.5.0] - 2026-12-13

Installing and cleaning up: `install.sh` installs the signed Linux binary
without root, `deco remove --force` removes shared images and the resources
of moved projects, containers can run as root, Bash completion and user
documentation arrive, and Deco now builds with the dependency versions locked
in `dune.lock/`.

### Added

- `deco completion bash` prints a completion script for Bash 4 or later; enable
  it with `source <(deco completion bash)`. It completes commands, options,
  project names after `-p`/`--project`, action names after `deco run`, template
  names, and directories.
- User documentation in `docs/`, for publishing with GitHub Pages: installation,
  a quick start, concepts, a page per command, the configuration reference,
  trust and security, shell completion and troubleshooting. CI checks the links
  between pages.
- `[user].mode = "root"` runs the container, hooks, actions, `deco exec`,
  `deco shell` and `deco run` as UID and GID 0, whatever user the image sets.
  `user.name`, `user.uid` and `user.gid` must be omitted. Changing to or from
  root mode makes an existing container incompatible until `deco refresh`.
- `deco remove --force` stops and removes the other containers that use the
  project image, including containers Deco doesn't manage, and then removes the
  image. Each container is named before it changes, without running hooks from
  other projects. It requires trusted configuration even with `--no-hooks`,
  can't be combined with `--keep-image`, and never removes a named volume that
  another container uses.
- `deco remove --force` recovers a moved or renamed project: it also removes
  the container, image and named volumes left at the old location, if that
  location no longer exists, without running hooks and naming each one first.
  A volume left there can't be kept with `--keep-volumes`. The conflict message
  for such a resource now suggests `deco remove --force` instead of Podman
  commands, and warns that named volumes' data is deleted.
- `install.sh`, published with each release, installs the Linux binary into
  `~/.local/bin` or another directory without root, and can upgrade, downgrade
  and uninstall it and install Bash completion. It always checks the SHA-256
  checksum, and checks the Sigstore signature with cosign, or with the cosign
  container image through Podman after asking. It replaces the binary only
  after every check passes, and stops on unsupported systems.

### Changed

- `.deco/config.toml` is parsed as TOML 1.1, so inline tables may span lines
  and end with a trailing comma. Building Deco needs otoml 2.0 or later.
- Releases are full releases rather than prereleases, so GitHub's latest
  release points to them.
- The Linux binary is published on its own as `deco-VERSION-linux-x86_64`
  rather than in a `.tar.gz` archive, and without `LICENSE` beside it, which
  stays in the source archive.
- Release notes come from this changelog, followed by install and verification
  instructions.
- `deco init --help` describes `--template`.
- Building from source uses Dune's package management: `dune build` builds
  OCaml and the dependencies at the versions in `dune.lock/`, and the release
  binary is built the same way. `dune build --pkg=disabled` still builds with
  an opam switch.
- Building Deco requires Cmdliner 2.1.1 or later.
- The README is now a short overview that links to the documentation.

## [0.4.1] - 2026-11-30

SELinux fixes: Deco now accepts correctly relabelled workspaces on SELinux
hosts running Podman 6.2, and no longer reports a relabel mismatch on hosts
without SELinux.

### Fixed

- On SELinux hosts with Podman 6.2, `assemble` and the other lifecycle
  commands no longer reject a container with "Mount relabel policy differs or
  cannot be verified". Once a container has been started, Podman 6.2 omits the
  workspace's `z` or `Z` relabel option from container inspection, so Deco now
  reads it from the container's recorded create command when inspection leaves
  it out.
- When a container is incompatible for another reason, lifecycle commands no
  longer also list "Mount relabel policy differs or cannot be verified" on
  hosts without SELinux, where the relabel option has no effect. Deco now
  checks whether SELinux is enabled before including that mismatch.

## [0.4.0] - 2026-11-29

Advanced configuration: the settings earlier releases accepted but ignored
are now applied, covering networking and published ports, additional mounts
and Deco-owned named volumes, the environment and secrets, security options
and namespaces, together with new resource limits, and `.deco/` and `.git`
are mounted read-only in the container by default.

### Added

- Deco labels the containers it creates with `dev.deco.create-digest`, a hash
  of the create-time settings that inspection cannot compare reliably. A
  container whose recorded hash differs from the configuration's is
  incompatible, and `deco refresh` recreates it. Containers created without
  the label are treated as having those settings unset, so existing containers
  stay compatible.
- Container security options: `container.privileged`, `devices`, `cap_add`,
  `cap_drop` and `security_options` are validated and passed to
  `podman create`, and they contribute to `dev.deco.create-digest`. Earlier
  releases accepted them but did not apply them; in particular, the
  templates' `cap_drop = ["ALL"]` now takes effect.
- `deco info` reports the security options in a `Security` section and a JSON
  `security` object, and the `deco trust` review lists them, flagging
  privileged mode, devices, added capabilities and security options.
- `assemble` and `refresh` refuse `cap_add` entries outside an image's
  `io.containers.capabilities` label, which Podman cannot apply, with exit
  code 4 before creating or removing a container.
- `test/templates_podman.py`, an opt-in live check of every template.
- Container environment: `[container.environment]` and `container.env_files`
  are validated and passed to `podman create` as `--env` and `--env-file`,
  with values passed literally. Env files must be existing regular files,
  resolved from the project root. Earlier releases accepted these settings but
  did not apply them; in particular, the `python` template's `UV_LINK_MODE`
  now takes effect. Variables and env file paths contribute to
  `dev.deco.create-digest`; env file contents do not, so run `deco refresh`
  after editing an env file.
- `deco info` reports the environment in an `Environment` section and a JSON
  `environment` object, and the `deco trust` review lists it, flagging env
  files outside the project. Only variable names and env file paths are shown:
  values never appear in previews, reports or the review.
- Workspace protection: `.deco/` and, unless
  `mounts.workspace.protect_git = false`, the project's `.git` directory are
  mounted read-only over the workspace, so code in the container cannot change
  the approved configuration or plant Git hooks and configuration that run on
  the host. When `.git` is a file (a linked worktree or submodule), `assemble`
  and `refresh` warn instead, suggesting a read-only `[[mounts.volumes]]` bind
  of the Git directory. The protection mounts contribute to
  `dev.deco.create-digest`.
- `deco info` reports workspace protection in its `Mounts` section and a JSON
  `protection` object, and marks protection mounts with `protected`; the
  `deco trust` review shows it, flagging a writable `.git`.
- Container network: `network.mode` (`bridge`, `host` or `pasta`) and
  `network.dns` are validated and passed to `podman create` as `--network`
  and `--dns`. Earlier releases accepted them but did not apply them; in
  particular, the templates' `mode = "pasta"` now takes effect. Unlike the v1
  specification, an omitted mode passes no `--network`, so Podman's default
  applies. DNS entries must be literal IP addresses. Both contribute to
  `dev.deco.create-digest`.
- When `podman create` fails with `mode = "pasta"`, the error notes that pasta
  needs Podman 4.4 or later with passt installed.
- `deco info` reports the network in a `Network` section, which replaces
  `DNS`, and a JSON `network` object with `mode` (`null` when unset) and
  `dns`; the top-level `dns` field is now filled. The `deco trust` review
  shows the mode and DNS servers, flagging `host` networking.
- Container namespaces: `[container.namespaces]` modes for `pid`, `ipc`,
  `uts`, `cgroup` and `user` are validated and passed literally to
  `podman create` as `--pid`, `--ipc`, `--uts`, `--cgroupns` and `--userns`.
  Earlier releases accepted them but did not apply them. `user` is rejected
  with `user.mode = "keep-id"`. With a shared PID namespace (`pid` other than
  `private`) the container is created without `--init`, which Podman refuses
  there. The modes contribute to `dev.deco.create-digest`.
- `deco info` reports the namespaces in a `Namespaces` section and a JSON
  `namespaces` object, and the `deco trust` review lists them, flagging
  `host`, `container:<id>` and `ns:<path>` modes.
- Additional mounts: `[[mounts.volumes]]` entries of type `bind`, `tmpfs`,
  `image` and `devpts` are validated and passed to `podman create` as
  `--mount`, after the workspace and its protection mounts. Earlier releases
  accepted them but did not apply them. Bind sources expand `~`, resolve from
  the project root and must exist; their canonical paths, like every entry,
  contribute to `dev.deco.create-digest`. A mount at or under a protected
  workspace path is rejected.
- `assemble` (when creating a container) and `refresh` check that every image
  used by an image mount exists locally, other than the project image, and
  stop with exit code 4 naming the missing ones; Deco never pulls mount
  sources.
- `deco info` reports the additional mounts after the workspace and protection
  mounts, and the `deco trust` review lists them, flagging bind mounts outside
  the project and noting read-write ones.
- Container secrets: `[[container.secrets]]` entries are validated and passed
  to `podman create` as `--secret`, exposing existing Podman secrets as files
  (`type = "mount"`, with `target`, `uid`, `gid` and `mode`) or environment
  variables (`type = "env"`). Earlier releases accepted them but did not apply
  them. Beyond the specification, an absolute mount `target` must not contain
  `,`, and an `env` secret without `target` needs a `name` that is a valid
  variable name, because Podman would otherwise set nothing. Entries, not
  values, contribute to `dev.deco.create-digest`.
- `assemble` (when creating a container) and `refresh` check that every
  configured secret exists before building or removing anything, and stop
  with exit code 4 naming the missing ones.
- `deco info` reports each secret's name, type and target in a `Secrets`
  section and a JSON `secrets` array, and the `deco trust` review lists them;
  contents are never read or shown.
- Published ports: `[[network.ports]]` entries are validated and passed to
  `podman create` as `--publish=BIND:HOST:CONTAINER/PROTOCOL`, binding to
  `127.0.0.1` over TCP unless configured otherwise. Ports must be in 1-65535,
  `bind` must be a literal IP address, two entries must not share a bind,
  host port and protocol, and ports are rejected with `mode = "host"`.
  Earlier releases accepted them but did not apply them. They contribute to
  `dev.deco.create-digest`.
- `deco info` reports the configured ports, which were always empty, and the
  `deco trust` review lists them in a `Ports` section, flagging ports bound to
  a non-loopback address.
- Named volumes: `[[mounts.volumes]]` entries with `type = "volume"` are
  applied as Deco-owned resources. Volume names must use letters, digits,
  `_`, `.` and `-`, starting with a letter or digit. `assemble` and `refresh`
  create each missing volume with the `dev.deco.managed`, `dev.deco.project`
  and `dev.deco.project-root` labels before creating the container, and
  `assemble`, `refresh` and `remove` refuse a configured volume that exists
  without them, with exit code 4 before anything changes. Earlier releases
  accepted these entries but did not apply them, and listed them under
  `Ignored planned settings`.
- `deco remove` removes the configured named volumes after the container and
  before the image; `--keep-volumes` keeps them and their contents.
- `deco refresh --volumes` removes the configured named volumes after the old
  container, so the replacement starts with empty ones. Without it, `refresh`
  keeps them.
- `remove` and `refresh --volumes` refuse, with exit code 4 and before anything
  changes, to remove a named volume that a container other than the project
  container uses, naming those containers.
- `deco info` reports each configured named volume's existence and ownership
  in a `Volumes` section and a JSON `volumes` array, and lists named volume
  mounts in `mounts`.
- Resource limits: `[container.resources]` `cpus`, `memory`, `memory_swap`
  and `pids` are validated and passed to `podman create` as `--cpus`,
  `--memory`, `--memory-swap` and `--pids-limit`, and they contribute to
  `dev.deco.create-digest`. Earlier releases rejected the table as unknown.
- `assemble` and `refresh` ask `podman info` which cgroup controllers Podman
  can use and, before building or creating anything, refuse with exit code 2
  any limit whose controller is missing or unknown, every limit under
  rootless Podman on cgroups v1, and `cpus` above the host's online CPUs.
  Deco never drops a limit.
- `deco validate` runs the same check when a limit is configured. When Podman
  is unavailable it still validates the rest and notes on stderr that the
  limits were not checked.
- `deco info` reports the limits in a `Resources` section and a JSON
  `resources` object, and the `deco trust` review lists them, unflagged.

### Changed

- Hooks and actions run as `<container.shell> -c <command>` instead of `-lc`,
  so they see the image's environment, as `deco exec` and `deco shell` do.
  Login shells on Debian, Ubuntu and Alpine images reset `PATH` from
  `/etc/profile`, which hid tools such as `go` and `cargo` that images add to
  `PATH`. Commands that relied on `/etc/profile` or `~/.profile` must now
  source them, for example `. ~/.profile && make test`.

### Fixed

- The go, rust and python templates build: they defaulted to Alpine base
  images while installing packages with `apt-get`, and now use Debian trixie.
- The podman template no longer sets `cap_add`, which its base image's
  `io.containers.capabilities` label made Podman unable to apply.
- Arrays of tables, such as `[[network.ports]]`, `[[mounts.volumes]]` and
  `[[container.secrets]]`, are accepted. Earlier releases rejected them as
  "Incorrect type for planned setting", so only the inline form worked, and
  uncommenting a template's example failed validation.

### Upgrade notes

- Most settings this release applies are create-time settings, recorded in
  `dev.deco.create-digest`. A container whose configuration sets one becomes
  incompatible, and lifecycle commands exit 4, until `deco refresh` recreates
  it with the setting applied. Any edit under `.deco/` also needs
  `deco trust` again. In particular:
  - Every container with a workspace needs a refresh to gain the read-only
    `.deco/` (and `.git`) mounts. Inside the container, Git commands that
    write to the repository, such as `git commit`, then fail; run them on the
    host or set `mounts.workspace.protect_git = false`.
  - Containers created from the templates need a refresh for their
    `cap_drop = ["ALL"]` and `network.mode = "pasta"`, and the `python`
    template's for its environment. Podman older than 4.4, such as Ubuntu
    22.04's 3.4, cannot use pasta: on such hosts, set `mode = "bridge"` or
    remove the key from `.deco/config.toml`, then approve the change with
    `deco trust`.
  - Configurations that set security options, `[container.environment]` or
    `container.env_files`, `network.mode` or `network.dns`,
    `[[network.ports]]`, `[container.namespaces]`, `[[container.secrets]]`,
    `[[mounts.volumes]]` or `[container.resources]` need a refresh too.
    Create secrets with `podman secret create` first.
- Named volumes are created empty by the refresh. Deco refuses a volume of the
  same name that already exists without its labels, so remove or rename it
  first.
- `deco remove` now removes owned named volumes and their contents; use
  `--keep-volumes` to keep them.
- Rootless hosts often delegate only the `memory` and `pids` cgroup
  controllers, so a `cpus` limit may need `cpu` delegated to your user first;
  `assemble`, `refresh` and `validate` refuse it otherwise.
- Projects generated from earlier templates keep their old files:
  - podman: remove `cap_add` from `.deco/config.toml`, or `assemble` refuses it.
  - go and rust: set `BASE_VARIANT = "trixie"` in `[build.args]`.
  - python: change `-alpine` to `-trixie` in the Containerfile's `FROM` line.

  After editing by hand, approve `.deco/` again with `deco trust`.
  `deco init --replace` instead regenerates both files and approves them.

## [0.3.0] - 2026-11-22

Developer workflows: lifecycle hooks, named actions, and configuration trust
that must approve `.deco/` before Deco acts on it.

### Added

- Lifecycle hooks. The `[hooks]` table's `post_create`, `post_start`,
  `pre_enter` and `pre_stop` commands run inside the container as
  `<container.shell> -lc <command>`, as the configured user and in
  `container.workdir`. `post_create` runs on a container's first start and
  `post_start` after every start Deco performs, in `assemble`, `refresh`,
  `start`, `exec`, `run` and `shell`; `pre_enter` runs before `shell` enters
  the container; `pre_stop` runs before `stop`, `remove` and `refresh` stop a
  running container. Hook output goes to stderr. A failing hook stops the
  command, and Deco exits with the hook's status. Dry runs list the hooks that
  would run.
- Named actions. The `[actions]` table maps names to shell commands.
  `deco actions` lists them, as a table or with `--format json`, without
  needing trust or Podman.
- `deco run NAME` runs an action in the container like `deco exec`: it starts
  a stopped container (running its hooks), passes the action's exit code
  through, and supports `--dry-run` and `-p NAME`.
- Configuration trust. `assemble`, `refresh`, `start`, `stop`, `remove`,
  `exec`, and `shell` now refuse with exit code 5 until the project's `.deco/`
  directory has been approved, and refuse again when anything in it changes,
  listing what changed. Dry runs still work and print a note. Existing
  projects need `deco trust` once after upgrading.
- `deco trust` reviews the configuration's security-relevant settings and
  approves it after confirmation, or with `--yes`. `--dry-run` shows the
  review only, `--show` prints the trust state, and `--revoke` removes every
  approval. Approvals are kept in `$XDG_STATE_HOME/deco/trust/`.
- `deco init` approves the configuration it writes.
- `deco info` reports the trust state, digest, last approval time, and changed
  entries.
- `--no-hooks` for `stop` and `remove` skips the `pre_stop` hook, so they work
  on configuration that is not trusted, with a warning.

### Changed

- `deco info` reports the configured hook and action names, and
  `deco validate` no longer lists `hooks` and `actions` as ignored planned
  settings.
- Deco labels the containers it creates with `dev.deco.shell`, so `pre_stop`
  can be skipped with a warning when the container's shell no longer matches
  the configuration.
- Ownership conflicts now name the image or container and say why it is not
  this project's: it was not created by Deco, it belongs to another Deco
  project, or it belongs to a project with the same name at another root. Each
  conflicting label is listed with its expected and found values, followed by
  a recovery hint. Removing the resource is suggested only for a moved
  project, and only if its old copy no longer exists.

### Known limitations

- Moving or renaming a project directory leaves its image and container owned
  by the old root, so Deco refuses to change them, `deco remove` included.
  Remove them with the `podman rm` and `podman rmi` commands the error prints,
  then run `deco assemble`.

## [0.2.0] - 2026-11-20

Better lifecycle management: restart, rebuild, inspect and list environments,
and select projects by name from anywhere.

### Added

- `deco refresh` rebuilds the image and recreates the container, replacing the
  old container only after the new image is built. `--keep-image` recreates the
  container from the existing image. `-d`/`--dry-run` previews the steps.
- `deco start` starts an existing stopped container after the same ownership
  and compatibility checks as `exec` and `shell`, then verifies that it is
  running. It never builds or creates resources.
- `deco info` reports the project's configuration and the state of its image
  and container: existence, IDs, creation times and age, ownership, Podman
  state, and compatibility with each mismatch listed. It is read-only. When
  Podman is unavailable it still prints the report and exits 3.
- `deco list` lists every Deco-managed container across all projects, running
  or stopped, from any directory.
- `--format human|json` for `info` and `list`, with a stable JSON shape.
- `-p NAME`/`--project NAME` selects an assembled project by its configured
  name from any directory, for every project command. The project root is
  located from container labels and its configuration is fully validated
  before use.

### Changed

- A failure to launch Podman is reported as Podman being unavailable (exit
  code 3) by every command, with a plain explanation such as "Podman was not
  found on PATH."
- Messages no longer name a specific release. Ignored planned settings are
  listed under `Ignored planned settings (not applied yet):`.

### Fixed

- Help and error output written to a pipe or file no longer contains ANSI
  styling when `TERM` is set.
- Commands that find the configured image missing now direct you to run
  `deco assemble`.
- `deco validate` escapes control characters in ignored setting paths, so an
  authored key cannot inject terminal sequences.

### Known limitations

- Lifecycle hooks are not run yet; in particular `start` does not run
  `post_start`, and its dry run says so.
- `deco info` reports `dns`, `ports`, `hooks` and `actions` as empty and
  reports only the workspace mount, because those settings are not applied
  yet. Configured values appear under ignored planned settings instead.

## [0.1.0] - 2026-11-18

First release: working project-local development containers in Podman.

### Added

- `deco init` creates `.deco/config.toml` and `.deco/build/Containerfile` from
  a template: alpine, debian, fedora, go, podman, python, rust or tumbleweed.
- `deco validate` checks the configuration, defaults, host paths and user
  identity without Podman.
- `deco assemble` builds a missing image, creates a missing container and
  starts it, reusing compatible existing resources.
- `deco exec` runs a command in the project container and `deco shell` opens an
  interactive shell, starting a compatible stopped container first.
- `deco stop` stops the project container, and `deco remove` removes the
  container and its image, retaining an image that other containers still use.
- Ownership labels on every resource: Deco never changes a container or image
  it did not create for this project.
- `-d`/`--dry-run` previews for every command that changes resources.
- Documented but not-yet-implemented settings are accepted, type-checked and
  ignored, and `deco validate` lists them.
- Signed source archives and a Linux x86_64 binary for each release.

[Unreleased]: https://github.com/Eccl3s/deco/compare/v0.5.0...HEAD
[0.5.0]: https://github.com/Eccl3s/deco/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/Eccl3s/deco/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/Eccl3s/deco/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/Eccl3s/deco/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/Eccl3s/deco/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/Eccl3s/deco/releases/tag/v0.1.0
