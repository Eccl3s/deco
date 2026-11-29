"""Opt-in default Debian workflow; builds/pulls the unchanged template image."""
import datetime
import json
import os
import pathlib
import pty
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import tomllib

binary=str(pathlib.Path(sys.argv[1]).resolve())
# Keep trust records out of the developer's real state directory.
state_home=tempfile.TemporaryDirectory(prefix='deco-state-')
env=dict(os.environ,XDG_STATE_HOME=state_home.name)
prefix=['podman','--remote=false']
def podman(*args, check=True):
    return subprocess.run(prefix+list(args),check=check,capture_output=True,text=True,timeout=60)
def terminate(signum,frame):
    raise SystemExit(128+signum)
signal.signal(signal.SIGTERM,terminate)
with tempfile.TemporaryDirectory(prefix='deco-debian-workflow-') as directory:
    root=pathlib.Path(directory).resolve()
    def deco(*args,cwd=None,check=True):
        return subprocess.run([binary]+list(args),check=check,capture_output=True,text=True,timeout=600,cwd=cwd,env=env)
    deco('init',str(root))
    # Init normalises the basename differently per resource, so read the names it wrote.
    config=tomllib.loads((root/'.deco/config.toml').read_text())
    name=config['project']['name']
    container=config['container']['name']
    image=config['image']['name']+':'+config['image'].get('tag','latest')
    def listed():
        # Run outside the project: list must not need one. Other projects'
        # managed containers may exist on this host, so keep only ours.
        result=subprocess.run([binary,'list','--format','json'],check=True,capture_output=True,text=True,timeout=60,cwd='/',env=env)
        assert result.stderr=='' and result.stdout.endswith(']\n'),result
        return [e for e in json.loads(result.stdout) if e['project_root']==str(root)]
    def info(*args,cwd=None):
        # Read the report outside the project unless a directory is given.
        result=deco(*args,'info','--format','json',cwd=cwd or '/')
        assert result.stderr=='' and result.stdout.endswith('}\n'),result
        return json.loads(result.stdout)
    def created(report,kind):
        # UTC, second precision, and not after now.
        text=report[kind]['created']
        assert text.endswith('Z') and '.' not in text,report
        when=datetime.datetime.strptime(text,'%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=datetime.timezone.utc)
        assert when<=datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(seconds=5),report
    originals={p:p.read_bytes() for p in (root/'.deco/config.toml',root/'.deco/build/Containerfile')}
    try:
        result=deco('--project-dir',str(root),'validate')
        # Every setting the templates enable is applied, so none is ignored.
        assert 'Ignored planned settings' not in result.stdout,result.stdout
        assert 'pasta' not in result.stdout and 'ALL' not in result.stdout
        deco('--project-dir',str(root),'assemble','--dry-run')
        deco('--project-dir',str(root),'assemble')
        result=deco('--project-dir',str(root),'exec','--','/bin/sh','-c','id -un; pwd; printf verified > .deco-workflow-proof')
        assert result.stdout.splitlines()==['dev','/workspace'],result.stdout
        assert (root/'.deco-workflow-proof').read_text()=='verified'
        # cap_drop = ["ALL"] empties the capability bounding set.
        result=deco('--project-dir',str(root),'exec','--','/bin/sh','-c','grep ^CapBnd: /proc/self/status')
        assert result.stdout.split()==['CapBnd:','0000000000000000'],result.stdout
        def network_mode():
            return podman('container','inspect','--format','{{.HostConfig.NetworkMode}}','--',container).stdout.strip()
        def running():
            return podman('container','inspect','--format','{{.State.Status}}','--',container).stdout.strip()=='running'
        def ids():
            return (podman('container','inspect','--format','{{.Id}}','--',container).stdout.strip(),
                    podman('image','inspect','--format','{{.Id}}','--',image).stdout.strip())
        # list reports the running container with full IDs and its labels.
        container_id,image_id=ids()
        [entry]=listed()
        assert entry=={'project':name,'project_root':str(root),'container':container,
                       'container_id':container_id,'state':'running',
                       'image':entry['image'],'image_id':image_id},entry
        assert entry['image'].endswith(image),entry
        # info reports the owned, compatible, running environment.
        report=info('--project-dir',str(root))
        assert report['project']=={'name':name,'description':config['project']['description'],
                                   'root':str(root),'config':str(root/'.deco/config.toml')},report
        assert report['podman']['available'] is True and report['podman']['version'],report
        assert {k:report['image'][k] for k in ('id','exists','owned')}=={'id':image_id,'exists':True,'owned':True},report
        assert {k:report['container'][k] for k in ('id','exists','state','podman_state','owned','compatible','incompatibilities')}=={
            'id':container_id,'exists':True,'state':'running','podman_state':'running',
            'owned':True,'compatible':True,'incompatibilities':[]},report
        created(report,'image'); created(report,'container')
        assert report['runtime']=={'user_mode':'keep-id','workdir':'/workspace','shell':'bash'},report
        assert report['security']=={'privileged':False,'devices':[],'cap_add':[],
                                    'cap_drop':['ALL'],'security_options':[]},report
        # The template's pasta networking is applied, not just reported.
        assert report['network']=={'mode':'pasta','dns':[]} and report['dns']==[],report
        assert network_mode()=='pasta'
        # .deco is mounted read-only over the workspace; the project has no .git.
        assert report['protection']=={'deco':'protected','git':'not-applicable'},report
        assert report['mounts']==[{'source':str(root),'target':'/workspace','type':'bind',
                                   'readonly':False,'relabel':'private','protected':False},
                                  {'source':str(root/'.deco'),'target':'/workspace/.deco','type':'bind',
                                   'readonly':True,'relabel':'none','protected':True}],report
        human=deco('info',cwd=root).stdout
        assert container_id in human and ' UTC (' in human and 'Compatible:  yes' in human,human
        assert '\x1b' not in human and 'Ignored planned settings' not in human,human
        table=subprocess.run([binary,'list'],check=True,capture_output=True,text=True,timeout=60,cwd='/',env=env).stdout
        assert container in table and str(root) in table and '\x1b' not in table,table
        # --project selects the listed project by name from an unrelated directory,
        # before or after the command; the lookup and dry runs only read Podman.
        result=deco('-p',name,'exec','--','/bin/sh','-c','pwd; cat .deco-workflow-proof',cwd='/')
        assert result.stdout.splitlines()==['/workspace','verified'],result.stdout
        result=deco('validate','--project',name,cwd='/')
        assert str(root/'.deco/config.toml') in result.stdout,result.stdout
        result=deco('stop','-p',name,'--dry-run',cwd='/')
        assert 'Stop preview' in result.stdout and running(),result.stdout
        # A real stop through --project still passes the ownership checks.
        result=deco('stop','-p',name,cwd='/')
        assert result.stdout=='Stopped '+container+'\n',result.stdout
        [entry]=listed()
        assert entry['container_id']==container_id and entry['state']=='exited',entry
        # info finds the project by name and reports the stopped container.
        report=info('-p',name)
        assert report['project']['root']==str(root),report
        assert report['container']['state']=='stopped' and report['container']['podman_state']=='exited',report
        assert report['container']['id']==container_id and report['container']['compatible'] is True,report
        # start previews without changing anything, then restarts the same
        # container by name from an unrelated directory; repeating it is a no-op.
        result=deco('start','-p',name,'--dry-run',cwd='/')
        assert 'Start preview' in result.stdout and not running(),result.stdout
        result=deco('-p',name,'start',cwd='/')
        assert result.stdout=='Started '+container+'\n',result.stdout
        assert running() and ids()[0]==container_id
        result=deco('start','--project',name,cwd='/')
        assert result.stdout=='Already running: '+container+'\n',result.stdout
        assert ids()[0]==container_id
        # --keep-image recreates the container from the same image.
        before_container,before_image=ids()
        result=deco('--project-dir',str(root),'refresh','--keep-image')
        assert 'Kept image '+image in result.stdout,result.stdout
        kept_container,kept_image=ids()
        assert kept_container!=before_container and kept_image==before_image and running()
        # A full refresh rebuilds (possibly from cache, so the ID may match) and recreates.
        result=deco('--project-dir',str(root),'refresh')
        assert 'Rebuilt image '+image in result.stdout,result.stdout
        refreshed_container,_=ids()
        assert refreshed_container!=kept_container and running()
        result=deco('--project-dir',str(root),'exec','--','/bin/sh','-c','id -un; pwd; cat .deco-workflow-proof')
        assert result.stdout.splitlines()==['dev','/workspace','verified'],result.stdout
        [entry]=listed()
        assert entry['container_id']==refreshed_container and entry['state']=='running',entry
        # Environment: literal values and an env file reach the container,
        # values never appear in previews or reports, and a changed
        # environment needs a refresh while editing the env file does not.
        config_path=root/'.deco/config.toml'
        env_file=root/'.deco-env'
        env_file.write_text('FROM_FILE=file value\nSHARED=from-file\n')
        text=originals[config_path].decode()
        assert text.count('[container]\n')==1,text
        config_path.write_text(text.replace('[container]\n','[container]\nenv_files = [".deco-env"]\n')
            +'\n[container.environment]\nLITERAL = "$HOME; $(false)"\nSHARED = "from-config"\n')
        result=deco('--project-dir',str(root),'validate')
        assert 'environment' not in result.stdout and 'env_files' not in result.stdout,result.stdout
        result=deco('--project-dir',str(root),'trust','--yes')
        assert '$(false)' not in result.stdout and 'from-config' not in result.stdout,result.stdout
        result=deco('--project-dir',str(root),'exec','--','true',check=False)
        assert result.returncode==4 and 'run deco refresh' in result.stderr,result
        result=deco('--project-dir',str(root),'refresh','--keep-image','--dry-run')
        assert "--env 'LITERAL=<hidden>'" in result.stdout and '--env-file '+str(env_file) in result.stdout,result.stdout
        assert '$(false)' not in result.stdout and 'from-config' not in result.stdout,result.stdout
        deco('--project-dir',str(root),'refresh','--keep-image')
        def container_env():
            result=deco('--project-dir',str(root),'exec','--','env')
            return dict(line.split('=',1) for line in result.stdout.splitlines() if '=' in line)
        variables=container_env()
        # --env overrides the env file whatever their order.
        assert variables['LITERAL']=='$HOME; $(false)' and variables['SHARED']=='from-config',variables
        assert variables['FROM_FILE']=='file value',variables
        report=info('--project-dir',str(root))
        assert report['environment']=={'variables':['LITERAL','SHARED'],'env_files':[str(env_file)]},report
        assert report['container']['compatible'] is True,report
        human=deco('info',cwd=root).stdout
        assert '$(false)' not in human and 'from-config' not in human and 'file value' not in human,human
        env_file.write_text('FROM_FILE=edited\n')
        assert container_env()['FROM_FILE']=='file value'
        # Restoring the original configuration restores its earlier approval;
        # the container then needs recreating without the environment.
        config_path.write_bytes(originals[config_path]); env_file.unlink()
        deco('--project-dir',str(root),'refresh','--keep-image')
        assert 'LITERAL' not in container_env()
        # Workspace protection: .deco is read-only in the container while the
        # rest of the workspace stays writable.
        def in_container(script):
            return deco('--project-dir',str(root),'exec','--','/bin/sh','-c',script,check=False)
        result=in_container('echo tampered >> .deco/config.toml')
        assert result.returncode!=0,result
        assert in_container('touch .deco/planted').returncode!=0
        assert not (root/'.deco/planted').exists()
        assert config_path.read_bytes()==originals[config_path]
        result=in_container('printf ok > .deco-writable && cat .deco-writable')
        assert result.returncode==0 and result.stdout=='ok',result
        (root/'.deco-writable').unlink()
        # A .git created after the container makes it incompatible until refresh,
        # which then mounts .git read-only too.
        subprocess.run(['git','init','-q',str(root)],check=True,capture_output=True,timeout=60,
                       env=dict(env,GIT_CONFIG_GLOBAL=os.devnull,GIT_CONFIG_SYSTEM=os.devnull))
        result=in_container('true')
        assert result.returncode==4 and 'run deco refresh' in result.stderr,result
        assert info('--project-dir',str(root))['protection']=={'deco':'protected','git':'protected'}
        deco('--project-dir',str(root),'refresh','--keep-image')
        result=in_container('cat .git/HEAD')
        assert result.returncode==0 and result.stdout.startswith('ref: '),result
        git_config=(root/'.git/config').read_bytes()
        assert in_container('touch .git/hooks/pre-commit').returncode!=0
        assert in_container('echo "[core] hooksPath = /tmp" >> .git/config').returncode!=0
        assert not (root/'.git/hooks/pre-commit').exists() and (root/'.git/config').read_bytes()==git_config
        # protect_git = false leaves .git writable, as configured.
        text=originals[config_path].decode()
        assert text.count('[mounts.workspace]\n')==1,text
        config_path.write_text(text.replace('[mounts.workspace]\n','[mounts.workspace]\nprotect_git = false\n'))
        deco('--project-dir',str(root),'trust','--yes')
        deco('--project-dir',str(root),'refresh','--keep-image')
        assert info('--project-dir',str(root))['protection']=={'deco':'protected','git':'disabled'}
        assert in_container('touch .git/writable').returncode==0 and (root/'.git/writable').exists()
        assert in_container('touch .deco/planted').returncode!=0
        # Restore the approved configuration and remove the repository.
        config_path.write_bytes(originals[config_path])
        shutil.rmtree(root/'.git')
        deco('--project-dir',str(root),'refresh','--keep-image')
        assert info('--project-dir',str(root))['protection']=={'deco':'protected','git':'not-applicable'}
        # Network: DNS servers and another mode each make the container
        # incompatible until refresh recreates it with them. Rootless bridge
        # networking is avoided: removing such a container needs the rootless
        # netns helper, which some hosts' confinement refuses to signal.
        def reconfigure(network):
            text=originals[config_path].decode()
            assert text.count('[network]\nmode = "pasta"\n')==1,text
            config_path.write_text(text.replace('[network]\nmode = "pasta"\n','[network]\n'+network))
            review=deco('--project-dir',str(root),'trust','--yes').stdout
            result=in_container('true')
            assert result.returncode==4 and 'run deco refresh' in result.stderr,result
            assert info('--project-dir',str(root))['container']['compatible'] is False
            return review
        def nameservers():
            result=in_container('cat /etc/resolv.conf')
            assert result.returncode==0,result
            return [line.split()[1] for line in result.stdout.splitlines() if line.startswith('nameserver ')]
        review=reconfigure('mode = "pasta"\ndns = ["192.0.2.53"]\n')
        assert 'Mode:           pasta\n  DNS:            192.0.2.53\n' in review,review
        result=deco('--project-dir',str(root),'validate')
        assert 'Ignored planned settings' not in result.stdout,result.stdout
        assert info('--project-dir',str(root))['network']=={'mode':'pasta','dns':['192.0.2.53']}
        result=deco('--project-dir',str(root),'refresh','--keep-image','--dry-run')
        assert '--network=pasta' in result.stdout and '--dns=192.0.2.53' in result.stdout,result.stdout
        deco('--project-dir',str(root),'refresh','--keep-image')
        assert network_mode()=='pasta' and running()
        assert nameservers()==['192.0.2.53']
        assert info('--project-dir',str(root))['container']['compatible'] is True
        human=deco('info',cwd=root).stdout
        assert 'Network\n  Mode:        pasta\n  DNS:         192.0.2.53\n' in human,human
        review=reconfigure('mode = "host"\n')
        assert 'Mode:           host  [removes network isolation]' in review,review
        deco('--project-dir',str(root),'refresh','--keep-image')
        assert network_mode()=='host' and running()
        assert info('--project-dir',str(root))['network']=={'mode':'host','dns':[]}
        assert info('--project-dir',str(root))['container']['compatible'] is True
        # Restoring the original configuration restores its earlier approval.
        config_path.write_bytes(originals[config_path])
        result=in_container('true')
        assert result.returncode==4 and 'run deco refresh' in result.stderr,result
        deco('--project-dir',str(root),'refresh','--keep-image')
        assert network_mode()=='pasta' and running()
        assert '192.0.2.53' not in nameservers()
        # Published ports: a loopback port reaches a listener in the container
        # and needs a refresh to add or remove. The host port is picked free.
        with socket.socket() as probe:
            probe.bind(('127.0.0.1',0)); host_port=probe.getsockname()[1]
        config_path.write_text(originals[config_path].decode()
            +'\n[[network.ports]]\nhost = %d\ncontainer = 8080\n'%host_port)
        result=deco('--project-dir',str(root),'validate')
        assert 'Ignored planned settings' not in result.stdout,result.stdout
        review=deco('--project-dir',str(root),'trust','--yes').stdout
        assert 'Ports\n  127.0.0.1:%d -> 8080/tcp\n'%host_port in review,review
        result=in_container('true')
        assert result.returncode==4 and 'run deco refresh' in result.stderr,result
        report=info('--project-dir',str(root))
        assert report['ports']==[{'host':host_port,'container':8080,'protocol':'tcp','bind':'127.0.0.1'}],report
        assert report['container']['compatible'] is False,report
        result=deco('--project-dir',str(root),'refresh','--keep-image','--dry-run')
        assert '--publish=127.0.0.1:%d:8080/tcp'%host_port in result.stdout,result.stdout
        deco('--project-dir',str(root),'refresh','--keep-image')
        assert running() and info('--project-dir',str(root))['container']['compatible'] is True
        mapping=podman('port','--',container).stdout.split('\n')
        assert '8080/tcp -> 127.0.0.1:%d'%host_port in mapping,mapping
        listener=subprocess.Popen([binary,'--project-dir',str(root),'exec','--','perl','-MIO::Socket::INET','-e',
            '$s=IO::Socket::INET->new(LocalAddr=>"0.0.0.0",LocalPort=>8080,Listen=>1,ReuseAddr=>1) or die $!;'
            '$c=$s->accept; print $c "deco-port\\n"; close $c'],
            stdout=subprocess.PIPE,stderr=subprocess.PIPE,env=env)
        try:
            # pasta may accept before the listener is up, then drop the
            # connection, so retry until the listener answers.
            reply=b''; deadline=time.monotonic()+60
            while reply!=b'deco-port\n' and time.monotonic()<deadline:
                try:
                    with socket.create_connection(('127.0.0.1',host_port),timeout=5) as client:
                        reply=client.recv(64)
                except OSError:
                    reply=b''
                if reply!=b'deco-port\n': time.sleep(0.5)
            assert reply==b'deco-port\n',reply
            assert listener.wait(timeout=60)==0,listener.communicate()
        finally:
            if listener.poll() is None:
                listener.kill(); listener.wait()
        # Removing the port needs a refresh, which stops publishing it.
        config_path.write_bytes(originals[config_path])
        result=in_container('true')
        assert result.returncode==4 and 'run deco refresh' in result.stderr,result
        deco('--project-dir',str(root),'refresh','--keep-image')
        assert podman('port','--',container).stdout.strip()==''
        with socket.socket() as probe:
            assert probe.connect_ex(('127.0.0.1',host_port))!=0
        # Namespaces: host PID and UTS namespaces show the host's PID 1 and
        # hostname. Podman cannot add its init to a shared PID namespace, so
        # the container runs without one and still stops and starts.
        config_path.write_text(originals[config_path].decode()
            +'\n[container.namespaces]\npid = "host"\nuts = "host"\n')
        result=deco('--project-dir',str(root),'validate')
        assert 'Ignored planned settings' not in result.stdout,result.stdout
        review=deco('--project-dir',str(root),'trust','--yes').stdout
        flag='[joins a namespace outside the container]'
        assert 'PID:            host  '+flag in review and 'UTS:            host  '+flag in review,review
        result=in_container('true')
        assert result.returncode==4 and 'run deco refresh' in result.stderr,result
        result=deco('--project-dir',str(root),'refresh','--keep-image','--dry-run')
        assert '--pid=host' in result.stdout and '--uts=host' in result.stdout and '--init' not in result.stdout,result.stdout
        deco('--project-dir',str(root),'refresh','--keep-image')
        assert running()
        report=info('--project-dir',str(root))
        assert report['namespaces']=={'pid':'host','ipc':None,'uts':'host','cgroup':None,'user':None},report
        assert report['container']['compatible'] is True,report
        modes=podman('container','inspect','--format','{{.HostConfig.PidMode}} {{.HostConfig.UTSMode}} {{.HostConfig.Init}}','--',container).stdout.split()
        assert modes==['host','host','false'],modes
        host_init=pathlib.Path('/proc/1/comm').read_text().strip()
        host_name=pathlib.Path('/proc/sys/kernel/hostname').read_text().strip()
        result=in_container('cat /proc/1/comm /proc/sys/kernel/hostname')
        assert result.returncode==0 and result.stdout.split()==[host_init,host_name],result
        deco('--project-dir',str(root),'stop')
        assert not running()
        deco('--project-dir',str(root),'start')
        assert running() and info('--project-dir',str(root))['container']['compatible'] is True
        # Restoring the original configuration brings back private namespaces
        # and the init.
        config_path.write_bytes(originals[config_path])
        result=in_container('true')
        assert result.returncode==4 and 'run deco refresh' in result.stderr,result
        deco('--project-dir',str(root),'refresh','--keep-image')
        modes=podman('container','inspect','--format','{{.HostConfig.PidMode}} {{.HostConfig.Init}}','--',container).stdout.split()
        assert modes==['private','true'],modes
        result=in_container('cat /proc/1/comm')
        assert result.returncode==0 and result.stdout.strip()!=host_init,result
        # Secrets: a missing secret stops refresh before anything changes;
        # once created, it reaches the container as a variable and as a file
        # with the configured owner and mode, and its value is never printed.
        secret_name='deco-test-secret-%d-%d'%(os.getpid(),int(time.time()))
        secret_value='deco-secret-value-%d'%time.time_ns()
        uid,gid=in_container('id -u; id -g').stdout.split()
        config_path.write_text(originals[config_path].decode()
            +'\n[[container.secrets]]\nname = "%s"\ntype = "env"\ntarget = "DECO_SECRET"\n'%secret_name
            +'\n[[container.secrets]]\nname = "%s"\ntarget = "/tmp/deco-secret"\nuid = %s\ngid = %s\nmode = "0400"\n'
            %(secret_name,uid,gid))
        result=deco('--project-dir',str(root),'validate')
        assert 'Ignored planned settings' not in result.stdout,result.stdout
        review=deco('--project-dir',str(root),'trust','--yes').stdout
        assert '%s (env, DECO_SECRET)'%secret_name in review and '%s (mount, /tmp/deco-secret)'%secret_name in review,review
        before=ids()[0]
        result=deco('--project-dir',str(root),'refresh','--keep-image',check=False)
        assert result.returncode==4 and 'Secret %s does not exist'%secret_name in result.stderr,result
        assert ids()[0]==before and running()
        try:
            subprocess.run(prefix+['secret','create',secret_name,'-'],input=secret_value,
                           check=True,capture_output=True,text=True,timeout=60)
            result=deco('--project-dir',str(root),'refresh','--keep-image','--dry-run')
            assert 'secret exists -- %s'%secret_name in result.stdout,result.stdout
            assert '--secret=%s,type=env,target=DECO_SECRET'%secret_name in result.stdout,result.stdout
            deco('--project-dir',str(root),'refresh','--keep-image')
            assert running() and ids()[0]!=before
            result=in_container('printf "%s" "$DECO_SECRET"; echo; cat /tmp/deco-secret; echo; stat -c "%a %u %g" /tmp/deco-secret')
            assert result.returncode==0 and result.stdout.splitlines()==[secret_value,secret_value,'400 %s %s'%(uid,gid)],result
            report=info('--project-dir',str(root))
            assert report['secrets']==[{'name':secret_name,'type':'env','target':'DECO_SECRET'},
                                       {'name':secret_name,'type':'mount','target':'/tmp/deco-secret'}],report
            assert report['container']['compatible'] is True,report
            outputs=[deco('info',cwd=root).stdout,deco('info','--format','json',cwd=root).stdout,
                     deco('--project-dir',str(root),'trust','--dry-run').stdout,
                     deco('--project-dir',str(root),'refresh','--keep-image','--dry-run').stdout]
            assert not any(secret_value in out for out in outputs)
            # Restoring the configuration removes the secrets on refresh.
            config_path.write_bytes(originals[config_path])
            deco('--project-dir',str(root),'refresh','--keep-image')
            result=in_container('printf "%s" "${DECO_SECRET-unset}"; test -e /tmp/deco-secret && echo present')
            assert result.stdout=='unset',result
        finally:
            config_path.write_bytes(originals[config_path])
            podman('secret','rm',secret_name,check=False)
        # Additional mounts: a read-only bind of a host file, a writable bind of
        # a host directory, a tmpfs, and an image mount of the project image,
        # which is never checked because refresh builds it when missing.
        with tempfile.TemporaryDirectory(prefix='deco-mounts-') as host_dir:
            host=pathlib.Path(host_dir).resolve()
            (host/'note').write_text('from-host')
            (host/'shared').mkdir()
            uid=in_container('id -u').stdout.strip()
            mounts_config=(originals[config_path].decode()
                +'\n[[mounts.volumes]]\nsource = "%s"\ntarget = "/opt/note"\nreadonly = true\n'%(host/'note')
                +'\n[[mounts.volumes]]\nsource = "%s"\ntarget = "/opt/shared"\n'%(host/'shared')
                +'\n[[mounts.volumes]]\ntarget = "/opt/scratch"\ntype = "tmpfs"\nmode = "1770"\nchown = true\n'
                +'\n[[mounts.volumes]]\nsource = "%s"\ntarget = "/opt/self"\ntype = "image"\nsubpath = "/etc"\n'%image)
            config_path.write_text(mounts_config)
            result=deco('--project-dir',str(root),'validate')
            assert 'Ignored planned settings' not in result.stdout,result.stdout
            review=deco('--project-dir',str(root),'trust','--yes').stdout
            assert '%s -> /opt/note (bind, read-only)  [outside the project]'%(host/'note') in review,review
            assert '%s -> /opt/shared (bind, read-write)  [outside the project, read-write]'%(host/'shared') in review,review
            result=in_container('true')
            assert result.returncode==4 and 'run deco refresh' in result.stderr,result
            result=deco('--project-dir',str(root),'refresh','--keep-image','--dry-run')
            assert '--mount type=tmpfs,destination=/opt/scratch,tmpfs-mode=1770,U=true' in result.stdout,result.stdout
            assert 'image exists' not in result.stdout,result.stdout
            deco('--project-dir',str(root),'refresh','--keep-image')
            assert running() and info('--project-dir',str(root))['container']['compatible'] is True
            result=in_container('cat /opt/note; echo; echo x >> /opt/note && echo WROTE || echo refused')
            assert result.stdout.split()==['from-host','refused'],result
            assert (host/'note').read_text()=='from-host'
            assert in_container('printf from-container > /opt/shared/out').returncode==0
            assert (host/'shared'/'out').read_text()=='from-container'
            result=in_container('stat -c "%a %u" /opt/scratch; touch /opt/scratch/f && echo ok')
            assert result.stdout.split()==['1770',uid,'ok'],result
            result=in_container('test -f /opt/self/debian_version && echo image; touch /opt/self/x && echo WROTE || echo refused')
            assert result.stdout.split()==['image','refused'],result
            mounts=info('--project-dir',str(root))['mounts']
            assert {'source':str(host/'note'),'target':'/opt/note','type':'bind','readonly':True,
                    'relabel':'none','protected':False} in mounts,mounts
            assert {'source':'-','target':'/opt/scratch','type':'tmpfs','readonly':False,
                    'relabel':'none','protected':False} in mounts,mounts
            # A missing image source stops refresh before anything changes.
            missing='localhost/deco-test-missing-%d:latest'%os.getpid()
            config_path.write_text(mounts_config
                +'\n[[mounts.volumes]]\nsource = "%s"\ntarget = "/opt/missing"\ntype = "image"\n'%missing)
            deco('--project-dir',str(root),'trust','--yes')
            before=ids()[0]
            result=deco('--project-dir',str(root),'refresh','--keep-image',check=False)
            assert result.returncode==4 and 'Image %s does not exist locally'%missing in result.stderr,result
            assert ids()[0]==before and running()
            # Restore the configuration and drop the mounts before the host
            # directory goes away.
            config_path.write_bytes(originals[config_path])
            deco('--project-dir',str(root),'refresh','--keep-image')
            assert in_container('test -e /opt/note').returncode!=0
        # Lifecycle hooks: each appends its name to a marker in the workspace,
        # which the hooks see as their working directory.
        hook_names=['post_create','post_start','pre_enter','pre_stop']
        config_path.write_text(originals[config_path].decode()+'\n[hooks]\n'+''.join(
            '%s = "printf \'%s\\\\n\' >> .deco-hooks"\n'%(hook,hook) for hook in hook_names)
            +'[actions]\nproof = "printf ran > .deco-action-proof; exit 3"\n')
        deco('--project-dir',str(root),'trust','--yes')
        marker=root/'.deco-hooks'
        def ran():
            if not marker.exists(): return []
            names=marker.read_text().split(); marker.unlink(); return names
        result=deco('--project-dir',str(root),'assemble','--dry-run')
        assert 'post_create hook' in result.stdout and 'post_start hook' in result.stdout,result.stdout
        assert ran()==[]
        # Already running: assemble repeats no hook.
        deco('--project-dir',str(root),'assemble')
        assert ran()==[]
        deco('--project-dir',str(root),'stop')
        assert ran()==['pre_stop'] and not running()
        deco('--project-dir',str(root),'start')
        assert ran()==['post_start'] and running()
        deco('--project-dir',str(root),'stop','--no-hooks')
        assert ran()==[] and not running()
        # exec starts the stopped container and runs post_start first.
        result=deco('--project-dir',str(root),'exec','--','/bin/sh','-c','cat .deco-hooks')
        assert result.stdout=='post_start\n',result.stdout
        assert ran()==['post_start'] and running()
        # Actions: listing needs no container; run uses exec's path, so it
        # starts a stopped container (running post_start) and passes the
        # action's exit status through.
        result=deco('--project-dir',str(root),'actions','--format','json')
        assert json.loads(result.stdout)==[{'name':'proof','command':'printf ran > .deco-action-proof; exit 3'}],result.stdout
        deco('--project-dir',str(root),'stop','--no-hooks')
        assert not running()
        action_proof=root/'.deco-action-proof'
        result=deco('--project-dir',str(root),'run','proof',check=False)
        assert result.returncode==3,result
        assert action_proof.read_text()=='ran' and ran()==['post_start'] and running()
        action_proof.unlink()
        result=deco('-p',name,'run','proof',cwd='/',check=False)
        assert result.returncode==3 and action_proof.read_text()=='ran' and ran()==[],result
        action_proof.unlink()
        result=deco('--project-dir',str(root),'run','nope',check=False)
        assert result.returncode==2 and "run 'deco actions'" in result.stderr,result
        # shell runs pre_enter immediately before entry.
        pid,master=pty.fork()
        if pid==0:
            os.environ.update(env)
            os.execv(binary,[binary,'--project-dir',str(root),'shell'])
        data=b''; status=None; sent=False; deadline=time.monotonic()+120
        try:
            while time.monotonic()<deadline:
                if select.select([master],[],[],0.1)[0]:
                    try: data+=os.read(master,4096)
                    except OSError: pass
                if not sent and (b'$ ' in data or b'# ' in data):
                    os.write(master,b'exit 0\n'); sent=True
                child,result_status=os.waitpid(pid,os.WNOHANG)
                if child: status=result_status; break
        finally:
            if status is None:
                os.kill(pid,signal.SIGKILL); os.waitpid(pid,0)
            os.close(master)
        assert status is not None and os.waitstatus_to_exitcode(status)==0,(status,data)
        assert ran()==['pre_enter'],data
        result=deco('--project-dir',str(root),'refresh','--keep-image')
        assert ran()==['pre_stop','post_create','post_start'] and running()
        # A new container runs post_create before post_start.
        deco('--project-dir',str(root),'remove','--keep-image')
        assert ran()==['pre_stop']
        deco('--project-dir',str(root),'assemble')
        assert ran()==['post_create','post_start'] and running()
        # Restoring the original configuration restores its earlier approval.
        config_path.write_bytes(originals[config_path])
        deco('--project-dir',str(root),'remove')
        assert ran()==[] and listed()==[]
        # After remove, info still succeeds and reports both resources missing.
        report=info('--project-dir',str(root))
        for kind in ('image','container'):
            assert {k:report[kind][k] for k in ('id','exists','created','owned')}=={
                'id':None,'exists':False,'created':None,'owned':None},report
        assert report['container']['state'] is None and report['container']['compatible'] is None,report
        # With its containers gone, the name no longer selects the project.
        result=deco('-p',name,'validate',cwd='/',check=False)
        assert result.returncode==2 and 'No assembled project' in result.stderr,result
        # start never creates a container: it directs the user to assemble.
        result=deco('--project-dir',str(root),'start',check=False)
        assert result.returncode==4 and 'run deco assemble' in result.stderr,result
        assert podman('container','exists','--',container,check=False).returncode==1
        assert podman('image','exists','--',image,check=False).returncode==1
        for path,original in originals.items(): assert path.read_bytes()==original
    finally:
        # Cleanup only resources carrying this unique project's ownership labels.
        for kind,ref in [('container',container),('image',image)]:
            found=podman(kind,'inspect','--',ref,check=False)
            if found.returncode: continue
            item=json.loads(found.stdout)[0]
            labels=item['Config']['Labels'] if kind=='container' else item.get('Labels',{})
            assert labels.get('dev.deco.project-root')==str(root) and labels.get('dev.deco.project')==name
            podman(kind,'rm',*(['--force'] if kind=='container' else ['--no-prune']),'--',item['Id'])
        # Refresh can leave the previous image untagged; remove only those labelled for this project.
        listed=podman('images','--all','--filter','label=dev.deco.project-root='+str(root),'--format','{{.ID}}',check=False)
        for image_id in sorted(set(listed.stdout.split())):
            podman('image','rm','--no-prune','--',image_id,check=False)
print('Default Debian workflow passed with unchanged generated files')
