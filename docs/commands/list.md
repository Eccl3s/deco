# deco list

List Deco-managed containers across all projects, running or stopped.

## Usage

```text
deco list [--format=human|json]
```

## Options

| Option | Description |
| --- | --- |
| `--format=FORMAT` | `human` (the default) for a table, or `json` for a stable array. |

`list` doesn't accept `--project` or `--project-dir`.

## Behaviour

`list` works from any directory and shows every container labelled as managed
by Deco, sorted by project and then container name. The project names it shows
can be passed to `-p` to act on a project from anywhere.

`state` is Podman's own state, such as `running`, `exited` or `created`.
Missing values are shown as `-`, or `null` in JSON. With no managed
containers it prints `No Deco-managed containers.`, or `[]` with
`--format json`.

A project root that no longer exists, because the project was moved or
deleted, is marked `(missing)`, with a line after the table explaining it
(`root_gone` is `true` in JSON). If the project was moved, run
`deco assemble` from its new location to replace its container; if it was
deleted, remove the container with `podman rm`.

`list` reports labels as they are recorded and doesn't check ownership, so an
entry isn't proof that Deco created the container. It needs Podman: when
Podman isn't available, it exits with code 3.

## Examples

```text
$ deco list
┌────────────┬──────────────────────────┬─────────┬───────────────────────────────────────┬───────────────────────┐
│ PROJECT    │ CONTAINER                │ STATE   │ IMAGE                                 │ PROJECT ROOT          │
├────────────┼──────────────────────────┼─────────┼───────────────────────────────────────┼───────────────────────┤
│ my-project │ my-project-dev-container │ running │ localhost/my-project-dev-image:latest │ /home/me/my-project   │
│ other      │ other-dev-container      │ exited  │ localhost/other-dev-image:latest      │ /home/me/other        │
└────────────┴──────────────────────────┴─────────┴───────────────────────────────────────┴───────────────────────┘
```

```sh
deco list --format json
deco stop -p other
```

## See also

- [Selecting a project](../concepts.md#selecting-a-project)
- [`deco list` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-list)
