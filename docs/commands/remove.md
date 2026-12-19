# deco remove

Remove the development container, its named volumes and its image.

## Usage

```text
deco remove [--keep-image] [--force] [--keep-volumes] [--no-hooks] [--dry-run] [--project=NAME] [--project-dir=PATH]
```

## Options

| Option | Description |
| --- | --- |
| `--keep-image` | Keep the image, without inspecting it. |
| `--force` | Stop and remove the other containers that use the image, then remove the image. Also removes the container and image left by this project at a previous location that no longer exists, even when the configuration isn't trusted. Can't be combined with `--keep-image`. |
| `--keep-volumes` | Keep the configured named volumes and their contents. |
| `--no-hooks` | Skip the `pre_stop` hook. The configuration then doesn't need to be trusted, unless named volumes would be removed. |
| `-d`, `--dry-run` | Print what would be removed, in order, without querying Podman. |
| `-p NAME`, `--project=NAME` | Select an assembled project by name; see [Selecting a project](../concepts.md#selecting-a-project). |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

## Behaviour

`remove` removes the project's resources in order:

1. If the container is running, run `pre_stop` and stop it.
2. Remove the container.
3. Remove the configured named volumes, unless `--keep-volumes` is given.
4. Remove the image, unless `--keep-image` is given.

It reports each resource as removed or already absent; missing resources
aren't an error. Only a container and image that carry this project's
[ownership labels](../concepts.md#managed-resources-and-ownership), and named
volumes created by Deco, are removed. Anything else with a configured name
exits with code 4. A named volume can be shared with other projects; `remove`
deletes it unless another existing container uses it, so use `--keep-volumes`
to keep a shared cache.

Removal is refused with exit code 4 when:

- a named volume is used by another container. This is checked before
  anything is removed, so nothing changes.
- the image is still used by other containers, which are listed. This is
  checked after the container and volumes have been removed, so only the image
  is left. Use `--force` to remove those containers too.

With `--force`, each container that still uses the image is stopped and
removed before the image, whoever created it. Deco prints a line naming each
one before it changes it, and says when a container isn't managed by Deco:

```text
Stopping and removing container 3f2a… (scratch), which uses the image and is not managed by Deco.
Removed container my-project-dev-container
Removed image my-project-dev-image:latest
```

Hooks from other projects never run. `--force` never removes a named volume
that another container uses; that is still refused. The flag itself is the
confirmation; Deco doesn't ask again. Because it changes resources other than
the project's own, `--force` requires trusted configuration even with
`--no-hooks`. Combining `--force` with `--keep-image` exits with code 2.

### Recovering a moved project

After the project directory is moved or renamed, its container and image
still carry the old path in their
[ownership labels](../concepts.md#managed-resources-and-ownership). `remove`
also removes those once you have run `deco trust` at the new location (or
with `--force`), but only when the old path no longer exists, so it never
takes resources from another copy of the project with the same name. Named
volumes carry no path, so `remove` deletes them as usual, data included,
unless you add `--keep-volumes`. To keep using
the project, run [`deco assemble`](assemble.md) instead: it replaces the old
container and image itself. Deco prints a
line for each moved resource before changing it:

```text
Removing container my-project-dev-container left by this project at /home/me/my-project, which no longer exists.
Removing image my-project-dev-image:latest left by this project at /home/me/my-project, which no longer exists.
Removed container my-project-dev-container
Volume removal skipped (--keep-volumes).
Removed image my-project-dev-image:latest
```

- A container left by the old copy is stopped without running any hook,
  because it was created from that copy's configuration.
- If the old path still exists, or can't be checked (for example because
  of a permission error), `remove` exits with code 4 before changing
  anything. Deco can't tell a deleted directory from one on a drive that isn't
  mounted, so mount it first if the old copy might be on one.

See [Moved projects](../troubleshooting.md#moved-projects) for the whole
workflow.

If `pre_stop` fails, nothing is removed and `remove` exits with the hook's
status. As with [`deco stop`](stop.md), `--no-hooks` lets `remove` run when
the configuration isn't trusted, with a warning, unless `--force` is also
given.

`remove` doesn't touch `.deco/` or the project's files, and doesn't remove
base images the project image was built from.

## Examples

```sh
deco remove
deco remove --keep-volumes   # keep caches and data for the next assemble
deco remove --force          # also remove other containers using the image,
                             # and what this project left at an old location
deco remove --dry-run
```

## See also

- [`deco remove` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-remove)
