# Installation

Deco runs on Linux and needs [Podman](https://podman.io/docs/installation) to
build and run development environments.

## Install script

Each [GitHub release](https://github.com/Eccl3s/deco/releases), from 0.5.0
onwards, includes `install.sh`, which installs the prebuilt Linux x86_64
binary. It needs Bash and curl, and no OCaml installation. The binary needs
glibc 2.35 or newer; on musl-based systems such as Alpine, and on other
architectures, build from source.

Install the latest release into `~/.local/bin`:

```sh
curl -fsSL https://github.com/Eccl3s/deco/releases/latest/download/install.sh | bash
```

To read the script before it runs, download it first:

```sh
curl -fsSLO https://github.com/Eccl3s/deco/releases/latest/download/install.sh
less install.sh
bash install.sh
```

The script never uses `sudo`. It stops with a message on an unsupported system,
and warns when Podman is missing or the install directory isn't on your
`PATH`.

Options go after `bash -s --` when piping, or after `bash install.sh`:

| Option | Effect |
| --- | --- |
| `--version X.Y.Z` | Install this version instead of the latest. Versions before 0.5.0 aren't supported. |
| `--bin-dir DIR` | Install into `DIR` instead of `$XDG_BIN_HOME`, or `~/.local/bin` when that isn't set. |
| `--completion` | Also install [Bash completion](shell-completion.md) into `${XDG_DATA_HOME:-~/.local/share}/bash-completion/completions/deco`. |
| `--require-signature` | Fail unless the Sigstore signature is checked. |
| `--cosign-container` | Without cosign, check the signature with the cosign container image without asking. |
| `--no-cosign-container` | Never use the cosign container image. |
| `--force` | Reinstall the installed version, or replace or remove a `deco` that doesn't report a Deco version. |
| `--uninstall` | Remove the binary and its completion file. |
| `-q`, `--quiet` | Print only warnings and errors. |

For example, to install 0.5.0 with completion:

```sh
curl -fsSL https://github.com/Eccl3s/deco/releases/latest/download/install.sh | bash -s -- --version 0.5.0 --completion
```

### Verification

The script downloads the binary into a temporary directory and replaces an
existing `deco` only after every check has passed:

1. The SHA-256 checksum always has to match.
2. The [Sigstore](https://www.sigstore.dev/) signature has to come from
   Deco's release workflow for that version. It's checked with
   [cosign](https://docs.sigstore.dev/cosign/system_config/installation/) when
   cosign is installed. Otherwise, when Podman is installed, the script asks
   on the terminal whether to run the `ghcr.io/sigstore/cosign/cosign`
   container image, pinned by digest, to check it. With no terminal to ask
   on, or when the check is declined, only the checksum is checked and the
   script warns about it; `--require-signature` makes that an error.
3. The new binary has to report the requested version.

The script also refuses to overwrite a `deco` in the install directory that
doesn't report a Deco version, unless `--force` is given.

### Upgrading

Run the script again to install the latest release. When that version is
already installed, it does nothing; `--force` reinstalls it. Use `--version` to
install a particular release, including an older one.

## Release files

Each release has these files, each with a `.sigstore.json` Sigstore bundle:

- `deco-VERSION-linux-x86_64`: the `deco` binary
- `deco-VERSION-linux-x86_64.sha256`: its checksum
- `deco-VERSION.tar.gz` and `deco-VERSION.tar.gz.sha256`: the source and its
  checksum
- `install.sh`: the install script

Releases before 0.5.0 instead published the binary in
`deco-VERSION-linux-x86_64.tar.gz`, and were prereleases.

To install by hand, download the binary and its checksum, then:

```sh
sha256sum -c deco-VERSION-linux-x86_64.sha256
install -Dm755 deco-VERSION-linux-x86_64 "$HOME/.local/bin/deco"
```

The release notes give the exact `cosign verify-blob` command for checking a
file's signature.

Make sure `$HOME/.local/bin` is on your `PATH`, then check the installation:

```sh
deco --version
```

## From source

Building from source needs [Dune](https://dune.build/install) 3.24 or newer,
a C compiler, `make`, `m4`, `patch`, `find`, curl and Git. Dune builds OCaml
and Deco's libraries at the versions locked in `dune.lock/`, so the first
build needs network access and takes a few minutes:

```sh
git clone https://github.com/Eccl3s/deco.git
cd deco
dune build
install -Dm755 _build/default/bin/deco.exe "$HOME/.local/bin/deco"
```

To build with an existing opam switch instead, which needs OCaml 5.5.2 or
newer, install the dependencies with opam and pass `--pkg=disabled` so Dune
uses the switch rather than `dune.lock/`:

```sh
opam install . --deps-only
dune build --pkg=disabled
```

The version is taken from Git when building from a clone, so
`deco --version` shows the nearest tag or commit.

To enable shell completion, see [Shell completion](shell-completion.md).

## Uninstall

Project images, containers and named volumes are separate from the Deco
binary. Remove each project's environment first if you no longer need it:

```sh
deco remove
```

Then remove the binary and its completion file with the install script,
adding `--bin-dir` if you installed elsewhere:

```sh
curl -fsSL https://github.com/Eccl3s/deco/releases/latest/download/install.sh | bash -s -- --uninstall
```

Or remove them yourself:

```sh
rm -f "$HOME/.local/bin/deco" "$HOME/.local/share/bash-completion/completions/deco"
```

Trust approvals are stored in `${XDG_STATE_HOME:-$HOME/.local/state}/deco/trust`
and can be deleted too.
