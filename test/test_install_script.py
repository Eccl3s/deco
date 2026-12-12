"""Exercise tools/install.sh against a local fake release server.

The script sees only the tools linked into a private PATH, plus shims that fake
the platform (uname, getconf, ldd) and the signature tools (cosign, podman), so
the host's own Podman or cosign never take part. Each run is a new session
without a controlling terminal, unless a test drives the prompt through a pty.
"""
import glob
import hashlib
import http.server
import os
import pathlib
import pty
import select
import shutil
import subprocess
import sys
import signal
import tempfile
import threading
import time

script = str(pathlib.Path(sys.argv[1]).resolve())
IMAGE = 'ghcr.io/sigstore/cosign/cosign:v3.1.4@sha256:'
IDENTITY = 'https://github.com/Eccl3s/deco/.github/workflows/release.yml@refs/tags/v'
LATEST = '0.6.0'
# Where /latest redirects. GitHub sends it to /releases while every release is
# a prerelease, and to /tag/vLATEST once a full release exists.
latest_target = ['/tag/v' + LATEST]


def binary(version):
    return ('#!/bin/sh\n'
            f'case "$1" in --version) echo {version};; '
            f'completion) echo "complete -F _deco_{version.replace(".", "_")} deco";; '
            '*) exit 3;; esac\n')


def release(root, version, content=None, checksum_name=None):
    """Publish version under root/download/vVERSION, GitHub style."""
    name = f'deco-{version}-linux-x86_64'
    directory = root / 'download' / ('v' + version)
    directory.mkdir(parents=True)
    content = binary(version) if content is None else content
    published = binary(version)
    (directory / name).write_text(content)
    digest = hashlib.sha256(published.encode()).hexdigest()
    (directory / (name + '.sha256')).write_text(f'{digest}  {checksum_name or name}\n')
    (directory / (name + '.sigstore.json')).write_text('{}\n')


class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/latest':
            self.send_response(302)
            self.send_header('Location', latest_target[0])
            self.end_headers()
        elif self.path.startswith('/tag/') or self.path == '/releases':
            self.send_response(200)
            self.send_header('Content-Length', '0')
            self.end_headers()
        else:
            super().do_GET()

    def log_message(self, *args):
        pass


SHIMS = {
    'uname': '''#!/bin/sh
case "$1" in -s) echo "${FAKE_UNAME_S:-Linux}";; -m) echo "${FAKE_UNAME_M:-x86_64}";; esac
''',
    'getconf': '''#!/bin/sh
test "$1" = GNU_LIBC_VERSION || exit 1
test "${FAKE_GLIBC-glibc 2.39}" = none && exit 1
echo "${FAKE_GLIBC-glibc 2.39}"
''',
    'ldd': '''#!/bin/sh
echo "${FAKE_LDD:-ldd (GNU libc) 2.39}"
''',
    'cosign': '''#!/bin/sh
printf 'cosign %s\\n' "$*" >> "$FAKE_LOG"
test -f "$PWD/$(eval echo \\${$#})" || exit 9
test "${FAKE_COSIGN_RESULT:-ok}" = ok
''',
    'podman': '''#!/bin/sh
printf 'podman %s\\n' "$*" >> "$FAKE_LOG"
test "${FAKE_PODMAN_RESULT:-ok}" = ok
''',
}
TOOLS = ['bash', 'sh', 'curl', 'sha256sum', 'mktemp', 'install', 'sort', 'head',
         'chmod', 'mv', 'rm', 'mkdir', 'cat', 'env']


with tempfile.TemporaryDirectory(prefix='deco-install-test-') as directory:
    root = pathlib.Path(directory)
    server_root = root / 'server'
    for version in ['0.5.0', LATEST]:
        release(server_root, version)
    release(server_root, '0.7.0', content=binary('0.7.0') + '# tampered\n')
    release(server_root, '0.8.0', checksum_name='deco-0.8.0-linux-x86_64.tar.gz')
    release(server_root, '0.9.0', content='#!/bin/sh\necho 0.1.0\n')
    release(server_root, '1.0.0')
    (server_root / 'download/v1.0.0/deco-1.0.0-linux-x86_64.sigstore.json').unlink()
    # The checksum must match, so publish the wrong version deliberately.
    wrong = server_root / 'download/v0.9.0/deco-0.9.0-linux-x86_64'
    (wrong.parent / (wrong.name + '.sha256')).write_text(
        hashlib.sha256(wrong.read_bytes()).hexdigest() + '  ' + wrong.name + '\n')

    server = http.server.ThreadingHTTPServer(
        ('127.0.0.1', 0),
        lambda *a: Handler(*a, directory=str(server_root)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base_url = f'http://127.0.0.1:{server.server_address[1]}'

    tools = root / 'tools'
    tools.mkdir()
    for tool in TOOLS:
        found = shutil.which(tool)
        assert found, tool
        (tools / tool).symlink_to(found)
    shim_dirs = {}
    for name, text in SHIMS.items():
        shim = root / 'shims' / name
        shim.mkdir(parents=True)
        (shim / name).write_text(text)
        (shim / name).chmod(0o755)
        shim_dirs[name] = str(shim)

    home = root / 'home'
    bin_dir = home / '.local/bin'
    completion = home / '.local/share/bash-completion/completions/deco'
    tmp = root / 'tmp'
    tmp.mkdir()
    log = root / 'log'

    def environment(cosign=False, podman=True, extra_path=(), **fake):
        path = [shim_dirs[name] for name in ['uname', 'getconf', 'ldd']]
        if cosign:
            path.append(shim_dirs['cosign'])
        if podman:
            path.append(shim_dirs['podman'])
        path += [str(p) for p in extra_path]
        path.append(str(tools))
        env = {'PATH': ':'.join(path), 'HOME': str(home), 'TMPDIR': str(tmp),
               'FAKE_LOG': str(log), 'DECO_INSTALL_BASE_URL': base_url, 'LANG': 'C'}
        env.update({'FAKE_' + key.upper(): value for key, value in fake.items()})
        return env

    def run(*args, expected=0, **options):
        if log.exists():
            log.unlink()
        result = subprocess.run(['bash', script, *args], capture_output=True, text=True,
                                env=environment(**options), stdin=subprocess.DEVNULL,
                                start_new_session=True, timeout=60)
        assert result.returncode == expected, (args, options, result)
        assert list(tmp.iterdir()) == [], list(tmp.iterdir())
        if bin_dir.exists():
            assert [p.name for p in bin_dir.iterdir() if p.name.startswith('.')] == []
        return result

    def run_with_terminal(answer, *args, **options):
        """Run with a pty as the controlling terminal and answer the prompt."""
        if log.exists():
            log.unlink()
        env = environment(**options)
        pid, fd = pty.fork()
        if pid == 0:
            # Never fall through into the rest of the test as a second copy.
            try:
                os.execve(shutil.which('bash'), ['bash', script, *args], env)
            finally:
                os._exit(127)
        output = b''
        answered = False
        deadline = time.monotonic() + 30
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                os.kill(pid, signal.SIGKILL)
                os.waitpid(pid, 0)
                os.close(fd)
                raise AssertionError('install.sh timed out on the terminal; output so far:\n'
                                     + output.decode(errors='replace'))
            ready, _, _ = select.select([fd], [], [], remaining)
            if not ready:
                continue
            try:
                chunk = os.read(fd, 1024)
            except OSError:
                break
            if not chunk:
                break
            output += chunk
            if not answered and b'[y/N]' in output:
                os.write(fd, answer.encode() + b'\n')
                answered = True
        _, status = os.waitpid(pid, 0)
        os.close(fd)
        assert list(tmp.iterdir()) == [], list(tmp.iterdir())
        return os.waitstatus_to_exitcode(status), output.decode(errors='replace'), answered

    def installed():
        return subprocess.run([str(bin_dir / 'deco'), '--version'], capture_output=True,
                              text=True, check=True).stdout.strip()

    def logged():
        return log.read_text() if log.exists() else ''

    # The cases below run in order and share one HOME: each one starts from
    # what the previous one installed.

    # Usage errors exit 2 before anything else.
    for args in (['--bogus'], ['--version', '1.2'], ['--version'], ['--bin-dir', '']):
        assert 'deco installer: error:' in run(*args, expected=2).stderr
    assert 'Usage: install.sh' in run('--help').stdout

    # Unsupported systems stop with a message that points to building from source.
    for options, message in [
        ({'uname_s': 'Darwin'}, 'unsupported system: Darwin'),
        ({'uname_m': 'aarch64'}, 'unsupported architecture: aarch64'),
        ({'glibc': 'glibc 2.31'}, 'glibc 2.31 is too old'),
        ({'glibc': 'none', 'ldd': 'musl libc (x86_64)'}, 'musl libc'),
        # Without glibc, a musl loader also means musl. The script looks for
        # the host's own /lib/ld-musl-*, which some hosts (GitHub's Ubuntu
        # runners) have beside glibc, so expect what this host has.
        ({'glibc': 'none'},
         'musl libc' if glob.glob('/lib/ld-musl-*') else 'cannot find glibc'),
    ]:
        stderr = run(expected=1, **options).stderr
        assert message in stderr and 'from source' in stderr, (options, stderr)
        assert not bin_dir.exists()

    # A release older than the first standalone binary is refused.
    assert 'installs 0.5.0 or later' in run('--version', '0.4.1', expected=1).stderr

    # While every release is a prerelease, GitHub's /latest has no tag to give.
    latest_target[0] = '/releases'
    stderr = run(expected=1).stderr
    assert 'cannot read the latest release version' in stderr and '--version' in stderr, stderr
    assert not bin_dir.exists()
    latest_target[0] = '/tag/v' + LATEST

    # Latest release, no terminal and no cosign: checksum only, with a warning,
    # and the Podman shim is never run.
    result = run()
    assert installed() == LATEST
    assert f'Installed Deco {LATEST} to {bin_dir}/deco' in result.stdout, result
    assert 'Checksum verified.' in result.stdout
    assert 'signature was not checked' in result.stderr
    assert 'not on your PATH' in result.stderr
    assert logged() == ''

    # --quiet keeps warnings but drops progress messages.
    result = run('--quiet', '--force')
    assert result.stdout == '' and 'signature was not checked' in result.stderr, result

    # Rerunning the same version is a no-op; --force reinstalls it.
    result = run()
    assert 'already installed' in result.stdout and 'Downloading' not in result.stdout
    assert 'Reinstalled Deco ' + LATEST in run('--force').stdout

    # An explicit downgrade, then an upgrade, with completion.
    assert 'Downgraded Deco from 0.6.0 to 0.5.0' in run('--version', 'v0.5.0').stdout
    result = run('--version=0.6.0', '--completion')
    assert 'Upgraded Deco from 0.5.0 to 0.6.0' in result.stdout
    assert completion.read_text() == 'complete -F _deco_0_6_0 deco\n'

    # A tampered binary, a checksum file naming another file, and a binary that
    # reports the wrong version change nothing.
    before = (bin_dir / 'deco').read_bytes()
    for version, message in [('0.7.0', 'checksum mismatch'),
                             ('0.8.0', 'does not name'),
                             ('0.9.0', "reports version '0.1.0'")]:
        stderr = run('--version', version, expected=1).stderr
        assert message in stderr and (bin_dir / 'deco').read_bytes() == before, (version, stderr)

    # A missing release file is a failed download that changes nothing.
    stderr = run('--version', '1.0.0', expected=1).stderr
    assert 'download failed' in stderr and (bin_dir / 'deco').read_bytes() == before, stderr

    # An unwritable directory is refused before downloading (root could write).
    if os.geteuid() != 0:
        locked = root / 'locked'
        locked.mkdir(mode=0o555)
        stderr = run('--bin-dir', str(locked), expected=1).stderr
        assert 'is not writable; choose another directory' in stderr, stderr
        assert list(locked.iterdir()) == []

    # cosign, when installed, checks the signature with the release identity.
    result = run('--version', '0.5.0', cosign=True)
    assert 'Signature verified with cosign.' in result.stdout, result
    assert (f'--certificate-identity {IDENTITY}0.5.0 --certificate-oidc-issuer '
            'https://token.actions.githubusercontent.com deco-0.5.0-linux-x86_64') in logged()
    assert 'podman' not in logged()
    result = run('--version', '0.6.0', cosign=True, cosign_result='fail', expected=1)
    assert 'did not verify' in result.stderr and installed() == '0.5.0'

    # --require-signature fails when nothing can check the signature.
    for options in ({'podman': False}, {}):
        stderr = run('--version', '0.6.0', '--require-signature', expected=1, **options).stderr
        assert '--require-signature' in stderr and installed() == '0.5.0'

    # --cosign-container runs the pinned image without asking.
    result = run('--version', '0.6.0', '--cosign-container', '--require-signature')
    assert 'cosign container image' in result.stdout and installed() == '0.6.0'
    call = logged()
    assert call.startswith('podman run --rm --pull=missing --user 0:0'), call
    assert ':/work:ro,Z' in call and IMAGE in call and IDENTITY + '0.6.0' in call, call
    stderr = run('--version', '0.5.0', '--cosign-container', podman_result='fail',
                 expected=1).stderr
    assert 'cosign container image' in stderr and installed() == '0.6.0'

    # On a terminal the script asks first; 'n' falls back to the checksum only,
    # 'y' uses the container. --no-cosign-container never asks.
    code, output, answered = run_with_terminal('n', '--version', '0.5.0')
    assert code == 0 and answered and 'signature was not checked' in output, output
    assert installed() == '0.5.0' and logged() == ''
    code, output, answered = run_with_terminal('y', '--version', '0.6.0')
    assert code == 0 and answered and 'cosign container image' in output, output
    assert installed() == '0.6.0' and IMAGE in logged()
    code, output, answered = run_with_terminal('y', '--version', '0.5.0', '--no-cosign-container')
    assert code == 0 and not answered and logged() == '', output

    # Missing Podman is only a warning; --bin-dir installs elsewhere.
    other = root / 'other bin'
    result = run('--bin-dir', str(other), podman=False)
    assert 'Podman was not found' in result.stderr
    assert (other / 'deco').exists()

    # Another deco earlier on PATH is reported.
    result = run('--bin-dir', str(other), '--force', extra_path=[bin_dir, other])
    assert f'another deco at {bin_dir}/deco' in result.stderr, result.stderr

    # A binary that is not Deco is neither replaced nor uninstalled without
    # --force.
    (other / 'deco').write_text('#!/bin/sh\necho something else\n')
    stderr = run('--bin-dir', str(other), expected=1).stderr
    assert 'does not report a Deco version' in stderr
    stderr = run('--bin-dir', str(other), '--uninstall', expected=1).stderr
    assert 'not removed' in stderr and (other / 'deco').exists()
    run('--bin-dir', str(other), '--uninstall', '--force')
    assert not (other / 'deco').exists()

    # Uninstall removes the binary and completion, then is a no-op.
    result = run('--uninstall')
    assert not (bin_dir / 'deco').exists() and not completion.exists()
    assert "run 'deco remove'" in result.stdout
    assert 'not installed' in run('--uninstall').stdout

    server.shutdown()
print('install.sh checks passed')
