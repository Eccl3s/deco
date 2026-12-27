# Configuration

A Deco environment is defined by two files:

- `.deco/config.toml` describes the image, the container and how Deco runs
  things in it. This page covers its tables.
- `.deco/build/Containerfile` defines the image; see
  [Containerfile](#containerfile).

The file is [TOML 1.1](https://toml.io/en/v1.1.0), so inline tables may span
several lines and end with a trailing comma.

Run [`deco validate`](commands/validate.md) after editing either file. Each
error names the setting it concerns, such as `container.resources.memory`.
Unknown tables and keys are errors. After changing `.deco/`, approve it again
with [`deco trust`](commands/trust.md).

Many settings are fixed when the container is created. Changing one makes the
existing container incompatible until [`deco refresh`](commands/refresh.md)
recreates it; see [Create-time settings](concepts.md#create-time-settings).
They are marked *create-time* below.

The [configuration specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-config.md)
defines every key and validation rule in full.

## Project

```toml
[project]
name = "my-project"
description = "Development environment for my project"
```

| Key | Default | Description |
| --- | --- | --- |
| `name` | required | The project's identifier, used to name its resources and to select it with `-p`. |
| `description` | none | Shown by `deco info`. |

`name` is 1–128 ASCII letters, digits, `.`, `_` or `-`, starting with a letter
or digit.

## Image and build

```toml
[image]
name = "my-project-dev-image"
tag = "latest"
max_age = "30d"

[build]
context = ".deco/build"
containerfile = "Containerfile"
target = "dev"
pull = true
no_cache = false

[build.args]
NODE_VERSION = "22"
```

| Key | Default | Description |
| --- | --- | --- |
| `image.name` | `<project.name>-dev-image` | The local image name, without a tag. |
| `image.tag` | `latest` | The local image tag. |
| `image.max_age` | `30d` | How old the image may get before Deco warns: a number of hours (`12h`), days (`30d`) or weeks (`2w`), or `off`. |
| `build.context` | `.deco/build` | The directory sent to the build. Relative paths resolve from the project root. |
| `build.containerfile` | `Containerfile` | The Containerfile, relative to the build context. |
| `build.target` | none | A stage of a multi-stage build. |
| `build.pull` | `false` | Pull newer versions of base images when building. |
| `build.no_cache` | `false` | Don't reuse cached build layers. |
| `build.args` | none | Build arguments, passed as strings without expansion. |

Only files inside the build context are available to `COPY` and `ADD`. The
project itself is mounted into the running container instead; see
[Workspace](#workspace).

`USER_NAME`, `USER_UID` and `USER_GID` are reserved: Deco sets them from
[`[user]`](#user). Don't put secrets in build arguments, because they can be
kept in the image's history.

Deco doesn't notice changes to the Containerfile or build context. Run
`deco refresh` to rebuild.

### Image age

An image that is never rebuilt misses package and security updates. When it was
last built longer ago than `image.max_age`, `assemble`, `start` and `shell` warn
on stderr and carry on:

```text
deco: warning: image built 45 days ago; run 'deco refresh' to rebuild it
```

`deco refresh` then rebuilds the image without cached layers and with the newest
base image, even if `build.no_cache` and `build.pull` are `false`, so its
packages are updated. That takes longer than a cached rebuild and needs network
access.

The age counts from the last build, not from the last package update. A rebuild
before the limit follows `build.no_cache` and `build.pull`, so by default it can
reuse cached layers and make the image new again without updating the packages in
them. Set both to `true` to update everything on each rebuild.

Images built by a version of Deco that didn't record the build time have no
known age, so there is no warning until they are rebuilt. Changing `max_age`
doesn't need a refresh, but like any change under `.deco/` it needs
`deco trust`.

## User

```toml
[user]
name = "dev"
mode = "keep-id"
```

`[user]` chooses who hooks, actions, `deco exec` and `deco shell` run as.

| Key | Default | Description |
| --- | --- | --- |
| `mode` | `image` | `keep-id`, `root` or `image`. |
| `name` | none | The account name. Required with `keep-id`; not allowed otherwise. |
| `uid` | `"host"` | `keep-id` only: the UID, or `"host"` for your own. |
| `gid` | `"host"` | `keep-id` only: the GID, or `"host"` for your own. |

- **`keep-id`** (used by the templates) maps your host user to the account
  `name` in the container, so files created in the workspace belong to you on
  the host. Deco passes `USER_NAME`, `USER_UID` and `USER_GID` as build
  arguments so the Containerfile can create the account, and creates the
  container with Podman's `--userns=keep-id`.
- **`root`** runs as UID and GID 0 in the container, whatever user the image
  sets. Deco creates the container with `--user 0:0` and passes no user build
  arguments. By default, with rootless Podman, container root is your own user
  on the host, so files it creates in the workspace still belong to you.
  Most templates set `cap_drop = ["ALL"]`, which leaves root without
  capabilities: `chown` fails, and `apt-get update` fails with
  `Failed to setgroups … Operation not permitted`. Remove `cap_drop`, or add
  back the capabilities you need with `cap_add`.
- **`image`** runs as whatever user the image sets, which is root if it sets
  none. It is the default when `[user]` is omitted.

The user mode and IDs are *create-time*.

## Container

```toml
[container]
name = "my-project-dev-container"
workdir = "/workspace"
shell = "bash"
cap_drop = ["ALL"]
```

| Key | Default | Description |
| --- | --- | --- |
| `name` | `<project.name>-dev-container` | The container name. |
| `workdir` | the workspace target, or the image's | Where hooks, actions, `exec` and `shell` run. An absolute path. |
| `shell` | `sh` | The shell for `deco shell`, and that runs hooks and actions as `<shell> -c <command>`. |

The shell isn't a login shell, so `/etc/profile` and `~/.profile` aren't read.
Source them in a command that needs them, for example
`. ~/.profile && make test`.

### Security options

```toml
[container]
privileged = false
devices = ["/dev/fuse"]
cap_add = ["NET_ADMIN"]
cap_drop = ["ALL"]
security_options = ["no-new-privileges"]
```

| Key | Podman flag |
| --- | --- |
| `privileged` | `--privileged` when `true` |
| `devices` | `--device`, each `HOST_PATH[:CONTAINER_PATH[:PERMISSIONS]]` |
| `cap_add` | `--cap-add` |
| `cap_drop` | `--cap-drop` |
| `security_options` | `--security-opt` |

These are *create-time*, and the [trust review](trust-and-security.md) flags
everything except dropped capabilities.

Most templates set `cap_drop = ["ALL"]`. Their user isn't root, so this mainly
stops setuid programs such as `sudo` from gaining capabilities.

Some images carry an `io.containers.capabilities` label that limits which
capabilities can be added. `assemble` and `refresh` refuse, with exit code 4,
a `cap_add` entry the label excludes, because Podman would otherwise ignore it
or fail to start the container.

### Namespaces

```toml
[container.namespaces]
pid = "host"
```

| Key | Podman flag |
| --- | --- |
| `pid` | `--pid` |
| `ipc` | `--ipc` |
| `uts` | `--uts` |
| `cgroup` | `--cgroupns` |
| `user` | `--userns` |

Each mode is passed to Podman as written, and an unset key keeps Podman's
default. `user` can't be set with `keep-id`, which sets the user namespace
itself. `host`, `container:<id>` and `ns:<path>` join a namespace outside the
container and are flagged in the trust review.

With any `pid` mode other than `private`, the container is created without
Podman's init process, which can't run in a shared PID namespace.

Namespaces are *create-time*.

### Resources

```toml
[container.resources]
cpus = 2.5
memory = "4g"
memory_swap = "6g"
pids = 1024
```

| Key | Podman flag | Description |
| --- | --- | --- |
| `cpus` | `--cpus` | A number greater than 0; may be fractional. |
| `memory` | `--memory` | A size such as `512m` or `4g` (`b`, `k`, `m`, `g`, or bytes with no suffix). |
| `memory_swap` | `--memory-swap` | Memory plus swap. Requires `memory`, at least as large; `"-1"` for unlimited swap. |
| `pids` | `--pids-limit` | A positive integer. |

Unset keys apply no limit. Limits are *create-time*, and sizes are compared as
written, so changing `"4g"` to `"4096m"` also needs a refresh.

Podman can only apply a limit through its cgroup controller, and rootless
Podman only on cgroups v2 with the controller delegated to your user.
`validate`, `assemble` and `refresh` check this with Podman and exit with
code 2 if a limit can't be applied, rather than silently dropping it:

```text
deco: container.resources.cpus requires the cpu cgroup controller, which Podman cannot use on this host
```

Many systemd hosts delegate only `memory` and `pids` to users. To delegate
`cpu` as well, create `/etc/systemd/system/user@.service.d/delegate.conf`:

```ini
[Service]
Delegate=cpu cpuset io memory pids
```

Then log in again. `podman info` lists the delegated controllers under
`cgroupControllers`.

## Environment and secrets

### Environment variables

```toml
[container]
env_files = [".env"]

[container.environment]
NODE_ENV = "development"
```

`[container.environment]` sets variables in the container, and `env_files`
passes host env files, which Podman reads when it creates the container. Values
are used literally, so `"$HOME"` is the five characters `$HOME`. Env file paths
resolve from the project root, `~` expands to your home directory, and the
files must exist. A variable set in both takes the `[container.environment]`
value.

Deco never prints the values: previews show `NAME=<hidden>`, and `deco info`
and the trust review show only names and file paths.

The environment is *create-time*. Editing an env file's contents doesn't make
the container incompatible, but the container keeps the old values until
`deco refresh` recreates it.

Values in `config.toml` are covered by trust; the contents of env files outside
`.deco/` aren't.

### Secrets

```toml
[[container.secrets]]
name = "npmrc"
target = "/home/dev/.npmrc"
uid = 1000
gid = 1000
mode = "0400"

[[container.secrets]]
name = "github-token"
type = "env"
target = "GITHUB_TOKEN"
```

`[[container.secrets]]` attaches existing Podman secrets to the container.
Create them with `podman secret create`; Deco never creates, reads or prints
their contents.

| Key | Default | Description |
| --- | --- | --- |
| `name` | required | The Podman secret's name. |
| `type` | `mount` | `mount` for a file, or `env` for an environment variable. |
| `target` | see below | The file path, or the variable name. |
| `uid`, `gid`, `mode` | Podman's | `mount` only: the file's owner and octal mode. Podman's default is root and `0444`. |

A `mount` secret appears at `/run/secrets/<name>` by default, at `target` if it
is absolute, or at `/run/secrets/<target>` if it is relative. An `env` secret
is exposed as the variable `target`, or as `name` if `target` is omitted, in
which case `name` must be a valid variable name.

`assemble` and `refresh` check that every secret exists before building or
creating anything, and exit with code 4 if one is missing:

```text
deco: Secret npmrc does not exist; create it with podman secret create
```

Secrets are *create-time*, but only the entries are compared, not their values.
After replacing a secret's value with `podman secret create --replace`, a
`mount` secret keeps the old value until `deco refresh`, while, with current
Podman, an `env` secret gets the new value in each new `exec`, `shell` or `run`.

## Networking

```toml
[network]
mode = "pasta"
dns = ["192.0.2.53"]

[[network.ports]]
host = 3000
container = 3000
```

| Key | Default | Description |
| --- | --- | --- |
| `mode` | Podman's default | `bridge`, `host` or `pasta`. |
| `dns` | none | DNS servers, as IPv4 or IPv6 addresses. |
| `ports` | none | Ports to publish; see below. |

Each `[[network.ports]]` entry publishes one port:

| Key | Default | Description |
| --- | --- | --- |
| `host` | required | The host port, 1–65535. |
| `container` | required | The container port, 1–65535. |
| `protocol` | `tcp` | `tcp` or `udp`. |
| `bind` | `127.0.0.1` | The host address to listen on. |

Ports bind to `127.0.0.1` by default, so they are only reachable from your
machine. The trust review flags any port bound to a non-loopback address such
as `0.0.0.0`, and flags `mode = "host"`, which shares the host's network and
can't be combined with `ports`.

All templates use `pasta`, which needs Podman 4.4 or later with passt
installed. On older hosts, such as Ubuntu 22.04, set `mode = "bridge"` or
remove the key. When `mode` is unset, Podman's own default applies, and
`deco info` shows it as `Podman default`.

Rootless Podman can't listen on host ports below 1024 by default. Starting the
container then fails with an error such as
`Listen failed for HOST TCP port 127.0.0.1/80: Permission denied`; choose a
higher `host` port and run `deco refresh`. The templates' non-root user can't
listen below 1024 inside the container either.

The network settings are *create-time*.

## Workspace

```toml
[mounts.workspace]
source = "."
target = "/workspace"
relabel = "private"
protect_git = true
```

| Key | Default | Description |
| --- | --- | --- |
| `source` | `.` | The host directory to mount, relative to the project root. |
| `target` | required | Where it appears in the container. |
| `relabel` | `none` | SELinux relabelling: `private`, `shared` or `none`. |
| `protect_git` | `true` | Mount the project's `.git` read-only. |

The workspace is mounted read-write, except that `.deco/` is always read-only
and `.git` is read-only unless `protect_git = false`. This stops code in the
container from changing the configuration you approved, or planting Git hooks
and settings that Git would run on the host.

With `.git` read-only, `git status`, `git log` and `git diff` work in the
container, but `git add`, `git commit`, `git fetch` and other commands that
write to the repository don't. Run them on the host, or set
`protect_git = false`.

When `.git` is a file, as in a linked worktree or a submodule, Deco can't
protect it. `assemble` and `refresh` warn each time they create the container,
and `deco info` reports it as `unprotected`. To protect the real Git directory
when it lies inside the workspace, add a read-only bind mount for it under
[`[[mounts.volumes]]`](#mounts-and-volumes).

On SELinux hosts, `relabel = "private"` (used by the templates) lets the
container read and write the workspace. Without SELinux it has no effect.

This protection isn't a sandbox: the rest of the workspace is writable, and
files there that the host later runs, such as a `Makefile` or `package.json`
scripts, can still be changed from the container. See
[Trust and security](trust-and-security.md#what-trust-doesnt-protect-against).

The workspace and its protection mounts are *create-time*.

## Mounts and volumes

```toml
[[mounts.volumes]]
source = "~/.ssh"
target = "/home/dev/.ssh"
readonly = true

[[mounts.volumes]]
type = "volume"
source = "my-project-cache"
target = "/home/dev/.cache"

[[mounts.volumes]]
type = "tmpfs"
target = "/tmp/build"
size = 268435456
mode = "1777"
chown = true

[[mounts.volumes]]
type = "image"
source = "docker.io/library/alpine:3.23"
target = "/opt/alpine"
```

Each `[[mounts.volumes]]` entry adds one mount. Targets must be absolute and
unique, and can't be at or under a protected workspace path such as
`/workspace/.git`.

| `type` | Required | Optional |
| --- | --- | --- |
| `bind` (default) | `source`, `target` | `readonly`, `relabel` |
| `volume` | `source`, `target` | `readonly` |
| `tmpfs` | `target` | `readonly`, `size` (bytes), `mode`, `chown` |
| `image` | `source`, `target` | `readonly` (default `true`), `subpath` |
| `devpts` | `target` | `uid`, `gid`, `mode`, `max` |

- **bind** mounts a host file or directory, which must exist. `~` expands to
  your home directory and relative paths resolve from the project root. Writes
  through a writable bind mount reach the host, and the trust review flags bind
  mounts from outside the project.
- **volume** mounts a Podman named volume, whose contents survive
  `deco refresh`; see below.
- **tmpfs** is an in-memory filesystem, owned by root unless `chown = true`.
- **image** mounts the contents of a local image. Deco never pulls it, and
  `assemble` and `refresh` exit with code 4 if it is missing.
- **devpts** mounts a pseudo-terminal filesystem.

Mounts are *create-time*.

### Named volumes

A volume's `source` is its name: letters, digits, `_`, `.` and `-`, starting
with a letter or digit. Deco creates missing volumes with the
`dev.deco.managed` [label](concepts.md#managed-resources-and-ownership) and
refuses, with exit code 4, to use one that exists without it. A volume
belongs to no project, so several projects can share one, such as a package
cache, and a moved project keeps its volumes.

```toml
[[mounts.volumes]]
type = "volume"
source = "uv-cache"          # the same name in each project shares it
target = "/home/dev/.cache/uv"
```

| Command | Named volumes |
| --- | --- |
| `deco assemble` | Creates missing ones; reuses existing ones. |
| `deco refresh` | Keeps them and their contents. |
| `deco refresh --volumes` | Removes them, then recreates them empty. |
| `deco remove` | Removes them, even if another project also configures them. |
| `deco remove --keep-volumes` | Keeps them and their contents. |

A volume that another container also uses isn't removed: `remove` and
`refresh --volumes` exit with code 4, naming the container, before changing
anything. Removing named volumes requires
[trusted](trust-and-security.md) configuration, even with `--no-hooks`.

## Lifecycle hooks

```toml
[hooks]
post_create = "npm install"
post_start = "echo Ready"
pre_enter = "echo Entering dev shell"
pre_stop = "echo Stopping"
```

Hooks are commands Deco runs in the container at fixed points. Each runs as
`<container.shell> -c <command>`, as the configured user, in the working
directory, without a terminal or stdin. Its output goes to stderr.

| Hook | When |
| --- | --- |
| `post_create` | After a new container's first start, before `post_start`. |
| `post_start` | After every start Deco performs, including when `exec`, `shell` or `run` start a stopped container. |
| `pre_enter` | Before every `deco shell` session. |
| `pre_stop` | Before `stop`, `remove` or `refresh` stop a running container. |

No hook runs for a container that is already running, and `pre_stop` doesn't
run for one that is already stopped. `stop --no-hooks` and `remove --no-hooks`
skip `pre_stop`.

If a hook fails, the command stops there and exits with the hook's status:

- After a failed `post_create` or `post_start`, the container keeps running.
- A failed `pre_enter` prevents the shell.
- A failed `pre_stop` leaves the container running and nothing is stopped or
  removed.

If the running container can no longer run `pre_stop` as configured, for
example after changing `[user]` or `container.shell` but before
`deco refresh`, Deco skips it with a warning and stops the container anyway.

Hooks aren't create-time settings: changes take effect the next time they run.

## Actions

```toml
[actions]
test = "cargo test"
lint = "cargo clippy --all-targets"
```

Actions are named commands that [`deco run`](commands/run.md) runs in the
container, in the same way as hooks, but with stdin and a terminal when
available. [`deco actions`](commands/actions.md) lists them.

Names start with a letter, followed by letters, digits, `_` or `-`, and are
case-sensitive. Commands must not be empty.

## Containerfile

`.deco/build/Containerfile` uses Dockerfile syntax. The image must:

- create the account named by `user.name` when using `keep-id`, from the
  `USER_NAME`, `USER_UID` and `USER_GID` build arguments
- contain the configured `container.shell`
- keep running when started, usually with `CMD ["sleep", "infinity"]`, so
  Deco can run commands in it

For example, the Debian template's Containerfile, shortened:

```dockerfile
ARG DEBIAN_RELEASE=stable
FROM debian:${DEBIAN_RELEASE}

ARG DEBIAN_FRONTEND=noninteractive
ARG ADDITIONAL_PACKAGES=""
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        ${ADDITIONAL_PACKAGES} \
    && rm -rf /var/lib/apt/lists/*

ARG USER_NAME=dev
ARG USER_UID=1000
ARG USER_GID=1000
RUN set -eux; \
    groupadd --gid "${USER_GID}" "${USER_NAME}"; \
    useradd --uid "${USER_UID}" --gid "${USER_GID}" --create-home --shell /bin/bash "${USER_NAME}"
ENV HOME=/home/${USER_NAME}

ENV LANG=C.UTF-8
WORKDIR /workspace
USER ${USER_NAME}
CMD ["sleep", "infinity"]
```

## Complete example

The configuration `deco init` writes from the Debian template, for a project
in `my-project/`:

```toml
[project]
name = "my-project"
description = "Deco Debian development environment"

[image]
name = "my-project-dev-image"

[build]
context = ".deco/build"
containerfile = "Containerfile"
pull = true
no_cache = false

[build.args]
DEBIAN_RELEASE = "stable"
ADDITIONAL_PACKAGES = ""

[user]
name = "dev"
mode = "keep-id"

[container]
name = "my-project-dev-container"
workdir = "/workspace"
shell = "bash"
cap_drop = ["ALL"]

[network]
mode = "pasta"

[mounts.workspace]
source = "."
target = "/workspace"
relabel = "private"
```

The generated file also contains commented-out examples for environment
variables, secrets, ports and actions.
