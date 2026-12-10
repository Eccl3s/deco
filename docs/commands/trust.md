# deco trust

Review and approve the project configuration.

## Usage

```text
deco trust [OPTION]…
```

## Options

| Option | Description |
| --- | --- |
| `-y`, `--yes` | Approve without asking for confirmation. |
| `-d`, `--dry-run` | Print the review without asking or recording an approval. |
| `--show` | Print the trust state, digest, last approval and changes, without the review. |
| `--revoke` | Remove every approval recorded for the project. |
| `-p NAME`, `--project=NAME` | Select an assembled project by name. |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

`--show` and `--revoke` can't be combined with each other or with `--yes` or
`--dry-run`; doing so exits with code 2.

## Behaviour

When the configuration is already trusted, `deco trust` prints
`Configuration is already trusted: <root>`, records nothing and exits with
code 0.

Otherwise, `deco trust` prints a review of everything the configuration will do on your
machine: the build, image and container settings, security-relevant options,
mounts, environment variable names, secrets, hooks and actions. Settings that
weaken isolation are flagged, and changes since the last approval are listed.
It then asks for confirmation.

- Answering yes records an approval of the exact contents of `.deco/`.
- Declining exits with code 1 and records nothing.
- Outside a terminal, `trust` refuses without `--yes` and exits with code 2,
  so scripts and CI have to approve explicitly.

Approvals are stored per user in `$XDG_STATE_HOME/deco/trust` (by default
`~/.local/state/deco/trust`), never in the project. See [Trust and security](../trust-and-security.md) for
what an approval covers and which commands need one.

## Examples

```sh
deco trust            # review and approve
deco trust --dry-run  # review only
deco trust --yes      # approve without asking, e.g. in CI
deco trust --revoke   # withdraw approval
```

```text
$ deco trust --show
State:          trusted
Root:           /home/me/my-project
Digest:         blake2b-256:e1fa384a…
Last approved:  2026-11-30 17:35 UTC (10 days ago)
```

## See also

- [Trust and security](../trust-and-security.md)
- [`deco trust` in the trust specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-trust.md#7-deco-trust)
