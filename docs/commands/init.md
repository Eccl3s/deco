# deco init

Initialize a Deco project from a built-in template.

## Usage

```text
deco init [OPTION]… [PATH]
```

`PATH` is the project root to initialize. It defaults to the current
directory. If `PATH` doesn't exist, `init` creates it; if it exists, it must be
a directory.

## Options

| Option | Description |
| --- | --- |
| `-t NAME`, `--template=NAME` | Use the built-in template `NAME` instead of `debian`. |
| `--list-templates` | List the built-in templates and exit. |
| `-d`, `--dry-run` | Print the files that would be written, without writing them. |
| `-R`, `--replace` | Replace existing `.deco/config.toml` and `.deco/build/Containerfile`. |

`init` doesn't accept `--project` or `--project-dir`.

## Behaviour

`init` writes two files under `PATH`:

- `.deco/config.toml`, with the project, image and container names derived
  from the directory name, the `keep-id` user mode, and the project mounted at
  `/workspace`.
- `.deco/build/Containerfile`, copied unchanged from the template.

The built-in templates are:

| Template | Description |
| --- | --- |
| `alpine` | Alpine development container |
| `debian` | Debian development container (the default) |
| `fedora` | Fedora development container |
| `go` | Go development container |
| `podman` | Podman development container |
| `python` | Python uv development container |
| `rust` | Rust development container |
| `tumbleweed` | Tumbleweed development container |

If either file already exists, `init` fails unless `--replace` is given.
`--replace` replaces only those two files and leaves anything else in
`.deco/` alone. `init` refuses if `PATH`, `.deco/`, `.deco/build/` or either
target file is a symlink or the wrong kind of file.

After writing the files, `init` approves the resulting `.deco/` and prints
`Trusted <root>`, so the project can be assembled straight away. With
`--replace`, that approval also covers any other files already in `.deco/`,
so review them first. If the approval can't be recorded, the files are kept and
`init` exits with code 1.

`init` doesn't run Podman, build anything or look up your user.

## Examples

```sh
deco init                      # Debian template in the current directory
deco init -t rust ~/src/app    # Rust template in another directory
deco init --dry-run -t python  # show the files without writing them
deco init --replace -t fedora  # switch an existing project to Fedora
```

## See also

- [Quick start](../quick-start.md)
- [Configuration](../configuration.md)
- [`deco init` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-init)
