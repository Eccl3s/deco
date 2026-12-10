# Installation

Deco runs on Linux and needs [Podman](https://podman.io/docs/installation) to
build and run development environments.

## Release binary

Each [GitHub release](https://github.com/Eccl3s/deco/releases) provides a
prebuilt Linux x86_64 binary that needs no OCaml installation. It needs glibc
2.35 or newer; on musl-based systems such as Alpine, build from source.
Releases are currently experimental prereleases.

Each release has these files:

- `deco-VERSION-linux-x86_64.tar.gz`: the `deco` binary and `LICENSE`
- `deco-VERSION-linux-x86_64.tar.gz.sha256`: its checksum
- `deco-VERSION-linux-x86_64.tar.gz.sigstore.json`: its Sigstore signature

Download the archive and its checksum, then verify and install the binary:

```sh
sha256sum -c deco-VERSION-linux-x86_64.tar.gz.sha256
tar -xzf deco-VERSION-linux-x86_64.tar.gz
install -Dm755 deco-VERSION-linux-x86_64/deco "$HOME/.local/bin/deco"
```

To also check that the archive was built by Deco's release workflow, verify
the signature with [cosign](https://docs.sigstore.dev/cosign/system_config/installation/).
The release notes give the exact `cosign verify-blob` command for that release.

Make sure `$HOME/.local/bin` is on your `PATH`, then check the installation:

```sh
deco --version
```

## From source

Building from source needs OCaml 5.5.2 or newer, opam and Dune:

```sh
git clone https://github.com/Eccl3s/deco.git
cd deco
opam install . --deps-only
dune build --pkg=disabled
install -Dm755 _build/default/bin/deco.exe "$HOME/.local/bin/deco"
```

`--pkg=disabled` makes Dune use the opam switch rather than the lock directory
checked in at `dune.lock/`, as the release workflow does. The version is taken
from Git when building from a clone, so `deco --version` shows the nearest tag
or commit.

To enable shell completion, see [Shell completion](shell-completion.md).

## Uninstall

Project images, containers and named volumes are separate from the Deco
binary. Remove each project's environment first if you no longer need it:

```sh
deco remove
```

Then remove the binary:

```sh
rm -f "$HOME/.local/bin/deco"
```

Trust approvals are stored in `${XDG_STATE_HOME:-$HOME/.local/state}/deco/trust`
and can be deleted too.
