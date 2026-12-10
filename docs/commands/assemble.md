# deco assemble

Build, create and start the development container.

## Usage

```text
deco assemble [--dry-run] [--project=NAME] [--project-dir=PATH]
```

## Options

| Option | Description |
| --- | --- |
| `-d`, `--dry-run` | Print the steps and the Podman build and create commands without running them. |
| `-p NAME`, `--project=NAME` | Select an assembled project by name; see [Selecting a project](../concepts.md#selecting-a-project). |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

## Behaviour

`assemble` brings the project's environment up, doing only what is missing:

1. Validate the configuration and check that it is [trusted](../trust-and-security.md).
2. Build the image if it doesn't exist.
3. If the container doesn't exist, create any missing named volumes, then
   create the container.
4. Start the container if it is stopped.
5. Run the [lifecycle hooks](../configuration.md#lifecycle-hooks):
   `post_create` then `post_start` for a new container, only `post_start` for
   a container that was stopped, and none when it was already running.

Existing images and containers are reused as they are. `assemble` never
rebuilds an image or replaces a container, even when the Containerfile has
changed; use [`deco refresh`](refresh.md) for that. An existing container
whose settings no longer match the configuration is refused with exit code 4;
see [Create-time settings](../concepts.md#create-time-settings).

Before building or creating anything, `assemble` also checks host state that
`validate` doesn't: that the configured Podman secrets and mount images exist,
that named volumes aren't owned by something else, and that Podman can apply
any resource limits. If any of these checks fails, `assemble` exits without
changing anything.

When both stdin and stdout are terminals, the build shows a compact progress
view; press `t` to show the full log. Redirected output, `NO_COLOR` and
`TERM=dumb` stream the full log instead.

A failed step leaves any resources it already created in place. Inspect them
with Podman, or remove them with [`deco remove`](remove.md), before trying
again.

## Examples

```sh
deco assemble
deco assemble --dry-run
```

## See also

- [`deco refresh`](refresh.md)
- [`deco assemble` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-assemble)
