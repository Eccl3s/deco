# deco start

Start the existing development container.

## Usage

```text
deco start [--dry-run] [--project=NAME] [--project-dir=PATH]
```

## Options

| Option | Description |
| --- | --- |
| `-d`, `--dry-run` | Print whether the container would be started and the hook that would run. |
| `-p NAME`, `--project=NAME` | Select an assembled project by name; see [Selecting a project](../concepts.md#selecting-a-project). |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

## Behaviour

`start` starts a stopped container and then runs its `post_start` hook. It
prints `Started <name>`, or `Already running: <name>` when the container was
already running, in which case no hook runs.

`start` never builds or creates anything. A missing image or container exits
with code 4 and points to [`deco assemble`](assemble.md).

Before starting, it checks that the image and container belong to this project
and that the container still matches the configuration. An incompatible
container, or one in an unsupported state such as `paused`, exits with code 4;
use [`deco refresh`](refresh.md) to recreate it.

If the image is older than `image.max_age`, `start` warns on stderr; see
[Image age](../configuration.md#image-age).

If `post_start` fails, the container is left running and `start` exits with
the hook's status.

You rarely need `start` on its own: `exec`, `shell` and `run` start a
stopped container automatically.

## Examples

```sh
deco start
deco start -p my-project
```

## See also

- [`deco stop`](stop.md)
- [`deco start` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-start)
