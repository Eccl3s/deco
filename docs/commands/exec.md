# deco exec

Execute a command in the development container.

## Usage

```text
deco exec [--dry-run] [--project=NAME] [--project-dir=PATH] -- COMMAND [ARG]…
```

The `--` separator is required. Options for `deco` go before it; everything
after it is the command.

## Options

| Option | Description |
| --- | --- |
| `-d`, `--dry-run` | Print the Podman command without running it. |
| `-p NAME`, `--project=NAME` | Select an assembled project by name; see [Selecting a project](../concepts.md#selecting-a-project). |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

## Behaviour

`exec` runs `COMMAND` in the container as the configured user, in the
configured working directory. The arguments are passed as they are, without a
shell, so pipes, globs and variables aren't expanded. Use
`deco exec -- sh -c '…'` or an [action](run.md) when you need a shell.

If the container is stopped, it is started first and `post_start` runs before
anything else; a failed hook stops there with the hook's exit status. A missing
container exits with code 4 and points to [`deco assemble`](assemble.md), and
an incompatible one exits with code 4 and points to [`deco refresh`](refresh.md).
The container is left running afterwards.

Stdin is passed through, and a terminal is allocated when both stdin and stdout
are terminals. `exec` exits with the command's exit status; if the command is
killed by a signal, it exits with 1.

## Examples

```sh
deco exec -- cargo test
deco exec -- sh -c 'echo $HOME'
deco exec -p my-project -- make
```

## See also

- [`deco run`](run.md)
- [`deco shell`](shell.md)
- [`deco exec` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-exec)
