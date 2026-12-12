# Deco

Deco creates repeatable, project-local development containers with Podman.
Each environment lives alongside the project it supports, defined by a
`.deco/config.toml` file and a `.deco/build/Containerfile`.

Deco can initialize a project from built-in templates, build the development
image, create the container, open a shell in it, and run named project actions
inside it.

> [!NOTE]
> Deco is in early development. The [specifications](specs/) describe the
> intended v1 behaviour, and the implementation does not yet cover all of it.

## Quick Start

Initialize the current project (from the Debian template by default; list the
others with `deco init --list-templates` and pick one with `-t NAME`):

```sh
deco init
```

Build the development image, then create and start the container:

```sh
deco assemble
```

Add a simple action to `.deco/config.toml`:

```toml
[actions]
hello = "echo hello world"
```

Because `.deco/` decides what Deco builds and runs, any change to it must be
reviewed and approved before Deco uses it again:

```sh
deco trust
```

Run the action inside the container, or open an interactive shell:

```sh
deco run hello
deco shell
```

Run `deco --help` to see every command.

## Documentation

The [documentation](docs/index.md) covers:

- [Installation](docs/installation.md) and the [quick start](docs/quick-start.md)
- [Concepts](docs/concepts.md): project selection, output formats, exit codes
  and resource ownership
- [Commands](docs/commands/index.md), one page each
- [Configuration](docs/configuration.md): every `.deco/config.toml` table
- [Trust and security](docs/trust-and-security.md)
- [Shell completion](docs/shell-completion.md) and
  [troubleshooting](docs/troubleshooting.md)

## Installation

### Install Script

On Linux x86_64 with glibc 2.35 or newer, install the latest release into
`~/.local/bin`:

```sh
curl -fsSL https://github.com/Eccl3s/deco/releases/latest/download/install.sh | bash
```

The script checks the binary's checksum, and its Sigstore signature when
cosign or Podman is available, before installing it. Run it again to upgrade.
See [Installation](docs/installation.md) for its options, verification and
installing by hand.

### From Source

```sh
git clone https://github.com/Eccl3s/deco.git
cd deco
opam install . --deps-only
dune build --pkg=disabled
install -Dm755 _build/default/bin/deco.exe "$HOME/.local/bin/deco"
```

### Shell Completion

To enable Bash completion, add this line to `~/.bashrc`:

```sh
source <(deco completion bash)
```

## Dependencies

Deco needs Podman: <https://podman.io/docs/installation>

OCaml 5.5.2 or newer, opam and Dune are required only when building from
source.

## Uninstall

Project images, containers and volumes are separate from the Deco binary.
Remove a project's environment first if you no longer need it:

```sh
deco remove
```

Then remove the binary:

```sh
rm -f "$HOME/.local/bin/deco"
```

Trust approvals are stored in `${XDG_STATE_HOME:-$HOME/.local/state}/deco/trust`
and can be deleted as well.

## Development

Install the dependencies, including those needed for testing:

```sh
opam install . --deps-only --with-test
```

Run the checks CI runs before submitting changes:

```sh
dune build
dune build @check
dune build @fmt          # `dune fmt` applies the formatting
dune runtest
dune build @test-shell-pty
opam lint deco.opam
shellcheck lib/cli/completion.bash
lychee --offline --include-fragments README.md 'docs/**/*.md'
```

The repository's own `.deco/` describes an environment for working on Deco,
with the OCaml toolchain and dependencies preinstalled. With Podman and a
built `deco` on the host:

```sh
deco trust
deco assemble
deco run ci
```

`deco actions` lists the other actions.

### Contributing

Changes land through pull requests. Commit messages follow
[Conventional Commits](https://www.conventionalcommits.org/), scoped to the
command or area they change, such as `feat(assemble): …` or `docs(spec): …`.

The [specifications](#specifications) define Deco's behaviour. When a change
affects behaviour, update the relevant spec, the pages in [`docs/`](docs/),
and the `[Unreleased]` section of [`CHANGELOG.md`](CHANGELOG.md).

## Specifications

Deco is developed against three specifications:

- [CLI Specification](specs/deco-cli.md) — Defines commands, options, output formats, exit codes, and lifecycle behaviour.
- [Config TOML Specification](specs/deco-config.md) — Defines configuration fields, defaults, validation rules, and runtime settings.
- [Configuration Trust Specification](specs/deco-trust.md) — Defines the trust digest, trust store, `deco trust`, and which commands require trust.

## License

Deco is licensed under the GNU General Public License version 3.0 or later (GPL-3.0-or-later).

See [LICENSE](LICENSE) for details.
