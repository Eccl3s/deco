# deco completion

Generate a shell completion script.

## Usage

```text
deco completion SHELL
```

`SHELL` is the shell to generate a script for. Only `bash` is supported.

## Options

`completion` takes no options besides `--help`. It doesn't accept
`--project` or `--project-dir`.

## Behaviour

`completion` prints the script to stdout. It needs Bash 4 or later. The script
completes commands, options, project names, action names and template names;
see [Shell completion](../shell-completion.md) for details.

## Examples

```sh
source <(deco completion bash)
```

## See also

- [Shell completion](../shell-completion.md)
- [`deco completion` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-completion)
