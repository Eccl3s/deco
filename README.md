# Deco

Deco is a command-line tool written in OCaml for creating repeatable, project-local development environments using Podman.

Each environment is defined by two files stored alongside the project:

- `.deco/config.toml` — Configures the development environment, including container settings, networking, mounts, lifecycle hooks, and actions.
- `.deco/build/Containerfile` — Defines the container image, including its operating system, development tools, and dependencies.

Deco aims to make development environments reproducible and easy to manage without requiring developers to manually configure and manage Podman containers.

> [!NOTE]
> Deco is currently in early development. Its specifications describe the intended v1 behaviour, but the implementation is not yet complete.

## Planned Features

Deco aims to support:

- Project initialization using built-in development environment templates.
- Declarative configuration through `.deco/config.toml`.
- Container image building with Podman.
- Persistent, project-local development containers.
- Interactive development shells.
- Execution of commands and named project actions.
- Container lifecycle management.
- Workspace mounts, networking, and environment configuration.
- Lifecycle hooks for container creation, startup, and shutdown.
- Configuration validation and diagnostic commands.

See [specs/](specs/) for the full CLI and configuration specifications.

## Getting Started

Deco currently implements `init`, `validate`, `trust`, `assemble`, `refresh`, `exec`, `shell`, `start`, `stop`, `remove`, `info`, `list`, `actions`, `run`, `completion`, help, and version output. Other commands
below describe the planned workflow.

Validate an existing project with `deco validate` or select one explicitly with
`deco --project-dir PATH validate` (the option also works after the command).
Use `deco --help` for details and `deco --version` for the development version.
Validation checks configuration, defaults, host paths and identity without Podman,
unless the project is selected with `--project` (see below) or
[resource limits](#container-resources) are configured. Runtime
compatibility, namespace feasibility, and image account/executable checks remain
deferred; this is not full v1 validation conformance. Errors go to stderr with
exit code 2; success identifies the config path on stdout with exit code 0.

### Selecting a project

Project commands (`validate`, `trust`, `assemble`, `refresh`, `exec`, `shell`,
`start`, `stop`, `remove`, `info`, `actions`, and `run`) find their project in one of three ways:

- By default, Deco searches the current directory and its parents for
  `.deco/config.toml`.
- `--project-dir PATH` selects that directory, with no parent fallback.
- `-p NAME` or `--project NAME` selects an assembled project by its configured
  `project.name`, from any directory. Names are those shown by `deco list`:

  ```sh
  deco list
  deco stop -p my-project
  deco -p my-project exec -- cargo test
  ```

Both options may appear before or after the command, but not after the `--` of
`deco exec`. They are mutually exclusive, and `init`, `list` and
`completion` accept neither.

`--project` finds the managed containers labelled with that project name and
uses their recorded project root. The root must still contain a
`.deco/config.toml` whose `project.name` matches, and that configuration is
fully validated before any further Podman command. Ownership checks against the
loaded configuration are unchanged, so the labels only locate the project; they
never authorise changes on their own. Because the lookup queries Podman, it
needs Podman even with `--dry-run`, though it only reads container labels.

The lookup fails with exit code 2 when:

- no container records the name (assemble the project first, or use
  `--project-dir`)
- containers record more than one distinct root for it
- the recorded root is missing or has no `.deco/config.toml`
- the configuration there names a different project

In the ambiguous and mismatched cases, use `--project-dir` to choose the
directory explicitly. Root labels that are not absolute paths are ignored.
Unavailable Podman returns 3, and a failed Podman listing returns 1.

The intended full workflow will be:

Initialize a project:

```sh
deco init
```

This creates:

```text
my-project/
├── .deco/
│   ├── config.toml
│   └── build/
│       └── Containerfile
└── ...
```

Validate the configuration:

```sh
deco validate
```

Build and start the development environment:

```sh
deco assemble
```

Enter the development container:

```sh
deco shell
```

Stop the container:

```sh
deco stop
```

Start it again later:

```sh
deco start
```

These commands describe the planned interface and may not yet be available.

### Ownership conflicts

Deco labels every image and container it creates with the project name and the
absolute project root, and only changes resources whose labels match the
current project. When a resource with the configured name carries other labels,
the command refuses with exit code 4. The message says what owns the resource
and lists each conflicting label with its expected and found values:

```text
deco: container my-project-dev-container belongs to Deco project "other-project"
  dev.deco.project: expected "my-project", found "other-project"
  dev.deco.project-root: expected "/home/me/my-project", found "/home/me/other-project"
  To keep it, set [container].name in .deco/config.toml to use a different name.
```

#### Known limitation: moved projects

Because ownership records the absolute project root, moving or renaming the
project directory leaves its image and container labelled with the old root.
Deco cannot tell this apart from another project with the same name elsewhere,
so it refuses to change them, `deco remove` included. For this case only, the
message names the old root and the Podman command that removes the resource:

```text
deco: container my-project-dev-container belongs to a Deco project with the same name at another location
  dev.deco.project-root: expected "/home/me/src/my-project", found "/home/me/my-project"
  If the project was moved from /home/me/my-project and that copy no longer exists, remove the old container with:
    podman rm my-project-dev-container
  Otherwise, set [container].name in .deco/config.toml to use a different name.
```

Run that command only if the old copy is gone. The image reports the same
conflict and has its own `podman rmi` command. Once both are removed,
`deco assemble` creates fresh resources for the new location.

### Create-time settings

Beyond the labels the specification lists, Deco labels each container it
creates with `dev.deco.create-digest`, a BLAKE2b-256 hash of the create-time
settings that container inspection cannot report reliably. Only the hash is
recorded, never the settings themselves, which may include secrets. When the
current configuration hashes differently, the container is incompatible:
lifecycle commands return 4, `deco info` lists the incompatibility, and
`deco refresh` recreates the container:

```text
Container settings differ from the configuration; run deco refresh
```

Deco does not say which setting changed. Only settings that add something to
`podman create` contribute to the hash, so a container created before this
label existed is treated as created with all of them unset, and it stays
compatible as long as the configuration leaves them unset. The
[container security options](#container-security-options), the
[container namespaces](#container-namespaces), the
[resource limits](#container-resources), the
[container environment](#container-environment), the
[container secrets](#container-secrets) (names and options, not their values),
the [network mode, DNS servers and published ports](#container-network), the
[additional mounts](#additional-mounts) (with canonical bind sources) and the
[workspace protection](#workspace-protection) mounts contribute. Env file
contents do not contribute, so editing an env file never makes a container
incompatible.

### Configuration trust

A project's `.deco/` directory decides what Deco builds and runs on your
machine, so a cloned repository could otherwise run arbitrary commands the
first time you use it. Deco therefore requires you to approve a project's
configuration before `assemble`, `refresh`, `start`, `stop`, `remove`, `exec`,
`shell`, or `run` use it. Run `deco trust` to review and approve it:

```text
$ deco trust
Project
  Name:           my-project
  Root:           /home/user/my-project
  Trust state:    untrusted

Build
  Context:        /home/user/my-project/.deco/build
...
Trust this configuration? [y/N] y
Trusted /home/user/my-project
```

The review lists the project and its trust state, what changed since the last
approval, and the security-relevant settings Deco applies: the build context
(flagged when it is outside `.deco/`), Containerfile, target, pull and cache
settings, build argument names, the image, the container name, shell, workdir
and user mode, the container security options (privileged mode, devices,
added capabilities and security options are flagged; dropped capabilities are
listed), the configured namespace modes (`host`, `container:<id>` and
`ns:<path>` are flagged), the [resource limits](#container-resources)
(unflagged), the environment variable names and env file paths (flagged when a
file is outside the project; values and file contents are never shown), the
secret names, types and targets (contents are never read), the
network mode (flagged when it is `host`), DNS servers and published ports
(flagged when bound to a non-loopback address), and
the workspace mount (flagged when its source is outside the project), its
[protection](#workspace-protection) (flagged when `.git` is left writable), and
the [additional mounts](#additional-mounts) (bind mounts outside the project
are flagged, noting read-write ones; named volumes are listed by name).
Settings that are accepted but not applied yet are listed with their values;
this release has none.

- `-y`/`--yes` approves without asking. Outside a terminal, `deco trust`
  refuses without `--yes` (exit 2), so scripts and CI must approve
  explicitly. Declining exits 1 and records nothing.
- `-d`/`--dry-run` prints the review and records nothing.
- `--show` prints the trust state, digest, last approval time, and changes.
- `--revoke` removes every approval for the project.

An approval covers the exact contents of everything under `.deco/`: every file,
directory, and symlink, plus the configuration file and Containerfile when a
symlink or `build.containerfile` places them outside `.deco/`. Any change makes
the project `changed` until it is approved again; reverting to previously
approved contents is trusted again, since the last 16 approvals are kept.
Unsupported file types in `.deco/`, such as a FIFO, are an error (exit 2).
Moving the project makes it `untrusted`. Approvals are stored outside the
project, in `$XDG_STATE_HOME/deco/trust/` (default
`~/.local/state/deco/trust/`), one file per project root; nothing in
`.deco/config.toml` or the environment grants trust.

When the configuration is not trusted, those commands exit 5 before any
further Podman operation and say why, listing changed entries:

```text
deco: configuration for /home/user/my-project has changed since it was trusted
  modified  config.toml
Run 'deco trust' to review and approve it.
```

Their dry runs still work and print a note instead. `deco init` approves the
configuration it writes. `validate`, `info`, `list`, `actions`, and `trust`
itself never require trust, and `info` reports the trust state.
`stop --no-hooks` and `remove --no-hooks` skip the `pre_stop` hook and
therefore do not require trust; they print a warning when the configuration is not trusted. The trust
review lists every configured hook and action command in full.

Unlike the full v1 specification, `remove` has no `--force`, so the rule that
`remove --no-hooks --force` still requires trust does not apply yet.
See [specs/deco-trust.md](specs/deco-trust.md) for the full design.

## Configuration

Deco uses two files to define a development environment.

### `.deco/config.toml`

The configuration file describes how Deco builds and manages the development container.

### `.deco/build/Containerfile`

The `Containerfile` defines the image used for the development environment.

It follows Dockerfile syntax and specifies the base operating system, installed packages, development tools, and runtime configuration.

For example:

```dockerfile
FROM debian:trixie-slim

ARG USER_NAME=dev
ARG USER_UID=1000
ARG USER_GID=1000

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        git \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd -g "${USER_GID}" "${USER_NAME}" \
    && useradd -m -u "${USER_UID}" -g "${USER_GID}" "${USER_NAME}"

ENV HOME=/home/${USER_NAME}

USER ${USER_NAME}

WORKDIR /workspace

CMD ["sleep", "infinity"]
```

By default, Deco uses `.deco/build` as the image build context and `Containerfile` as the build definition.

These locations can be customized through the `[build]` section of `.deco/config.toml`.

The build context is separate from the project workspace. Files outside the build context are not available to `COPY` and `ADD` instructions during the image build.

The project workspace can instead be mounted into the running container using `[mounts.workspace]`.

The workspace is mounted read-write, except for `.deco/` and `.git`, which
are read-only inside the container; see
[Workspace protection](#workspace-protection).

When using keep-id mode, Deco configures Podman's user namespace to map the host user's UID and GID to the configured container UID and GID. This allows the development environment to use an existing container user without requiring its UID or GID to match those of the host user.

### Building and Refreshing

Create the development environment:

```sh
deco assemble
```

Deco builds the image if it does not exist, creates the container if necessary, and starts it.

Existing compatible images and containers are reused.

To rebuild the image and recreate the container:

```sh
deco refresh
```

`--keep-image` recreates only the container from the existing image. Configured
[named volumes](#named-volumes) and their contents are kept; `--volumes` also
removes them after the old container is removed, so the replacement starts
with empty ones. A volume that another container uses is refused with exit
code 4 before anything changes. `deco refresh --volumes -d` previews the
removal.

Changes to the Containerfile do not automatically trigger a rebuild when running `deco assemble`.

### Container security options

`[container]` accepts the security options of the v1 specification, which Deco
passes to `podman create`:

```toml
[container]
privileged = false                 # --privileged when true
devices = ["/dev/fuse"]            # --device=...
cap_add = ["NET_ADMIN"]            # --cap-add=...
cap_drop = ["ALL"]                 # --cap-drop=...
security_options = ["no-new-privileges"]  # --security-opt=...
```

Lists keep their order; omitted keys add no flags. Validation follows the
specification: each `devices` entry is `HOST_PATH`,
`HOST_PATH:CONTAINER_PATH` or `HOST_PATH:CONTAINER_PATH:PERMISSIONS`, with
absolute paths and permissions made of `r`, `w` and `m`, each at most once;
capability names use ASCII letters, digits, `_` and `-`; security options must
not be empty. Device paths and security options must not contain NUL bytes.

The settings appear in `--dry-run` previews, in the `Security` section of
`deco info` (and its JSON `security` object), and in the `deco trust` review,
which flags everything except dropped capabilities. They are create-time
settings, so changing one makes an existing container incompatible until
`deco refresh` recreates it (see [Create-time settings](#create-time-settings)).
Most templates set `cap_drop = ["ALL"]`. Their users are not root and already
run without effective capabilities; dropping them all also empties the
capability bounding set, so setuid programs and file capabilities, such as
`sudo`, cannot grant any.

Podman cannot add capabilities to a container whose image carries an
`io.containers.capabilities` label outside the label's list: a root process
silently lacks them and a non-root process fails to start. `assemble` and
`refresh` therefore refuse, with exit code 4 and before creating or removing a
container, any `cap_add` entry the image's label excludes. The `podman`
template's base image has such a label, which already grants what nested
rootless Podman needs, so the template adds no capabilities.

### Container namespaces

`[container.namespaces]` selects the container's PID, IPC, UTS, cgroup and
user namespaces, as the v1 specification describes:

```toml
[container.namespaces]
pid = "host"                       # --pid=host
uts = "host"                       # --uts=host
```

| Key | Flag |
| --- | --- |
| `pid` | `--pid` |
| `ipc` | `--ipc` |
| `uts` | `--uts` |
| `cgroup` | `--cgroupns` |
| `user` | `--userns` |

Each mode is passed to Podman exactly as written, and an unset key passes no
flag, so Podman's default applies; Podman itself rejects an unknown mode when
creating the container. Modes must not be blank or contain NUL bytes.
`user` must be omitted with `user.mode = "keep-id"`, because keep-id sets the
user namespace itself. `host`, `container:<id>` and `ns:<path>` join a
namespace outside the container, which weakens isolation, so the `deco trust`
review flags them; other modes, such as `private` or `nomap`, are listed
unflagged.

Unlike the full v1 specification:

- Podman cannot add its init (`--init`) to a shared PID namespace, so when
  `pid` is anything other than `private`, Deco creates the container without
  it. The image's command then receives the stop signal directly instead of
  through the init; the templates' `sleep infinity` still stops and starts
  normally.
- In image mode, Deco normally requires the container's user namespace to be
  Podman's default. With `user` configured, it compares the user namespace
  only through [Create-time settings](#create-time-settings), because Podman
  reports some modes, such as `auto`, in its own form.

Namespaces are create-time settings: setting, changing or removing a mode
makes an existing container incompatible until `deco refresh` recreates it.

### Container resources

`[container.resources]` limits what the container may use, as the v1
specification describes:

```toml
[container.resources]
cpus = 2.5                         # --cpus=2.5
memory = "4g"                      # --memory=4g
memory_swap = "6g"                 # --memory-swap=6g
pids = 1024                        # --pids-limit=1024
```

| Key | Type | Flag | Cgroup controller |
| --- | --- | --- | --- |
| `cpus` | integer or float | `--cpus` | `cpu` |
| `memory` | string | `--memory` | `memory` |
| `memory_swap` | string | `--memory-swap` | `memory` |
| `pids` | integer | `--pids-limit` | `pids` |

Every key is optional, and an unset key passes no flag, so Podman's default
applies; Deco imposes no limits of its own. `cpus` must be greater than 0 and
may be fractional; it is passed as the shortest decimal that means the same
value, so `2.0` becomes `--cpus=2`. `memory` and `memory_swap` are a positive
integer without leading zeros, optionally followed by `b`, `k`, `m` or `g` (in
either case; no suffix means bytes), and are passed as written.
`memory_swap` is the combined limit of memory and swap: it requires `memory`,
must not be smaller than it, and may be `"-1"` for unlimited swap. `pids` must
be a positive integer.

Podman can apply a limit only through its cgroup controller, and rootless
Podman only on cgroups v2 with the controller delegated to your user. Before
building or creating anything, `assemble` and `refresh` ask `podman info`
which controllers Podman can use, and refuse with exit code 2, naming each
limit, when one is missing, when the controllers are unknown, when rootless
Podman runs on cgroups v1, or when `cpus` exceeds the host's online CPUs. Deco
never drops a limit and continues:

```text
deco: container.resources.cpus requires the cpu cgroup controller, which Podman cannot use on this host
```

`deco validate` runs the same check when a limit is configured; when Podman is
unavailable it still validates everything else and notes on stderr that the
limits were not checked. Many systemd hosts delegate only `memory` and `pids`
to user sessions. To delegate `cpu` too, add a drop-in such as
`/etc/systemd/system/user@.service.d/delegate.conf` containing
`[Service]` and `Delegate=cpu cpuset io memory pids`, then log in again;
`podman info` lists the delegated controllers under `cgroupControllers`.

The limits appear in `--dry-run` previews, in the `Resources` section of
`deco info` (and its JSON `resources` object), and, unflagged, in the
`deco trust` review. They are create-time settings: setting, changing or
removing a limit makes an existing container incompatible until
`deco refresh` recreates it. Sizes are compared as written, so changing
`"4g"` to `"4096m"` also needs a refresh.

### Container environment

`[container.environment]` sets environment variables in the container, and
`container.env_files` passes host env files, as the v1 specification
describes:

```toml
[container]
env_files = [".env"]               # --env-file=...

[container.environment]
NODE_ENV = "development"           # --env NODE_ENV=development
```

Values are passed literally: Deco performs no shell or environment expansion,
so `"$HOME"` is the five characters `$HOME`. Variable names must match
`[A-Za-z_][A-Za-z0-9_]*`, and values must not contain NUL bytes. Env file
paths resolve from the project root (with `~` and `~/` expanded), may be
anywhere on the host, and must be existing regular files; Podman reads their
contents when it creates the container. A variable set in both places takes
the `[container.environment]` value.

Values may be secrets, so Deco never prints them: `--dry-run` previews show
`--env 'NAME=<hidden>'`, and `deco info` and the `deco trust` review list only
variable names and env file paths. The values are still part of the approved
configuration, because `.deco/config.toml` is covered by trust; env file
contents are not, so an env file outside `.deco/` can change without
re-approval.

The environment is a create-time setting: adding, removing or changing a
variable, or changing the list of env files, makes an existing container
incompatible until `deco refresh` recreates it (see
[Create-time settings](#create-time-settings)). Editing an env file's contents
does not, and the running container keeps the values it was created with;
run `deco refresh` to pick up the change.

### Container secrets

`[[container.secrets]]` attaches existing Podman secrets to the container, as
the v1 specification describes. Deco never creates, reads or prints a
secret's contents; manage them with `podman secret`.

```toml
[[container.secrets]]
name = "npmrc"                     # --secret=npmrc,type=mount,target=/home/dev/.npmrc,uid=1000,gid=1000,mode=0400
target = "/home/dev/.npmrc"
uid = 1000
gid = 1000
mode = "0400"

[[container.secrets]]
name = "github-token"              # --secret=github-token,type=env,target=GITHUB_TOKEN
type = "env"
target = "GITHUB_TOKEN"
```

- `name` is required and must not contain whitespace, `,` or `=`.
- `type = "mount"` (the default) exposes the secret as a file: at
  `/run/secrets/<name>` by default, at an absolute `target` path, or at
  `/run/secrets/<target>` for a relative `target`. `uid`, `gid` and `mode`
  (3 or 4 octal digits) set its owner and permissions; Podman's default is
  root-owned and mode `0444`.
- `type = "env"` exposes it as the environment variable named by `target`.
  `uid`, `gid` and `mode` are rejected.

Beyond the full v1 specification:

- An absolute mount `target` must not contain `,`, which separates the options
  of the `--secret` value; Podman would reject it when creating the container.
- An `env` secret without a `target` is exposed under its `name`, so `name`
  must then be a valid variable name (`[A-Za-z_][A-Za-z0-9_]*`). Podman sets
  no variable at all for a name such as `github-token`, so Deco rejects it
  and asks for a `target`.

Podman reports a missing secret only when creating the container, after the
image is built. Deco therefore checks with `podman secret exists` that every
configured secret exists, in `assemble` when it will create a container and in
`refresh` before rebuilding or removing anything, and stops with exit code 4,
naming the missing secrets:

```text
deco: Secret npmrc does not exist; create it with podman secret create
```

`deco validate` does not run this check; it contacts Podman only for
[resource limits](#container-resources).

Secrets are create-time settings: adding, removing or changing an entry makes
an existing container incompatible until `deco refresh` recreates it. Only the
entries are compared, not the values, so replacing a secret's value with
`podman secret create --replace` does not make the container incompatible. A
mount secret's file keeps the old value, even across restarts, until
`deco refresh` recreates the container, whereas Podman gives each new
`deco exec` or `deco shell` session an env secret's current value.

### Container network

`[network]` selects the container's network mode, DNS servers and published
ports, as the v1 specification describes:

```toml
[network]
mode = "pasta"                     # --network=pasta
dns = ["192.0.2.53"]               # --dns=192.0.2.53

[[network.ports]]
host = 3000                        # --publish=127.0.0.1:3000:3000/tcp
container = 3000
```

`mode` is `bridge`, `host` or `pasta`, and every template sets `pasta`.
`host` shares the host's network namespace, which removes network isolation,
so the `deco trust` review flags it. `dns` entries must be literal IPv4 or
IPv6 addresses, such as `1.1.1.1` or `2606:4700:4700::1111`; hostnames, zone
identifiers and short forms like `127.1` are rejected. They are passed in
configured order, in any mode: with `host` networking, Podman still writes
them into the container's `/etc/resolv.conf`.

Each `[[network.ports]]` entry publishes one container port. `host` and
`container` are required and must be in 1-65535; `protocol` is `tcp` (the
default) or `udp`; `bind` is the host address to listen on, a literal IP
address that defaults to `127.0.0.1`, so a port is reachable only from this
machine unless you choose otherwise. Entries are passed in configured order as
`--publish=BIND:HOST:CONTAINER/PROTOCOL`, with an IPv6 bind in brackets
(`[::1]:3000:3000/tcp`). The same container port may be published more than
once, but two entries must not share a `bind`, `host` and `protocol`. Ports
must be absent or empty with `mode = "host"`: Podman would otherwise discard
them with only a warning. The `deco trust` review flags every port whose
`bind` is not a loopback address (`127.0.0.0/8` or `::1`), such as `0.0.0.0`,
`::` or a LAN address, because other hosts can reach it.

Unlike the full v1 specification:

- An omitted `mode` does not mean `bridge`: Deco passes no `--network`, so
  Podman's own default applies (for rootless Podman, `pasta` on Podman 5 and
  `slirp4netns` on Podman 4). `deco info` reports it as `Podman default`
  (`null` in JSON).
- Duplicate ports are detected on the `bind` address as written, so `::1` and
  `0:0:0:0:0:0:0:1` count as different addresses. Podman accepts such a pair
  when creating the container, and starting it then fails with a forwarding
  conflict.

`pasta` needs Podman 4.4 or later with passt installed. When `podman create`
fails with `mode = "pasta"`, Deco's error adds a note saying so; Deco never
falls back to another mode. On hosts without pasta, such as Ubuntu 22.04
(Podman 3.4), set `mode = "bridge"` or remove the key.

Rootless Podman cannot listen on host ports below
`net.ipv4.ip_unprivileged_port_start` (usually 1024). Deco does not check
this: `podman create` succeeds, and starting the container fails with
Podman's error, such as
`Listen failed for HOST TCP port 127.0.0.1/80: Permission denied`. The
created container is kept; choose a higher `host` port and run
`deco refresh`, or lower the sysctl. The same limit applies inside the
container: with the templates' non-root user and `cap_drop = ["ALL"]`, a
server there cannot listen below 1024 either, so publish a high container
port too.

The network is a create-time setting: changing the mode, the DNS servers or
the published ports makes an existing container incompatible until
`deco refresh` recreates it (see [Create-time settings](#create-time-settings)).

### Workspace protection

Code running in the container can write to the workspace, and the host acts on
some of its files later. Deco therefore mounts two paths read-only over the
workspace mount, as `specs/deco-config.md` (Protected workspace paths)
describes:

- `.deco/` is always read-only, so the container cannot change the
  configuration you approve with `deco trust`.
- The project's `.git` directory is read-only unless
  `mounts.workspace.protect_git = false`, so the container cannot plant Git
  hooks or set configuration, such as `core.hooksPath` or `core.fsmonitor`,
  that Git would run on the host. Submodules' Git directories, under
  `.git/modules/`, are covered too.

```toml
[mounts.workspace]
source = "."
target = "/workspace"
protect_git = true                 # the default; false makes .git writable
```

Each path is protected only when it lies inside the workspace source. The
mounts are `--mount type=bind,...,ro=true` flags after the workspace
`--volume`, shown in `--dry-run` previews; they are not relabelled, since the
workspace's `relabel` already labels their content.

With `.git` read-only, commands that only read the repository, such as
`git status`, `git log` and `git diff`, work in the container; commands that
write to it, such as `git add`, `git commit`, `git fetch`, `git checkout` and
`git config`, fail there. Run them on the host, or set `protect_git = false`.

Deco checks `<project root>/.git` only, and never reads Git files. When `.git`
is a file, as in a linked worktree or a submodule checkout, nothing is mounted
for it: `assemble` and `refresh` (and their dry runs) warn on stderr each time
they create the container, and `deco info` and the `deco trust` review report
it as `unprotected`. When the Git directory the file names is inside the
workspace, protect it with a read-only bind entry in
[`[[mounts.volumes]]`](#additional-mounts) whose `source` is that directory and
whose `target` is its path in the container; the warning suggests this, and
setting `protect_git = false` silences it. A mount whose target is at or under
a protected path is refused, since it would replace that path's read-only
mount.

`deco info` reports the states in its `Mounts` section and the JSON
`protection` object (`deco` is `protected` or `not-applicable`; `git` is
`protected`, `unprotected`, `disabled` or `not-applicable`), and lists the
read-only mounts with `protected: true`. The set of protection mounts is a
create-time setting: a container created without them, including every
container with a workspace created by an earlier release, and one created
before `.git` existed, is incompatible until `deco refresh` recreates it.

Workspace protection is not a sandbox. The rest of the workspace stays
writable, and files there that the host later runs or reads as configuration,
such as a `Makefile`, `package.json` scripts, a direnv `.envrc`, editor
settings or a `core.hooksPath` directory like `.husky`, can still be changed
from the container. Review changes made in the container before building,
running or committing them on the host (see `specs/deco-trust.md`).

### Additional mounts

`[[mounts.volumes]]` adds bind, named volume, tmpfs, image and devpts mounts,
as the v1 specification describes. Each entry becomes one `--mount`, after the
workspace and its protection mounts, in configured order:

```toml
[[mounts.volumes]]
source = "~/.ssh"                  # --mount type=bind,source=/home/user/.ssh,destination=/home/dev/.ssh,ro=true
target = "/home/dev/.ssh"
readonly = true

[[mounts.volumes]]
source = "my-project-cache"        # --mount type=volume,source=my-project-cache,destination=/home/dev/.cache
target = "/home/dev/.cache"
type = "volume"

[[mounts.volumes]]
target = "/tmp/build"              # --mount type=tmpfs,destination=/tmp/build,tmpfs-size=268435456,tmpfs-mode=1777,U=true
type = "tmpfs"
size = 268435456
mode = "1777"
chown = true

[[mounts.volumes]]
source = "docker.io/library/alpine:3.23"   # --mount type=image,source=docker.io/library/alpine:3.23,destination=/opt/alpine
target = "/opt/alpine"
type = "image"
```

| Type | Required | Optional |
| --- | --- | --- |
| `bind` (default) | `source`, `target` | `readonly`, `relabel` |
| `volume` | `source`, `target` | `readonly` |
| `tmpfs` | `target` | `readonly`, `size`, `mode`, `chown` |
| `image` | `source`, `target` | `readonly` (default `true`), `subpath` |
| `devpts` | `target` | `uid`, `gid`, `mode`, `max` |

Any other key for a type is an error. Targets must be absolute container paths,
unique across the workspace and every entry, and no value may contain `,`.
`mode` is one to four octal digits, and an image `subpath` is an absolute path
inside the image.

- **bind**: `source` is a host file or directory that must exist. `~` and `~/`
  expand to your home directory, relative paths resolve from the project root,
  and the canonical path is what Deco mounts, reports and compares. Writes
  through a writable bind mount reach the host.
- **volume**: a Podman named volume that Deco owns; see
  [Named volumes](#named-volumes).
- **tmpfs**: an in-memory filesystem, owned by root unless `chown = true`
  chowns it to the container user.
- **image**: the content of a local image, read-only unless
  `readonly = false`. Deco never pulls mount sources, and Podman would create
  the container and fail only when starting it, so `assemble` (when creating
  a container) and `refresh` first check with `podman image exists` that each
  image is present and stop with exit code 4 otherwise. The project's own
  image is not checked, since the same command builds it when it is missing.
- **devpts**: a pseudo-terminal filesystem.

A mount at or under a protected workspace path, such as
`/workspace/.git/hooks`, is an error: it would replace that path's read-only
mount, which [workspace protection](#workspace-protection) exists to keep.

Unlike the full v1 specification:

- `relabel` on a bind mount behaves like the workspace's: `shared` and
  `private` are passed to Podman, and a host without SELinux is not an error.
- Removing a named volume that another container uses is refused, and
  `--force` does not apply to volumes (see [Named volumes](#named-volumes)).

Mounts are create-time settings: adding, removing or changing an entry, or
moving a bind mount's source, makes an existing container incompatible until
`deco refresh` recreates it.

### Named volumes

A `type = "volume"` entry mounts a Podman named volume, whose contents persist
across container recreation. Its `source` is the volume name: letters, digits,
`_`, `.` and `-`, starting with a letter or digit. Several entries may share a
volume.

Named volumes are Deco-owned resources like the image and container. Before
creating the container, `assemble` (and `refresh`) creates each missing volume
with `podman volume create` and the ownership labels `dev.deco.managed`,
`dev.deco.project` and `dev.deco.project-root`, because Podman would otherwise
create it unlabelled. `assemble`, `refresh` and `remove` inspect every
configured volume before changing anything, and one that exists without this
project's labels is a conflict: Deco names it and exits with code 4. To use
such a volume, remove it with `podman volume rm` or pick another name.

| Command | Named volumes |
| --- | --- |
| `deco assemble` | Creates missing ones before creating the container; reuses owned ones. |
| `deco refresh` | Keeps them and their contents. |
| `deco refresh --volumes` | Removes them after the old container, then recreates them empty. |
| `deco remove` | Removes them after the container and before the image. |
| `deco remove --keep-volumes` | Keeps them and their contents. |

Before removing a volume, `remove` and `refresh --volumes` list the containers
that use it. A volume used by any container other than the project container
is refused with exit code 4, naming those containers, before anything is
stopped or removed; remove those containers first. Dry runs show each
`podman volume create`, `inspect` and `rm` command in order.

`deco info` lists each configured volume in a `Volumes` section and a JSON
`volumes` array (see [Show project information](#show-project-information)),
and the `deco trust` review lists volume entries, unflagged, with the other
mounts.

### Lifecycle hooks

The optional `[hooks]` table holds shell commands that Deco runs inside the
container at fixed points of the lifecycle:

```toml
[hooks]
post_create = "npm install"
post_start = "echo Ready"
pre_enter = "echo Entering dev shell"
pre_stop = "echo Stopping"
```

Every hook runs as `<container.shell> -c <command>` through `podman exec`, as
the configured user and in `container.workdir`, without a TTY or stdin. It is
not a login shell, so it sees the image's environment, as `deco exec` does,
without reading `/etc/profile` or `~/.profile`; source them in the command if
it needs them. Its
output (stdout and stderr) streams to Deco's stderr, so it never mixes into
Deco's stdout, such as the output of a redirected `deco exec`. Hooks run only after the usual ownership
and compatibility checks, and only for trusted configuration (see
[Configuration trust](#configuration-trust)).

| Hook | Runs in | When |
| --- | --- | --- |
| `post_create` | `assemble`, `refresh`, `start`, `exec`, `run`, `shell` | On a container's first start, before `post_start`: after `assemble` or `refresh` creates and starts it, or when a container that was created but never started (for example after an interrupted `assemble`) is started later |
| `post_start` | `assemble`, `refresh`, `start`, `exec`, `run`, `shell` | After every start Deco performs, including `exec`, `run`, and `shell` starting a stopped container |
| `pre_enter` | `shell` | Immediately before entering the shell |
| `pre_stop` | `stop`, `remove`, `refresh` | Before Deco stops a running container |

A container that is already running repeats no hook, and `pre_stop` is skipped
when the container is already stopped. `stop --no-hooks` and
`remove --no-hooks` skip `pre_stop`.

Hooks fail fast: a nonzero exit stops the command before any later step, and
Deco exits with the hook's own exit status (1 if it was killed by a signal).

- A failed `post_create` or `post_start` leaves the container running;
  `post_start` does not run after a failed `post_create`.
- A failed `pre_enter` prevents shell entry.
- A failed `pre_stop` prevents the stop or removal, and leaves the container
  running. During `refresh` it leaves the old container unchanged.
- A refresh whose `post_create` or `post_start` fails after the old container
  was removed is reported as a partial refresh: the replacement is running and
  the old container is not restored. Run `deco refresh` again once the hook is
  fixed.

Every `--dry-run` preview lists the hook commands in execution order, with the
conditions under which they run, without running them.

Unlike the full v1 specification, `pre_stop` is skipped with a warning, and
the stop goes ahead, when the running container cannot run the hook as
configured: its keep-id user, identity label, configured working directory or
shell differ from the current configuration (for example after editing
`[user]` or `container.shell` and approving the change, before running
`deco refresh`). To make the shell check possible, Deco labels each container
it creates with `dev.deco.shell`, beyond the labels the specification lists;
containers created before this label existed are not checked for the shell.

### Actions

The optional `[actions]` table names shell commands for common project tasks,
which `deco actions` lists and `deco run NAME` runs in the container:

```toml
[actions]
test = "cargo test"
lint = "cargo clippy --all-targets"
```

Names must match `[A-Za-z][A-Za-z0-9_-]*` and are case-sensitive; commands
must be strings. Unlike the full v1 specification, which only requires a
non-empty command, a command made only of whitespace is also rejected.

## Installation

Deco is not yet available as an installable release.

Installation instructions will be added when the initial implementation is ready.

## Building From Source

Deco is written in OCaml and uses Dune as its build system and OPAM for dependency management.

### Prerequisites

- OCaml 5.5.2 or newer; CI tests 5.5.2.
- OPAM
- Dune
- [Podman](https://podman.io/docs/installation)

Podman is required for container operations.

### Build

From the project root, install dependencies:

```sh
opam install . --deps-only --with-test
```

Build the project:

```sh
dune build
```

Run the development executable:

```sh
dune exec deco -- --help
```

These instructions assume the initial Dune project and executable have been configured.

## Development

Deco is developed using OCaml, Dune, and OPAM.

Build the project:

```sh
dune build
```

Run tests:

```sh
dune runtest
```

Check compilation:

```sh
dune build @check
```

Check formatting:

```sh
dune build @fmt
```

Format the source code:

```sh
dune fmt
```

Before submitting changes, run:

```sh
dune build
dune build @check
dune build @fmt
dune runtest
```

### Developing Deco in its own environment

The repository's `.deco/` describes a Deco environment for working on Deco: an
openSUSE Tumbleweed image with OCaml 5.5.2, Deco's opam dependencies,
ocamlformat 0.29.0 and Python 3. With Podman and a built `deco` on the host:

```sh
deco trust        # review and approve .deco/
deco assemble     # the first build compiles OCaml, so it takes a while
deco actions      # list the actions
deco run ci       # the pre-PR checks, with TERM set and unset
deco shell        # an interactive shell in /workspace
```

The actions are `build`, `check`, `fmt`, `format`, `test`, `test-noterm`, `pty`,
`release-test`, `deps` (run it after changing `deco.opam`) and `ci`. They pass
`--pkg=disabled` to dune, as the release workflow does, so the opam switch is
used rather than `dune.lock/`.

Builds in the container go to `_build-deco/`, so they never clash with a host
`_build/`. The dune cache is kept in the `deco-dev-dune-cache` named volume,
which survives `deco refresh`; `deco refresh --volumes` empties it. `.deco/`
and `.git` are read-only in the container, so commit on the host. The live
Podman suites (`test/*_podman.py`) also run on the host, since the container
has no Podman of its own. `deco remove` removes the container, the cache
volume and the image.

## Specifications

Deco is developed against three specifications:

- [CLI Specification](specs/deco-cli.md) — Defines commands, options, output formats, exit codes, and lifecycle behaviour.
- [Config TOML Specification](specs/deco-config.md) — Defines configuration fields, defaults, validation rules, and runtime settings.
- [Configuration Trust Specification](specs/deco-trust.md) — Defines the trust digest, trust store, `deco trust`, and which commands require trust.

## License

Deco is licensed under the GNU General Public License version 3.0 or later (GPL-3.0-or-later).

See [LICENSE](LICENSE) for details.

`[user]` supports `keep-id` and `image`. Explicit UID/GID values
must be in 0–4294967294 and fit an OCaml `int`. Image mode, including an
omitted mode, forbids UID/GID settings; this is a restriction beyond the v1 specification.

### Build and release versions

The CLI derives its version during the build from Dune package metadata, or
from Git (including an untagged commit identifier). There is no runtime Git
dependency and no hardcoded development version.

Before preparing a release archive, embed the release version in `dune-project`
and regenerate `deco.opam` in a disposable release checkout. Build and verify
`deco --version` before archiving. Metadata-free archives without Git fail to
build; raw GitHub source archives must first receive explicit version metadata.
The existing release workflow does not prepare these archives automatically.

### Initialize a project

Run `deco init [PATH]` to create `.deco/config.toml` and
`.deco/build/Containerfile`, using the Debian template by default.
`deco init --list-templates` lists alpine, debian, fedora, go, podman, python,
rust, and tumbleweed. Select one with `--template NAME` or `-t NAME`.
The existing built-in Containerfiles are copied unchanged.

After writing the files, init approves the resulting `.deco/` (see
[Configuration trust](#configuration-trust)) and prints `Trusted <root>`. With
`--replace` this approval also covers any other files already in `.deco/`. If
the approval cannot be recorded, the files are kept and init exits 1.

Use `--dry-run` (`-d`) to preview generated files without writing, or
`--replace` (`-R`) to replace the two target files while preserving unrelated
content. Existing targets otherwise cause an error. Replacement is atomic per
file, with rollback on ordinary failures; the pair is not crash-atomic and
concurrent external edits are unsupported. Symlinks inside the output structure
are rejected.

Generated configuration explicitly selects keep-id and a workspace at
`/workspace`; UID/GID keys are omitted. Init performs no host identity lookup,
build-argument generation, image builds, or Podman operations. Generated
configuration preserves template settings unchanged, and every setting the
templates use is applied (see
[Planned configuration compatibility](#planned-configuration-compatibility)).

Each built-in template consists of `<name>.toml` and `<name>.Containerfile`
in `lib/templates`, embedded at build time. Init substitutes `{{project_name}}`,
`{{image_name}}`, and `{{container_name}}` in the TOML, preserving other text.
These tokens belong inside quoted TOML values. Containerfiles remain unchanged;
init never strips settings from generated TOML. Missing partners and
unknown or unterminated placeholders fail the embedding build.

### Assemble a supported configuration

`deco assemble` builds a missing image, creates a missing container, and starts
it. Compatible running containers are reused. Configuration must validate first;
all eight built-in templates are accepted unchanged.
For a minimal supported setup, use `.deco/config.toml`:

```toml
[project]
name = "example"
```

And `.deco/build/Containerfile`:

```dockerfile
FROM alpine:3.23
CMD ["sleep", "infinity"]
```

Run `deco assemble --dry-run` (or `-d`) to preview the high-level steps, including any configured hooks, and complete,
multiline Podman build/create commands without invoking Podman or writing files.
The image ID appears as a placeholder resolved during execution. Use `--project-dir PATH` before or after `assemble` to select a project.
`--project NAME` is accepted too, but only finds a project that already has a
managed container; see [Selecting a project](#selecting-a-project).

Exit codes are 0 for success, 1 for runtime failure, 2 for invalid configuration or
usage, 3 for unavailable Podman, 4 for ownership, compatibility, or state
conflicts, and 5 when the configuration is not trusted (see
[Configuration trust](#configuration-trust)); the other lifecycle commands
use the same codes. Failed operations retain partial resources; inspect them with Podman
before retrying. Assemble never automatically rebuilds or replaces resources.
[Container security options](#container-security-options) are applied; other
advanced configuration remains unsupported. Configured hooks run after the
start: `post_create` then `post_start` for a new container, only `post_start`
for a started one, and none for a container that was already running (see
[Lifecycle hooks](#lifecycle-hooks)). Automated CLI tests use fake
Podman responses; disposable live integration coverage is a separate step.

Compact build output requires both stdin and stdout to be terminals. Press `t`
to expand the full log permanently. Redirected output, `NO_COLOR`, and
`TERM=dumb` use normal full-log streaming instead.

### Execute a command

Run `deco exec -- COMMAND ARG...` in an assembled environment, for example
`deco exec -- cargo test`. The separator is required. Arguments are passed
without shell evaluation. Compatible stopped containers start automatically;
missing containers require `deco assemble`. When `exec` starts a stopped
container, `post_start` runs before the command; a failed hook prevents it.

Stdin is inherited; a TTY is allocated when stdin and stdout are both terminals.
Command exit codes pass through unchanged; abnormal termination returns 1.
Use `deco exec --dry-run -- COMMAND` to preview without invoking Podman.

### Local runtime and SELinux detection

Deco explicitly uses local Podman (`--remote=false`), ignoring implicit
remote connection selection. Assemble and exec use a lightweight version check and resolve
SELinux status only when it affects workspace relabel compatibility, including
whether a relabel mismatch belongs among the reported incompatibilities. It checks
local sysfs first and falls back to Podman info when the result is unknown.
Permissive SELinux is treated as enabled. Detection is reused within one command
invocation; ownership and compatibility checks still run on every invocation.
The workspace's relabel option is read from the inspected mount options, or,
when Podman omits it there, as Podman 6.2 does once a container has been
started, from the container's recorded create command.

Successful resource inspections avoid separate existence checks. Assemble and
exec inspect the configured image and container concurrently before ownership
and compatibility validation. Failed inspections use an existence check to
distinguish missing resources from runtime errors. Mutations and subsequent
verification remain sequential.

### Enter the development shell

Run `deco shell` to enter `container.shell` as the configured user and workdir.
Both stdin and stdout must be terminals. Compatible stopped containers start
first; exiting the shell leaves the container running. Normal exit codes pass
through; abnormal termination returns 1. Podman retains its existing container
environment behavior; arbitrary host environment variables are not copied.

When `shell` starts a stopped container, `post_start` runs first; `pre_enter`
then runs immediately before every entry, and a failed `pre_enter` prevents
entry with the hook's exit status.

Use `deco shell --dry-run` (or `-d`) without a terminal to preview entry,
including the hooks that would run.
Run `dune build @test-shell-pty` for opt-in Linux PTY tests using Python 3's
standard library and fake Podman; ordinary tests require no Python.

### List actions

Run `deco actions` to list the configured [actions](#actions), sorted by name.
It reads the configuration only: no trust, container, or Podman is needed,
except to locate a project with `-p NAME`.

```text
$ deco actions
┌──────┬────────────────────────────┐
│ NAME │ COMMAND                    │
├──────┼────────────────────────────┤
│ lint │ cargo clippy --all-targets │
│ test │ cargo test                 │
└──────┴────────────────────────────┘
```

Control characters in commands are escaped, so each action stays on one row.
The table is for reading, not parsing; `--format json` prints a stable array of
`{"name": ..., "command": ...}` objects with the exact commands. With no
actions, the table form prints `No actions configured.` and the JSON form
prints `[]`; both succeed. Invalid configuration returns 2.

### Run an action

Run `deco run NAME` to run a configured action as
`<container.shell> -c <command>`, as the configured user and in
`container.workdir`, with the same environment as hooks. It works like
`deco exec`:

- Compatible stopped containers start automatically, running `post_start`
  (and `post_create` for a container that was never started) before the
  action; a failed hook prevents it. A missing container returns 4 and
  requires `deco assemble`.
- Stdin is inherited; a TTY is allocated when stdin and stdout are both
  terminals. Exiting or interrupting the action leaves the container running.
- The action's exit code passes through unchanged; abnormal termination
  returns 1.
- Untrusted configuration returns 5 (see
  [Configuration trust](#configuration-trust)).

An unknown name is a usage error (exit 2) that points to `deco actions`.
Use `deco run --dry-run NAME` (or `-d`) to preview the start, hooks, and
action without invoking Podman, and `deco run NAME -p my-project` to run an
action of a listed project from anywhere.

### Shell completion

Deco can complete its commands and arguments in Bash 4 or later. Add this line
to `~/.bashrc`:

```sh
source <(deco completion bash)
```

Or, if the `bash-completion` package is installed, save the script where it is
loaded on first use, and repeat this after upgrading Deco:

```sh
mkdir -p ~/.local/share/bash-completion/completions
deco completion bash > ~/.local/share/bash-completion/completions/deco
```

Besides commands, options and fixed values such as those of `--format`, it
completes:

- project names after `-p` and `--project`, from the containers Deco manages
- action names after `deco run`, from the project that `deco run` would use,
  including one selected with `-p` or `--project-dir`
- template names after `deco init --template`
- directories after `--project-dir` and `deco init`
- filenames on the host after `--`, as in `deco exec -- cat src/`

Options are offered once you type `-`. Project names need Podman, and action
names need a valid configuration, but not trust. When either is unavailable,
nothing is offered and no error is shown. After an argument that contains `:`,
which Bash splits into separate words, completion may offer nothing.

### Start the development container

Run `deco start` to start an existing stopped project container, or
`deco start --dry-run` (`-d`) to preview without Podman. Success prints
`Started <name>`, or `Already running: <name>` when nothing needed to change.
Start never builds or creates resources: a missing container or image returns 4
and directs you to `deco assemble`.

Start runs the same checks as `exec` and `shell` before starting anything: the
configured image must exist, both resources must carry this project's ownership
labels, and the container must match the configuration (image, init, user
strategy, working directory, workspace mount, including SELinux relabelling,
and the [create-time settings](#create-time-settings)).
Incompatible containers and unsupported states such as `paused` return 4; use
`deco refresh` to recreate an incompatible container. After a start, Deco
reinspects the same container and requires it to be running with unchanged
container and image IDs. A failed start, or a container that is not running
afterwards, returns 1; changed IDs return 4. When the start command completed
but verification failed, the error says so. Invalid configuration/usage returns
2 and unavailable Podman 3.

After Deco starts the container, it runs `post_start`; an already running
container runs no hook. A failed hook leaves the container running and returns
the hook's exit status. The dry-run preview lists the hook. Use `-p NAME` to
start a listed project from any directory,
for example `deco start -p my-project`.

### Stop the development container

Run `deco stop` to stop a running managed container, or `deco stop --dry-run`
(`-d`) to preview without Podman. Success prints `Stopped <name>` or
`Already stopped: <name>`. Normal configuration validation is required, followed
by container ownership and state checks; image and environment compatibility
are not required. Missing/unmanaged containers and unsupported states return 4;
invalid configuration/usage returns 2, unavailable Podman 3, and runtime failure 1.
For a running container, `pre_stop` runs first; a failed hook leaves the
container running and returns the hook's exit status. Stop does not remove
resources. `--no-hooks` skips `pre_stop`; untrusted configuration returns 5
unless `--no-hooks` is given, which stops anyway with a warning (see
[Configuration trust](#configuration-trust)).

Run the opt-in disposable integration check with an existing local image that
supports `sleep` (no images are pulled):

```sh
DECO_TEST_IMAGE=your-local-image python3 test/stop_podman.py _build/default/bin/deco.exe
```

### Remove the development environment

Run `deco remove` to stop and remove the owned project container, then remove
its owned [named volumes](#named-volumes) and its owned configured image.
Missing resources are successful no-ops. Use `--keep-volumes` to keep the named
volumes and their contents, `--keep-image` to skip all image operations, or `-d`/`--dry-run` for a conditional
preview without Podman queries or live dependency enumeration.

Success reports removed or already-absent resources. An image with remaining
container dependents is retained; all dependent IDs/names are reported with exit
code 4. Unmanaged resources and unsupported states also return 4. Invalid
configuration/usage returns 2, unavailable Podman 3, and runtime failures 1.
Failures report completed commands without claiming verification succeeded.
A running container runs `pre_stop` before it is stopped; a failed hook
prevents the removal and returns the hook's exit status. `--no-hooks` skips
`pre_stop`; untrusted configuration returns 5 unless `--no-hooks` is given,
which removes anyway with a warning (see
[Configuration trust](#configuration-trust)).

Unlike the full v1 specification, `remove` does not implement `--force`, and a
named volume that another container uses is refused before anything is removed
(see [Named volumes](#named-volumes)). Removal never changes
unrelated dependent containers or prunes parent images. Only `deco remove` is
supported as the removal command.

Run the opt-in live test with an existing local base image supporting `sleep`:

```sh
DECO_TEST_IMAGE=your-local-image python3 test/remove_podman.py _build/default/bin/deco.exe
```

The test builds disposable ownership-labelled child images without pulling,
exercises the named volume lifecycle with a uniquely named volume, cleans up
only its test resources, and preserves the supplied base image.

### List managed containers

Run `deco list` from any directory to list every container labelled
`dev.deco.managed=true`, running or stopped, across all projects. No project is
needed, and `--project-dir` and `--project` are rejected. Entries are sorted by
project, then container name. Pass a listed project's name to `-p`/`--project`
to act on it from anywhere, for example `deco stop -p my-project`.

```text
$ deco list
┌────────────┬──────────────────────────┬─────────┬───────────────────────────────────────┬───────────────────────┐
│ PROJECT    │ CONTAINER                │ STATE   │ IMAGE                                 │ PROJECT ROOT          │
├────────────┼──────────────────────────┼─────────┼───────────────────────────────────────┼───────────────────────┤
│ my-project │ my-project-dev-container │ running │ localhost/my-project-dev-image:latest │ /home/user/my-project │
│ other      │ other-dev-container      │ exited  │ localhost/other-dev-image:latest      │ /home/user/other      │
└────────────┴──────────────────────────┴─────────┴───────────────────────────────────────┴───────────────────────┘
```

The human table is for reading, not parsing. Use `--format json` (before or
after the command) for a stable array that also includes full container and
image IDs:

```sh
deco list --format json
```

```json
[
  {
    "project": "my-project",
    "project_root": "/home/user/my-project",
    "container": "my-project-dev-container",
    "container_id": "<full container ID>",
    "state": "running",
    "image": "localhost/my-project-dev-image:latest",
    "image_id": "<full image ID>"
  }
]
```

`state` is Podman's own state, such as `running`, `exited`, or `created`.
Missing labels or images are `null` in JSON and `-` in the table. With no
managed containers, the table form prints `No Deco-managed containers.` and the
JSON form prints `[]`; both succeed.

`list` reports labels as recorded and performs no ownership checks, so an
entry is not proof that Deco created the container. Unavailable Podman returns
3, and a failed or malformed Podman listing returns 1.

### Show project information

Run `deco info` to report the project's resolved configuration and the state of
its image and container. It only queries Podman and never changes anything, so
it is safe to run at any time; use `-p NAME` to inspect a listed project from
any directory.

```text
$ deco info
Project
  Name:        my-project
  Description: Deco Debian development environment
  Root:        /home/user/my-project
  Config:      /home/user/my-project/.deco/config.toml

Trust
  State:       changed
  Digest:      blake2b-256:<digest>
  Approved:    2026-11-12 08:29 UTC (8 days ago)
    - modified config.toml

Podman
  Available:   yes
  Version:     5.7.0

Image
  Name:        my-project-dev-image
  Tag:         latest
  ID:          <full image ID>
  Exists:      yes
  Created:     2026-11-11 09:14 UTC (9 days ago)
  Owned:       yes

Container
  Name:        my-project-dev-container
  ID:          <full container ID>
  Exists:      yes
  State:       stopped (exited)
  Created:     2026-11-12 08:30 UTC (8 days ago)
  Owned:       yes
  Compatible:  no
    - Container init is disabled

Runtime
  User mode:   keep-id
  Workdir:     /workspace
  Shell:       bash

Security
  Privileged:  no
  Devices:     none
  Cap add:     none
  Cap drop:    ALL
  Options:     none

Namespaces
  PID:         -
  IPC:         -
  UTS:         -
  Cgroup:      -
  User:        -

Environment
  Variables:   NODE_ENV
  Env files:   /home/user/my-project/.env

Secrets
  npmrc (mount, /home/dev/.npmrc)

Resources
  CPUs:        2
  Memory:      4g
  Memory+swap: -
  PIDs:        1024

Mounts
  .deco:       protected
  .git:        protected
  /home/user/my-project -> /workspace (bind, read-write, relabel private)
  /home/user/my-project/.deco -> /workspace/.deco (bind, read-only, relabel none, protected)
  /home/user/my-project/.git -> /workspace/.git (bind, read-only, relabel none, protected)
  my-project-cache -> /home/dev/.cache (volume, read-write, relabel none)

Volumes
  my-project-cache (exists, owned)

Network
  Mode:        pasta
  DNS:         none

Ports
  127.0.0.1:3000 -> 3000/tcp

Hooks
  post_create
  post_start

Actions
  lint
  test
```

`State` is `running`, `stopped`, `paused`, or `unknown`, followed by Podman's
own state when it differs. `Owned` says whether the resource carries this
project's ownership labels, and `Compatible` whether the container matches the
configuration as `exec`, `shell`, and `start` require; it is evaluated only when
both resources exist and are owned, and each mismatch is listed. Unknown values
are `-`. Values are escaped as in `deco list`. The report is informational: any
command that later uses a resource verifies it again.

Use `--format json` (before or after the command) for a stable object:

```json
{
  "project": {
    "name": "my-project",
    "description": "Deco Debian development environment",
    "root": "/home/user/my-project",
    "config": "/home/user/my-project/.deco/config.toml"
  },
  "trust": {
    "state": "changed",
    "digest": "blake2b-256:<digest>",
    "trusted_at": "2026-11-12T08:29:10Z",
    "changed": [{ "path": "config.toml", "change": "modified" }]
  },
  "podman": { "available": true, "version": "5.7.0" },
  "image": {
    "name": "my-project-dev-image",
    "tag": "latest",
    "id": "<full image ID>",
    "exists": true,
    "created": "2026-11-11T09:14:02Z",
    "owned": true
  },
  "container": {
    "name": "my-project-dev-container",
    "id": "<full container ID>",
    "exists": true,
    "state": "stopped",
    "podman_state": "exited",
    "created": "2026-11-12T08:30:45Z",
    "owned": true,
    "compatible": false,
    "incompatibilities": ["Container init is disabled"]
  },
  "runtime": { "user_mode": "keep-id", "workdir": "/workspace", "shell": "bash" },
  "security": {
    "privileged": false,
    "devices": [],
    "cap_add": [],
    "cap_drop": ["ALL"],
    "security_options": []
  },
  "namespaces": {
    "pid": null,
    "ipc": null,
    "uts": null,
    "cgroup": null,
    "user": null
  },
  "environment": {
    "variables": ["NODE_ENV"],
    "env_files": ["/home/user/my-project/.env"]
  },
  "secrets": [
    { "name": "npmrc", "type": "mount", "target": "/home/dev/.npmrc" }
  ],
  "resources": { "cpus": 2, "memory": "4g", "memory_swap": null, "pids": 1024 },
  "protection": { "deco": "protected", "git": "protected" },
  "mounts": [
    {
      "source": "/home/user/my-project",
      "target": "/workspace",
      "type": "bind",
      "readonly": false,
      "relabel": "private",
      "protected": false
    },
    {
      "source": "/home/user/my-project/.deco",
      "target": "/workspace/.deco",
      "type": "bind",
      "readonly": true,
      "relabel": "none",
      "protected": true
    },
    {
      "source": "/home/user/my-project/.git",
      "target": "/workspace/.git",
      "type": "bind",
      "readonly": true,
      "relabel": "none",
      "protected": true
    },
    {
      "source": "my-project-cache",
      "target": "/home/dev/.cache",
      "type": "volume",
      "readonly": false,
      "relabel": "none",
      "protected": false
    }
  ],
  "volumes": [
    { "name": "my-project-cache", "exists": true, "owned": true }
  ],
  "network": { "mode": "pasta", "dns": [] },
  "dns": [],
  "ports": [
    { "host": 3000, "container": 3000, "protocol": "tcp", "bind": "127.0.0.1" }
  ],
  "hooks": ["post_create", "post_start"],
  "actions": ["lint", "test"]
}
```

Timestamps are UTC with second precision, so JSON output does not change
between runs. A missing resource has `exists: false` and `null` for its `id`,
`created`, and `owned`; `compatible` is `null` unless it was evaluated.
`trust.state` is `trusted`, `changed`, or `untrusted`; `trusted_at` is the
matching approval's time when trusted, the latest approval's when changed, and
`null` when untrusted; `changed` is empty unless the state is `changed`.

`info` exits 0 whenever it can report, including when resources are missing,
unowned, or incompatible. When Podman is unavailable it still prints the full
report, with `podman.available` false and every Podman-derived value `null`
(`-` in human output), reports the problem on stderr, and exits 3. With
`-p NAME` the project itself cannot be located without Podman, so that case
exits 3 without a report. Invalid configuration or usage returns 2 and any
other Podman failure 1, without a report. `info` never requires trust; when
the trust state cannot be determined, for example because `.deco/` contains a
FIFO, it prints the report with `trust` set to `null` (`-` in human output),
reports the problem on stderr, and exits 2, even if Podman is also
unavailable.

`hooks` names the configured hooks in execution order and `actions` the
configured action names, sorted. `security` holds the configured container
security options, the values Deco passes to `podman create`; an existing
container created with different values is reported as incompatible.
`namespaces` holds the configured [namespace modes](#container-namespaces) as
written, each `null` when unset.
`environment` lists the configured variable names, sorted, and the canonical
env file paths in configured order; values are never reported. Each `secrets`
entry holds a configured [secret](#container-secrets)'s `name`, `type` and
`target` (`null` when unset); its owner, mode and contents are never reported.
`resources` holds the configured [resource limits](#container-resources), each
`null` when unset: `cpus` and `pids` as numbers (`cpus` an integer when whole)
and the sizes as written.
`protection`
and the `protected` mounts are described under
[Workspace protection](#workspace-protection). `network` holds the configured
`mode` and `dns` servers, the values Deco passes to `podman create`; `mode` is
`null` when unset, so Podman's default applies, and the top-level `dns` repeats
`network.dns`. `ports` lists the published ports in configured order, with
defaults applied and `bind` as written. `mounts` lists the workspace mount,
its protection mounts, then each [additional mount](#additional-mounts) in
configured order, with a bind mount's canonical source, an image mount's
image, a named volume's name, or `-`. `volumes` lists each distinct configured
[named volume](#named-volumes), sorted by name, with `exists` and `owned`;
both are `null` when Podman is unavailable, and `owned` is `null` when the
volume does not exist. In human output each is shown as `exists, owned`,
`exists, not owned`, `missing`, or `-`.

### Planned configuration compatibility

All eight built-in templates can be initialized, validated, and previewed without
editing their files, and no setting is currently accepted but ignored. Every
[mount type](#additional-mounts), including
[named volumes](#named-volumes), is applied, and so are the
[container security options](#container-security-options), the
[container namespaces](#container-namespaces), the
[resource limits](#container-resources), the
[container environment](#container-environment), the
[container secrets](#container-secrets) and the
[network settings](#container-network).

Only documented v1 keys are tolerated. Unknown keys, nested typos, wrong types,
invalid TOML, and errors in implemented fields still fail.

When a later release documents a v1 setting before applying it, that setting
will be accepted, structurally checked and ignored: `deco validate` will list
its path under `Ignored planned settings (not applied yet):` on stdout and
succeed, `deco info` will end its human report with the same list, and other
commands will ignore it silently. Values are not printed, except in the
`deco trust` review, which shows them so that you can see what you are
approving. The v1 specification continues to describe the behaviour expected
from future releases.

Run the opt-in default-template workflow check with:

```sh
python3 test/template_podman.py _build/default/bin/deco.exe
```

This builds the unchanged Debian template (including image pulls and package
installation), exercises validate/assemble/exec/stop/remove in a temporary project,
and cleans up only its owned resources without pruning parent images.

Check every template, or only those named, with:

```sh
python3 test/templates_podman.py _build/default/bin/deco.exe [TEMPLATE ...]
```

Each template is generated, assembled and removed in its own temporary project.
The check verifies the applied security options (the capability bounding set,
devices, and nested Podman for the `podman` template), runs the template's
toolchain through `container.shell -c` as hooks and actions do, and requires
`deco info` to report the container compatible. It pulls every template's base
image, so the first run is slow.
