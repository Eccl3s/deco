"""Opt-in removal integration test; only uniquely labelled child images and uniquely named volumes are deleted."""
import json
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
base = os.environ.get('DECO_TEST_IMAGE')
if not base:
    raise SystemExit('Set DECO_TEST_IMAGE to a local image supporting sleep')
prefix = ['podman', '--remote=false']

def podman(*args, check=True):
    result = subprocess.run(prefix + list(args), capture_output=True, text=True, timeout=60)
    if check and result.returncode:
        raise RuntimeError((args, result.stderr))
    return result

base_id = podman('image', 'inspect', '--format', '{{.Id}}', '--', base).stdout.strip()
containers = []
images = set()
volumes = []

def terminate(signum, frame):
    raise SystemExit(128 + signum)

signal.signal(signal.SIGTERM, terminate)
with tempfile.TemporaryDirectory(prefix='deco-remove-live-') as directory:
    root = pathlib.Path(directory).resolve()
    (root / '.deco/build').mkdir(parents=True)
    project = 'deco-remove-' + uuid.uuid4().hex
    image_name = 'localhost/' + project
    labels = ['--label', 'dev.deco.managed=true', '--label', 'dev.deco.project=' + project,
              '--label', 'dev.deco.project-root=' + str(root)]
    def config(name):
        # Approve each configuration, including the Containerfile build() wrote.
        (root / '.deco/config.toml').write_text(f'[project]\nname="{project}"\n[image]\nname="{image_name}"\n[container]\nname="{name}"\n')
        subprocess.run([binary, '--project-dir', str(root), 'trust', '--yes'], check=True, capture_output=True, timeout=60, env=env)
    def build():
        path = root / '.deco/build/Containerfile'
        path.write_text('FROM ' + base_id + '\n')
        podman('build', '--pull=never', '--network=none', '--tag', image_name + ':latest',
               *labels, '--file', str(path), str(path.parent))
        iid = podman('image', 'inspect', '--format', '{{.Id}}', image_name).stdout.strip()
        assert iid != base_id
        images.add(iid)
        return iid
    def create(managed=True):
        name = project + '-' + uuid.uuid4().hex
        cid = podman('create', '--init', '--name', name, '--pull=never',
                     *(labels if managed else ['--label', 'dev.deco.managed=false']), '--entrypoint', 'sleep', '--', image_name, '300').stdout.strip()
        containers.append(cid)
        podman('start', '--', cid)
        return name, cid
    def remove(expected, *args):
        result = subprocess.run([binary, '--project-dir', str(root), 'remove', *args], capture_output=True, text=True, timeout=60, env=env)
        assert result.returncode == expected, result
        return result
    def exists(kind, ref):
        return podman(kind, 'exists', '--', ref, check=False).returncode == 0
    def deco(expected, *args):
        result = subprocess.run([binary, '--project-dir', str(root), *args], capture_output=True, text=True, timeout=300, env=env)
        assert result.returncode == expected, result
        return result
    def volume_config(name, volume):
        # A long-running command, since Deco starts the image's own.
        (root / '.deco/build/Containerfile').write_text('FROM ' + base_id + '\nCMD ["sleep", "infinity"]\n')
        (root / '.deco/config.toml').write_text(
            f'[project]\nname="{project}"\n[image]\nname="{image_name}"\n[container]\nname="{name}"\n'
            f'[[mounts.volumes]]\nsource="{volume}"\ntarget="/data"\ntype="volume"\n')
        deco(0, 'trust', '--yes')
    def marker(present):
        test = 'test -e /data/marker' if present else 'test ! -e /data/marker'
        deco(0, 'exec', '--', 'sh', '-c', test)
    def limits_config(name, limits):
        (root / '.deco/config.toml').write_text(
            f'[project]\nname="{project}"\n[image]\nname="{image_name}"\n[container]\nname="{name}"\n'
            f'[container.resources]\n{limits}')
        deco(0, 'trust', '--yes')
    def host_config(name):
        return json.loads(podman('container', 'inspect', '--', name).stdout)[0]['HostConfig']
    def built():
        if exists('image', image_name):
            images.add(podman('image', 'inspect', '--format', '{{.Id}}', image_name).stdout.strip())
    try:
        iid = build()
        name,cid = create(); config(name)
        remove(0, '--keep-image'); assert not exists('container',cid) and exists('image',iid)
        name,cid = create(); config(name)
        _,dependent = create(False)
        result=remove(4)
        assert dependent in result.stderr and not exists('container',cid) and exists('image',iid)
        assert podman('container','inspect','--format','{{.State.Status}}',dependent).stdout.strip()=='running'
        podman('stop','--',dependent)
        remove(4)
        assert podman('container','inspect','--format','{{.State.Status}}',dependent).stdout.strip()=='exited'
        podman('container','rm','--',dependent)
        remove(0); remove(0); assert not exists('image',iid)
        # --force names the running dependent Deco does not manage, stops and
        # removes it, then removes the image; with --keep-image it is a usage
        # error that changes nothing.
        iid=build(); name,cid=create(); config(name)
        _,dependent=create(False)
        remove(2,'--force','--keep-image')
        assert exists('container',cid) and exists('container',dependent) and exists('image',iid)
        result=remove(0,'--force')
        assert f'container {dependent} ' in result.stdout and 'is not managed by Deco.' in result.stdout, result
        assert not exists('container',cid) and not exists('container',dependent) and not exists('image',iid)
        iid=build(); name,cid=create(); config(name)
        remove(0); assert not exists('container',cid) and not exists('image',iid)
        iid=build(); name,cid=create(False); config(name)
        remove(4,'--keep-image')
        assert exists('container',cid) and exists('image',iid)
        # The volume checks build their own image with a long-running command.
        podman('container','rm','--force','--',cid); podman('image','rm','--',iid)
        # Named volumes: created with ownership labels, kept by refresh,
        # emptied by refresh --volumes, kept by remove --keep-volumes and
        # removed by remove.
        volume = project + '-data'; volumes.append(volume)
        name = project + '-volumes'; containers.append(name)
        volume_config(name, volume)
        deco(0, 'assemble'); built()
        found = podman('volume', 'inspect', '--format', '{{json .Labels}}', '--', volume).stdout
        for label in ('"dev.deco.managed":"true"', '"dev.deco.project":"' + project + '"'):
            assert label in found, found
        assert 'dev.deco.user-identity' not in found, found
        deco(0, 'exec', '--', 'sh', '-c', 'touch /data/marker')
        deco(0, 'refresh'); built(); marker(True)
        # A volume another container uses is refused before anything changes.
        other = project + '-other'
        containers.append(podman('create', '--name', other, '--pull=never', '--label', 'dev.deco.managed=false',
                                 '--volume', volume + ':/x', '--entrypoint', 'sleep', '--', base_id, '300').stdout.strip())
        for args in (['remove'], ['refresh', '--volumes']):
            result = deco(4, *args)
            assert volume in result.stderr and other in result.stderr, result
            assert exists('container', name) and exists('volume', volume)
        marker(True)
        podman('container', 'rm', '--', other)
        result = deco(0, 'refresh', '--volumes'); built()
        assert 'Removed volume ' + volume + ' (--volumes)' in result.stdout, result
        marker(False)
        assert 'dev.deco.managed' in podman('volume', 'inspect', '--format', '{{json .Labels}}', '--', volume).stdout
        deco(0, 'exec', '--', 'sh', '-c', 'touch /data/marker')
        result = deco(0, 'remove', '--keep-volumes', '--keep-image')
        assert 'Volume removal skipped (--keep-volumes).' in result.stdout, result
        assert not exists('container', name) and exists('volume', volume)
        deco(0, 'assemble'); marker(True)
        result = deco(0, 'remove')
        assert 'Removed volume ' + volume in result.stdout, result
        assert not exists('container', name) and not exists('volume', volume) and not exists('image', image_name)
        # An existing volume without this project's labels is a conflict.
        podman('volume', 'create', '--', volume)
        result = deco(4, 'assemble')
        assert volume in result.stderr, result
        assert not exists('container', name)
        result = deco(4, 'remove', '--keep-volumes')
        assert volume in result.stderr and exists('volume', volume), result
        # A moved project: assemble at one location, copy the project to
        # another, and recover from there. While the old copy exists,
        # remove --force refuses its resources; once it is gone, it removes
        # the container, volume and image, but --keep-volumes cannot keep the
        # volume.
        with tempfile.TemporaryDirectory(prefix='deco-moved-live-') as parent:
            parent = pathlib.Path(parent).resolve()
            old, new = parent / 'old', parent / 'new'
            (old / '.deco/build').mkdir(parents=True)
            moved_name = project + '-moved'; containers.append(moved_name)
            moved_volume = project + '-moved-data'; volumes.append(moved_volume)
            moved_image = image_name + '-moved'
            (old / '.deco/build/Containerfile').write_text('FROM ' + base_id + '\nCMD ["sleep", "infinity"]\n')
            (old / '.deco/config.toml').write_text(
                f'[project]\nname="{project}"\n[image]\nname="{moved_image}"\n[container]\nname="{moved_name}"\n'
                f'[[mounts.volumes]]\nsource="{moved_volume}"\ntarget="/data"\ntype="volume"\n')
            def at(where, expected, *args):
                result = subprocess.run([binary, '--project-dir', str(where), *args], capture_output=True, text=True, timeout=300, env=env)
                assert result.returncode == expected, result
                return result
            at(old, 0, 'trust', '--yes')
            try:
                at(old, 0, 'assemble')
            finally:
                if exists('image', moved_image):
                    images.add(podman('image', 'inspect', '--format', '{{.Id}}', moved_image).stdout.strip())
            moved_iid = podman('image', 'inspect', '--format', '{{.Id}}', moved_image).stdout.strip()
            def all_exist():
                return exists('container', moved_name) and exists('volume', moved_volume) and exists('image', moved_iid)
            shutil.copytree(old, new, symlinks=True)
            at(new, 0, 'trust', '--yes')
            result = at(new, 4, 'remove', '--force')
            assert 'still exists or cannot be checked' in result.stderr and result.stdout == '', result
            assert all_exist()
            shutil.rmtree(old)
            result = at(new, 4, 'assemble')
            assert 'deco remove --force' in result.stderr, result
            result = at(new, 4, 'remove', '--force', '--keep-volumes')
            assert '--keep-volumes cannot keep it' in result.stderr and result.stdout == '', result
            assert all_exist()
            result = at(new, 0, 'remove', '--force')
            for kind, ref in (('container', moved_name), ('volume', moved_volume), ('image', moved_image + ':latest')):
                assert f'Removing {kind} {ref} left by this project at {old}, which no longer exists' in result.stdout, result
            assert 'its data is lost.' in result.stdout, result
            assert not exists('container', moved_name) and not exists('volume', moved_volume) and not exists('image', moved_iid)
        # Resource limits are applied when Podman can apply them, and refused
        # before anything is built or created when it cannot. What it can
        # apply depends on the host's cgroup controllers.
        host = json.loads(podman('info', '--format', 'json').stdout)['host']
        rootless_v1 = host.get('security', {}).get('rootless') and host.get('cgroupVersion') == 'v1'
        def usable(controller):
            return not rootless_v1 and controller in (host.get('cgroupControllers') or [])
        name = project + '-limits'; containers.append(name)
        if usable('memory') and usable('pids'):
            limits_config(name, 'memory="64m"\npids=128\n')
            deco(0, 'assemble'); built()
            applied = host_config(name)
            assert applied['Memory'] == 64 * 1024 * 1024 and applied['PidsLimit'] == 128, applied
            # A changed limit makes the container incompatible until refreshed.
            limits_config(name, 'memory="64m"\npids=256\n')
            result = deco(4, 'exec', '--', 'true')
            assert 'deco refresh' in result.stderr, result
            deco(0, 'refresh', '--keep-image')
            assert host_config(name)['PidsLimit'] == 256
            deco(0, 'remove')
            assert not exists('container', name) and not exists('image', image_name)
        else:
            print('Skipped applied memory and pids limits: controllers unavailable')
        limits_config(name, 'cpus=1\n')
        if usable('cpu'):
            deco(0, 'assemble'); built()
            assert host_config(name)['NanoCpus'] == 1_000_000_000
            deco(0, 'remove')
        else:
            for command in ('validate', 'assemble', 'refresh'):
                result = deco(2, command)
                assert 'container.resources.cpus' in result.stderr and 'cpu cgroup controller' in result.stderr, result
            assert not exists('container', name) and not exists('image', image_name)
    finally:
        failures=[]
        for cid in reversed(containers):
            if exists('container',cid):
                result=podman('container','rm','--force','--',cid,check=False)
                if result.returncode: failures.append(result.stderr)
        for volume in volumes:
            if exists('volume',volume):
                result=podman('volume','rm','--force','--',volume,check=False)
                if result.returncode: failures.append(result.stderr)
        for iid in images:
            if exists('image',iid):
                result=podman('image','rm','--no-prune','--',iid,check=False)
                if result.returncode: failures.append(result.stderr)
        assert exists('image',base_id), 'Supplied base image disappeared'
        if failures: raise RuntimeError(failures)
print('Disposable Podman removal checks passed')
