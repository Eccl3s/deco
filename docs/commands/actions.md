# deco actions

List the configured actions.

## Usage

```text
deco actions [--format=human|json] [--project=NAME] [--project-dir=PATH]
```

## Options

| Option | Description |
| --- | --- |
| `--format=FORMAT` | `human` (the default) for a table, or `json` for a stable array. |
| `-p NAME`, `--project=NAME` | Select an assembled project by name; see [Selecting a project](../concepts.md#selecting-a-project). |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

## Behaviour

`actions` lists the actions under `[actions]`, sorted by name. It only reads
the configuration: it doesn't need trust, a container or Podman, except to find
a project selected with `-p`.

With no actions configured, it prints `No actions configured.`, or `[]` with
`--format json`. An invalid configuration exits with code 2.

The table is for reading. Control characters in commands are escaped so each
action stays on one row. Use `--format json` in scripts; it gives the exact
commands.

## Examples

```text
$ deco actions
┌──────┬────────────────────────────┐
│ NAME │ COMMAND                    │
├──────┼────────────────────────────┤
│ lint │ cargo clippy --all-targets │
│ test │ cargo test                 │
└──────┴────────────────────────────┘
```

```text
$ deco actions --format json
[
  { "name": "lint", "command": "cargo clippy --all-targets" },
  { "name": "test", "command": "cargo test" }
]
```

## See also

- [`deco run`](run.md)
- [`deco actions` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-actions)
