# deco run

Run a configured action in the development container.

## Usage

```text
deco run [--dry-run] [--project=NAME] [--project-dir=PATH] ACTION
```

`ACTION` is the name of an action under `[actions]` in `.deco/config.toml`;
`deco actions` lists them.

## Options

| Option | Description |
| --- | --- |
| `-d`, `--dry-run` | Print the start, hooks and action without running them. |
| `-p NAME`, `--project=NAME` | Select an assembled project by name; see [Selecting a project](../concepts.md#selecting-a-project). |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

## Behaviour

`run` runs the action's command as `<container.shell> -c <command>`, as the
configured user, in the configured working directory, with the same environment
as hooks. Because it goes through the shell, actions can use pipes, `&&` and
variables.

If the container is stopped, it is started first and `post_start` runs before
anything else; a failed hook stops there with the hook's exit status. A missing
container exits with code 4 and points to [`deco assemble`](assemble.md), and
an incompatible one exits with code 4 and points to [`deco refresh`](refresh.md).
The container is left running afterwards.

Stdin is passed through, and a terminal is allocated when both stdin and stdout
are terminals. `run` exits with the action's exit status; if it is killed by a
signal, it exits with 1. An unknown action name exits with code 2.

## Examples

```toml
[actions]
test = "cargo test"
lint = "cargo clippy --all-targets"
```

```sh
deco run test
deco run lint -p my-project
deco run --dry-run test
```

## See also

- [`deco actions`](actions.md)
- [Actions](../configuration.md#actions)
- [`deco run` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-run)
