# Concepts

## Projects and .deco/

A Deco project is any directory that contains `.deco/config.toml`. That
directory is the project root. A project's `.deco/` holds everything Deco needs
to build its environment:

```text
my-project/
├── .deco/
│   ├── config.toml        # container, mounts, hooks, actions
│   └── build/
│       └── Containerfile  # the image
└── ...
```

Each project has one image and one development container, plus any named
volumes it configures. The project root is mounted into the container as the
workspace, at `/workspace` in the built-in templates. `.deco/` and, by default,
`.git` are mounted read-only inside the container, so code running there can't
change the configuration Deco runs or rewrite Git history.

`.deco/` is meant to be committed with the project, so everyone working on it
gets the same environment. Because a cloned `.deco/` can run arbitrary
commands, Deco only uses one you have approved; see
[Trust and security](trust-and-security.md).

## Selecting a project

Commands that work on one project (`validate`, `trust`, `assemble`, `refresh`,
`start`, `stop`, `remove`, `exec`, `shell`, `run`, `info` and `actions`) find
it in one of three ways:

- **By default**, Deco searches the current directory and then each parent
  directory for `.deco/config.toml`, so commands work from anywhere inside the
  project.
- **`--project-dir PATH`** uses that directory, without searching its parents.
- **`-p NAME` or `--project NAME`** selects an assembled project by its
  configured `project.name`, from any directory. The names are those shown by
  `deco list`:

  ```sh
  deco list
  deco stop -p my-project
  deco exec -p my-project -- cargo test
  ```

Both options can go before or after the command name, but not after the `--`
of `deco exec`. They can't be combined. `init`, `list` and `completion` accept
neither; `init` takes a `PATH` argument instead.

`--project` finds the project through the labels of its containers, so it needs
Podman, even with `--dry-run`, and only works once the project has been
assembled. The directory recorded there must still contain a
`.deco/config.toml` with the same project name. When the lookup is ambiguous or
the project has moved, use `--project-dir` instead.

## Output formats

`info`, `list` and `actions` accept `--format human` (the default) or
`--format json`.

Human output is for reading and may change between releases. JSON output is
a stable interface for scripts: it is a single JSON document followed by a
newline, with nothing else on stdout. Its fields are defined in the
[CLI specification](https://github.com/Eccl3s/deco/blob/main/specs/deco-cli.md#4-informational-output-formats),
and later v1 releases may add fields but won't remove or change existing ones.

Errors and warnings go to stderr. Deco doesn't use colour when stdout isn't a
terminal or when `NO_COLOR` is set.

## Exit codes

| Code | Meaning |
| --- | --- |
| `0` | Success. |
| `1` | A Podman operation, build, hook, action or other runtime step failed. |
| `2` | The command line or the project configuration is invalid. |
| `3` | Podman isn't installed or can't be used. |
| `4` | Existing resources conflict with the request, or an unsafe removal was refused. |
| `5` | The project configuration isn't trusted. |

`exec`, `run` and `shell` return the exit status of the command they run. If it
was killed by a signal, Deco returns `1` and reports it on stderr.

## Managed resources and ownership

Deco labels every image and container it creates with the project's name and
its absolute root directory:

| Label | Value |
| --- | --- |
| `dev.deco.managed` | `true` |
| `dev.deco.project` | the configured `project.name` |
| `dev.deco.project-root` | the absolute project root |

Images also record when Deco last built them, in `dev.deco.built-at`. Every
build sets it, even one that reuses all cached layers, so `deco refresh` always
produces a new image and leaves the previous one untagged.

Containers using the `keep-id` [user mode](configuration.md#user) also
record the user and group IDs they were created with, in
`dev.deco.user-identity`. Named volumes get only `dev.deco.managed`: they
belong to no project, so projects can share them and a moved project keeps
them.

Deco finds its resources by their configured names and only changes them when
these labels match the current project. If something with the same name
belongs to another project, or wasn't created by Deco, the command stops with
exit code 4 and explains which label differs. Deco never adopts or replaces a
resource it doesn't own; the only exception is the container and image left
by a moved copy of the project, which `assemble`, `refresh`, `stop` and
`remove` accept once the old copy is gone. See
[Resource conflicts](troubleshooting.md#resource-conflicts).

Because the labels record the absolute root, moving or renaming a project
directory makes its existing container and image look like another
project's; see
[Moved projects](troubleshooting.md#moved-projects) for how to recover.

## Create-time settings

Most container settings, such as mounts, environment, ports, security options
and resource limits, are fixed when Podman creates the container. Deco
records them on the container so it can tell when the configuration has
changed since then:

- Settings that Podman can report back are compared directly.
- The rest are combined into a hash stored in the `dev.deco.create-digest`
  label. Only the hash is stored, never the settings themselves, which may
  include secrets.

When they no longer match, the container is incompatible: commands that start
or use it (`assemble`, `start`, `exec`, `shell` and `run`) exit with code 4,
`deco info` lists the difference, and `deco refresh`
recreates the container with the current settings:

```text
Container settings differ from the configuration; run deco refresh
```

Changing actions or hooks never needs a refresh, because they are read each
time they run. Editing the contents of an env file doesn't make a container
incompatible either.

Deco doesn't track changes to the Containerfile, and `deco assemble` never
rebuilds an existing image. After changing the Containerfile, run
`deco refresh` to rebuild the image and recreate the container.
