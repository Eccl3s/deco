open Deco

let load text =
  let source = Result.get_ok (Config.Decode.from_string text) in
  let effective = Result.get_ok (Config.Resolve.apply source) in
  ({
     ignored_paths = [];
     contents = "";
     project = { root = "/project"; config_path = "/project/.deco/config.toml" };
     source;
     effective;
     host_paths =
       {
         build_context = "/project/.deco/build";
         containerfile = "/project/.deco/build/Containerfile";
         workspace_source = None;
         env_files = [];
         protected = [];
         deco_protection = Not_applicable;
         git_protection = Not_applicable;
         volume_sources = [];
       };
     identity = User_identity.Image;
   }
    : Config_loader.t)

(* Changing the age limit must not make a container incompatible. *)
let max_age () =
  let digest suffix =
    Create_settings.of_loaded (load ("project.name='x'\n" ^ suffix))
  in
  Alcotest.(check string)
    "not a create setting" (digest "")
    (digest "image.max_age='7d'")

let digest () =
  Alcotest.(check string)
    "label name" "dev.deco.create-digest" Create_settings.label;
  (* Stable, and formatted like the trust digest. *)
  let empty = Create_settings.digest [] in
  assert (empty = Create_settings.digest []);
  let prefix = "blake2b-256:" in
  assert (String.starts_with ~prefix empty);
  let hex = String.sub empty 12 (String.length empty - 12) in
  Alcotest.(check int) "hex digits" 64 (String.length hex);
  assert (
    String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) hex);
  (* Known answers, computed independently, guard the persisted encoding: any
     drift would make every labelled container incompatible. *)
  Alcotest.(check string)
    "empty"
    "blake2b-256:0e5751c026e543b2e8ab2eb06099daa1d1e5df47778f7787faab45cdf12fe3a8"
    empty;
  Alcotest.(check string)
    "known answer"
    "blake2b-256:587eb695f312145d7d6f45fef290546f139b18a17792f8612e1c98218c8f714b"
    (Create_settings.digest [ ("container.cap_drop", "ALL") ]);
  (* Order does not matter; content does. *)
  let a = [ ("container.cap_drop", "ALL"); ("network.mode", "pasta") ] in
  assert (Create_settings.digest a = Create_settings.digest (List.rev a));
  assert (Create_settings.digest a <> empty);
  assert (
    Create_settings.digest [ ("k", "a") ]
    <> Create_settings.digest [ ("k", "b") ]);
  (* Length prefixes keep key/value boundaries distinct. *)
  assert (
    Create_settings.digest [ ("ab", "c") ]
    <> Create_settings.digest [ ("a", "bc") ]);
  assert (
    Create_settings.digest [ ("a", ""); ("b", "") ]
    <> Create_settings.digest [ ("a", "b") ]);
  (* Duplicate keys are a programming error. *)
  assert (
    match Create_settings.digest [ ("k", "a"); ("k", "b") ] with
    | _ -> false
    | exception Invalid_argument _ -> true);
  (* Settings that do not change podman create do not contribute, so this
     configuration matches a container created before the label existed. *)
  let loaded =
    load
      "project.name='example'\n\
       container.workdir='/work'\n\
       container.shell='/bin/zsh'\n\
       hooks.post_start='echo ready'\n"
  in
  assert (Create_settings.fields loaded = []);
  assert (Create_settings.of_loaded loaded = empty)

(* Security options contribute only when they change podman create. *)
let security_options () =
  let prefixed values =
    String.concat ""
      (List.map
         (fun v ->
           let b = Bytes.create 8 in
           Bytes.set_int64_be b 0 (Int64.of_int (String.length v));
           Bytes.to_string b ^ v)
         values)
  in
  let fields text =
    Create_settings.fields (load ("project.name='x'\n" ^ text))
  in
  let empty = Create_settings.digest [] in
  List.iter
    (fun text ->
      assert (fields text = []);
      assert (
        Create_settings.of_loaded (load ("project.name='x'\n" ^ text)) = empty))
    [
      "";
      "container.privileged=false";
      "container={devices=[],cap_add=[],cap_drop=[],security_options=[]}";
    ];
  assert (
    fields
      "container.privileged=true\n\
       container.devices=['/dev/fuse','/dev/a:/dev/b']\n\
       container.cap_add=['SYS_ADMIN']\n\
       container.cap_drop=['ALL']\n\
       container.security_options=['label=disable']"
    = [
        ("container.privileged", "true");
        ("container.devices", prefixed [ "/dev/fuse"; "/dev/a:/dev/b" ]);
        ("container.cap_add", prefixed [ "SYS_ADMIN" ]);
        ("container.cap_drop", prefixed [ "ALL" ]);
        ("container.security_options", prefixed [ "label=disable" ]);
      ]);
  (* Every setting changes the digest, and so does reordering a list. *)
  let digest text =
    Create_settings.of_loaded (load ("project.name='x'\n" ^ text))
  in
  let all =
    List.map digest
      [
        "";
        "container.privileged=true";
        "container.devices=['/dev/fuse']";
        "container.cap_add=['ALL']";
        "container.cap_drop=['ALL']";
        "container.security_options=['ALL']";
        "container.cap_drop=['ALL','MKNOD']";
        "container.cap_drop=['MKNOD','ALL']";
      ]
  in
  assert (List.length (List.sort_uniq compare all) = List.length all)

(* List values are length-prefixed, so the digest does not rely on validation
   rejecting NUL: one entry containing NUL cannot collide with two entries. *)
let length_prefixes () =
  let base = load "project.name='x'\n" in
  let with_options security_options =
    Create_settings.of_loaded
      {
        base with
        effective =
          {
            base.effective with
            container = { base.effective.container with security_options };
          };
      }
  in
  assert (with_options [ "a"; "b" ] <> with_options [ "a\000b" ]);
  assert (with_options [ "ab" ] <> with_options [ "a"; "b" ])

(* Env files (canonical paths) and the environment (name, value pairs)
   contribute in configured order, only when configured. *)
let environment () =
  let prefixed values =
    String.concat ""
      (List.map
         (fun v ->
           let b = Bytes.create 8 in
           Bytes.set_int64_be b 0 (Int64.of_int (String.length v));
           Bytes.to_string b ^ v)
         values)
  in
  let load ?(env_files = []) text =
    let loaded = load ("project.name='x'\n" ^ text) in
    { loaded with host_paths = { loaded.host_paths with env_files } }
  in
  assert (
    Create_settings.fields (load "container={environment={},env_files=[]}") = []);
  assert (
    Create_settings.fields
      (load
         ~env_files:[ "/project/b.env"; "/host/a.env" ]
         "container.env_files=['b.env','~/a.env']\n\
          container.environment={ZED='z',ALPHA=''}")
    = [
        ("container.env_files", prefixed [ "/project/b.env"; "/host/a.env" ]);
        ("container.environment", prefixed [ "ZED"; "z"; "ALPHA"; "" ]);
      ]);
  let digest ?env_files text =
    Create_settings.of_loaded (load ?env_files text)
  in
  let all =
    [
      digest "";
      digest "container.environment.A='1'";
      digest "container.environment.A='2'";
      digest "container.environment.B='1'";
      digest "container.environment={A='1',B='2'}";
      digest "container.environment={B='2',A='1'}";
      (* Name/value boundaries are length-prefixed. *)
      digest "container.environment={A='B',C=''}";
      digest "container.environment={A='',BC=''}";
      digest ~env_files:[ "/a.env" ] "container.env_files=['/a.env']";
      digest ~env_files:[ "/b.env" ] "container.env_files=['/b.env']";
      digest ~env_files:[ "/a.env"; "/b.env" ]
        "container.env_files=['/a.env','/b.env']";
      digest ~env_files:[ "/b.env"; "/a.env" ]
        "container.env_files=['/b.env','/a.env']";
    ]
  in
  assert (List.length (List.sort_uniq compare all) = List.length all);
  (* Only resolved paths count: two spellings of one file give one digest. *)
  assert (
    digest ~env_files:[ "/project/.env" ] "container.env_files=['.env']"
    = digest ~env_files:[ "/project/.env" ]
        "container.env_files=['/project/.env']")

(* Protected workspace paths contribute their sources and targets, in order,
   when there are any. *)
let protected_paths () =
  let prefixed values =
    String.concat ""
      (List.map
         (fun v ->
           let b = Bytes.create 8 in
           Bytes.set_int64_be b 0 (Int64.of_int (String.length v));
           Bytes.to_string b ^ v)
         values)
  in
  let with_protected protected =
    let loaded = load "project.name='x'\n" in
    { loaded with host_paths = { loaded.host_paths with protected } }
  in
  let deco : Host_paths.protected_path =
    { source = "/project/.deco"; target = "/w/.deco" }
  and git : Host_paths.protected_path =
    { source = "/project/.git"; target = "/w/.git" }
  in
  assert (Create_settings.fields (with_protected []) = []);
  assert (
    Create_settings.fields (with_protected [ deco; git ])
    = [
        ( "mounts.protected",
          prefixed [ "/project/.deco"; "/w/.deco"; "/project/.git"; "/w/.git" ]
        );
      ]);
  let digest protected = Create_settings.of_loaded (with_protected protected) in
  let all =
    [
      digest [];
      digest [ deco ];
      digest [ deco; git ];
      digest [ git; deco ];
      digest [ { deco with target = "/other/.deco" } ];
    ]
  in
  assert (List.length (List.sort_uniq compare all) = List.length all)

(* The network mode contributes only when set, and DNS servers only when
   configured, in configured order. *)
let network () =
  let prefixed values =
    String.concat ""
      (List.map
         (fun v ->
           let b = Bytes.create 8 in
           Bytes.set_int64_be b 0 (Int64.of_int (String.length v));
           Bytes.to_string b ^ v)
         values)
  in
  let fields text =
    Create_settings.fields (load ("project.name='x'\n" ^ text))
  in
  let digest text =
    Create_settings.of_loaded (load ("project.name='x'\n" ^ text))
  in
  let empty = Create_settings.digest [] in
  List.iter
    (fun text ->
      assert (fields text = []);
      assert (digest text = empty))
    [ "network={}"; "network.dns=[]" ];
  Alcotest.(check (list (pair string string)))
    "network mode"
    [ ("network.mode", "pasta") ]
    (fields "network.mode='pasta'");
  assert (
    fields "network={mode='bridge',dns=['9.9.9.9','2606:4700:4700::1111']}"
    = [
        ("network.mode", "bridge");
        ("network.dns", prefixed [ "9.9.9.9"; "2606:4700:4700::1111" ]);
      ]);
  let all =
    List.map digest
      [
        "";
        "network.mode='bridge'";
        "network.mode='host'";
        "network.mode='pasta'";
        "network.dns=['1.1.1.1']";
        "network.dns=['9.9.9.9']";
        "network.dns=['1.1.1.1','9.9.9.9']";
        "network.dns=['9.9.9.9','1.1.1.1']";
        "network={mode='pasta',dns=['1.1.1.1']}";
      ]
  in
  assert (List.length (List.sort_uniq compare all) = List.length all)

(* Published ports contribute their publish values in configured order, only
   when configured; explicit defaults hash like omitted ones. *)
let ports () =
  let prefixed values =
    String.concat ""
      (List.map
         (fun v ->
           let b = Bytes.create 8 in
           Bytes.set_int64_be b 0 (Int64.of_int (String.length v));
           Bytes.to_string b ^ v)
         values)
  in
  let fields text =
    Create_settings.fields (load ("project.name='x'\n" ^ text))
  in
  let digest text =
    Create_settings.of_loaded (load ("project.name='x'\n" ^ text))
  in
  assert (fields "network.ports=[]" = []);
  assert (
    fields
      "network.ports=[{host=3000,container=80},{host=53,container=53,protocol='udp',bind='::1'}]"
    = [
        ( "network.ports",
          prefixed [ "127.0.0.1:3000:80/tcp"; "[::1]:53:53/udp" ] );
      ]);
  assert (
    digest "network.ports=[{host=3000,container=80}]"
    = digest
        "network.ports=[{host=3000,container=80,protocol='tcp',bind='127.0.0.1'}]");
  let all =
    List.map digest
      [
        "";
        "network.ports=[{host=3000,container=80}]";
        "network.ports=[{host=3001,container=80}]";
        "network.ports=[{host=3000,container=81}]";
        "network.ports=[{host=3000,container=80,protocol='udp'}]";
        "network.ports=[{host=3000,container=80,bind='0.0.0.0'}]";
        "network.ports=[{host=3000,container=80},{host=4000,container=90}]";
        "network.ports=[{host=4000,container=90},{host=3000,container=80}]";
        "network={mode='pasta',ports=[{host=3000,container=80}]}";
      ]
  in
  assert (List.length (List.sort_uniq compare all) = List.length all)

(* Each configured namespace mode contributes as written; unset modes do not. *)
let namespaces () =
  let fields text =
    Create_settings.fields (load ("project.name='x'\n" ^ text))
  in
  let digest text =
    Create_settings.of_loaded (load ("project.name='x'\n" ^ text))
  in
  assert (fields "container.namespaces={}" = []);
  Alcotest.(check (list (pair string string)))
    "namespaces in order"
    [
      ("container.namespaces.pid", "host");
      ("container.namespaces.user", "nomap");
    ]
    (fields "container.namespaces={user='nomap',pid='host'}");
  let all =
    List.map digest
      [
        "";
        "container.namespaces.pid='host'";
        "container.namespaces.pid='private'";
        "container.namespaces.ipc='host'";
        "container.namespaces.uts='host'";
        "container.namespaces.cgroup='host'";
        "container.namespaces.user='host'";
        "container.namespaces={pid='host',ipc='host'}";
      ]
  in
  assert (List.length (List.sort_uniq compare all) = List.length all)

(* Each configured resource limit contributes, cpus normalised and sizes as
   written; unset limits do not. *)
let resources () =
  let fields text =
    Create_settings.fields (load ("project.name='x'\n" ^ text))
  in
  let digest text =
    Create_settings.of_loaded (load ("project.name='x'\n" ^ text))
  in
  assert (fields "container.resources={}" = []);
  Alcotest.(check (list (pair string string)))
    "resources in order"
    [
      ("container.resources.cpus", "2");
      ("container.resources.memory", "4g");
      ("container.resources.pids", "64");
    ]
    (fields "container.resources={pids=64,cpus=2.0,memory='4g'}");
  assert (
    digest "container.resources.cpus=2" = digest "container.resources.cpus=2.0");
  assert (digest "container.resources={}" = digest "");
  let all =
    List.map digest
      [
        "";
        "container.resources.cpus=2";
        "container.resources.cpus=2.5";
        "container.resources.memory='4g'";
        "container.resources.memory='4096m'";
        "container.resources={memory='4g',memory_swap='-1'}";
        "container.resources={memory='4g',memory_swap='6g'}";
        "container.resources.pids=64";
        "container.resources.pids=65";
      ]
  in
  assert (List.length (List.sort_uniq compare all) = List.length all)

(* check_resources reads podman info only when a limit is configured, and
   reports every limit the host cannot apply. *)
let check_resources () =
  let info json =
    Ok { Process.status = Unix.WEXITED 0; stdout = json; stderr = "" }
  in
  let check ?(response = info "{}") text =
    let calls = ref 0 in
    let run argv =
      if argv <> Podman_command.info then failwith (String.concat " " argv);
      incr calls;
      response
    in
    let result =
      Container_runtime.check_resources ~run
        (load ("project.name='x'\n" ^ text))
    in
    (result, !calls)
  in
  let host ?(version = "v2") ?(rootless = true) ?(cpus = 4) controllers =
    info
      (Printf.sprintf
         {|{"host":{"cgroupVersion":"%s","cgroupControllers":[%s],"cpus":%d,"security":{"rootless":%b}}}|}
         version
         (String.concat "," (List.map (Printf.sprintf "%S") controllers))
         cpus rootless)
  in
  let all =
    "container.resources={cpus=2,memory='4g',memory_swap='6g',pids=64}"
  in
  assert (check "" = (Ok [], 0));
  assert (check "container.resources={}" = (Ok [], 0));
  assert (check ~response:(host [ "cpu"; "memory"; "pids" ]) all = (Ok [], 1));
  (* This host's shape: rootless cgroups v2 without the cpu controller. *)
  assert (
    check ~response:(host [ "memory"; "pids" ]) all
    = ( Ok
          [
            "container.resources.cpus requires the cpu cgroup controller, \
             which Podman cannot use on this host";
          ],
        1 ));
  assert (
    check ~response:(host []) all
    = ( Ok
          (List.map
             (fun (key, controller) ->
               "container.resources." ^ key ^ " requires the " ^ controller
               ^ " cgroup controller, which Podman cannot use on this host")
             [
               ("cpus", "cpu");
               ("memory", "memory");
               ("memory_swap", "memory");
               ("pids", "pids");
             ]),
        1 ));
  (* Unknown controllers fail closed. *)
  assert (
    check "container.resources.pids=64"
    = ( Ok
          [
            "container.resources.pids requires the pids cgroup controller, \
             which Podman did not report";
          ],
        1 ));
  (* Rootless cgroups v1 refuses every limit; rootful v1 uses the
     controllers. *)
  assert (
    check
      ~response:(host ~version:"v1" [ "cpu"; "memory"; "pids" ])
      "container.resources={memory='4g',pids=64}"
    = ( Ok
          [
            "container.resources.memory cannot be applied by rootless Podman \
             on cgroups v1";
            "container.resources.pids cannot be applied by rootless Podman on \
             cgroups v1";
          ],
        1 ));
  assert (
    check
      ~response:(host ~version:"v1" ~rootless:false [ "memory" ])
      "container.resources.memory='4g'"
    = (Ok [], 1));
  (* cpus may not exceed the online CPU count, when it is known. *)
  assert (
    check ~response:(host ~cpus:4 [ "cpu" ]) "container.resources.cpus=4"
    = (Ok [], 1));
  assert (
    check ~response:(host ~cpus:4 [ "cpu" ]) "container.resources.cpus=4.5"
    = ( Ok
          [
            "container.resources.cpus is 4.5, more than the host's 4 online \
             CPUs";
          ],
        1 ));
  assert (
    check
      ~response:(info {|{"host":{"cgroupControllers":["cpu"]}}|})
      "container.resources.cpus=64"
    = (Ok [], 1));
  (* Podman being unavailable is an error, not a skipped check. *)
  match
    check
      ~response:
        (Ok { Process.status = Unix.WEXITED 125; stdout = ""; stderr = "" })
      "container.resources.pids=64"
  with
  | Error (Podman.Unavailable _), 1 -> ()
  | _ -> assert false

(* check_secrets asks Podman about each configured name once, in sorted order,
   and names every missing one; with no secrets it runs nothing. *)
let check_secrets () =
  let check ~existing text =
    let asked = ref [] in
    let run argv =
      match argv with
      | [ "podman"; "--remote=false"; "secret"; "exists"; "--"; name ] ->
          asked := name :: !asked;
          Ok
            {
              Process.status =
                Unix.WEXITED (if List.mem name existing then 0 else 1);
              stdout = "";
              stderr = "";
            }
      | _ -> failwith (String.concat " " argv)
    in
    let result =
      Container_runtime.check_secrets ~run (load ("project.name='x'\n" ^ text))
    in
    (result, List.rev !asked)
  in
  assert (check ~existing:[] "" = (Ok (), []));
  let two =
    "container.secrets=[{name='b'},{name='a',type='env',target='A'},{name='b',target='x'}]"
  in
  assert (check ~existing:[ "a"; "b" ] two = (Ok (), [ "a"; "b" ]));
  assert (
    check ~existing:[ "a" ] two
    = ( Error
          (Container_runtime.Conflict
             "Secret b does not exist; create it with podman secret create"),
        [ "a"; "b" ] ));
  assert (
    fst (check ~existing:[] two)
    = Error
        (Container_runtime.Conflict
           "Secrets a, b do not exist; create them with podman secret create"))

(* Secrets contribute their --secret values in configured order, only when
   configured. *)
let secrets () =
  let prefixed values =
    String.concat ""
      (List.map
         (fun v ->
           let b = Bytes.create 8 in
           Bytes.set_int64_be b 0 (Int64.of_int (String.length v));
           Bytes.to_string b ^ v)
         values)
  in
  let fields text =
    Create_settings.fields (load ("project.name='x'\n" ^ text))
  in
  let digest text =
    Create_settings.of_loaded (load ("project.name='x'\n" ^ text))
  in
  assert (fields "container.secrets=[]" = []);
  assert (
    fields
      "container.secrets=[{name='npmrc',mode='0400'},{name='TOKEN',type='env'}]"
    = [
        ( "container.secrets",
          prefixed [ "npmrc,type=mount,mode=0400"; "TOKEN,type=env" ] );
      ]);
  assert (
    digest "container.secrets=[{name='a'}]"
    = digest "container.secrets=[{name='a',type='mount'}]");
  let all =
    List.map digest
      [
        "";
        "container.secrets=[{name='a'}]";
        "container.secrets=[{name='b'}]";
        "container.secrets=[{name='a',target='x'}]";
        "container.secrets=[{name='a',uid=1}]";
        "container.secrets=[{name='a',mode='0400'}]";
        "container.secrets=[{name='A',type='env'}]";
        "container.secrets=[{name='a'},{name='b'}]";
        "container.secrets=[{name='b'},{name='a'}]";
      ]
  in
  assert (List.length (List.sort_uniq compare all) = List.length all)

(* Image mount sources leave out the project image, however it is written,
   and each missing one is named; nothing runs without image mounts. *)
let image_mount_sources () =
  let sources text =
    Container_runtime.image_mount_sources (load ("project.name='x'\n" ^ text))
  in
  assert (sources "mounts.volumes=[{target='/t',type='tmpfs'}]" = []);
  Alcotest.(check (list string))
    "image sources sorted" [ "a"; "b" ]
    (sources
       "mounts.volumes=[{source='b',target='/1',type='image'},\n\
       \  {source='x-dev-image:latest',target='/2',type='image'},\n\
       \  {source='localhost/x-dev-image:latest',target='/3',type='image'},\n\
       \  {source='x-dev-image',target='/4',type='image'},\n\
       \  {source='localhost/x-dev-image',target='/5',type='image'},\n\
       \  {source='a',target='/6',type='image'},\n\
       \  {source='b',target='/7',type='image',subpath='/etc'},\n\
       \  {source='b',target='/8',type='volume'}]");
  (* With another tag, the untagged name is a different image. *)
  Alcotest.(check (list string))
    "project image left out" [ "x-dev-image" ]
    (sources
       "image.tag='dev'\n\
        mounts.volumes=[{source='x-dev-image',target='/1',type='image'},\n\
       \  {source='x-dev-image:dev',target='/2',type='image'}]");
  let check ~existing text =
    let asked = ref [] in
    let run = function
      | [ "podman"; "--remote=false"; "image"; "exists"; "--"; name ] ->
          asked := name :: !asked;
          Ok
            {
              Process.status =
                Unix.WEXITED (if List.mem name existing then 0 else 1);
              stdout = "";
              stderr = "";
            }
      | argv -> failwith (String.concat " " argv)
    in
    let result =
      Container_runtime.check_image_sources ~run
        (load ("project.name='x'\n" ^ text))
    in
    (result, List.rev !asked)
  in
  let two =
    "mounts.volumes=[{source='b',target='/1',type='image'},\n\
    \  {source='a',target='/2',type='image'}]"
  in
  assert (check ~existing:[] "" = (Ok (), []));
  assert (check ~existing:[ "a"; "b" ] two = (Ok (), [ "a"; "b" ]));
  assert (
    fst (check ~existing:[ "a" ] two)
    = Error
        (Container_runtime.Conflict
           "Image b does not exist locally; pull or build it, since Deco does \
            not pull mount sources"));
  assert (
    fst (check ~existing:[] two)
    = Error
        (Container_runtime.Conflict
           "Images a, b do not exist locally; pull or build them, since Deco \
            does not pull mount sources"))

(* Applied mounts contribute their --mount values, with canonical bind
   sources, in configured order; named volumes and no mounts contribute
   nothing. *)
let mounts () =
  let prefixed values =
    String.concat ""
      (List.map
         (fun v ->
           let b = Bytes.create 8 in
           Bytes.set_int64_be b 0 (Int64.of_int (String.length v));
           Bytes.to_string b ^ v)
         values)
  in
  let load ?sources text =
    let loaded = load ("project.name='x'\n" ^ text) in
    let volume_sources =
      match sources with
      | Some s -> s
      | None -> List.map (fun _ -> None) loaded.effective.mounts.volumes
    in
    { loaded with host_paths = { loaded.host_paths with volume_sources } }
  in
  let fields ?sources text = Create_settings.fields (load ?sources text) in
  let digest ?sources text = Create_settings.of_loaded (load ?sources text) in
  assert (fields "mounts.volumes=[]" = []);
  assert (
    fields "mounts.volumes=[{source='cache',target='/c',type='volume'}]"
    = [
        ( "mounts.volumes",
          prefixed [ "type=volume,source=cache,destination=/c" ] );
      ]);
  assert (
    fields
      ~sources:[ Some "/home/u/.ssh"; None; None ]
      "mounts.volumes=[{source='~/.ssh',target='/s',readonly=true},\n\
      \  {source='cache',target='/c',type='volume'},\n\
      \  {target='/t',type='tmpfs'}]"
    = [
        ( "mounts.volumes",
          prefixed
            [
              "type=bind,source=/home/u/.ssh,destination=/s,ro=true";
              "type=volume,source=cache,destination=/c";
              "type=tmpfs,destination=/t";
            ] );
      ]);
  (* The digest follows the canonical source, not the configured spelling. *)
  assert (
    digest ~sources:[ Some "/home/u/.ssh" ]
      "mounts.volumes=[{source='~/.ssh',target='/s'}]"
    = digest ~sources:[ Some "/home/u/.ssh" ]
        "mounts.volumes=[{source='/home/u/.ssh',target='/s'}]");
  let all =
    [
      digest "";
      digest ~sources:[ Some "/a" ] "mounts.volumes=[{source='a',target='/s'}]";
      digest ~sources:[ Some "/b" ] "mounts.volumes=[{source='a',target='/s'}]";
      digest ~sources:[ Some "/a" ]
        "mounts.volumes=[{source='a',target='/s',readonly=true}]";
      digest ~sources:[ Some "/a" ]
        "mounts.volumes=[{source='a',target='/s',relabel='shared'}]";
      digest "mounts.volumes=[{target='/t',type='tmpfs'}]";
      digest "mounts.volumes=[{target='/t',type='tmpfs',size=1}]";
      digest "mounts.volumes=[{target='/u',type='tmpfs'}]";
      digest "mounts.volumes=[{source='alpine',target='/i',type='image'}]";
      digest
        "mounts.volumes=[{source='alpine',target='/i',type='image',readonly=false}]";
      digest "mounts.volumes=[{target='/p',type='devpts'}]";
      digest
        "mounts.volumes=[{target='/t',type='tmpfs'},{target='/u',type='tmpfs'}]";
      digest
        "mounts.volumes=[{target='/u',type='tmpfs'},{target='/t',type='tmpfs'}]";
    ]
  in
  assert (List.length (List.sort_uniq compare all) = List.length all)

(* inspect_owned_volumes inspects each configured named volume once, sorted,
   keeps absence, and refuses an unowned one by name; with none it runs
   nothing. *)
let inspect_owned_volumes () =
  let owned =
    {|"Labels":{"dev.deco.managed":"true","dev.deco.project":"x","dev.deco.project-root":"/project"}|}
  in
  let volumes = ref [] in
  let asked = ref [] in
  let run argv =
    let reply status stdout =
      Ok { Process.status = Unix.WEXITED status; stdout; stderr = "" }
    in
    match argv with
    | [ "podman"; "--remote=false"; "volume"; "inspect"; "--"; name ] -> (
        asked := name :: !asked;
        match List.assoc_opt name !volumes with
        | Some labels ->
            reply 0 (Printf.sprintf {|[{"Name":"%s",%s}]|} name labels)
        | None -> reply 125 "")
    | [ "podman"; "--remote=false"; "volume"; "exists"; "--"; _ ] -> reply 1 ""
    | _ -> failwith (String.concat " " argv)
  in
  let check text =
    asked := [];
    let result =
      Container_runtime.inspect_owned_volumes ~run
        (load ("project.name='x'\n" ^ text))
    in
    (result, List.rev !asked)
  in
  assert (check "" = (Ok [], []));
  let config =
    "mounts.volumes=[{source='b',target='/b',type='volume'},\n\
    \  {source='a',target='/a',type='volume'},\n\
    \  {source='b',target='/b2',type='volume'},{target='/t',type='tmpfs'}]"
  in
  volumes := [ ("b", owned) ];
  (match check config with
  | Ok [ ("a", Podman.Absent); ("b", Podman.Present v) ], [ "a"; "b" ] ->
      Alcotest.(check string) "inspected volume" "b" v.Podman.name
  | _ -> assert false);
  volumes := [ ("a", {|"Labels":{}|}); ("b", owned) ];
  match check config with
  | Error (Container_runtime.Conflict message), [ "a" ] ->
      assert (
        String.starts_with ~prefix:"volume a exists but was not created by Deco"
          message)
  | _ -> assert false

(* check_volume_users ignores the project container and names every other
   user of each volume. *)
let check_volume_users () =
  let users = function
    | "a" -> {|[{"Id":"projectcontainer","ImageID":"i","Names":["x-dev"]}]|}
    | "b" ->
        {|[{"Id":"projectcontainer","ImageID":"i","Names":["x-dev"]},{"Id":"0123456789abcdef","ImageID":"i","Names":["other"]}]|}
    | _ -> "[]"
  in
  let run argv =
    match List.rev argv with
    | "json" :: "--format" :: filter :: _
      when String.starts_with ~prefix:"volume=" filter ->
        Ok
          {
            Process.status = Unix.WEXITED 0;
            stdout = users (String.sub filter 7 (String.length filter - 7));
            stderr = "";
          }
    | _ -> failwith (String.concat " " argv)
  in
  let check names =
    Container_runtime.check_volume_users ~run ~except:[ "projectcontainer" ]
      names
  in
  assert (check [] = Ok ());
  assert (check [ "a"; "c" ] = Ok ());
  assert (
    check [ "a"; "b" ]
    = Error
        (Container_runtime.Conflict
           "Volume b is used by another container: other (0123456789ab)\n\
           \  Deco does not remove a volume another container uses; remove \
            those containers first."))

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "create_settings"
    [
      ( "digest",
        [
          case "digest" digest;
          case "length prefixes" length_prefixes;
          case "image max_age" max_age;
        ] );
      ( "container",
        [
          case "security options" security_options;
          case "environment" environment;
          case "namespaces" namespaces;
          case "resources" resources;
          case "secrets" secrets;
        ] );
      ("network", [ case "mode and DNS" network; case "ports" ports ]);
      ( "mounts",
        [
          case "protected paths" protected_paths;
          case "image mount sources" image_mount_sources;
          case "mounts" mounts;
        ] );
      ( "checks",
        [
          case "check_resources" check_resources;
          case "check_secrets" check_secrets;
          case "inspect_owned_volumes" inspect_owned_volumes;
          case "check_volume_users" check_volume_users;
        ] );
    ]
