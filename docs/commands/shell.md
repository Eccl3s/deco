# deco shell

Open an interactive shell in the development container.

## Usage

```text
deco shell [--dry-run] [--project=NAME] [--project-dir=PATH]
```

## Options

| Option | Description |
| --- | --- |
| `-d`, `--dry-run` | Print the hooks and the Podman command without running them. |
| `-p NAME`, `--project=NAME` | Select an assembled project by name; see [Selecting a project](../concepts.md#selecting-a-project). |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

## Behaviour

`shell` starts the shell set by `container.shell`, as the configured user, in
the configured working directory. Both stdin and stdout must be terminals,
except with `--dry-run`.

If the container is stopped, it is started first and `post_start` runs before
anything else; a failed hook stops there with the hook's exit status. A missing
container exits with code 4 and points to [`deco assemble`](assemble.md), and
an incompatible one exits with code 4 and points to [`deco refresh`](refresh.md).
The container is left running afterwards.

The `pre_enter` hook runs just before every shell session. If it fails, the
shell isn't started and `shell` exits with the hook's status.

If the image is older than `image.max_age`, `shell` warns on stderr before the
shell opens; see
[Image age](../configuration.md#image-age).

Exiting the shell leaves the container running. `shell` exits with the shell's
exit status. Environment variables from the host aren't copied in; configure
them under [`[container]`](../configuration.md#environment-and-secrets).

## Examples

```sh
deco shell
deco shell -p my-project
```

## See also

- [`deco exec`](exec.md)
- [`deco shell` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-shell)
