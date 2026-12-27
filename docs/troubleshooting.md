# Troubleshooting

Deco's [exit code](concepts.md#exit-codes) tells you what kind of problem
occurred, and its error message usually says what to do next.
[`deco info`](commands/info.md) shows the state of a project's configuration,
trust, image and container in one place.

## Podman is unavailable

```text
deco: Podman was not found on PATH.
```

Exit code 3 means Deco couldn't run Podman. Check that `podman --version`
works for your user. Deco always uses local Podman, never a remote
connection.

`init`, `validate`, `trust`, `actions` and `completion` work without Podman,
unless the project is selected with `-p` or `validate` has resource limits to
check; only project-name completion needs it. `deco info` still prints its
report, with the Podman-derived values unknown, and exits with code 3.

## Configuration is untrusted

```text
deco: configuration for /home/me/my-project has changed since it was trusted
  modified  config.toml
Run 'deco trust' to review and approve it.
```

Exit code 5 means `.deco/` doesn't match an approval: it changed, the project
is new to you, or the project moved. Review and approve it with
[`deco trust`](commands/trust.md).

To stop or remove the environment without approving a change, use
`deco stop --no-hooks` or `deco remove --no-hooks`. `deco remove --force`
still requires trust.

In CI, or anywhere without a terminal, approve with `deco trust --yes`.

## Resource conflicts

Exit code 4 means existing Podman resources don't fit the request. The message
names the resource and what's wrong with it.

**The resource belongs to something else.** Deco only changes images,
containers and volumes that carry the current project's
[ownership labels](concepts.md#managed-resources-and-ownership):

```text
deco: container my-project-dev-container belongs to Deco project "other-project"
  dev.deco.project: expected "my-project", found "other-project"
  dev.deco.project-root: expected "/home/me/my-project", found "/home/me/other-project"
  To keep it, set [container].name in .deco/config.toml to use a different name.
```

Choose a different `container.name`, `image.name` or volume name, or remove the
other resource with Podman if you no longer need it.

**The container doesn't exist.** `start`, `stop`, `exec`, `shell` and `run`
never create a container. Run [`deco assemble`](commands/assemble.md).

**A secret or mount image is missing.** Create the secret with
`podman secret create`, or pull or build the image, then run the command again.

**The image or a volume is still in use.** `remove` and `refresh --volumes`
list the containers using it. Remove those containers first, or, for the image,
run `deco remove --force`, which stops and removes them for you. `--force`
never removes a volume that another container uses.

## Moved projects

Ownership labels record the project's absolute path, so after moving or
renaming the project directory, its existing container and image look like
another project's. Named volumes carry no path and are unaffected. Commands
that use the container, such as `deco shell`, refuse with exit code 4:

```text
deco: container my-project-dev-container was left by this project at /home/me/my-project, which no longer exists.
  Run deco assemble to replace it, or deco stop --no-hooks to stop it.
```

`deco list` marks such projects' roots `(missing)`, and `deco info` shows
where the container and image were left. `deco -p NAME` can't find a project
whose recorded location no longer exists; run Deco from the new location
instead.

A container that was running when you moved the project keeps running. To
stop it, run `deco stop --no-hooks` from the new location. The moved project
isn't trusted there yet, and `--no-hooks` doesn't need trust; Deco runs no
hook in the old container either way. It stops it only if the old location no
longer exists.

From the project's new location:

1. Run `deco trust`. The approval belongs to the old location, so the moved
   project needs a new one. Deco mentions that the same configuration was
   approved at the old location, but it still asks.
2. Run `deco assemble`. It removes the container and image left at the old
   location, without running hooks in the old container, rebuilds the image
   (usually from the layer cache), and creates a new container that uses the
   existing named volumes. `post_create` runs again, as for any new container.
   See [After moving the project](commands/assemble.md#after-moving-the-project).

Anything installed by hand inside the old container is lost; named volumes
and the project's files are kept.

If the old copy still exists, for example because the project was copied
rather than moved, Deco commands refuse with exit code 4 and list the
container, image and named volumes the two copies share:

```text
deco: container my-project-dev-container and image my-project-dev-image:latest belong to the copy of this project at /home/me/my-project, which still exists or cannot be checked.
  To use both, set [project].name in .deco/config.toml (the default container and image names follow [project].name).
  Both copies would still share the named volume my-project-cache; change their [[mounts.volumes]] sources to separate them.
  Or, if that copy is no longer needed, run deco remove --keep-volumes in it, then run this command again.
```

If both copies are meant to exist, set the listed keys in this copy's
`.deco/config.toml`. Renaming the project doesn't separate named volumes:
sharing a cache is usually fine, but give a data volume, such as a database's,
a different source. If the old copy isn't needed, run
`deco remove --keep-volumes` in it, so this copy keeps its volumes, then
delete it. If the old copy is on a drive that isn't mounted, mount it first.

## Settings changed since the container was created

```text
Container settings differ from the configuration; run deco refresh
```

Many settings are fixed when the container is created. After changing one,
commands that use the container exit with code 4 until
[`deco refresh`](commands/refresh.md) recreates it. `deco info` lists each
difference under `Compatible`. See
[Create-time settings](concepts.md#create-time-settings).

Changes to the Containerfile aren't detected at all. If the container doesn't
have what you just added to the image, run `deco refresh`.

## Image built a long time ago

```text
deco: warning: image built 45 days ago; run 'deco refresh' to rebuild it
```

The image is older than `image.max_age`, 30 days by default. The command still
works. Rebuild the image, or change or turn off the limit; see
[Image age](configuration.md#image-age).

## SELinux and mounts

On SELinux hosts such as Fedora, the container can't read a bind mount that
hasn't been relabelled, and commands fail with `Permission denied` inside the
container. Set `relabel = "private"` on `[mounts.workspace]`, as the templates
do, or on the `[[mounts.volumes]]` entry, then run `deco refresh`.

Use `relabel = "shared"` for a directory that other containers also mount.
Don't relabel system directories or your home directory as a whole.

## Other problems

- **A hook failed.** Deco exits with the hook's status, and its output is on
  stderr. See [Lifecycle hooks](configuration.md#lifecycle-hooks) for what is
  left running.
- **A resource limit can't be applied** (exit code 2). Podman needs the
  matching cgroup controller; see [Resources](configuration.md#resources).
- **Ports below 1024 fail to start.** Rootless Podman can't listen on them by
  default; see [Networking](configuration.md#networking).
- **`pasta` isn't available.** Older Podman versions need `mode = "bridge"`;
  see [Networking](configuration.md#networking).
- **`git commit` fails in the container.** `.git` is read-only there; see
  [Workspace](configuration.md#workspace).
