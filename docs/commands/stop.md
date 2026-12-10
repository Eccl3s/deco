# deco stop

Stop the development container.

## Usage

```text
deco stop [--no-hooks] [--dry-run] [--project=NAME] [--project-dir=PATH]
```

## Options

| Option | Description |
| --- | --- |
| `--no-hooks` | Skip the `pre_stop` hook. The configuration then doesn't need to be trusted. |
| `-d`, `--dry-run` | Print the hook and the stop that would run. |
| `-p NAME`, `--project=NAME` | Select an assembled project by name; see [Selecting a project](../concepts.md#selecting-a-project). |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

## Behaviour

For a running container, `stop` runs `pre_stop` and then stops it, printing
`Stopped <name>`. If the container is already stopped, it prints
`Already stopped: <name>` and runs no hook. A missing container, or one this
project doesn't own, exits with code 4.

If `pre_stop` fails, the container is left running and `stop` exits with the
hook's status.

`stop` needs the configuration to be trusted because it runs `pre_stop`. With
`--no-hooks` it runs nothing from the configuration, so it stops the container
even when the configuration isn't trusted, and prints a warning.

`stop` doesn't remove anything; the container can be started again with
`deco start`.

## Examples

```sh
deco stop
deco stop --no-hooks   # after pulling an unreviewed .deco/ change
```

## See also

- [`deco start`](start.md)
- [`deco remove`](remove.md)
- [`deco stop` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-stop)
