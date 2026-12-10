# Commands

Run `deco --help` for an overview, or `deco COMMAND --help` for a command's
options.

| Command | Summary |
| --- | --- |
| [`deco init`](init.md) | Initialize a Deco project from a built-in template. |
| [`deco validate`](validate.md) | Validate a project's configuration. |
| [`deco trust`](trust.md) | Review and approve the project configuration. |
| [`deco assemble`](assemble.md) | Build, create, and start the development container. |
| [`deco refresh`](refresh.md) | Rebuild the image and recreate the development container. |
| [`deco start`](start.md) | Start the existing development container. |
| [`deco stop`](stop.md) | Stop the managed development container. |
| [`deco remove`](remove.md) | Remove the owned development container, named volumes and image. |
| [`deco exec`](exec.md) | Execute a command in the development container. |
| [`deco shell`](shell.md) | Enter the configured interactive shell. |
| [`deco run`](run.md) | Run a configured action in the development container. |
| [`deco actions`](actions.md) | List the configured actions. |
| [`deco info`](info.md) | Show project configuration and Podman resource state. |
| [`deco list`](list.md) | List Deco-managed containers across all projects. |
| [`deco completion`](completion.md) | Generate a shell completion script. |

## Common options

These options work with every command that operates on one project; see
[Selecting a project](../concepts.md#selecting-a-project).

| Option | Description |
| --- | --- |
| `-p NAME`, `--project=NAME` | Select an assembled project by its configured name, from any directory. |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

Most commands accept `-d`/`--dry-run` to print what they would do without
doing it; each command's page says whether it does. `info`, `list` and `actions`
accept `--format human|json`; see [Output formats](../concepts.md#output-formats).

Every command accepts `--help`, and `deco --version` prints the version.
Exit codes are listed under [Exit codes](../concepts.md#exit-codes).
