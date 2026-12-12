"""Prepare a release: tagged source, the native executable, and release notes.

  prepare.py source TAG DIST
  prepare.py binary TAG DIST SOURCE_DIR
  prepare.py notes TAG OUTPUT REPOSITORY WORKFLOW_REF
"""
import hashlib
import pathlib
import re
import shutil
import subprocess
import sys


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def checksum(path):
    """Write PATH.sha256 in the format `sha256sum -c` reads."""
    path.with_name(path.name + '.sha256').write_text(
        hashlib.sha256(path.read_bytes()).hexdigest() + '  ' + path.name + '\n')


def changelog_section(text, version):
    """The body of the CHANGELOG.md section for VERSION and its compare link."""
    lines = text.splitlines()
    heading = re.compile(r'## \[' + re.escape(version) + r'\] - \d{4}-\d{2}-\d{2}')
    starts = [i for i, line in enumerate(lines) if heading.fullmatch(line)]
    if len(starts) != 1:
        raise SystemExit(f'CHANGELOG.md needs exactly one "## [{version}] - YYYY-MM-DD" section')
    body = []
    for line in lines[starts[0] + 1:]:
        if line.startswith('## [') or re.match(r'\[[^\]]+\]: ', line):
            break
        body.append(line)
    body = '\n'.join(body).strip()
    if not body:
        raise SystemExit(f'The CHANGELOG.md section for {version} is empty')
    link = re.search(r'^\[' + re.escape(version) + r'\]: (\S+)$', text, re.MULTILINE)
    return body, link.group(1) if link else None


def notes(version, repository, workflow_ref):
    body, link = changelog_section(pathlib.Path('CHANGELOG.md').read_text(), version)
    identity = f'https://github.com/{workflow_ref}'
    binary = f'deco-{version}-linux-x86_64'
    parts = [body]
    if link:
        parts.append(f'Full changes: {link}')
    parts.append(f'''## Install

The Linux x86_64 binary needs glibc 2.35 or newer and local Podman; Alpine and
other musl systems are unsupported.

```sh
curl -fsSL https://github.com/{repository}/releases/download/v{version}/install.sh | bash -s -- --version {version}
```

Or download `{binary}` and its checksum, then:

```sh
sha256sum -c {binary}.sha256
install -m 755 {binary} ~/.local/bin/deco
```

## Verify

Each artifact has a Sigstore bundle. Verify one with
[cosign](https://docs.sigstore.dev/cosign/system_config/installation/):

```sh
cosign verify-blob --bundle ARTIFACT.sigstore.json \\
  --certificate-identity {identity} \\
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \\
  ARTIFACT
```''')
    return '\n\n'.join(parts) + '\n'


def main():
    mode, tag = sys.argv[1:3]
    if not re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', tag):
        raise SystemExit('Expected a release tag such as v0.1.0')
    version = tag[1:]
    if mode == 'notes':
        output, repository, workflow_ref = sys.argv[3:6]
        pathlib.Path(output).write_text(notes(version, repository, workflow_ref))
        return
    out = pathlib.Path(sys.argv[3]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    if mode == 'source':
        tag_ref = 'refs/tags/' + tag
        assert run('git', 'rev-parse', tag_ref + '^{commit}') == run('git', 'rev-parse', 'HEAD')
        subprocess.run(['git', 'merge-base', '--is-ancestor', tag_ref, 'origin/main'], check=True)
        text = pathlib.Path('dune-project').read_text()
        assert re.search(r'\(version\s+' + re.escape(version) + r'\)', text)
        assert f'version: "{version}"' in pathlib.Path('deco.opam').read_text()
        # The release notes come from this section, so fail before building.
        changelog_section(pathlib.Path('CHANGELOG.md').read_text(), version)
        artifact = out / f'deco-{version}.tar.gz'
        subprocess.run(['git', 'archive', '--format=tar.gz', f'--prefix=deco-{version}/', '-o', str(artifact), tag_ref], check=True)
        installer = out / 'install.sh'
        shutil.copyfile('tools/install.sh', installer)
        installer.chmod(0o755)
    elif mode == 'binary':
        source = pathlib.Path(sys.argv[4]).resolve()
        binary = source / '_build/default/bin/deco.exe'
        assert run(str(binary), '--version') == version
        assert 'X86-64' in run('readelf', '-h', str(binary)).upper()
        symbols = re.findall(r'GLIBC_(\d+)\.(\d+)', run('readelf', '--version-info', str(binary)))
        assert symbols and max((int(a), int(b)) for a, b in symbols) <= (2, 35), symbols
        dependencies = run('ldd', str(binary))
        allowed = {'linux-vdso.so.1', 'libc.so.6', 'libm.so.6', 'libpthread.so.0', 'libdl.so.2', 'librt.so.1', 'ld-linux-x86-64.so.2'}
        for line in dependencies.splitlines():
            assert pathlib.Path(line.split()[0]).name in allowed, dependencies
            assert 'not found' not in line, dependencies
        # Published on its own; install.sh and manual installs use it as is.
        artifact = out / f'deco-{version}-linux-x86_64'
        shutil.copyfile(binary, artifact)
        artifact.chmod(0o755)
        subprocess.run(['strip', str(artifact)], check=True)
        assert run(str(artifact), '--version') == version
    else:
        raise SystemExit('Expected source, binary or notes')
    checksum(artifact)
    print(artifact)


main()
