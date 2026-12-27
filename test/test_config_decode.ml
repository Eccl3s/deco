let ok text =
  match Config.Decode.from_string text with
  | Ok value -> value
  | Error errors ->
      Alcotest.failf "Expected %S to decode:\n%s" text
        (String.concat "\n" (List.map Config.Decode.error_to_string errors))

let bad text =
  match Config.Decode.from_string text with
  | Error errors ->
      assert (errors <> []);
      errors
  | Ok _ -> Alcotest.failf "Expected %S to be rejected" text

(* A TOML path, such as [["mounts"; "workspace"]]. *)
let path = Alcotest.(list string)

(* The paths of the schema errors [text] is rejected with. *)
let schema_paths text =
  List.filter_map
    (function Config.Decode.Schema_error e -> Some e.path | _ -> None)
    (bad text)

(* [text] is rejected with exactly one schema error, at [expected]. *)
let one_error_at expected text =
  match bad text with
  | [ Config.Decode.Schema_error e ] ->
      Alcotest.check path ("error path for " ^ text) expected e.path
  | errors ->
      Alcotest.failf "Expected one schema error for %S, got:\n%s" text
        (String.concat "\n" (List.map Config.Decode.error_to_string errors))

(* Among the schema errors [text] is rejected with, one is at [expected]. *)
let has_error_at expected text =
  let paths = schema_paths text in
  if not (List.mem expected paths) then
    Alcotest.failf "Expected an error at %s for %S, got: %s"
      (String.concat "." expected)
      text
      (String.concat ", " (List.map (String.concat ".") paths))

(* Lenient name lookup ignores unrelated schema errors. *)
let lenient_project_name () =
  List.iter
    (fun (text, expected) ->
      Alcotest.(check (option string))
        text expected
        (Config.Decode.project_name text))
    [
      ("[project]\nname='demo'", Some "demo");
      ("project.name='demo'\nunknown=1\n[bogus]\nx=[1]", Some "demo");
      ("[project]\ndescription='d'", None);
      ("[project]\nname=1", None);
      ("project='demo'", None);
      ("", None);
      ("not valid toml =", None);
    ]

let tables_and_rejections () =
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
  let max_age =
    (Option.get (ok "project.name='x'\nimage.max_age='7d'").image).max_age
  in
  Alcotest.(check (option string)) "image.max_age" (Some "7d") max_age;
  ignore (bad "project.name='x'\nimage.max_age=7");
  (* TOML 1.1: inline tables may span lines and end with a comma. *)
  let c =
    ok
      "project.name='demo'\n\
       build.args = {\n\
      \  VERSION = '22',\n\
      \  CHANNEL = 'stable',\n\
       }"
  in
  Alcotest.(check (list (pair string string)))
    "multi-line inline table"
    [ ("CHANNEL", "stable"); ("VERSION", "22") ]
    (List.sort compare (Option.get c.build).args);
  List.iter
    (fun text -> ignore (bad text))
    [
      "";
      "project=[]";
      "project={name=1}";
      "project={name='x',extra=true}";
      "project.name='x'\nuser.mode='host-user'";
      "project.name='x'\nnetwork.mdoe='host'";
      "project.name='x'\nunknown={}";
      "project.name='x'\ncontainer.env_filse=['.env']";
      "project.name='x'\ncontainer.name=42";
      "project.name='x'\nmounts.workspace={}";
      "project.name='x'\nbuild.args.X=1";
      "project.name='x'\nproject.name='y'";
      "project = ";
      "project.name='x'\nuser.uid=999999999999999999999999999999";
    ];
  let errors =
    bad "project.name=1\ncontainer.shell=false\nbuild.pull='false'"
  in
  Alcotest.(check int) "every error is reported" 3 (List.length errors);
  Alcotest.(check (list path))
    "errors sorted by path"
    [ [ "build"; "pull" ]; [ "container"; "shell" ]; [ "project"; "name" ] ]
    (List.filter_map
       (function Config.Decode.Schema_error e -> Some e.path | _ -> None)
       errors);
  Alcotest.(check int)
    "one error for a scalar project" 1
    (List.length (bad "project=1"));
  let c =
    ok
      "project={name='  '}\n\
       build.args={'a.b'='$HOME/~'}\n\
       user={}\n\
       container={}\n\
       mounts={}"
  in
  Alcotest.(check (list (pair string string)))
    "dotted key kept literally"
    [ ("a.b", "$HOME/~") ]
    (Option.get c.build).args;
  assert ((Option.get c.user).mode = None)

let enums_and_workspace () =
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
  one_error_at
    [ "mounts"; "workspace"; "protect_git" ]
    "project.name='x'\nmounts.workspace={target='/w',protect_git='no'}";
  let message =
    bad "project.name='x'\nbuild.args.'a.b'=1"
    |> List.hd |> Config.Decode.error_to_string
  in
  if not (String.starts_with ~prefix:"build.args.\"a.b\":" message) then
    Alcotest.failf "Expected a quoted dotted key in %S" message

let errors_and_integers () =
  let open Config.Decode in
  (match bad "project = " with
  | [ Syntax_error { location = Some _; _ } ] -> ()
  | _ -> Alcotest.fail "Expected syntax location");
  (match bad "project.name='x'\nuser.uid=999999999999999999999999999999" with
  | [ Syntax_error { location = None; message } ] ->
      Alcotest.(check string)
        "numeric parser failure" "Integer exceeds the supported OCaml int range"
        message
  | _ -> Alcotest.fail "Expected numeric parser failure");
  Alcotest.(check string)
    "error without a path" "problem"
    (error_to_string (Schema_error { path = []; message = "problem" }));
  Alcotest.(check string)
    "unsupported enum value"
    "user.mode: Unsupported value \"host-user\" (expected one of: \"keep-id\", \
     \"image\", \"root\")"
    (bad "project.name='x'\nuser.mode='host-user'" |> List.hd |> error_to_string);
  one_error_at [ "project" ] "[[project]]\nname='x'";
  one_error_at [ "mounts"; "workspace" ]
    "project.name='x'\nmounts={workspace='w'}";
  let errors =
    bad
      "project={description=1}\n\
       mounts.workspace={source=1,relabel='bad'}\n\
       container.shell=1"
  in
  Alcotest.(check int) "every nested error is reported" 6 (List.length errors);
  List.iter
    (fun (literal, expected) ->
      let c =
        ok ("project.name='x'\nuser.uid=" ^ literal ^ "\nuser.gid=" ^ literal)
      in
      let user = Option.get c.user in
      assert (user.uid = Some (Config.Id expected));
      assert (user.gid = Some (Config.Id expected)))
    [ ("-5", -5); ("0x1F", 31); ("0o17", 15) ]

let hooks () =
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
    (fun (input, path) -> one_error_at path ("project.name='x'\n" ^ input))
    [
      ("hooks.post_start=1", [ "hooks"; "post_start" ]);
      ("hooks.post_strat='x'", [ "hooks"; "post_strat" ]);
      ("hooks='x'", [ "hooks" ]);
    ]

let actions () =
  let actions text = (ok ("project.name='x'\n" ^ text)).actions in
  let check = Alcotest.(check (option (list (pair string string)))) in
  check "configured order"
    (Some [ ("test", "make test"); ("b", "y") ])
    (actions "[actions]\ntest='make test'\nb='y'");
  check "inline table" (Some [ ("a", "1") ]) (actions "actions={a='1'}");
  check "absent" None (actions "");
  List.iter
    (fun (input, path) -> one_error_at path ("project.name='x'\n" ^ input))
    [
      ("actions.test=1", [ "actions"; "test" ]);
      ("actions.test=['a']", [ "actions"; "test" ]);
      ("actions='x'", [ "actions" ]);
    ]

(* Container security options decode as typed values, in configured order. *)
let container_options () =
  let decoded text = Option.get (ok ("project.name='x'\n" ^ text)).container in
  let strings = Alcotest.(option (list string)) in
  let c =
    decoded
      "container.privileged=true\n\
       container.devices=['/dev/fuse','/dev/a:/dev/b:rw']\n\
       container.cap_add=['SYS_ADMIN','MKNOD']\n\
       container.cap_drop=['ALL']\n\
       container.security_options=['label=disable']"
  in
  Alcotest.(check (option bool)) "privileged" (Some true) c.privileged;
  Alcotest.check strings "devices"
    (Some [ "/dev/fuse"; "/dev/a:/dev/b:rw" ])
    c.devices;
  Alcotest.check strings "cap_add" (Some [ "SYS_ADMIN"; "MKNOD" ]) c.cap_add;
  Alcotest.check strings "cap_drop" (Some [ "ALL" ]) c.cap_drop;
  Alcotest.check strings "security_options" (Some [ "label=disable" ])
    c.security_options;
  let c = decoded "container.cap_drop=[]" in
  assert (c.cap_drop = Some [] && c.privileged = None && c.devices = None);
  List.iter
    (fun (text, key) ->
      one_error_at [ "container"; key ] ("project.name='x'\n" ^ text))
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
  Alcotest.check strings "env_files" (Some [ "b.env"; "a.env" ]) c.env_files;
  Alcotest.(check (option (list (pair string string))))
    "environment"
    (Some [ ("ZED", "$HOME"); ("ALPHA", "a b") ])
    c.environment;
  one_error_at
    [ "container"; "environment"; "TOKEN" ]
    "project.name='x'\ncontainer.environment.TOKEN=42";
  let c = decoded "container.name='n'" in
  assert (c.env_files = None && c.environment = None)

(* [network] decodes mode and dns. *)
let network () =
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
  assert (n.mode = Some Config.Host_network);
  Alcotest.(check (option (list string))) "dns" (Some [ "1.1.1.1" ]) n.dns;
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
let ports () =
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
  List.iter
    (fun (text, path) -> has_error_at path ("project.name='x'\n" ^ text))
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
let namespaces () =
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
let resources () =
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
let secrets () =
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
  List.iter
    (fun (text, path) -> has_error_at path ("project.name='x'\n" ^ text))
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
let volumes () =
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
  List.iter
    (fun (text, path) -> has_error_at path ("project.name='x'\n" ^ text))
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

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "config_decode"
    [
      ("project", [ case "lenient name lookup" lenient_project_name ]);
      ( "schema",
        [
          case "tables and rejections" tables_and_rejections;
          case "enums and workspace" enums_and_workspace;
          case "errors and integers" errors_and_integers;
        ] );
      ("hooks", [ case "hooks" hooks ]);
      ("actions", [ case "actions" actions ]);
      ( "container",
        [
          case "security and environment" container_options;
          case "namespaces" namespaces;
          case "resources" resources;
          case "secrets" secrets;
        ] );
      ("network", [ case "mode and dns" network; case "ports" ports ]);
      ("mounts", [ case "volumes" volumes ]);
    ]
