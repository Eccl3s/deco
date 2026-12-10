# Quick start

This walks through setting up a Deco environment for an existing project. It
assumes Deco and Podman are [installed](installation.md).

## Initialize a project

From the project's root directory, run:

```sh
deco init
```

This writes two files from the built-in Debian template:

- `.deco/config.toml` configures the container: its name, user, workspace
  mount, environment, hooks and actions.
- `.deco/build/Containerfile` defines the image: the base system and the tools
  installed in it.

To start from a different template, list them and pick one with `-t`:

```sh
deco init --list-templates
deco init -t rust
```

Use `deco init --dry-run` to see the files without writing them. Both files
are yours to edit; see [Configuration](configuration.md).

`init` also approves the new `.deco/` directory, so Deco can use it straight
away. See [Trust and security](trust-and-security.md).

## Assemble the environment

```sh
deco assemble
```

This builds the image from the Containerfile, creates the container with the
project mounted at `/workspace`, and starts it. The first build can take a
while. Running `deco assemble` again reuses what already exists.

To see the Podman commands it would run without running them, use
`deco assemble --dry-run`.

## Add an action

Actions are named commands for common project tasks. Add one to
`.deco/config.toml`:

```toml
[actions]
hello = "echo hello world"
```

`deco actions` lists the configured actions.

## Trust the change

Because `.deco/` decides what Deco builds and runs on your machine, Deco only
uses it once you have approved its exact contents. Any change, including the
one above, has to be approved again:

```sh
deco trust
```

This shows a review of the configuration, highlights what changed since the
last approval, and asks for confirmation. Until then, `assemble`, `refresh`,
`start`, `stop`, `remove`, `exec`, `shell` and `run` exit with status 5.
`validate`, `info`, `list` and `actions` work without approval, as does
`--dry-run` of any command.

## Run commands

Run the action in the container:

```sh
deco run hello
```

Run any other command with `deco exec`; the `--` separator is required:

```sh
deco exec -- ls -la
```

Or open an interactive shell in the workspace:

```sh
deco shell
```

Exiting the shell leaves the container running. When you are done:

```sh
deco stop      # stop the container
deco remove    # remove the container, its named volumes and the image
```

Next, see [Concepts](concepts.md) for how Deco finds projects and manages
resources, or the [command reference](commands/index.md).
