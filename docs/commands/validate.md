# deco validate

Validate a project's configuration.

## Usage

```text
deco validate [--project=NAME] [--project-dir=PATH]
```

## Options

| Option | Description |
| --- | --- |
| `-p NAME`, `--project=NAME` | Select an assembled project by name; see [Selecting a project](../concepts.md#selecting-a-project). |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

## Behaviour

`validate` checks `.deco/config.toml` without building or starting anything:

- the TOML syntax, the known tables and keys, and their types and values
- the rules between settings, after defaults are filled in
- host paths such as the build context, Containerfile, env files and bind
  mount sources
- the user identity the configuration needs

It doesn't need Podman, unless the project is selected with `--project` or
`[container.resources]` sets a limit. In that case it also asks Podman whether
each limit can be applied. When Podman isn't available, that check is skipped
with a note on stderr.

Some checks only happen when the environment is assembled, such as whether
the configured secrets and mount images exist, so a valid configuration can
still fail at `deco assemble`.

`validate` doesn't require [trust](../trust-and-security.md).

On success it prints the configuration path and exits with code 0. Errors go
to stderr, each naming the setting it concerns, and `validate` exits with
code 2.

## Examples

```text
$ deco validate
Configuration valid: /home/me/my-project/.deco/config.toml
```

## See also

- [Configuration](../configuration.md)
- [`deco validate` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-validate)
