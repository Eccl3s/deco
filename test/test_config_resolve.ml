let decode suffix =
  match Config.Decode.from_string ("project.name='demo'\n" ^ suffix) with
  | Ok config -> config
  | Error _ -> failwith "Invalid fixture"

let resolve config =
  match Config.Resolve.apply config with
  | Ok effective -> effective
  | Error _ -> failwith "Unexpected validation error"

let defaults () =
  let original = decode "" in
  let before = Marshal.to_string original [] in
  let c = resolve original in
  assert (Marshal.to_string original [] = before);
  assert (resolve original = c);
  Alcotest.(check string) "c.image.name" "demo-dev-image" c.image.name;
  Alcotest.(check string) "c.image.tag" "latest" c.image.tag;
  Alcotest.(check string)
    "image reference" "demo-dev-image:latest"
    (Config.Effective.image_reference c.image);
  Alcotest.(check string)
    "c.container.name" "demo-dev-container" c.container.name;
  Alcotest.(check string) "c.container.shell" "sh" c.container.shell;
  assert (c.container.workdir = None && c.mounts.workspace = None);
  Alcotest.(check string) "c.build.context" ".deco/build" c.build.context;
  Alcotest.(check string)
    "c.build.containerfile" "Containerfile" c.build.containerfile;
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
  Alcotest.(check (option string))
    "c.container.workdir" (Some "/w") c.container.workdir;
  let w = Option.get c.mounts.workspace in
  Alcotest.(check string) "w.source" "." w.source;
  assert (w.relabel = Config.No_relabel);
  Alcotest.(check string) "w.target" "/w" w.target;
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
  Alcotest.(check string) "c.image.name" "custom" c.image.name;
  Alcotest.(check string) "c.image.tag" "dev" c.image.tag;
  Alcotest.(check string)
    "image reference" "custom:dev"
    (Config.Effective.image_reference c.image);
  Alcotest.(check string) "c.build.context" "~/build" c.build.context;
  Alcotest.(check string) "c.build.containerfile" "Custom" c.build.containerfile;
  Alcotest.(check (option string)) "c.build.target" (Some "dev") c.build.target;
  assert (c.build.pull && c.build.no_cache);
  assert (
    c.build.args
    = (Option.get (decode "build.args={Z='1',A='$HOME'}").build).args);
  assert (c.user.uid = Some (Config.Id 42) && c.user.gid = Some (Config.Id 43));
  Alcotest.(check string) "c.container.name" "custom" c.container.name;
  Alcotest.(check string) "c.container.shell" "bash" c.container.shell;
  Alcotest.(check (option string))
    "c.container.workdir" (Some "/other") c.container.workdir;
  Alcotest.(check string)
    "workspace source" "$HOME" (Option.get c.mounts.workspace).source;
  assert ((Option.get c.mounts.workspace).relabel = Config.Private);
  let c = resolve (decode "user={mode='keep-id',name='dev',uid=7}") in
  assert (c.user.uid = Some (Config.Id 7) && c.user.gid = Some Config.Host);
  let c =
    resolve
      (decode
         "image.tag='latest'\n\
          user={mode='keep-id',name='dev',uid=5,gid='host'}\n\
          build={pull=false,no_cache=false}")
  in
  Alcotest.(check string) "c.image.tag" "latest" c.image.tag;
  assert (c.user.uid = Some (Config.Id 5));
  assert (c.user.gid = Some Config.Host);
  assert ((not c.build.pull) && not c.build.no_cache);
  let invalid = decode "user.mode='keep-id'\ncontainer.name='!'" in
  match (Config.Resolve.apply invalid, Config.Validate.check invalid) with
  | Error actual, Error expected -> assert (actual = expected)
  | _ -> failwith "Expected unchanged validation errors"

let max_age () =
  let check name expected toml =
    Alcotest.(check (option int))
      name expected (resolve (decode toml)).image.max_age
  in
  check "omitted" (Some (30 * 86400)) "";
  check "days" (Some (7 * 86400)) "image.max_age='7d'";
  check "off" None "image.max_age='off'"

let workdir_and_names () =
  let c = resolve (decode "container.workdir='/explicit'") in
  Alcotest.(check (option string))
    "c.container.workdir" (Some "/explicit") c.container.workdir;
  assert (c.mounts.workspace = None);
  let named n suffix =
    match
      Config.Decode.from_string
        ("project.name='" ^ String.make n 'a' ^ "'\n" ^ suffix)
    with
    | Ok c -> c
    | Error _ -> failwith "Invalid fixture"
  in
  let c = resolve (named 114 "") in
  Alcotest.(check int)
    "derived container name length" 128
    (String.length c.container.name);
  let invalid = named 115 "" in
  (match (Config.Resolve.apply invalid, Config.Validate.check invalid) with
  | Error actual, Error expected -> assert (actual = expected)
  | _ -> failwith "Expected derived-name failure");
  (* Image names use repository limits, not the 128-character container limit. *)
  let c = resolve (named 128 "container.name='short'") in
  Alcotest.(check string) "c.container.name" "short" c.container.name;
  Alcotest.(check int)
    "derived image name length" 138
    (String.length c.image.name)

let image_reference () =
  let source = decode "image={name='Bad',tag=''}" in
  assert (
    Config.Resolve.apply source
    = Result.map (fun () -> assert false) (Config.Validate.check source));
  let c =
    resolve (decode "image={name='REGISTRY.example:5000/team/demo',tag='Dev'}")
  in
  Alcotest.(check string)
    "c.image.name" "REGISTRY.example:5000/team/demo" c.image.name;
  Alcotest.(check string) "c.image.tag" "Dev" c.image.tag

let hooks () =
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
  Alcotest.(check (list (pair string string)))
    "configured hooks in run order"
    [ ("post_start", "go"); ("pre_stop", "stop") ]
    (Config.Effective.configured_hooks c.hooks)

let actions () =
  assert ((resolve (decode "")).actions = []);
  Alcotest.(check (list (pair string string)))
    "actions sorted by name"
    [ ("Zed", "z"); ("build", "b"); ("test", "t") ]
    (resolve (decode "actions={test='t',build='b',Zed='z'}")).actions

(* Security options default to off and empty, and keep configured order. *)
let security_options () =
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
  Alcotest.(check (list string)) "c.devices" [ "/dev/b"; "/dev/a" ] c.devices;
  Alcotest.(check (list string)) "c.cap_add" [ "MKNOD"; "SYS_ADMIN" ] c.cap_add;
  Alcotest.(check (list string)) "c.cap_drop" [ "ALL" ] c.cap_drop;
  Alcotest.(check (list string))
    "c.security_options" [ "label=disable" ] c.security_options

(* The environment defaults to empty and keeps configured order. *)
let environment () =
  let c = (resolve (decode "")).container in
  assert (c.env_files = [] && c.environment = []);
  let c =
    (resolve
       (decode
          "container.env_files=['b.env','a.env']\n\
           container.environment={ZED='z',ALPHA='a'}"))
      .container
  in
  Alcotest.(check (list string)) "c.env_files" [ "b.env"; "a.env" ] c.env_files;
  Alcotest.(check (list (pair string string)))
    "c.environment"
    [ ("ZED", "z"); ("ALPHA", "a") ]
    c.environment

(* An omitted network mode stays unset, so Podman's default applies; DNS
   defaults to empty and keeps configured order. *)
let network () =
  let n = (resolve (decode "")).network in
  assert (n.mode = None && n.dns = []);
  assert ((resolve (decode "network={}")).network = n);
  let n =
    (resolve (decode "network={mode='pasta',dns=['9.9.9.9','1.1.1.1']}"))
      .network
  in
  assert (n.mode = Some Config.Pasta);
  Alcotest.(check (list string)) "n.dns" [ "9.9.9.9"; "1.1.1.1" ] n.dns

(* Ports default to TCP on 127.0.0.1 and keep configured order; the publish
   value brackets IPv6 binds. *)
let ports () =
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
  Alcotest.(check (list string))
    "publish values"
    [ "127.0.0.1:3000:80/tcp"; "[::1]:5353:53/udp"; "0.0.0.0:8080:8080/tcp" ]
    (List.map Config.Effective.publish_value ports)

(* Namespaces default to unset and are listed in a fixed order. *)
let namespaces () =
  let n = (resolve (decode "")).container.namespaces in
  assert (Config.Effective.configured_namespaces n = []);
  let n =
    (resolve (decode "container.namespaces={user='nomap',pid='host'}"))
      .container
      .namespaces
  in
  Alcotest.(check (option string)) "n.pid" (Some "host") n.pid;
  Alcotest.(check (option string)) "n.user" (Some "nomap") n.user;
  assert (n.ipc = None);
  Alcotest.(check (list (pair string string)))
    "configured namespaces"
    [ ("pid", "host"); ("user", "nomap") ]
    (Config.Effective.configured_namespaces n)

(* Resource limits default to unset and render in a fixed order, with cpus
   as the shortest decimal that reads back as the same value. *)
let resource_limits () =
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
  Alcotest.(check (list (pair string string)))
    "configured resources"
    [ ("cpus", "2.5"); ("memory", "4g"); ("memory_swap", "6G"); ("pids", "64") ]
    (Config.Effective.configured_resources r);
  Alcotest.(check (list string))
    "resource flags"
    [ "--cpus=2.5"; "--memory=4g"; "--memory-swap=6G"; "--pids-limit=64" ]
    (Config.Effective.resource_flags r);
  List.iter
    (fun (cpus, expected) ->
      Alcotest.(check string)
        (Printf.sprintf "cpus %g" cpus)
        expected
        (Config.Effective.cpus_value cpus))
    [ (2., "2"); (0.5, "0.5"); (0.1, "0.1"); (1.25, "1.25"); (16., "16") ]

(* Secrets default to mount secrets and render only the configured options. *)
let secrets () =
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
  Alcotest.(check (list string))
    "secret values"
    [
      "npmrc,type=mount";
      "npmrc,type=mount,target=/home/dev/.npmrc,uid=1000,gid=1000,mode=0400";
      "github-token,type=env,target=GITHUB_TOKEN";
    ]
    (List.map Config.Effective.secret_value secrets)

(* Mounts default by type and render one --mount value each. *)
let mounts () =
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
  Alcotest.(check (list string))
    "mount targets in order"
    [ "/home/dev/.ssh"; "/cache"; "/src"; "/i"; "/j"; "/t"; "/dev/pts2" ]
    (List.map (fun (v : Config.Effective.volume) -> v.target) volumes);
  assert (
    List.map (fun (v : Config.Effective.volume) -> v.readonly) volumes
    = [ true; false; false; true; false; true; false ]);
  Alcotest.(check (list string))
    "mount values"
    [
      "type=bind,source=/host//home/dev/.ssh,destination=/home/dev/.ssh,ro=true,relabel=private";
      "type=volume,source=cache,destination=/cache";
      "type=bind,source=/host//src,destination=/src";
      "type=image,source=alpine,destination=/i,subpath=/etc";
      "type=image,source=alpine,destination=/j,rw=true";
      "type=tmpfs,destination=/t,tmpfs-size=1048576,tmpfs-mode=1777,ro=true,U=true";
      "type=devpts,destination=/dev/pts2,uid=0,gid=5,mode=620,max=10";
    ]
    (List.map
       (fun v ->
         Config.Effective.mount_value v
           ~source:
             (if v.Config.Effective.kind = Config.Bind_mount then
                Some ("/host/" ^ v.target)
              else None))
       volumes)

(* Named volumes are listed once each, sorted by name. *)
let named_volumes () =
  assert (Config.Effective.named_volumes (resolve (decode "")) = []);
  Alcotest.(check (list string))
    "named volumes deduplicated and sorted" [ "alpha"; "zeta" ]
    (Config.Effective.named_volumes
       (resolve
          (decode
             "mounts.volumes=[{source='zeta',target='/z',type='volume'},\n\
             \  {source='alpha',target='/a',type='volume'},\n\
             \  {source='zeta',target='/z2',type='volume',readonly=true},\n\
             \  {source='src',target='/src'},\n\
             \  {source='alpine',target='/i',type='image'}]")))

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "config_resolve"
    [
      ( "defaults",
        [
          case "defaults" defaults;
          case "workdir and derived names" workdir_and_names;
          case "image reference" image_reference;
          case "image max_age" max_age;
        ] );
      ( "hooks and actions",
        [ case "hooks" hooks; case "actions sorted by name" actions ] );
      ( "container",
        [
          case "security options" security_options;
          case "environment" environment;
          case "namespaces" namespaces;
          case "resource limits" resource_limits;
          case "secrets" secrets;
        ] );
      ("network", [ case "mode and DNS" network; case "published ports" ports ]);
      ("mounts", [ case "mounts" mounts; case "named volumes" named_volumes ]);
    ]
