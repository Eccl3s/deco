let decode text =
  match Config.Decode.from_string text with
  | Ok value -> value
  | Error _ -> failwith "Invalid test TOML"

let config suffix = decode ("project.name='demo'\n" ^ suffix)
let valid value = assert (Config.Validate.check value = Ok ())

let errors value =
  match Config.Validate.check value with
  | Error errors ->
      assert (errors <> []);
      errors
  | Ok () -> failwith "Expected validation error"

let valid_configurations () =
  valid (config "");
  List.iter
    (fun suffix -> valid (config suffix))
    [
      "user={mode='keep-id',name='dev',uid=5}";
      "container={shell='sh',workdir='/'}";
      "container={shell='/bin/sh',workdir='/workspace//src/'}";
      "mounts.workspace.target='/workspace'";
      "build.args={A='',_A1='$HOME',user_uid='literal'}";
      "user={mode='image'}";
    ];
  List.iter
    (fun suffix -> ignore (errors (config suffix)))
    [
      "container.name='-bad'";
      "container.workdir='relative'";
      "container.workdir='/a/./b'";
      "container.workdir='/a/../b'";
      "container.shell='  '";
      "container.shell='bin/sh'";
      "mounts.workspace.target=''";
      "build.args.'bad.key'=''";
      "build.args.USER_NAME=''";
      "build.args.USER_UID=''";
      "build.args.USER_GID=''";
      "user.mode='keep-id'";
      "user={mode='keep-id',name='  '}";
      "user.name='dev'";
      "user={mode='image',name=''}";
    ];
  List.iter
    (fun name -> ignore (errors (decode ("project.name='" ^ name ^ "'"))))
    [ ""; "  "; "-bad"; "bad!"; "é"; String.make 129 'a' ];
  List.iter
    (fun name ->
      valid
        (decode
           ("project.name='" ^ name
          ^ "'\ncontainer.name='short'\nimage.name='valid'")))
    [ "a"; "0"; "A.b_c-d"; String.make 128 'a' ];
  let c = config "user={}\ncontainer={}\nmounts={}" in
  let before = Marshal.to_string c [] in
  valid c;
  assert (Marshal.to_string c [] = before);
  let es =
    errors
      (config
         "container={name='!',shell=''}\n\
          user.mode='keep-id'\n\
          build.args.'a.b'=''")
  in
  Alcotest.(check int) "every error is reported" 4 (List.length es);
  let paths = List.map (fun (e : Config.Validate.error) -> e.path) es in
  assert (
    paths
    = [
        [ "build"; "args"; "a.b" ];
        [ "container"; "name" ];
        [ "container"; "shell" ];
        [ "user"; "name" ];
      ]);
  assert (
    String.starts_with ~prefix:"build.args.\"a.b\":"
      (Config.Validate.error_to_string (List.hd es)));
  Alcotest.(check string)
    "error without a path" "problem"
    (Config.Validate.error_to_string { path = []; message = "problem" })

let invalid_values () =
  ignore (errors (config "container.shell='/bin/../sh'"));
  ignore (errors (config "build.args.''='x'"));
  (* Image syntax is checked; identity bounds remain deferred. *)
  ignore (errors (config "image={tag=''}"));
  ignore (errors (config "user={mode='image',uid=1000}"));
  (* Lexical paths need only be absolute and exclude dot components. *)
  valid (config "container={shell='/',workdir='/a//b/'}")

let name_lengths () =
  let named n suffix =
    decode ("project.name='" ^ String.make n 'a' ^ "'\n" ^ suffix)
  in
  List.iter
    (fun suffix ->
      valid (named 114 suffix);
      List.iter
        (fun n ->
          match errors (named n suffix) with
          | [ e ] ->
              Alcotest.(check (list string))
                "e.path" [ "container"; "name" ] e.path;
              assert (
                String.starts_with
                  ~prefix:"Derived container name exceeds 128 characters"
                  e.message)
          | _ -> failwith "Expected derived-name error")
        [ 115; 128 ])
    [ ""; "container={}"; "container.shell='sh'" ];
  valid (named 128 "container.name='short'\nimage.name='valid'");
  ignore (errors (named 128 "container.name='!'"));
  match errors (decode "project.name='-invalid'") with
  | [ e ] -> assert (e.path = [ "project"; "name" ])
  | _ -> failwith "Unexpected cascading diagnostic"

let image_names () =
  let image name = config ("image.name='" ^ name ^ "'") in
  List.iter
    (fun name -> valid (image name))
    [
      "demo";
      "team/demo";
      "localhost/demo";
      "REGISTRY.example:5000/team/demo";
      "127.0.0.1:5000/demo";
      "a.b_c__d---e";
      String.make 255 'a';
      "example.org/" ^ String.make 243 'a';
    ];
  List.iter
    (fun name -> ignore (errors (image name)))
    [
      "";
      "Demo";
      "a/";
      "/a";
      "a//b";
      "a___b";
      "a_-b";
      "a-_b";
      "a..b";
      "a-";
      "a:tag";
      "a@sha256:abc";
      "https://example.org/a";
      "docker://a";
      "a b";
      "é";
      "host:port/a";
      "[::1]:5000/a";
      String.make 256 'a';
      "example.org/" ^ String.make 244 'a';
    ];
  List.iter
    (fun tag -> valid (config ("image.tag='" ^ tag ^ "'")))
    [ "A"; "_tag"; "v1.0-dev"; String.make 128 'a' ];
  List.iter
    (fun tag -> ignore (errors (config ("image.tag='" ^ tag ^ "'"))))
    [ ""; " "; "-a"; ".a"; "a/b"; "a:b"; String.make 129 'a' ];
  Alcotest.(check int)
    "two image errors" 2
    (List.length (errors (config "image={name='Bad',tag=''}")));
  ignore (errors (decode "project.name='Demo'"));
  valid (decode "project.name='Demo'\nimage.name='demo'")

(* Action names match [A-Za-z][A-Za-z0-9_-]* and are case-sensitive;
   commands must not be blank or contain NUL bytes. *)
let action_names () =
  List.iter
    (fun suffix -> valid (config suffix))
    [
      "actions={test='make test',Test='make Test',a_b-c9='x'}";
      "actions={}";
      "[actions]\ndev = 'npm run dev'";
    ];
  List.iter
    (fun (suffix, name, message) ->
      match errors (config suffix) with
      | [ { path; message = actual } ] ->
          assert (path = [ "actions"; name ]);
          if actual <> message then failwith actual
      | _ -> failwith ("Expected one error: " ^ suffix))
    [
      ( "actions={'1x'='x'}",
        "1x",
        "Expected an action name matching [A-Za-z][A-Za-z0-9_-]*" );
      ( "actions={'a.b'='x'}",
        "a.b",
        "Expected an action name matching [A-Za-z][A-Za-z0-9_-]*" );
      ( "actions={'-x'='x'}",
        "-x",
        "Expected an action name matching [A-Za-z][A-Za-z0-9_-]*" );
      ( "actions={''='x'}",
        "",
        "Expected an action name matching [A-Za-z][A-Za-z0-9_-]*" );
      ("actions={test=''}", "test", "Must not be blank");
      ("actions={test='  '}", "test", "Must not be blank");
      ("actions={test=\"a\\u0000b\"}", "test", "Must not contain NUL bytes");
    ]

(* Container security options follow the spec's syntax rules. *)
let security_options () =
  List.iter
    (fun suffix -> valid (config suffix))
    [
      "container.privileged=true";
      "container.devices=['/dev/fuse','/dev/a:/dev/b','/dev/a:/b:rwm','/x:/y:m']";
      "container.cap_add=['SYS_ADMIN','net-admin','CAP_9']";
      "container.cap_drop=['ALL']";
      "container.security_options=['label=disable','no-new-privileges']";
      "container={devices=[],cap_add=[],cap_drop=[],security_options=[]}";
    ];
  List.iter
    (fun (suffix, path) ->
      match Config.Validate.check (config suffix) with
      | Error [ e ] -> assert (e.path = [ "container"; path ])
      | _ -> failwith suffix)
    [
      ("container.devices=['']", "devices[0]");
      ("container.devices=['dev/fuse']", "devices[0]");
      ("container.devices=['/dev/a','dev/b']", "devices[1]");
      ("container.devices=['/dev/a:b']", "devices[0]");
      ("container.devices=['/dev/a:']", "devices[0]");
      ("container.devices=['/dev/a:/b:']", "devices[0]");
      ("container.devices=['/dev/a:/b:rx']", "devices[0]");
      ("container.devices=['/dev/a:/b:rr']", "devices[0]");
      ("container.devices=['/dev/a:/b:rw:m']", "devices[0]");
      ("container.cap_add=['']", "cap_add[0]");
      ("container.cap_add=['NET ADMIN']", "cap_add[0]");
      ("container.cap_drop=['ALL','SYS.ADMIN']", "cap_drop[1]");
      ("container.security_options=['']", "security_options[0]");
      ("container.security_options=[\"a\\u0000b\"]", "security_options[0]");
      ("container.devices=[\"/dev/a\\u0000b\"]", "devices[0]");
    ]

(* Environment variable names follow [A-Za-z_][A-Za-z0-9_]*; values are literal
   but must not contain NUL; env file paths must not be blank. *)
let environment () =
  List.iter
    (fun suffix -> valid (config suffix))
    [
      "container.environment={NODE_ENV='development',_A1='$HOME',empty=''}";
      "container.env_files=['.env','~/x.env','/abs/x.env']";
      "container={environment={},env_files=[]}";
    ];
  List.iter
    (fun (suffix, path) ->
      match Config.Validate.check (config suffix) with
      | Error [ e ] -> assert (e.path = "container" :: path)
      | _ -> failwith suffix)
    [
      ("container.environment.'1A'='x'", [ "environment"; "1A" ]);
      ("container.environment.'A-B'='x'", [ "environment"; "A-B" ]);
      ("container.environment.''='x'", [ "environment"; "" ]);
      ("container.environment.A=\"a\\u0000b\"", [ "environment"; "A" ]);
      ("container.env_files=['']", [ "env_files[0]" ]);
      ("container.env_files=['.env','  ']", [ "env_files[1]" ]);
      ("container.env_files=[\"a\\u0000b\"]", [ "env_files[0]" ]);
    ]

(* DNS entries must be literal IP addresses, in any network mode. *)
let dns () =
  List.iter
    (fun suffix -> valid (config suffix))
    [
      "network.mode='bridge'";
      "network={mode='pasta',dns=['192.0.2.53','2606:4700:4700::1111']}";
      "network={mode='host'}";
      "network={mode='host',dns=[]}";
      "network={mode='host',dns=['1.1.1.1']}";
      "network.dns=['1.1.1.1']";
    ];
  List.iter
    (fun (suffix, path) ->
      match Config.Validate.check (config suffix) with
      | Error [ e ] -> assert (e.path = "network" :: path)
      | _ -> failwith suffix)
    [
      ("network.dns=['dns.example']", [ "dns[0]" ]);
      ("network.dns=['1.1.1.1','127.1']", [ "dns[1]" ]);
      ("network.dns=['fe80::1%eth0']", [ "dns[0]" ]);
    ]

(* Published ports: ranges, bind literals, duplicate (bind, host, protocol)
   tuples, and host mode. *)
let published_ports () =
  List.iter
    (fun suffix -> valid (config suffix))
    [
      "network.ports=[{host=1,container=65535}]";
      "network.ports=[{host=3000,container=3000,protocol='udp',bind='::1'}]";
      (* The same container port, or the same host port on another bind or
         protocol, may be published more than once. *)
      "network.ports=[{host=3000,container=80},{host=3001,container=80}]";
      "network.ports=[{host=53,container=53},{host=53,container=53,protocol='udp'}]";
      "network.ports=[{host=80,container=80},{host=80,container=80,bind='::1'}]";
      "network={mode='host',ports=[]}";
      "network={mode='pasta',ports=[{host=8080,container=80}]}";
    ];
  List.iter
    (fun (suffix, path) ->
      match Config.Validate.check (config suffix) with
      | Error [ e ] -> if e.path <> "network" :: path then failwith suffix
      | _ -> failwith suffix)
    [
      ("network.ports=[{host=0,container=1}]", [ "ports[0]"; "host" ]);
      ("network.ports=[{host=1,container=65536}]", [ "ports[0]"; "container" ]);
      ("network.ports=[{host=-1,container=1}]", [ "ports[0]"; "host" ]);
      ( "network.ports=[{host=1,container=1,bind='localhost'}]",
        [ "ports[0]"; "bind" ] );
      ( "network.ports=[{host=1,container=1,bind='[::1]'}]",
        [ "ports[0]"; "bind" ] );
      (* An omitted bind and protocol duplicate their defaults. *)
      ( "network.ports=[{host=80,container=80},\n\
        \  {host=80,container=81,bind='127.0.0.1',protocol='tcp'}]",
        [ "ports[1]" ] );
      ( "network.ports=[{host=1,container=1},{host=2,container=2},\n\
        \  {host=2,container=3}]",
        [ "ports[2]" ] );
      ("network={mode='host',ports=[{host=1,container=1}]}", [ "ports" ]);
    ];
  match
    Config.Validate.check
      (config
         "network.ports=[{host=1,container=1},{host=2,container=2},{host=1,container=3}]")
  with
  | Error [ e ] ->
      Alcotest.(check string)
        "e.message" "Duplicates network.ports[0]: same bind, host and protocol"
        e.message
  | _ -> assert false

(* Namespace modes are passed literally but must not be blank or contain NUL;
   a user namespace is rejected in keep-id mode, which sets its own. *)
let namespaces () =
  List.iter
    (fun suffix -> valid (config suffix))
    [
      "container.namespaces={pid='host',ipc='host',uts='host',cgroup='host'}";
      "container.namespaces={pid='container:other',ipc='ns:/proc/1/ns/ipc'}";
      "container.namespaces.user='nomap'";
      "user.mode='image'\ncontainer.namespaces.user='auto'";
      "user={mode='keep-id',name='dev'}\ncontainer.namespaces.pid='host'";
    ];
  List.iter
    (fun (suffix, path) ->
      match Config.Validate.check (config suffix) with
      | Error [ e ] ->
          if e.path <> [ "container"; "namespaces"; path ] then failwith suffix
      | _ -> failwith suffix)
    [
      ("container.namespaces.pid=''", "pid");
      ("container.namespaces.uts='  '", "uts");
      ("container.namespaces.ipc=\"a\\u0000b\"", "ipc");
      ( "user={mode='keep-id',name='dev'}\ncontainer.namespaces.user='host'",
        "user" );
    ]

let max_age () =
  let seconds = Alcotest.(result (option int) string) in
  let check value expected =
    Alcotest.check seconds value expected
      (Config.Validate.max_age_seconds value);
    let c = config (Printf.sprintf "image.max_age='%s'" value) in
    match expected with
    | Ok _ -> valid c
    | Error message ->
        assert (errors c = [ { path = [ "image"; "max_age" ]; message } ])
  in
  check "off" (Ok None);
  check "1h" (Ok (Some 3600));
  check "30d" (Ok (Some 2_592_000));
  check "2w" (Ok (Some 1_209_600));
  let expected =
    Error
      "Expected \"off\" or an age: a positive integer without leading zeros \
       and an h, d or w suffix, such as \"30d\""
  in
  List.iter
    (fun value -> check value expected)
    [
      "";
      "d";
      "7";
      "0d";
      "07d";
      "-7d";
      "+7d";
      "7D";
      "7m";
      "7 d";
      " 7d";
      "1.5d";
      "1_0d";
      "0x1d";
      "1d12h";
      "OFF";
      "never";
    ];
  check "99999999999999999999d" (Error "Age is too large");
  check (string_of_int max_int ^ "h") (Error "Age is too large")

(* Resource limits: cpus is a positive finite number; sizes are positive
   integers without leading zeros and an optional b, k, m or g suffix;
   memory_swap is -1 or at least memory and requires it; pids is positive. *)
let resource_limits () =
  List.iter
    (fun suffix -> valid (config suffix))
    [
      "container.resources={cpus=2.5,memory='4g',memory_swap='6g',pids=1024}";
      "container.resources={cpus=1}";
      "container.resources={cpus=0.01}";
      "container.resources={memory='512M'}";
      "container.resources={memory='1073741824'}";
      "container.resources={memory='100b'}";
      "container.resources={memory='4K',memory_swap='-1'}";
      "container.resources={memory='1g',memory_swap='1024m'}";
      "container.resources={pids=1}";
      "container.resources={}";
    ];
  List.iter
    (fun (suffix, key, message) ->
      match Config.Validate.check (config suffix) with
      | Error [ e ] ->
          if e.path <> [ "container"; "resources"; key ] then failwith suffix;
          if e.message <> message then failwith (suffix ^ ": " ^ e.message)
      | _ -> failwith suffix)
    [
      ("container.resources.cpus=0", "cpus", "Must be greater than 0");
      ("container.resources.cpus=-1.5", "cpus", "Must be greater than 0");
      ("container.resources.cpus=inf", "cpus", "Expected a finite number");
      ("container.resources.cpus=nan", "cpus", "Expected a finite number");
      ("container.resources.pids=0", "pids", "Must be a positive integer");
      ("container.resources.pids=-1", "pids", "Must be a positive integer");
      ( "container.resources.memory_swap='4g'",
        "memory_swap",
        "Requires container.resources.memory" );
      ( "container.resources.memory_swap='-1'",
        "memory_swap",
        "Requires container.resources.memory" );
      ( "container.resources={memory='4g',memory_swap='4095m'}",
        "memory_swap",
        "Must not be smaller than container.resources.memory" );
      ( "container.resources.memory='99999999999999999999'",
        "memory",
        "Size is too large" );
      ( "container.resources.memory='9999999999999999g'",
        "memory",
        "Size is too large" );
    ];
  let size_error =
    "Expected a size: a positive integer without leading zeros and an optional \
     b, k, m or g suffix"
  in
  List.iter
    (fun value ->
      List.iter
        (fun (suffix, key) ->
          match Config.Validate.check (config suffix) with
          | Error [ e ] ->
              if
                e.path <> [ "container"; "resources"; key ]
                || e.message <> size_error
              then failwith suffix
          | _ -> failwith suffix)
        [
          ("container.resources.memory='" ^ value ^ "'", "memory");
          ( "container.resources={memory='1g',memory_swap='" ^ value ^ "'}",
            "memory_swap" );
        ])
    [ ""; "0"; "04g"; "g"; "4gb"; "4 g"; "4t"; "-4g"; "1.5g"; "+4g"; "4k " ]

(* Secrets: names and relative targets must not contain the --secret
   separators; env secrets take a variable name and no file options; mount
   secrets take a container path or target name, IDs and an octal mode. *)
let secrets () =
  List.iter
    (fun suffix -> valid (config suffix))
    [
      "container.secrets=[{name='npmrc'}]";
      "container.secrets=[{name='npmrc',target='/home/dev/.npmrc',uid=1000,gid=1000,mode='0400'}]";
      "container.secrets=[{name='npmrc',type='mount',target='npmrc',mode='644'}]";
      (* Podman splits options at the first '=', so '=' and spaces are fine in
         an absolute path; only ',' separates options. *)
      "container.secrets=[{name='a',target='/home/dev/a=b c'}]";
      "container.secrets=[{name='github-token',type='env',target='GITHUB_TOKEN'}]";
      "container.secrets=[{name='TOKEN',type='env'}]";
    ];
  List.iter
    (fun (suffix, key) ->
      match Config.Validate.check (config suffix) with
      | Error [ e ] ->
          if e.path <> [ "container"; "secrets[0]"; key ] then failwith suffix
      | _ -> failwith suffix)
    [
      ("container.secrets=[{name=''}]", "name");
      ("container.secrets=[{name='a b'}]", "name");
      ("container.secrets=[{name='a,type=env'}]", "name");
      ("container.secrets=[{name='a=b'}]", "name");
      (* Podman would expose it as a variable named github-token: none. *)
      ("container.secrets=[{name='github-token',type='env'}]", "name");
      ("container.secrets=[{name='a',type='env',target='1X'}]", "target");
      ("container.secrets=[{name='a',type='env',target='A',uid=1}]", "uid");
      ("container.secrets=[{name='a',type='env',target='A',gid=1}]", "gid");
      ( "container.secrets=[{name='a',type='env',target='A',mode='0400'}]",
        "mode" );
      ("container.secrets=[{name='a',target='rel ative'}]", "target");
      ("container.secrets=[{name='a',target='x,uid=0'}]", "target");
      ("container.secrets=[{name='a',target='/a/../b'}]", "target");
      ("container.secrets=[{name='a',target='/a,b'}]", "target");
      ("container.secrets=[{name='a',target='/a,uid=0'}]", "target");
      ("container.secrets=[{name='a',uid=-1}]", "uid");
      ("container.secrets=[{name='a',gid=4294967295}]", "gid");
      ("container.secrets=[{name='a',mode='400 '}]", "mode");
      ("container.secrets=[{name='a',mode='0800'}]", "mode");
      ("container.secrets=[{name='a',mode='40'}]", "mode");
      ("container.secrets=[{name='a',mode='04000'}]", "mode");
    ]

(* Mount entries: per-type required and rejected keys, container paths,
   unique targets including the workspace, and value formats. *)
let mount_entries () =
  List.iter
    (fun suffix -> valid (config suffix))
    [
      "mounts.volumes=[{source='~/.ssh',target='/home/dev/.ssh',readonly=true,relabel='none'}]";
      "mounts.volumes=[{source='relative/dir',target='/d',type='bind'}]";
      "mounts.volumes=[{source='cache',target='/c',type='volume',readonly=true}]";
      "mounts.volumes=[{source='My_project.cache-2',target='/c',type='volume'}]";
      "mounts.volumes=[{source='docker.io/library/alpine:3.23',target='/i',type='image',subpath='/etc',readonly=false}]";
      "mounts.volumes=[{target='/t',type='tmpfs',size=268435456,mode='1777',chown=true,readonly=true}]";
      "mounts.volumes=[{target='/dev/pts2',type='devpts',uid=0,gid=5,mode='620',max=1024}]";
      "mounts.volumes=[{target='/t',type='tmpfs',mode='7'}]";
      "mounts.workspace.target='/workspace'\n\
       mounts.volumes=[{target='/workspace/sub',type='tmpfs'}]";
    ];
  List.iter
    (fun (suffix, path) ->
      match Config.Validate.check (config suffix) with
      | Error [ e ] -> if e.path <> "mounts" :: path then failwith suffix
      | Error es ->
          failwith
            (suffix ^ ": "
            ^ String.concat "; " (List.map Config.Validate.error_to_string es))
      | Ok () -> failwith suffix)
    [
      ("mounts.volumes=[{target='/b'}]", [ "volumes[0]"; "source" ]);
      ( "mounts.volumes=[{target='/v',type='volume'}]",
        [ "volumes[0]"; "source" ] );
      ( "mounts.volumes=[{source='/var/cache',target='/v',type='volume'}]",
        [ "volumes[0]"; "source" ] );
      ( "mounts.volumes=[{source='~/cache',target='/v',type='volume'}]",
        [ "volumes[0]"; "source" ] );
      ( "mounts.volumes=[{source='.cache',target='/v',type='volume'}]",
        [ "volumes[0]"; "source" ] );
      ( "mounts.volumes=[{source='my cache',target='/v',type='volume'}]",
        [ "volumes[0]"; "source" ] );
      ("mounts.volumes=[{target='/i',type='image'}]", [ "volumes[0]"; "source" ]);
      ( "mounts.volumes=[{source='/s',target='/t',type='tmpfs'}]",
        [ "volumes[0]"; "source" ] );
      ( "mounts.volumes=[{source='/s',target='/t',type='devpts'}]",
        [ "volumes[0]"; "source" ] );
      ( "mounts.volumes=[{source='/s',target='/b',size=1}]",
        [ "volumes[0]"; "size" ] );
      ( "mounts.volumes=[{source='v',target='/v',type='volume',relabel='shared'}]",
        [ "volumes[0]"; "relabel" ] );
      ( "mounts.volumes=[{source='i',target='/i',type='image',chown=true}]",
        [ "volumes[0]"; "chown" ] );
      ( "mounts.volumes=[{target='/t',type='tmpfs',subpath='/x'}]",
        [ "volumes[0]"; "subpath" ] );
      ( "mounts.volumes=[{target='/p',type='devpts',readonly=true}]",
        [ "volumes[0]"; "readonly" ] );
      ( "mounts.volumes=[{target='/p',type='devpts',size=1}]",
        [ "volumes[0]"; "size" ] );
      ( "mounts.volumes=[{source='/s',target='/b',uid=0}]",
        [ "volumes[0]"; "uid" ] );
      ( "mounts.volumes=[{source='/s',target='relative'}]",
        [ "volumes[0]"; "target" ] );
      ( "mounts.volumes=[{source='/s',target='/a/../b'}]",
        [ "volumes[0]"; "target" ] );
      ( "mounts.volumes=[{source='/s',target='/a,b'}]",
        [ "volumes[0]"; "target" ] );
      ( "mounts.volumes=[{source='/a,b',target='/b'}]",
        [ "volumes[0]"; "source" ] );
      ("mounts.volumes=[{source='  ',target='/b'}]", [ "volumes[0]"; "source" ]);
      ( "mounts.volumes=[{source='alpine latest',target='/i',type='image'}]",
        [ "volumes[0]"; "source" ] );
      ( "mounts.volumes=[{source='alpine',target='/i',type='image',subpath='etc'}]",
        [ "volumes[0]"; "subpath" ] );
      ( "mounts.volumes=[{source='alpine',target='/i',type='image',subpath='/a/./b'}]",
        [ "volumes[0]"; "subpath" ] );
      ( "mounts.volumes=[{target='/t',type='tmpfs',mode='18'}]",
        [ "volumes[0]"; "mode" ] );
      ( "mounts.volumes=[{target='/t',type='tmpfs',mode='01777'}]",
        [ "volumes[0]"; "mode" ] );
      ( "mounts.volumes=[{target='/t',type='tmpfs',size=0}]",
        [ "volumes[0]"; "size" ] );
      ( "mounts.volumes=[{target='/p',type='devpts',max=0}]",
        [ "volumes[0]"; "max" ] );
      ( "mounts.volumes=[{target='/p',type='devpts',gid=-1}]",
        [ "volumes[0]"; "gid" ] );
      ( "mounts.volumes=[{target='/t',type='tmpfs'},{target='/t/',type='tmpfs'}]",
        [ "volumes[1]"; "target" ] );
      ( "mounts.workspace.target='/workspace'\n\
         mounts.volumes=[{target='/workspace',type='tmpfs'}]",
        [ "volumes[0]"; "target" ] );
    ];
  match
    Config.Validate.check
      (config
         "mounts.workspace.target='/w'\n\
          mounts.volumes=[{target='/a',type='tmpfs'},{target='/w',type='tmpfs'},{target='/a',type='tmpfs'}]")
  with
  | Error [ a; b ] ->
      Alcotest.(check string)
        "a.message" "Duplicates mounts.workspace.target" a.message;
      Alcotest.(check string)
        "b.message" "Duplicates mounts.volumes[0].target" b.message
  | _ -> assert false

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "config_validate"
    [
      ( "schema",
        [
          case "valid configurations" valid_configurations;
          case "invalid values" invalid_values;
        ] );
      ( "names",
        [
          case "project and derived names" name_lengths;
          case "image names" image_names;
          case "image max_age" max_age;
          case "action names" action_names;
        ] );
      ( "container",
        [
          case "security options" security_options;
          case "environment and env files" environment;
          case "namespace modes" namespaces;
          case "resource limits" resource_limits;
          case "secrets" secrets;
        ] );
      ( "network",
        [ case "DNS entries" dns; case "published ports" published_ports ] );
      ("mounts", [ case "mount entries" mount_entries ]);
    ]
