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

After the project directory is moved, `stop` still stops the container left
at the old location, as long as that location no longer exists. It runs no
hook in it, because that container was created from the old copy's
configuration. The moved project isn't trusted at its new location until you
run `deco trust`, so use `deco stop --no-hooks` before then:

```text
Stopped my-project-dev-container, left by this project at /home/me/my-project, which no longer exists; no hooks were run.
```

If the old location still exists, `stop` exits with code 4 and changes
nothing. See [Moved projects](../troubleshooting.md#moved-projects).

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
deco stop --no-hooks   # after pulling an unreviewed .deco/ change,
                       # or after moving the project
```

## See also

- [`deco start`](start.md)
- [`deco remove`](remove.md)
- [`deco stop` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-stop)
