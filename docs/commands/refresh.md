# deco refresh

Rebuild the image and recreate the development container.

## Usage

```text
deco refresh [--keep-image] [--volumes] [--dry-run] [--project=NAME] [--project-dir=PATH]
```

## Options

| Option | Description |
| --- | --- |
| `--keep-image` | Recreate only the container, from the existing image, instead of rebuilding it. |
| `--volumes` | Also remove the configured named volumes, so the new container starts with empty ones. Their contents are lost. |
| `-d`, `--dry-run` | Print the complete refresh without running it. |
| `-p NAME`, `--project=NAME` | Select an assembled project by name; see [Selecting a project](../concepts.md#selecting-a-project). |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

## Behaviour

Use `refresh` after changing the Containerfile, or when a command reports that
the container's settings differ from the configuration.

1. Validate the configuration and check that it is trusted.
2. Rebuild the image, unless `--keep-image` is given, in which case the image
   must already exist.
3. If the container is running, run `pre_stop` and stop it.
4. Remove the container.
5. With `--volumes`, remove the configured named volumes.
6. Create any missing named volumes, then create and start the new container.
7. Run `post_create`, then `post_start`.

The image is rebuilt before the old container is stopped, so it keeps running
during the build, and a failed build leaves it untouched. A failure after the
old container has been removed is reported as a partial operation; the old
container isn't restored, so fix the problem and run `refresh` or `assemble`
again.

An image older than `image.max_age` is rebuilt without cached layers and with the
newest base image, whatever `build.no_cache` and `build.pull` say, so that its
packages are updated; see [Image age](../configuration.md#image-age).

Without `--volumes`, named volumes and their contents are kept. With it, a
volume that another container uses is refused with exit code 4 before anything
changes.

If there is no container yet, `refresh` skips the stop and removal and creates
one.

After the project directory is moved, `refresh` replaces the container and
image left at the old location like its own, as long as that location no
longer exists, without running hooks in the old container. `--keep-image`
refuses an image left there, with exit code 4. See
[Moved projects](../troubleshooting.md#moved-projects).

## Examples

```sh
deco refresh                 # rebuild the image and recreate the container
deco refresh --keep-image    # recreate the container only
deco refresh --volumes -d    # preview a refresh that empties the volumes
```

## See also

- [Create-time settings](../concepts.md#create-time-settings)
- [`deco refresh` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-refresh)
