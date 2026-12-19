"""Opt-in live checks for moved, copied and symlinked projects.

DECO_TEST_IMAGE must name a local image with sh, sleep, touch and cat. Every
checked message is printed at the end, so its wording can be reviewed.
"""
import os
import pathlib
import shutil
import signal
import subprocess
import sys
import tempfile
import uuid

binary = str(pathlib.Path(sys.argv[1]).resolve())
# Keep trust records out of the developer's real state directory.
state_home = tempfile.TemporaryDirectory(prefix='deco-state-')
env = dict(os.environ, XDG_STATE_HOME=state_home.name)
image = os.environ.get('DECO_TEST_IMAGE')
if not image:
    raise SystemExit('Set DECO_TEST_IMAGE to an existing local image with sh and sleep')
prefix = ['podman', '--remote=false']
project = 'deco-moved-' + uuid.uuid4().hex[:12]
container = project + '-dev-container'
image_ref = project + '-dev-image:latest'
volume = project + '-cache'
transcript = []


def terminate(signum, frame):
    raise SystemExit(128 + signum)


signal.signal(signal.SIGTERM, terminate)


def podman(*args, check=True):
    return subprocess.run(prefix + list(args), check=check, capture_output=True, text=True, timeout=60)


def deco(root, *args, expected=0, label=None):
    # list takes no project; it is run with root None.
    selection = [] if root is None else ['--project-dir', str(root)]
    result = subprocess.run([binary] + selection + list(args), capture_output=True,
                            text=True, timeout=600, env=env, stdin=subprocess.DEVNULL)
    if result.returncode != expected:
        raise AssertionError(f'deco {" ".join(args)} in {root}: exit {result.returncode}, expected {expected}\n'
                             f'stdout:\n{result.stdout}\nstderr:\n{result.stderr}')
    if label:
        transcript.append((label, f'$ deco {" ".join(args)}  # exit {result.returncode}',
                           result.stdout + result.stderr))
    return result


def exists(kind, name):
    return podman(kind, 'exists', '--', name, check=False).returncode == 0


def root_label(kind, name):
    # Containers keep their labels under Config; images at the top level.
    field = '.Config.Labels' if kind == 'container' else '.Labels'
    found = podman(kind, 'inspect', '--format', '{{index ' + field + ' "dev.deco.project-root"}}', '--', name,
                   check=False)
    return found.stdout.strip() if found.returncode == 0 else None


def state():
    return podman('container', 'inspect', '--format', '{{.State.Status}}', '--', container).stdout.strip()


def in_volume(path):
    result = podman('run', '--rm', '--pull=never', '-v', f'{volume}:/cache', '--entrypoint', 'sh', '--', image,
                    '-c', f'cat /cache/{path} 2>/dev/null || true')
    return result.stdout


def write_project(root, name=project):
    (root / '.deco/build').mkdir(parents=True, exist_ok=True)
    (root / '.deco/build/Containerfile').write_text(f'FROM {image}\nCMD ["sleep", "infinity"]\n')
    (root / '.deco/config.toml').write_text(
        f'[project]\nname = "{name}"\n'
        '[build]\npull = false\n'
        '[[mounts.volumes]]\ntype = "volume"\n'
        f'source = "{volume}"\ntarget = "/cache"\n'
        '[hooks]\n'
        'post_create = "echo created >> /cache/post_create"\n'
        'pre_stop = "echo stopped >> /cache/pre_stop"\n')


podman('image', 'inspect', '--', image)
with tempfile.TemporaryDirectory(prefix='deco-moved-live-') as directory:
    base = pathlib.Path(directory).resolve()
    parent = base / 'parent'
    a = parent / 'a'
    b = base / 'b'
    try:
        write_project(a)
        deco(a, 'trust', '--yes')
        deco(a, 'assemble')
        assert state() == 'running'
        assert root_label('container', container) == str(a)
        assert in_volume('post_create') == 'created\n'
        podman('exec', '--', container, 'sh', '-c', 'echo kept > /cache/data')

        # 1. Move the project while its container is running.
        a.rename(b)
        result = deco(b, 'start', expected=5, label='untrusted after the move')
        assert f'approved at {a}, which no longer exists' in result.stderr, result.stderr
        result = deco(b, 'trust', '--show', label='trust --show after the move')
        assert 'Prior approval: ' + str(a) in result.stdout, result.stdout
        deco(b, 'trust', '--yes')
        result = deco(b, 'start', expected=4, label='start after the move')
        assert result.stderr == (f'deco: container {container} was left by this project at {a}, which no longer '
                                 'exists.\n  Run deco assemble to replace it, or deco stop --no-hooks to stop it.\n'), \
            result.stderr
        # list shows every managed container on the host: keep the header,
        # this project's row and the note.
        result = deco(None, 'list')
        rows = [line for line in result.stdout.splitlines()
                if 'PROJECT ROOT' in line or project in line or line.startswith('(missing)')]
        transcript.append(('list after the move (this project)', '$ deco list  # exit 0', '\n'.join(rows)))
        assert any(f'{a} (missing)' in row for row in rows), result.stdout
        assert rows[-1].startswith('(missing): the project root no longer exists.'), rows
        result = deco(b, 'info')
        owned = [line for line in result.stdout.splitlines() if line.lstrip().startswith('Owned:')]
        transcript.append(('info after the move (Owned lines)', '$ deco info  # exit 0', '\n'.join(owned)))
        assert owned == [f'  Owned:       no (left by this project at {a}, which no longer exists; run deco assemble)'] * 2, \
            owned
        result = deco(b, 'assemble', label='assemble after the move')
        assert f'left by this project at {a}, which no longer exists' in result.stdout + result.stderr
        assert state() == 'running'
        assert root_label('container', container) == str(b)
        assert root_label('image', image_ref) == str(b)
        # No hook ran in the old container; post_create ran in the new one; the
        # volume kept its data.
        assert in_volume('pre_stop') == '', in_volume('pre_stop')
        assert in_volume('post_create') == 'created\ncreated\n'
        assert in_volume('data') == 'kept\n'
        deco(b, 'start', label='start after assemble')

        # 2. Move it back: the old approval at a still matches, so no trust is
        # needed; stop --no-hooks stops the moved container.
        parent.mkdir(exist_ok=True)
        b.rename(a)
        result = deco(a, 'stop', '--no-hooks', label='stop --no-hooks after moving back')
        assert result.stdout == (f'Stopped {container}, left by this project at {b}, which no longer exists; '
                                 'no hooks were run.\n'), result.stdout
        assert state() == 'exited'
        deco(a, 'assemble', label='assemble after moving back')
        assert root_label('container', container) == str(a)
        assert in_volume('pre_stop') == ''
        assert in_volume('data') == 'kept\n'

        # 3. A symlink to the project resolves to the same root: nothing moved.
        link = base / 'link'
        link.symlink_to(a)
        deco(link, 'start', label='start through a symlink')
        assert root_label('container', container) == str(a)

        # 4. A copy next to the original: everything shared is reported at
        # once, and the original is left alone.
        copy = base / 'copy'
        shutil.copytree(a, copy, symlinks=True)
        deco(copy, 'trust', '--yes')
        for command in ['assemble', 'start', 'stop', 'remove']:
            result = deco(copy, command, expected=4, label=f'{command} in a copy')
            assert result.stderr.startswith(
                f'deco: container {container} and image {image_ref} belong to the copy of this project at {a}, '
                'which still exists or cannot be checked.\n'), result.stderr
            assert f'named volume {volume}' in result.stderr
            assert 'deco remove --keep-volumes in it' in result.stderr
        assert state() == 'running'
        assert root_label('container', container) == str(a)
        shutil.rmtree(copy)

        # 5. Renaming a parent directory moves the project too.
        renamed = base / 'renamed'
        parent.rename(renamed)
        moved = renamed / 'a'
        deco(moved, 'trust', '--yes')
        deco(moved, 'assemble', label='assemble after renaming the parent')
        assert root_label('container', container) == str(moved)
        assert in_volume('data') == 'kept\n'
        assert in_volume('pre_stop') == ''

        # Removing the project removes its volume too.
        deco(moved, 'remove', label='remove')
        assert not exists('container', container)
        assert not exists('image', image_ref)
        assert not exists('volume', volume)
    finally:
        found = podman('container', 'ls', '--all', '--quiet', '--filter', f'label=dev.deco.project={project}',
                       check=False).stdout.split()
        for cid in found:
            podman('rm', '--force', '--', cid, check=False)
        podman('image', 'rm', '--force', '--', image_ref, check=False)
        podman('volume', 'rm', '--force', '--', volume, check=False)

for label, command, output in transcript:
    print(f'== {label}\n{command}\n{output.rstrip()}\n')
print('Disposable Podman moved-project checks passed')
