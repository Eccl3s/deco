"""Exercise packaging with a read-only input; ABI tools are isolated fixtures."""
import hashlib
import os
import pathlib
import stat
import subprocess
import sys
import tempfile

prepare = str(pathlib.Path(sys.argv[1]).resolve())
with tempfile.TemporaryDirectory(prefix='deco-package-test-') as directory:
    root = pathlib.Path(directory)
    source = root / 'source'
    binary = source / '_build/default/bin/deco.exe'
    binary.parent.mkdir(parents=True)
    binary.write_text('#!/bin/sh\necho 0.1.0\n')
    binary.chmod(0o555)
    (source / 'LICENSE').write_text('test license')
    tools = root / 'tools'
    tools.mkdir()
    for name in ['readelf', 'ldd', 'strip']:
        path = tools / name
        path.write_text('#!' + sys.executable + '\n' + '''
import os, pathlib, stat, sys
name=pathlib.Path(sys.argv[0]).name
if name=='readelf': print('Advanced Micro Devices X86-64' if sys.argv[1]=='-h' else 'GLIBC_2.35')
elif name=='ldd': print('libc.so.6 => /lib/libc.so.6 (0x123)')
else:
    target=pathlib.Path(sys.argv[1])
    assert stat.S_IMODE(target.stat().st_mode)==0o755
    with target.open('a') as output: output.write('# stripped fixture\\n')
''')
        path.chmod(0o755)
    dist = root / 'dist'
    subprocess.run([sys.executable, prepare, 'binary', 'v0.1.0', str(dist), str(source)],
                   env=dict(os.environ, PATH=str(tools) + ':' + os.environ['PATH']), check=True)
    assert stat.S_IMODE(binary.stat().st_mode) == 0o555
    # The binary is published on its own, stripped and executable, with a
    # checksum that sha256sum -c accepts; there is no archive.
    published = dist / 'deco-0.1.0-linux-x86_64'
    assert stat.S_IMODE(published.stat().st_mode) == 0o755
    assert b'stripped fixture' in published.read_bytes()
    assert (published.with_name(published.name + '.sha256').read_text()
            == hashlib.sha256(published.read_bytes()).hexdigest() + '  ' + published.name + '\n')
    subprocess.run(['sha256sum', '--check', '--status', published.name + '.sha256'], cwd=dist, check=True)
    assert sorted(p.name for p in dist.iterdir()) == [published.name, published.name + '.sha256']

    # Source: a tagged checkout yields the source archive and install.sh, and
    # fails early without a changelog section for the version.
    repo = root / 'repo'
    (repo / 'tools').mkdir(parents=True)
    (repo / 'tools/install.sh').write_text('#!/usr/bin/env bash\necho install\n')
    (repo / 'dune-project').write_text('(lang dune 3.0)\n(version 0.2.0)\n')
    (repo / 'deco.opam').write_text('version: "0.2.0"\n')
    changelog = repo / 'CHANGELOG.md'
    changelog.write_text('''# Changelog

## [Unreleased]

## [0.2.0] - 2026-12-01

The second release.

### Added

- A feature.

## [0.1.0] - 2026-11-01

The first release.

[Unreleased]: https://example.test/compare/v0.2.0...HEAD
[0.2.0]: https://example.test/compare/v0.1.0...v0.2.0
[0.1.0]: https://example.test/releases/tag/v0.1.0
''')
    git = ['git', '-c', 'user.name=t', '-c', 'user.email=t@example.test', '-c', 'commit.gpgsign=false', '-c', 'tag.gpgsign=false']
    subprocess.run(['git', 'init', '-q', '-b', 'main', str(repo)], check=True)
    subprocess.run(git + ['add', '.'], cwd=repo, check=True)
    subprocess.run(git + ['commit', '-qm', 'release'], cwd=repo, check=True)
    subprocess.run(git + ['tag', 'v0.2.0'], cwd=repo, check=True)
    subprocess.run(['git', 'update-ref', 'refs/remotes/origin/main', 'HEAD'], cwd=repo, check=True)
    source_dist = root / 'source-dist'
    subprocess.run([sys.executable, prepare, 'source', 'v0.2.0', str(source_dist)], cwd=repo, check=True,
                   stdout=subprocess.DEVNULL)
    assert sorted(p.name for p in source_dist.iterdir()) == ['deco-0.2.0.tar.gz', 'deco-0.2.0.tar.gz.sha256', 'install.sh']
    installer = source_dist / 'install.sh'
    assert installer.read_text() == (repo / 'tools/install.sh').read_text()
    assert stat.S_IMODE(installer.stat().st_mode) == 0o755

    # Notes: the changelog section, its compare link, then install and verify
    # instructions naming this version and the signing workflow.
    notes = root / 'notes.md'
    workflow = 'owner/deco/.github/workflows/release.yml@refs/tags/v0.2.0'
    subprocess.run([sys.executable, prepare, 'notes', 'v0.2.0', str(notes), 'owner/deco', workflow], cwd=repo, check=True)
    text = notes.read_text()
    assert text.startswith('The second release.\n\n### Added\n\n- A feature.\n\nFull changes: https://example.test/compare/v0.1.0...v0.2.0\n'), text
    assert 'The first release' not in text and '[Unreleased]' not in text
    assert 'https://github.com/owner/deco/releases/download/v0.2.0/install.sh | bash -s -- --version 0.2.0' in text
    assert 'sha256sum -c deco-0.2.0-linux-x86_64.sha256' in text
    assert '--certificate-identity https://github.com/' + workflow in text
    assert 'glibc 2.35' in text
    # The oldest section ends at the link references.
    subprocess.run([sys.executable, prepare, 'notes', 'v0.1.0', str(notes), 'owner/deco', workflow], cwd=repo, check=True)
    assert notes.read_text().startswith('The first release.\n\nFull changes: https://example.test/releases/tag/v0.1.0\n')

    # A version without a section, or with an empty one, fails in both modes.
    for content in [changelog.read_text().replace('## [0.2.0] - 2026-12-01', '## [0.2.1] - 2026-12-01'),
                    changelog.read_text().replace('The second release.\n\n### Added\n\n- A feature.\n', '')]:
        changelog.write_text(content)
        subprocess.run(git + ['commit', '-qam', 'edit'], cwd=repo, check=True)
        subprocess.run(git + ['tag', '-f', 'v0.2.0'], cwd=repo, check=True, stdout=subprocess.DEVNULL)
        subprocess.run(['git', 'update-ref', 'refs/remotes/origin/main', 'HEAD'], cwd=repo, check=True)
        for args in (['notes', 'v0.2.0', str(notes), 'owner/deco', workflow], ['source', 'v0.2.0', str(root / 'unused')]):
            result = subprocess.run([sys.executable, prepare, *args], cwd=repo, capture_output=True, text=True)
            assert result.returncode != 0 and 'CHANGELOG.md' in result.stderr, (args, result)
print('Release packaging and notes checks passed')
