# Trust and security

## Why trust is required

A project's `.deco/` decides what Deco does on your machine. It can request
privileged mode, host devices, extra capabilities, host namespaces and
networking, and writable mounts of host paths such as `~/.ssh`. Its
Containerfile runs during builds, and its hooks run without asking. Using an
unreviewed `.deco/` is like running unreviewed code on your host.

So Deco only builds, starts, stops, removes or runs anything for a
configuration you have approved. This covers `.deco/` contents that arrive by
cloning a repository, pulling changes, switching branches or extracting an
archive.

An approval belongs to you and to one project directory, and covers the exact
contents of `.deco/`. Any change, and moving or renaming the project, needs a
new approval. Nothing in the project or the environment can grant trust.

## Reviewing a configuration

Run [`deco trust`](commands/trust.md) to see the review and approve it:

```text
$ deco trust
Project
  Name:           my-project
  Root:           /home/me/my-project
  Trust state:    changed
…
Trust this configuration? [y/N] y
Trusted /home/me/my-project
```

The review lists the hooks and actions in full and every security-relevant
setting. It flags the ones that weaken isolation (see
[below](#security-relevant-settings)) and lists the files that changed since
your last approval. Environment variable values and the contents of env files
and secrets are never shown.

[`deco init`](commands/init.md) approves the configuration it writes, so a new
project can be used straight away.

A project is in one of three states, which `deco trust --show` and
[`deco info`](commands/info.md) report:

| State | Meaning |
| --- | --- |
| `trusted` | `.deco/` matches an approval. |
| `changed` | There are approvals, but `.deco/` matches none of them. The changed files are listed. |
| `untrusted` | There's no approval for this project directory. |

Deco keeps the last 16 approvals for each project, so switching back to a
branch whose `.deco/` you already approved doesn't need a new approval.

Approvals belong to a project directory, so a moved project is `untrusted`
at its new location. If the same configuration was approved at a directory
that no longer exists, the error, the `deco trust` review and `deco info`
show it as `Prior approval`, but you still have to approve it again.

### What an approval covers

An approval covers every file, directory and symlink under `.deco/`, and the
configuration file or Containerfile if a symlink or `build.containerfile`
places them outside it. File modes and timestamps aren't included.

It doesn't cover env file contents, files in the build context outside
`.deco/`, mounted files, or the rest of the workspace. Special files in
`.deco/`, such as a FIFO, are an error (exit code 2).

Approvals are stored in `$XDG_STATE_HOME/deco/trust` (by default
`~/.local/state/deco/trust`), one file per project directory.
`deco trust --revoke` removes a project's approvals.

## Commands that require trust

| Requires trust | Doesn't require trust |
| --- | --- |
| `assemble`, `refresh`, `start`, `stop`, `remove`, `exec`, `shell`, `run` | `init`, `validate`, `trust`, `info`, `list`, `actions`, `completion`, and any `--dry-run` |

When the configuration isn't trusted, these commands exit with code 5 before
doing anything, and say why:

```text
deco: configuration for /home/me/my-project has changed since it was trusted
  modified  config.toml
Run 'deco trust' to review and approve it.
```

They never ask for approval themselves. Dry runs still work, with a note that
the configuration isn't trusted.

`stop` and `remove` need trust because they run the `pre_stop` hook. With
`--no-hooks` they run nothing from the configuration, so you can always stop or
remove an environment after pulling a change you don't want to approve. They
print a warning when the configuration isn't trusted. `remove --force` is the
exception: it stops and removes containers that may not belong to the project,
and resources left by a moved copy of it, so it requires trust even with
`--no-hooks`. Removing named volumes also requires trust, because any
project's volume can be named in `.deco/config.toml`: without trust, use
`deco remove --no-hooks --keep-volumes`. After a move, `remove` doesn't
accept what the old location left until you run `deco trust` at the new one.

In scripts and CI, approve explicitly with `deco trust --yes`; without a
terminal, `deco trust` refuses to ask.

## Security-relevant settings

The review flags these settings, because they give the container access to the
host or to other machines:

| Setting | Flagged when |
| --- | --- |
| `build.context` | It is outside `.deco/`. |
| `container.privileged` | It is `true`. |
| `container.devices`, `container.cap_add`, `container.security_options` | Any are set. |
| `container.namespaces` | A mode is `host`, `container:<id>` or `ns:<path>`. |
| `container.env_files` | A file is outside the project. |
| `network.mode` | It is `host`. |
| `network.ports` | A port is bound to a non-loopback address, such as `0.0.0.0`. |
| `mounts.workspace.source` | It is outside the project. |
| `mounts.workspace.protect_git` | It is `false`, leaving `.git` writable, or `.git` is a file Deco can't protect, as in a linked worktree. |
| `[[mounts.volumes]]` | A bind mount's source is outside the project; the flag also notes when it is read-write. |

Dropped capabilities, resource limits, other namespace modes and named volumes
are listed without a flag. See [Configuration](configuration.md) for each
setting.

## Workspace protection

Trust stops Deco from acting on a `.deco/` you haven't approved. Workspace
protection stops code in the container from changing it in the first place:

- `.deco/` is always mounted read-only in the container.
- The project's `.git` directory is mounted read-only, unless
  `mounts.workspace.protect_git = false`. This stops the container from
  planting Git hooks, or settings such as `core.hooksPath` and
  `core.fsmonitor`, that Git would run on the host.

See [Workspace](configuration.md#workspace) for how this affects Git inside
the container.

## What trust doesn't protect against

Neither trust nor workspace protection is a sandbox. They don't protect
against:

- Project code that approved hooks and actions run. For example, an approved
  `post_create = "npm install"` runs scripts from `package.json`, which is
  outside `.deco/`.
- Changes to env files, build-context files outside `.deco/`, or the
  workspace.
- The rest of the workspace, which stays writable from the container. Files
  the host later runs or reads, such as a `Makefile`, `package.json` scripts,
  a direnv `.envrc`, editor settings or a `.husky` hooks directory, can still
  be changed there.
- A Git directory Deco doesn't protect, such as one named by a `.git` file in a
  linked worktree, or nested repositories in the workspace.
- Anything outside the workspace that the configuration mounts writable.
- Someone who can write to your trust store, or to the project while Deco runs.

Review changes made in the container before building, running or committing
them on the host.

See the [trust specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-trust.md)
for the full design.
