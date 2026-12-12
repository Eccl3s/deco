#!/usr/bin/env bash
# Install, upgrade or uninstall the Deco release binary for Linux x86_64.
#
#   curl -fsSL https://github.com/Eccl3s/deco/releases/latest/download/install.sh | bash
#
# Run with --help for the options. Nothing here needs root: the binary goes to
# ${XDG_BIN_HOME:-$HOME/.local/bin} unless --bin-dir names another directory.
# The existing binary is replaced only after the checksum, the signature (when
# it can be checked) and the new binary itself have passed.

set -euo pipefail

readonly REPOSITORY="Eccl3s/deco"
readonly DEFAULT_BASE_URL="https://github.com/${REPOSITORY}/releases"
readonly OIDC_ISSUER="https://token.actions.githubusercontent.com"
# Pinned by digest: the image index of cosign v3.1.4, the version the release
# workflow signs with.
readonly COSIGN_IMAGE="ghcr.io/sigstore/cosign/cosign:v3.1.4@sha256:0f06154836d2de34f887a5c273506d52ca43edaa1d9e53e6510fa78a48f69c2d"
# The first release published as a standalone binary; earlier releases only
# have an archive, which this script does not install.
readonly MIN_VERSION="0.5.0"
readonly MIN_GLIBC_MAJOR=2
readonly MIN_GLIBC_MINOR=35
readonly SOURCE_DOCS="https://github.com/${REPOSITORY}/blob/main/docs/installation.md#from-source"

BASE_URL="${DECO_INSTALL_BASE_URL:-$DEFAULT_BASE_URL}"
BASE_URL="${BASE_URL%/}"
BIN_DIR="${XDG_BIN_HOME:-${HOME}/.local/bin}"
COMPLETION_DIR="${XDG_DATA_HOME:-${HOME}/.local/share}/bash-completion/completions"
REQUESTED_VERSION=""
COMPLETION=false
COSIGN_CONTAINER="ask"
REQUIRE_SIGNATURE=false
UNINSTALL=false
FORCE=false
QUIET=false
TMP_DIR=""
STAGED=""

if [[ -t 2 && -z "${NO_COLOR:-}" ]]; then
  readonly RED=$'\033[31m' YELLOW=$'\033[33m' RESET=$'\033[0m'
else
  readonly RED="" YELLOW="" RESET=""
fi

info() {
  if [[ "$QUIET" == false ]]; then printf '%s\n' "$*"; fi
}

warn() {
  printf '%sdeco installer: warning:%s %s\n' "$YELLOW" "$RESET" "$*" >&2
}

# error CODE MESSAGE: 2 is a usage error, 1 any other failure.
error() {
  local code="$1"
  shift
  printf '%sdeco installer: error:%s %s\n' "$RED" "$RESET" "$*" >&2
  exit "$code"
}

usage() {
  cat <<'USAGE'
Usage: install.sh [OPTIONS]

Install the latest Deco release, or the version given, for Linux x86_64. Run
it again to upgrade.

Options:
  --version X.Y.Z         Install this version instead of the latest.
  --bin-dir DIR           Install into DIR (default: $XDG_BIN_HOME or
                          ~/.local/bin). DIR must be writable; root is never
                          used.
  --completion            Also install Bash completion into
                          $XDG_DATA_HOME/bash-completion/completions
                          (default: ~/.local/share/bash-completion/completions).
  --cosign-container      Without cosign installed, check the signature with the
                          cosign container image through Podman, without asking.
  --no-cosign-container   Never use the cosign container image.
  --require-signature     Fail unless the Sigstore signature is checked.
  --uninstall             Remove the binary and its completion file. The binary
                          must report a Deco version.
  --force                 Reinstall even when this version is already installed,
                          and replace or, with --uninstall, remove BIN_DIR/deco
                          even when it does not report a Deco version.
  -q, --quiet             Print only warnings and errors.
  -h, --help              Show this help.

The SHA-256 checksum is always checked. The Sigstore signature is checked with
cosign when it is installed; otherwise, when Podman is installed, the script
offers to run the cosign container image instead.

Environment:
  DECO_INSTALL_BASE_URL   Where releases are downloaded from (default:
                          https://github.com/Eccl3s/deco/releases). The
                          signature must still come from Deco's release
                          workflow.
USAGE
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --version)
        [[ $# -ge 2 ]] || error 2 "--version needs a value, such as --version 0.5.0"
        REQUESTED_VERSION="$2"
        shift 2
        ;;
      --version=*)
        REQUESTED_VERSION="${1#*=}"
        shift
        ;;
      --bin-dir)
        [[ $# -ge 2 ]] || error 2 "--bin-dir needs a directory"
        BIN_DIR="$2"
        shift 2
        ;;
      --bin-dir=*)
        BIN_DIR="${1#*=}"
        shift
        ;;
      --completion)
        COMPLETION=true
        shift
        ;;
      --cosign-container)
        COSIGN_CONTAINER="yes"
        shift
        ;;
      --no-cosign-container)
        COSIGN_CONTAINER="no"
        shift
        ;;
      --require-signature)
        REQUIRE_SIGNATURE=true
        shift
        ;;
      --uninstall)
        UNINSTALL=true
        shift
        ;;
      --force)
        FORCE=true
        shift
        ;;
      -q | --quiet)
        QUIET=true
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        error 2 "unknown option: $1 (see --help)"
        ;;
    esac
  done
  if [[ -n "$REQUESTED_VERSION" ]]; then
    REQUESTED_VERSION="${REQUESTED_VERSION#v}"
    [[ "$REQUESTED_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
      error 2 "--version must look like 0.5.0, not '$REQUESTED_VERSION'"
  fi
  [[ -n "$BIN_DIR" ]] || error 2 "--bin-dir must not be empty"
}

unsupported() {
  error 1 "$1. The release binary needs Linux x86_64 with glibc ${MIN_GLIBC_MAJOR}.${MIN_GLIBC_MINOR} or newer; build Deco from source instead: ${SOURCE_DOCS}"
}

check_platform() {
  local system machine glibc major minor
  system="$(uname -s)"
  machine="$(uname -m)"
  [[ "$system" == "Linux" ]] || unsupported "unsupported system: $system"
  [[ "$machine" == "x86_64" ]] || unsupported "unsupported architecture: $machine"
  if glibc="$(getconf GNU_LIBC_VERSION 2>/dev/null)" && [[ "$glibc" == glibc\ * ]]; then
    glibc="${glibc#glibc }"
    major="${glibc%%.*}"
    minor="${glibc#*.}"
    minor="${minor%%.*}"
    [[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ ]] ||
      unsupported "cannot read the glibc version '$glibc'"
    if ((major < MIN_GLIBC_MAJOR || (major == MIN_GLIBC_MAJOR && minor < MIN_GLIBC_MINOR))); then
      unsupported "glibc $glibc is too old"
    fi
  elif [[ "$(ldd --version 2>&1 || true)" == *[mM][uU][sS][lL]* ]] || compgen -G '/lib/ld-musl-*' >/dev/null; then
    unsupported "musl libc (for example Alpine) is not supported"
  else
    unsupported "cannot find glibc"
  fi
}

check_tools() {
  local tool
  for tool in curl sha256sum mktemp install sort; do
    command -v "$tool" >/dev/null 2>&1 || error 1 "$tool is required but was not found"
  done
}

completion_file() {
  printf '%s/deco' "$COMPLETION_DIR"
}

uninstall() {
  local binary="$BIN_DIR/deco" completion
  completion="$(completion_file)"
  if [[ ! -e "$binary" && ! -L "$binary" ]]; then
    info "Deco is not installed in $BIN_DIR"
  else
    # Only remove what reports a Deco version, so a different program named
    # deco in another --bin-dir is left alone unless --force says otherwise.
    if [[ -z "$(installed_version)" && "$FORCE" == false ]]; then
      error 1 "$binary does not report a Deco version, so it was not removed; check it, then remove it yourself or rerun with --force"
    fi
    rm -f -- "$binary" || error 1 "cannot remove $binary"
    info "Removed $binary"
  fi
  if [[ -e "$completion" || -L "$completion" ]]; then
    rm -f -- "$completion" || error 1 "cannot remove $completion"
    info "Removed $completion"
  fi
  info "Project containers, images and named volumes are not removed; run 'deco remove' in each project first if you no longer need them."
  info "Trust approvals stay in ${XDG_STATE_HOME:-$HOME/.local/state}/deco/trust."
}

download() {
  curl --fail --silent --show-error --location --connect-timeout 10 --retry 2 \
    --output "$2" "$1" || error 1 "download failed: $1"
}

latest_version() {
  local url tag
  url="$(curl --fail --silent --show-error --location --connect-timeout 10 --retry 2 \
    --output /dev/null --write-out '%{url_effective}' "$BASE_URL/latest")" ||
    error 1 "cannot find the latest release at $BASE_URL/latest"
  tag="${url##*/}"
  [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    error 1 "cannot read the latest release version from $url (GitHub's latest release skips prereleases); choose one with --version"
  printf '%s' "${tag#v}"
}

# The version BIN_DIR/deco reports, or nothing when it is missing, fails, or
# prints something other than a Deco version.
installed_version() {
  local output
  if [[ -f "$BIN_DIR/deco" && -x "$BIN_DIR/deco" ]] &&
    output="$("$BIN_DIR/deco" --version 2>/dev/null)" &&
    [[ "$output" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf '%s' "$output"
  fi
}

# older_than A B: whether version A sorts before version B.
older_than() {
  [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" == "$1" ]]
}

cleanup() {
  if [[ -n "$STAGED" ]]; then rm -f -- "$STAGED"; fi
  if [[ -n "$TMP_DIR" ]]; then rm -rf -- "$TMP_DIR"; fi
}

verify_checksum() {
  local asset="$1" expected
  expected="$(<"$TMP_DIR/$asset.sha256")"
  [[ "$expected" =~ ^[0-9a-f]{64}\ \  && "${expected#*  }" == "$asset" ]] ||
    error 1 "$asset.sha256 does not name $asset"
  (cd "$TMP_DIR" && sha256sum --check --status "$asset.sha256") ||
    error 1 "checksum mismatch for $asset; nothing was installed"
  info "Checksum verified."
}

ask_container() {
  local answer
  if [[ ! -r /dev/tty ]] || ! { : </dev/tty; } 2>/dev/null; then
    return 1
  fi
  printf 'cosign is not installed. Verify the signature with the cosign container image\n  %s\nusing Podman? It is pulled if missing. [y/N] ' "$COSIGN_IMAGE" >/dev/tty
  read -r answer </dev/tty || return 1
  [[ "$answer" == [yY] || "$answer" == [yY][eE][sS] ]]
}

verify_signature() {
  local asset="$1" version="$2" identity
  identity="https://github.com/${REPOSITORY}/.github/workflows/release.yml@refs/tags/v${version}"
  local args=(verify-blob --bundle "$asset.sigstore.json"
    --certificate-identity "$identity"
    --certificate-oidc-issuer "$OIDC_ISSUER" "$asset")
  if command -v cosign >/dev/null 2>&1; then
    (cd "$TMP_DIR" && cosign "${args[@]}" >/dev/null 2>&1) ||
      error 1 "the Sigstore signature of $asset did not verify; nothing was installed"
    info "Signature verified with cosign."
    return
  fi
  local use=false
  if command -v podman >/dev/null 2>&1; then
    case "$COSIGN_CONTAINER" in
      yes) use=true ;;
      ask) if ask_container; then use=true; fi ;;
      no) ;;
    esac
  fi
  if [[ "$use" == true ]]; then
    # Container root is the calling user under rootless Podman, so it can read
    # the private download directory.
    podman run --rm --pull=missing --user 0:0 --env HOME=/root \
      --volume "$TMP_DIR:/work:ro,Z" --workdir /work \
      "$COSIGN_IMAGE" "${args[@]}" >/dev/null 2>&1 ||
      error 1 "the Sigstore signature of $asset did not verify with the cosign container image; nothing was installed"
    info "Signature verified with the cosign container image."
    return
  fi
  if [[ "$REQUIRE_SIGNATURE" == true ]]; then
    error 1 "--require-signature was given, but the signature cannot be checked: install cosign, or Podman to use --cosign-container"
  fi
  warn "the Sigstore signature was not checked (install cosign, or use --cosign-container with Podman); only the checksum was verified"
}

install_completion() {
  local target staged
  target="$(completion_file)"
  mkdir -p -- "$COMPLETION_DIR" || error 1 "cannot create $COMPLETION_DIR"
  staged="$COMPLETION_DIR/.deco.install.$$"
  if "$BIN_DIR/deco" completion bash >"$staged" 2>/dev/null; then
    mv -f -- "$staged" "$target" || error 1 "cannot write $target"
    info "Installed Bash completion to $target"
  else
    rm -f -- "$staged"
    warn "this Deco version cannot generate Bash completion; skipped"
  fi
}

check_path() {
  local found
  if ! command -v podman >/dev/null 2>&1; then
    warn "Podman was not found; Deco needs it to build and run development environments: https://podman.io/docs/installation"
  fi
  case ":${PATH}:" in
    *":${BIN_DIR}:"* | *":${BIN_DIR%/}:"*) ;;
    *)
      warn "$BIN_DIR is not on your PATH; add it, for example: export PATH=\"$BIN_DIR:\$PATH\""
      return
      ;;
  esac
  found="$(command -v deco 2>/dev/null || true)"
  if [[ -n "$found" && "$found" != "$BIN_DIR/deco" && "$found" != "${BIN_DIR%/}/deco" ]]; then
    warn "another deco at $found comes first on your PATH"
  fi
}

install_release() {
  local version current asset
  version="${REQUESTED_VERSION:-$(latest_version)}"
  if older_than "$version" "$MIN_VERSION"; then
    error 1 "Deco $version has no standalone binary; this script installs $MIN_VERSION or later. For older releases, see https://github.com/${REPOSITORY}/releases/tag/v${version}"
  fi
  current="$(installed_version)"
  if [[ -z "$current" && "$FORCE" == false ]] && [[ -e "$BIN_DIR/deco" || -L "$BIN_DIR/deco" ]]; then
    error 1 "$BIN_DIR/deco exists but does not report a Deco version, so it was not replaced; check it, then rerun with --force to replace it"
  fi
  if [[ "$current" == "$version" && "$FORCE" == false ]]; then
    info "Deco $version is already installed in $BIN_DIR (use --force to reinstall it)"
    if [[ "$COMPLETION" == true ]]; then install_completion; fi
    check_path
    return
  fi

  mkdir -p -- "$BIN_DIR" 2>/dev/null || error 1 "cannot create $BIN_DIR; choose another directory with --bin-dir"
  [[ -w "$BIN_DIR" ]] || error 1 "$BIN_DIR is not writable; choose another directory with --bin-dir"

  TMP_DIR="$(mktemp -d)" || error 1 "cannot create a temporary directory"
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  asset="deco-${version}-linux-x86_64"
  info "Downloading Deco $version..."
  local file
  for file in "$asset" "$asset.sha256" "$asset.sigstore.json"; do
    download "$BASE_URL/download/v${version}/$file" "$TMP_DIR/$file"
  done

  verify_checksum "$asset"
  verify_signature "$asset" "$version"

  chmod 755 "$TMP_DIR/$asset"
  local reported
  reported="$("$TMP_DIR/$asset" --version 2>/dev/null)" ||
    error 1 "the downloaded binary does not run on this system; nothing was installed"
  [[ "$reported" == "$version" ]] ||
    error 1 "the downloaded binary reports version '$reported', not $version; nothing was installed"

  # The only step that changes the installed binary: a rename on the same
  # filesystem, so it is replaced whole or not at all.
  STAGED="$BIN_DIR/.deco.install.$$"
  install -m 755 "$TMP_DIR/$asset" "$STAGED" || error 1 "cannot write to $BIN_DIR"
  mv -f -- "$STAGED" "$BIN_DIR/deco" || error 1 "cannot replace $BIN_DIR/deco"
  STAGED=""
  if [[ -n "$current" ]]; then
    local change=Upgraded
    if [[ "$current" == "$version" ]]; then
      change=Reinstalled
    elif older_than "$version" "$current"; then
      change=Downgraded
    fi
    if [[ "$change" == Reinstalled ]]; then
      info "Reinstalled Deco $version in $BIN_DIR/deco"
    else
      info "$change Deco from $current to $version in $BIN_DIR/deco"
    fi
  else
    info "Installed Deco $version to $BIN_DIR/deco"
  fi

  if [[ "$COMPLETION" == true ]]; then install_completion; fi
  check_path
}

main() {
  parse_args "$@"
  if [[ "$UNINSTALL" == true ]]; then
    uninstall
    return
  fi
  check_platform
  check_tools
  install_release
}

main "$@"
