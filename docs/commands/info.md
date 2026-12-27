# deco info

Show the project's configuration and the state of its Podman resources.

## Usage

```text
deco info [--format=human|json] [--project=NAME] [--project-dir=PATH]
```

## Options

| Option | Description |
| --- | --- |
| `--format=FORMAT` | `human` (the default) for labelled sections, or `json` for a stable object. |
| `-p NAME`, `--project=NAME` | Select an assembled project by name; see [Selecting a project](../concepts.md#selecting-a-project). |
| `--project-dir=PATH` | Select a project directory without searching its parents. |

## Behaviour

`info` reports, in sections:

- the project's name, root and configuration file
- the [trust](../trust-and-security.md) state, any changes since approval, and
  an approval of the same configuration at a location that no longer exists
- whether Podman is available, and its version
- the image and container: whether they exist, when they were created, whether
  this project owns them, and the container's state
- when Deco last built the image, and whether it is older than
  [`image.max_age`](../configuration.md#image-age)
- whether the container still matches the configuration, listing each
  difference
- the resolved user mode, working directory, shell, security options,
  namespaces, environment variable names, secrets, resource limits, mounts,
  volumes, network, ports, hooks and action names

It only reads from Podman and never changes anything, so it's safe to run at
any time, and it doesn't require trust. Environment variable values and secret
contents are never shown.

When the image or container was left by this project at a previous
location, `Owned` says where, and whether that location still exists:

```text
  Owned:       no (left by this project at /home/me/my-project, which no longer exists; run deco assemble)
```

An image past its age limit is marked as stale:

```text
  Built:       2026-10-06 09:14 UTC (45 days ago), stale; run deco refresh
```

The suggestion is left out when this project doesn't own the image, because
`refresh` may refuse it; see `Owned` instead.

`Built` is `-` when the build time isn't known, as for images built by a version
of Deco that didn't record it. `Created` is Podman's own creation time, which a
rebuild from cached layers may keep. In JSON these are `image.built_at` and
`image.stale`.

`info` exits with code 0 even when resources are missing, not owned or
incompatible. When Podman isn't available, it still prints the report, with the
Podman-derived values unknown, and exits with code 3. If the trust state can't
be determined, it also prints the report, with trust shown as `-` (`null` in
JSON), and exits with code 2. An invalid configuration exits with code 2, and
any other Podman failure with code 1, both without a report.

The human report is for reading. The JSON fields are defined in the
[CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-info).

## Examples

```text
$ deco info
Project
  Name:        my-project
  Description: Deco Debian development environment
  Root:        /home/me/my-project
  Config:      /home/me/my-project/.deco/config.toml

Trust
  State:       trusted
  …

Container
  Name:        my-project-dev-container
  ID:          <full container ID>
  Exists:      yes
  State:       stopped (exited)
  Created:     2026-11-12 08:30 UTC (8 days ago)
  Owned:       yes
  Compatible:  no
    - Container init is disabled
…
```

## See also

- [Create-time settings](../concepts.md#create-time-settings)
- [`deco info` in the CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#deco-info)
