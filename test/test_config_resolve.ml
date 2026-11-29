let decode suffix =
  match Config.Decode.from_string ("project.name='demo'\n" ^ suffix) with
  | Ok config -> config
  | Error _ -> failwith "Invalid fixture"

let resolve config =
  match Config.Resolve.apply config with
  | Ok effective -> effective
  | Error _ -> failwith "Unexpected validation error"

let () =
  let original = decode "" in
  let before = Marshal.to_string original [] in
  let c = resolve original in
  assert (Marshal.to_string original [] = before);
  assert (resolve original = c);
  assert (c.image.name = "demo-dev-image" && c.image.tag = "latest");
  assert (Config.Effective.image_reference c.image = "demo-dev-image:latest");
  assert (c.container.name = "demo-dev-container" && c.container.shell = "sh");
  assert (c.container.workdir = None && c.mounts.workspace = None);
  assert (
    c.build.context = ".deco/build" && c.build.containerfile = "Containerfile");
  assert (
    c.build.target = None && c.build.args = [] && (not c.build.pull)
    && not c.build.no_cache);
  assert (
    c.user.mode = Config.Image && c.user.name = None && c.user.uid = None
    && c.user.gid = None);
  assert (
    c = resolve (decode "image={}\nbuild={}\nuser={}\ncontainer={}\nmounts={}"));
  let c =
    resolve
      (decode "user={name='dev',mode='keep-id'}\nmounts.workspace.target='/w'")
  in
  assert (c.user.uid = Some Config.Host && c.user.gid = Some Config.Host);
  assert (c.build.args = []);
  assert (c.container.workdir = Some "/w");
  let w = Option.get c.mounts.workspace in
  assert (w.source = "." && w.relabel = Config.No_relabel && w.target = "/w");
  assert w.protect_git;
  assert (
    not
      (Option.get
         (resolve (decode "mounts.workspace={target='/w',protect_git=false}"))
           .mounts
           .workspace)
        .protect_git);
  let c =
    resolve
      (decode
         "image={name='custom',tag='dev'}\n\
          build={context='~/build',containerfile='Custom',target='dev',pull=true,no_cache=true,args={Z='1',A='$HOME'}}\n\
          user={mode='keep-id',name='dev',uid=42,gid=43}\n\
          container={name='custom',shell='bash',workdir='/other'}\n\
          mounts.workspace={source='$HOME',target='/w',relabel='private'}")
  in
  assert (c.image.name = "custom" && c.image.tag = "dev");
  assert (Config.Effective.image_reference c.image = "custom:dev");
  assert (
    c.build.context = "~/build"
    && c.build.containerfile = "Custom"
    && c.build.target = Some "dev");
  assert (c.build.pull && c.build.no_cache);
  assert (
    c.build.args
    = (Option.get (decode "build.args={Z='1',A='$HOME'}").build).args);
  assert (c.user.uid = Some (Config.Id 42) && c.user.gid = Some (Config.Id 43));
  assert (
    c.container.name = "custom"
    && c.container.shell = "bash"
    && c.container.workdir = Some "/other");
  assert (
    (Option.get c.mounts.workspace).source = "$HOME"
    && (Option.get c.mounts.workspace).relabel = Config.Private);
  let c = resolve (decode "user={mode='keep-id',name='dev',uid=7}") in
  assert (c.user.uid = Some (Config.Id 7) && c.user.gid = Some Config.Host);
  let c =
    resolve
      (decode
         "image.tag='latest'\n\
          user={mode='keep-id',name='dev',uid=5,gid='host'}\n\
          build={pull=false,no_cache=false}")
  in
  assert (
    c.image.tag = "latest"
    && c.user.uid = Some (Config.Id 5)
    && c.user.gid = Some Config.Host);
  assert ((not c.build.pull) && not c.build.no_cache);
  let invalid = decode "user.mode='keep-id'\ncontainer.name='!'" in
  match (Config.Resolve.apply invalid, Config.Validate.check invalid) with
  | Error actual, Error expected -> assert (actual = expected)
  | _ -> failwith "Expected unchanged validation errors"

let () =
  let c = resolve (decode "container.workdir='/explicit'") in
  assert (c.container.workdir = Some "/explicit" && c.mounts.workspace = None);
  let named n suffix =
    match
      Config.Decode.from_string
        ("project.name='" ^ String.make n 'a' ^ "'\n" ^ suffix)
    with
    | Ok c -> c
    | Error _ -> failwith "Invalid fixture"
  in
  let c = resolve (named 114 "") in
  assert (String.length c.container.name = 128);
  let invalid = named 115 "" in
  (match (Config.Resolve.apply invalid, Config.Validate.check invalid) with
  | Error actual, Error expected -> assert (actual = expected)
  | _ -> failwith "Expected derived-name failure");
  (* Image names use repository limits, not the 128-character container limit. *)
  let c = resolve (named 128 "container.name='short'") in
  assert (c.container.name = "short" && String.length c.image.name = 138)

let () =
  let source = decode "image={name='Bad',tag=''}" in
  assert (
    Config.Resolve.apply source
    = Result.map (fun () -> assert false) (Config.Validate.check source));
  let c =
    resolve (decode "image={name='REGISTRY.example:5000/team/demo',tag='Dev'}")
  in
  assert (
    c.image.name = "REGISTRY.example:5000/team/demo" && c.image.tag = "Dev")

let () =
  let none =
    {
      Config.Effective.post_create = None;
      post_start = None;
      pre_enter = None;
      pre_stop = None;
    }
  in
  let c = resolve (decode "") in
  assert (c.hooks = none);
  assert (Config.Effective.configured_hooks c.hooks = []);
  let c = resolve (decode "hooks={pre_stop='stop',post_start='go'}") in
  assert (c.hooks = { none with post_start = Some "go"; pre_stop = Some "stop" });
  assert (
    Config.Effective.configured_hooks c.hooks
    = [ ("post_start", "go"); ("pre_stop", "stop") ])

let () =
  assert ((resolve (decode "")).actions = []);
  assert (
    (resolve (decode "actions={test='t',build='b',Zed='z'}")).actions
    = [ ("Zed", "z"); ("build", "b"); ("test", "t") ])

(* Security options default to off and empty, and keep configured order. *)
let () =
  let c = (resolve (decode "")).container in
  assert (
    (not c.privileged) && c.devices = [] && c.cap_add = [] && c.cap_drop = []
    && c.security_options = []);
  let c =
    (resolve
       (decode
          "container.privileged=true\n\
           container.devices=['/dev/b','/dev/a']\n\
           container.cap_add=['MKNOD','SYS_ADMIN']\n\
           container.cap_drop=['ALL']\n\
           container.security_options=['label=disable']"))
      .container
  in
  assert c.privileged;
  assert (c.devices = [ "/dev/b"; "/dev/a" ]);
  assert (c.cap_add = [ "MKNOD"; "SYS_ADMIN" ]);
  assert (c.cap_drop = [ "ALL" ] && c.security_options = [ "label=disable" ])

(* The environment defaults to empty and keeps configured order. *)
let () =
  let c = (resolve (decode "")).container in
  assert (c.env_files = [] && c.environment = []);
  let c =
    (resolve
       (decode
          "container.env_files=['b.env','a.env']\n\
           container.environment={ZED='z',ALPHA='a'}"))
      .container
  in
  assert (c.env_files = [ "b.env"; "a.env" ]);
  assert (c.environment = [ ("ZED", "z"); ("ALPHA", "a") ])

(* An omitted network mode stays unset, so Podman's default applies; DNS
   defaults to empty and keeps configured order. *)
let () =
  let n = (resolve (decode "")).network in
  assert (n.mode = None && n.dns = []);
  assert ((resolve (decode "network={}")).network = n);
  let n =
    (resolve (decode "network={mode='pasta',dns=['9.9.9.9','1.1.1.1']}"))
      .network
  in
  assert (n.mode = Some Config.Pasta);
  assert (n.dns = [ "9.9.9.9"; "1.1.1.1" ])

(* Ports default to TCP on 127.0.0.1 and keep configured order; the publish
   value brackets IPv6 binds. *)
let () =
  assert ((resolve (decode "")).network.ports = []);
  let ports =
    (resolve
       (decode
          "network.ports=[{host=3000,container=80},\n\
          \  {host=5353,container=53,protocol='udp',bind='::1'},\n\
          \  {host=8080,container=8080,bind='0.0.0.0'}]"))
      .network
      .ports
  in
  assert (
    ports
    = [
        {
          host = 3000;
          container = 80;
          protocol = Config.Tcp;
          bind = "127.0.0.1";
        };
        { host = 5353; container = 53; protocol = Config.Udp; bind = "::1" };
        {
          host = 8080;
          container = 8080;
          protocol = Config.Tcp;
          bind = "0.0.0.0";
        };
      ]);
  assert (
    List.map Config.Effective.publish_value ports
    = [ "127.0.0.1:3000:80/tcp"; "[::1]:5353:53/udp"; "0.0.0.0:8080:8080/tcp" ])

(* Namespaces default to unset and are listed in a fixed order. *)
let () =
  let n = (resolve (decode "")).container.namespaces in
  assert (Config.Effective.configured_namespaces n = []);
  let n =
    (resolve (decode "container.namespaces={user='nomap',pid='host'}"))
      .container
      .namespaces
  in
  assert (n.pid = Some "host" && n.user = Some "nomap" && n.ipc = None);
  assert (
    Config.Effective.configured_namespaces n
    = [ ("pid", "host"); ("user", "nomap") ])

(* Resource limits default to unset and render in a fixed order, with cpus
   as the shortest decimal that reads back as the same value. *)
let () =
  let r = (resolve (decode "")).container.resources in
  assert (Config.Effective.configured_resources r = []);
  assert (Config.Effective.resource_flags r = []);
  let r =
    (resolve
       (decode
          "container.resources={pids=64,memory_swap='6G',memory='4g',cpus=2.5}"))
      .container
      .resources
  in
  assert (
    Config.Effective.configured_resources r
    = [
        ("cpus", "2.5"); ("memory", "4g"); ("memory_swap", "6G"); ("pids", "64");
      ]);
  assert (
    Config.Effective.resource_flags r
    = [ "--cpus=2.5"; "--memory=4g"; "--memory-swap=6G"; "--pids-limit=64" ]);
  List.iter
    (fun (cpus, expected) ->
      if Config.Effective.cpus_value cpus <> expected then failwith expected)
    [ (2., "2"); (0.5, "0.5"); (0.1, "0.1"); (1.25, "1.25"); (16., "16") ]

(* Secrets default to mount secrets and render only the configured options. *)
let () =
  assert ((resolve (decode "")).container.secrets = []);
  let secrets =
    (resolve
       (decode
          "container.secrets=[{name='npmrc'},\n\
          \  \
           {name='npmrc',target='/home/dev/.npmrc',uid=1000,gid=1000,mode='0400'},\n\
          \  {name='github-token',type='env',target='GITHUB_TOKEN'}]"))
      .container
      .secrets
  in
  assert (
    List.map (fun (s : Config.Effective.secret) -> s.kind) secrets
    = [ Config.Secret_mount; Config.Secret_mount; Config.Secret_env ]);
  assert (
    List.map Config.Effective.secret_value secrets
    = [
        "npmrc,type=mount";
        "npmrc,type=mount,target=/home/dev/.npmrc,uid=1000,gid=1000,mode=0400";
        "github-token,type=env,target=GITHUB_TOKEN";
      ])

(* Mounts default by type and render one --mount value each. *)
let () =
  assert ((resolve (decode "")).mounts.volumes = []);
  let volumes =
    (resolve
       (decode
          "mounts.volumes=[{source='~/.ssh',target='/home/dev/.ssh',readonly=true,relabel='private'},\n\
          \  {source='cache',target='/cache',type='volume'},\n\
          \  {source='src',target='/src'},\n\
          \  {source='alpine',target='/i',type='image',subpath='/etc'},\n\
          \  {source='alpine',target='/j',type='image',readonly=false},\n\
          \  \
           {target='/t',type='tmpfs',size=1048576,mode='1777',chown=true,readonly=true},\n\
          \  {target='/dev/pts2',type='devpts',uid=0,gid=5,mode='620',max=10}]"))
      .mounts
      .volumes
  in
  assert (
    List.map (fun (v : Config.Effective.volume) -> v.target) volumes
    = [ "/home/dev/.ssh"; "/cache"; "/src"; "/i"; "/j"; "/t"; "/dev/pts2" ]);
  assert (
    List.map (fun (v : Config.Effective.volume) -> v.readonly) volumes
    = [ true; false; false; true; false; true; false ]);
  assert (
    List.map
      (fun v ->
        Config.Effective.mount_value v
          ~source:
            (if v.Config.Effective.kind = Config.Bind_mount then
               Some ("/host/" ^ v.target)
             else None))
      volumes
    = [
        "type=bind,source=/host//home/dev/.ssh,destination=/home/dev/.ssh,ro=true,relabel=private";
        "type=volume,source=cache,destination=/cache";
        "type=bind,source=/host//src,destination=/src";
        "type=image,source=alpine,destination=/i,subpath=/etc";
        "type=image,source=alpine,destination=/j,rw=true";
        "type=tmpfs,destination=/t,tmpfs-size=1048576,tmpfs-mode=1777,ro=true,U=true";
        "type=devpts,destination=/dev/pts2,uid=0,gid=5,mode=620,max=10";
      ])

(* Named volumes are listed once each, sorted by name. *)
let () =
  assert (Config.Effective.named_volumes (resolve (decode "")) = []);
  assert (
    Config.Effective.named_volumes
      (resolve
         (decode
            "mounts.volumes=[{source='zeta',target='/z',type='volume'},\n\
            \  {source='alpha',target='/a',type='volume'},\n\
            \  {source='zeta',target='/z2',type='volume',readonly=true},\n\
            \  {source='src',target='/src'},\n\
            \  {source='alpine',target='/i',type='image'}]"))
    = [ "alpha"; "zeta" ])
