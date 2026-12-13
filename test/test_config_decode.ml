let ok text =
  match Config.Decode.from_string text with
  | Ok value -> value
  | Error errors ->
      failwith
        (String.concat "\n" (List.map Config.Decode.error_to_string errors))

let bad text =
  match Config.Decode.from_string text with
  | Error errors ->
      assert (errors <> []);
      errors
  | Ok _ -> failwith "Expected rejection"

(* Lenient name lookup ignores unrelated schema errors. *)
let () =
  let name = Config.Decode.project_name in
  assert (name "[project]\nname='demo'" = Some "demo");
  assert (name "project.name='demo'\nunknown=1\n[bogus]\nx=[1]" = Some "demo");
  assert (name "[project]\ndescription='d'" = None);
  assert (name "[project]\nname=1" = None);
  assert (name "project='demo'" = None);
  assert (name "" = None);
  assert (name "not valid toml =" = None)

let () =
  let minimal = ok "[project]\nname='demo'" in
  assert (minimal.project.name = "demo" && minimal.user = None);
  let c =
    ok
      "project.name='demo'\n\
       build={pull=false,args={VERSION='22'}}\n\
       user={name='dev',mode='keep-id',uid='host',gid=1000}\n\
       mounts.workspace={target='/workspace',relabel='shared'}"
  in
  assert ((Option.get c.build).pull = Some false);
  assert ((Option.get c.user).uid = Some Config.Host);
  (* TOML 1.1: inline tables may span lines and end with a comma. *)
  let c =
    ok
      "project.name='demo'\n\
       build.args = {\n\
      \  VERSION = '22',\n\
      \  CHANNEL = 'stable',\n\
       }"
  in
  assert (
    List.sort compare (Option.get c.build).args
    = [ ("CHANNEL", "stable"); ("VERSION", "22") ]);
  List.iter
    (fun text -> ignore (bad text))
    [
      "";
      "project=[]";
      "project={name=1}";
      "project={name='x',extra=true}";
      "project.name='x'\nuser.mode='host-user'";
      "project.name='x'\nnetwork.mdoe='host'";
      "project.name='x'\nmounts.workspace={}";
      "project.name='x'\nbuild.args.X=1";
      "project.name='x'\nproject.name='y'";
      "project = ";
      "project.name='x'\nuser.uid=999999999999999999999999999999";
    ];
  let errors =
    bad "project.name=1\ncontainer.shell=false\nbuild.pull='false'"
  in
  assert (List.length errors = 3);
  let paths =
    List.filter_map
      (function Config.Decode.Schema_error e -> Some e.path | _ -> None)
      errors
  in
  assert (
    paths
    = [ [ "build"; "pull" ]; [ "container"; "shell" ]; [ "project"; "name" ] ]);
  assert (List.length (bad "project=1") = 1);
  let c =
    ok
      "project={name='  '}\n\
       build.args={'a.b'='$HOME/~'}\n\
       user={}\n\
       container={}\n\
       mounts={}"
  in
  assert ((Option.get c.build).args = [ ("a.b", "$HOME/~") ]);
  assert ((Option.get c.user).mode = None)

let () =
  List.iter
    (fun (text, expected) ->
      let c =
        ok
          ("project.name='x'\nmounts.workspace={target='/w',relabel='" ^ text
         ^ "'}")
      in
      assert (
        (Option.get (Option.get c.mounts).workspace).relabel = Some expected))
    [
      ("shared", Config.Shared);
      ("private", Config.Private);
      ("none", Config.No_relabel);
    ];
  assert (
    (Option.get (ok "project.name='x'\nuser.mode='image'").user).mode
    = Some Config.Image);
  assert (
    (Option.get (ok "project.name='x'\nuser.mode='root'").user).mode
    = Some Config.Root);
  ignore (bad "project.name='x'\n[[build]]\npull=true");
  ignore (bad "project.name='x'\nuser.uid='1000'");
  ignore (bad "project.name='x'\nuser.uid=1.0");
  ignore (bad "project.name='x'\nmounts.workspace={target='/w',relabel='bad'}");
  (* protect_git is an optional boolean. *)
  let workspace text =
    Option.get
      (Option.get
         (ok ("project.name='x'\nmounts.workspace={target='/w'" ^ text ^ "}"))
           .mounts)
        .workspace
  in
  assert ((workspace "").protect_git = None);
  assert ((workspace ",protect_git=false").protect_git = Some false);
  (match
     Config.Decode.from_string
       "project.name='x'\nmounts.workspace={target='/w',protect_git='no'}"
   with
  | Error [ Config.Decode.Schema_error e ] ->
      assert (e.path = [ "mounts"; "workspace"; "protect_git" ])
  | _ -> assert false);
  let message =
    bad "project.name='x'\nbuild.args.'a.b'=1"
    |> List.hd |> Config.Decode.error_to_string
  in
  assert (String.starts_with ~prefix:"build.args.\"a.b\":" message)

let () =
  let open Config.Decode in
  (match bad "project = " with
  | [ Syntax_error { location = Some _; _ } ] -> ()
  | _ -> failwith "Expected syntax location");
  (match bad "project.name='x'\nuser.uid=999999999999999999999999999999" with
  | [ Syntax_error { location = None; message } ] ->
      assert (message = "Integer exceeds the supported OCaml int range")
  | _ -> failwith "Expected numeric parser failure");
  assert (
    error_to_string (Schema_error { path = []; message = "problem" })
    = "problem");
  let enum_error =
    bad "project.name='x'\nuser.mode='host-user'" |> List.hd |> error_to_string
  in
  assert (
    enum_error
    = "user.mode: Unsupported value \"host-user\" (expected one of: \
       \"keep-id\", \"image\", \"root\")");
  List.iter
    (fun (input, path) ->
      match bad input with
      | [ Schema_error e ] -> assert (e.path = path)
      | _ -> failwith "Expected one parent error")
    [
      ("[[project]]\nname='x'", [ "project" ]);
      ("project.name='x'\nmounts={workspace='w'}", [ "mounts"; "workspace" ]);
    ];
  let errors =
    bad
      "project={description=1}\n\
       mounts.workspace={source=1,relabel='bad'}\n\
       container.shell=1"
  in
  assert (List.length errors = 6);
  List.iter
    (fun (literal, expected) ->
      let c =
        ok ("project.name='x'\nuser.uid=" ^ literal ^ "\nuser.gid=" ^ literal)
      in
      let user = Option.get c.user in
      assert (user.uid = Some (Config.Id expected));
      assert (user.gid = Some (Config.Id expected)))
    [ ("-5", -5); ("0x1F", 31); ("0o17", 15) ]

let () =
  let c =
    ok "project.name='x'\n[hooks]\npost_create='npm install'\npre_stop=''"
  in
  assert (
    c.hooks
    = Some
        {
          post_create = Some "npm install";
          post_start = None;
          pre_enter = None;
          pre_stop = Some "";
        });
  assert ((ok "project.name='x'").hooks = None);
  List.iter
    (fun (input, path) ->
      match bad ("project.name='x'\n" ^ input) with
      | [ Schema_error e ] -> assert (e.path = path)
      | _ -> failwith ("Expected one hook error: " ^ input))
    [
      ("hooks.post_start=1", [ "hooks"; "post_start" ]);
      ("hooks.post_strat='x'", [ "hooks"; "post_strat" ]);
      ("hooks='x'", [ "hooks" ]);
    ]

let () =
  let c = ok "project.name='x'\n[actions]\ntest='make test'\nb='y'" in
  assert (c.actions = Some [ ("test", "make test"); ("b", "y") ]);
  assert ((ok "project.name='x'\nactions={a='1'}").actions = Some [ ("a", "1") ]);
  assert ((ok "project.name='x'").actions = None);
  List.iter
    (fun (input, path) ->
      match bad ("project.name='x'\n" ^ input) with
      | [ Schema_error e ] -> assert (e.path = path)
      | _ -> failwith ("Expected one action error: " ^ input))
    [
      ("actions.test=1", [ "actions"; "test" ]);
      ("actions.test=['a']", [ "actions"; "test" ]);
      ("actions='x'", [ "actions" ]);
    ]

(* Container security options decode as typed values, in configured order. *)
let () =
  let decoded text =
    match Config.Decode.from_string ("project.name='x'\n" ^ text) with
    | Ok config -> Option.get config.container
    | Error _ -> failwith "Invalid fixture"
  in
  let c =
    decoded
      "container.privileged=true\n\
       container.devices=['/dev/fuse','/dev/a:/dev/b:rw']\n\
       container.cap_add=['SYS_ADMIN','MKNOD']\n\
       container.cap_drop=['ALL']\n\
       container.security_options=['label=disable']"
  in
  assert (c.privileged = Some true);
  assert (c.devices = Some [ "/dev/fuse"; "/dev/a:/dev/b:rw" ]);
  assert (c.cap_add = Some [ "SYS_ADMIN"; "MKNOD" ]);
  assert (c.cap_drop = Some [ "ALL" ]);
  assert (c.security_options = Some [ "label=disable" ]);
  let c = decoded "container.cap_drop=[]" in
  assert (c.cap_drop = Some [] && c.privileged = None && c.devices = None);
  List.iter
    (fun (text, path) ->
      match Config.Decode.from_string ("project.name='x'\n" ^ text) with
      | Error [ Config.Decode.Schema_error e ] ->
          assert (e.path = [ "container"; path ])
      | _ -> assert false)
    [
      ("container.privileged='yes'", "privileged");
      ("container.devices='/dev/fuse'", "devices");
      ("container.cap_add=[1]", "cap_add");
      ("container.cap_drop=['ALL',false]", "cap_drop");
      ("container.security_options={}", "security_options");
      ("container.env_files='.env'", "env_files");
      ("container.env_files=[1]", "env_files");
      ("container.environment=['A=1']", "environment");
    ];
  (* The environment keeps configured order; values are literal. *)
  let c =
    decoded
      "container.env_files=['b.env','a.env']\n\
       [container.environment]\n\
       ZED='$HOME'\n\
       ALPHA='a b'"
  in
  assert (c.env_files = Some [ "b.env"; "a.env" ]);
  assert (c.environment = Some [ ("ZED", "$HOME"); ("ALPHA", "a b") ]);
  (match
     Config.Decode.from_string
       "project.name='x'\ncontainer.environment.TOKEN=42"
   with
  | Error [ Config.Decode.Schema_error e ] ->
      assert (e.path = [ "container"; "environment"; "TOKEN" ])
  | _ -> assert false);
  let c = decoded "container.name='n'" in
  assert (c.env_files = None && c.environment = None)

(* [network] decodes mode and dns; ports remain planned and are stripped. *)
let () =
  let n =
    Option.get
      (ok
         "project.name='x'\n\
          [network]\n\
          mode='host'\n\
          dns=['1.1.1.1']\n\
          ports=[{host=1,container=1}]")
        .network
  in
  assert (n.mode = Some Config.Host_network && n.dns = Some [ "1.1.1.1" ]);
  assert ((Option.get (ok "project.name='x'\nnetwork={}").network).mode = None);
  assert (
    (Option.get (ok "project.name='x'\nnetwork.mode='bridge'").network).mode
    = Some Config.Bridge);
  List.iter
    (fun text -> ignore (bad ("project.name='x'\n" ^ text)))
    [
      "network.mode='slirp4netns'";
      "network.mode=1";
      "network.dns='1.1.1.1'";
      "network.dns=[1]";
      "network=[]";
    ]

(* [[network.ports]] decodes inline or as an array of tables; host and
   container are required in each row. *)
let () =
  let ports text =
    Option.get (Option.get (ok ("project.name='x'\n" ^ text)).network).ports
  in
  let expected =
    Config.
      [
        { host = 3000; container = 3000; protocol = None; bind = None };
        { host = 5353; container = 53; protocol = Some Udp; bind = Some "::1" };
      ]
  in
  assert (
    ports
      "network.ports=[{host=3000,container=3000},\n\
      \  {host=5353,container=53,protocol='udp',bind='::1'}]"
    = expected);
  assert (
    ports
      "[[network.ports]]\n\
       host=3000\n\
       container=3000\n\
       [[network.ports]]\n\
       host=5353\n\
       container=53\n\
       protocol='udp'\n\
       bind='::1'"
    = expected);
  assert (ports "network.ports=[]" = []);
  let schema_paths text =
    List.filter_map
      (function Config.Decode.Schema_error e -> Some e.path | _ -> None)
      (bad ("project.name='x'\n" ^ text))
  in
  List.iter
    (fun (text, path) ->
      let paths = schema_paths text in
      if not (List.mem path paths) then failwith text)
    [
      ("network.ports=[{container=1}]", [ "network"; "ports[0]"; "host" ]);
      ( "network.ports=[{host=1,container=1},{host=1}]",
        [ "network"; "ports[1]"; "container" ] );
      ( "network.ports=[{host='1',container=1}]",
        [ "network"; "ports[0]"; "host" ] );
      ( "network.ports=[{host=1,container=1,protocol='sctp'}]",
        [ "network"; "ports[0]"; "protocol" ] );
      ( "network.ports=[{host=1,container=1,typo=true}]",
        [ "network"; "ports[0]"; "typo" ] );
      ("network.ports={host=1,container=1}", [ "network"; "ports" ]);
      ("network.ports=[1]", [ "network"; "ports[0]" ]);
      ( "[[network.ports]]\nhost=1\ncontainer=1\nbind=1",
        [ "network"; "ports[0]"; "bind" ] );
    ]

(* [container.namespaces] decodes its five string keys; anything else is an
   error. *)
let () =
  let namespaces text =
    (Option.get (ok ("project.name='x'\n" ^ text)).container).namespaces
  in
  assert (namespaces "container.name='c'" = None);
  assert (
    namespaces
      "[container.namespaces]\n\
       pid='host'\n\
       ipc='shareable'\n\
       uts='host'\n\
       cgroup='private'\n\
       user='nomap'"
    = Some
        {
          pid = Some "host";
          ipc = Some "shareable";
          uts = Some "host";
          cgroup = Some "private";
          user = Some "nomap";
        });
  assert (
    namespaces "container.namespaces={}"
    = Some { pid = None; ipc = None; uts = None; cgroup = None; user = None });
  List.iter
    (fun text -> ignore (bad ("project.name='x'\n" ^ text)))
    [
      "container.namespaces.pid=1";
      "container.namespaces.net='host'";
      "container.namespaces.cgroupns='host'";
      "container.namespaces='host'";
    ]

(* [container.resources] decodes cpus as an integer or float, the sizes as
   strings and pids as an integer; anything else is an error. *)
let () =
  let resources text =
    (Option.get (ok ("project.name='x'\n" ^ text)).container).resources
  in
  assert (resources "container.name='c'" = None);
  assert (
    resources
      "[container.resources]\n\
       cpus=2.5\n\
       memory='4g'\n\
       memory_swap='-1'\n\
       pids=1024"
    = Some
        {
          cpus = Some 2.5;
          memory = Some "4g";
          memory_swap = Some "-1";
          pids = Some 1024;
        });
  assert (
    resources "container.resources={cpus=2}"
    = Some { cpus = Some 2.; memory = None; memory_swap = None; pids = None });
  List.iter
    (fun text -> ignore (bad ("project.name='x'\n" ^ text)))
    [
      "container.resources.cpus='2'";
      "container.resources.memory=4096";
      "container.resources.memory_swap=-1";
      "container.resources.pids=1.5";
      "container.resources.cpu=2";
      "container.resources='4g'";
    ]

(* [[container.secrets]] decodes inline or as an array of tables; name is
   required. *)
let () =
  let secrets text =
    Option.get (Option.get (ok ("project.name='x'\n" ^ text)).container).secrets
  in
  let expected : Config.secret list =
    [
      {
        name = "npmrc";
        kind = None;
        target = Some "/home/dev/.npmrc";
        uid = Some 1000;
        gid = Some 1000;
        mode = Some "0400";
      };
      {
        name = "github-token";
        kind = Some Config.Secret_env;
        target = Some "GITHUB_TOKEN";
        uid = None;
        gid = None;
        mode = None;
      };
    ]
  in
  assert (
    secrets
      "[[container.secrets]]\n\
       name='npmrc'\n\
       target='/home/dev/.npmrc'\n\
       uid=1000\n\
       gid=1000\n\
       mode='0400'\n\
       [[container.secrets]]\n\
       name='github-token'\n\
       type='env'\n\
       target='GITHUB_TOKEN'"
    = expected);
  assert (
    secrets
      "container.secrets=[{name='npmrc',target='/home/dev/.npmrc',uid=1000,gid=1000,mode='0400'},\n\
      \  {name='github-token',type='env',target='GITHUB_TOKEN'}]"
    = expected);
  let schema_paths text =
    List.filter_map
      (function Config.Decode.Schema_error e -> Some e.path | _ -> None)
      (bad ("project.name='x'\n" ^ text))
  in
  List.iter
    (fun (text, path) ->
      if not (List.mem path (schema_paths text)) then failwith text)
    [
      ("container.secrets=[{type='env'}]", [ "container"; "secrets[0]"; "name" ]);
      ( "container.secrets=[{name='a',type='file'}]",
        [ "container"; "secrets[0]"; "type" ] );
      ( "container.secrets=[{name='a',uid='1000'}]",
        [ "container"; "secrets[0]"; "uid" ] );
      ( "container.secrets=[{name='a',mode=400}]",
        [ "container"; "secrets[0]"; "mode" ] );
      ( "container.secrets=[{name='a',typo=true}]",
        [ "container"; "secrets[0]"; "typo" ] );
      ("container.secrets={name='a'}", [ "container"; "secrets" ]);
    ]

(* [[mounts.volumes]] decodes every key, inline or as an array of tables;
   target is required and the type is a closed set. *)
let () =
  let volumes text =
    Option.get (Option.get (ok ("project.name='x'\n" ^ text)).mounts).volumes
  in
  let empty : Config.volume =
    {
      source = None;
      target = "/t";
      kind = None;
      readonly = None;
      relabel = None;
      subpath = None;
      size = None;
      mode = None;
      uid = None;
      gid = None;
      max = None;
      chown = None;
    }
  in
  assert (
    volumes
      "[[mounts.volumes]]\n\
       source='~/.ssh'\n\
       target='/t'\n\
       readonly=true\n\
       relabel='private'\n\
       [[mounts.volumes]]\n\
       target='/t'\n\
       type='tmpfs'\n\
       size=1024\n\
       mode='1777'\n\
       chown=true"
    = [
        {
          empty with
          source = Some "~/.ssh";
          readonly = Some true;
          relabel = Some Config.Private;
        };
        {
          empty with
          kind = Some Config.Tmpfs_mount;
          size = Some 1024;
          mode = Some "1777";
          chown = Some true;
        };
      ]);
  assert (
    volumes
      "mounts.volumes=[{target='/t',type='devpts',uid=0,gid=5,max=10},\n\
      \  {source='alpine',target='/t',type='image',subpath='/etc'}]"
    = [
        {
          empty with
          kind = Some Config.Devpts_mount;
          uid = Some 0;
          gid = Some 5;
          max = Some 10;
        };
        {
          empty with
          source = Some "alpine";
          kind = Some Config.Image_mount;
          subpath = Some "/etc";
        };
      ]);
  let schema_paths text =
    List.filter_map
      (function Config.Decode.Schema_error e -> Some e.path | _ -> None)
      (bad ("project.name='x'\n" ^ text))
  in
  List.iter
    (fun (text, path) ->
      if not (List.mem path (schema_paths text)) then failwith text)
    [
      ("mounts.volumes=[{source='/a'}]", [ "mounts"; "volumes[0]"; "target" ]);
      ( "mounts.volumes=[{target='/t',type='overlay'}]",
        [ "mounts"; "volumes[0]"; "type" ] );
      ( "mounts.volumes=[{target='/t',relabel='z'}]",
        [ "mounts"; "volumes[0]"; "relabel" ] );
      ( "mounts.volumes=[{target='/t',readonly='yes'}]",
        [ "mounts"; "volumes[0]"; "readonly" ] );
      ( "mounts.volumes=[{target='/t',size='1g'}]",
        [ "mounts"; "volumes[0]"; "size" ] );
      ( "mounts.volumes=[{target='/t',typo=1}]",
        [ "mounts"; "volumes[0]"; "typo" ] );
      ("mounts.volumes={target='/t'}", [ "mounts"; "volumes" ]);
    ]
