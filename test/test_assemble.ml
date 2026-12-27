open Deco

(* Fixture: a loaded project, and an image and container that match it. *)
let source =
  Result.get_ok (Config.Decode.from_string "[project]\nname='example'\n")

let effective = Result.get_ok (Config.Resolve.apply source)

let loaded : Config_loader.t =
  {
    ignored_paths = [];
    contents = "";
    source;
    effective;
    project = { root = "/project"; config_path = "/project/.deco/config.toml" };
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
    identity = Image;
  }

let labels =
  [
    ("dev.deco.managed", "true");
    ("dev.deco.project", "example");
    ("dev.deco.project-root", "/project");
  ]

let image : Podman.image =
  { id = "iid"; labels; user = ""; workdir = "/"; created = None }

let c : Podman.container =
  {
    id = "cid";
    labels;
    state = "running";
    image_id = "iid";
    user = "";
    userns = "";
    workdir = "/";
    init = true;
    mounts = [];
    created = None;
  }

let with_volumes text =
  let source =
    Result.get_ok
      (Config.Decode.from_string ("project.name='example'\n" ^ text))
  in
  let effective = Result.get_ok (Config.Resolve.apply source) in
  {
    loaded with
    effective;
    host_paths =
      {
        loaded.host_paths with
        volume_sources = List.map (fun _ -> None) effective.mounts.volumes;
      };
  }

let bind destination : Podman.mount =
  { kind = "bind"; source = "/x"; destination; options = [] }

let configured =
  with_volumes
    "mounts.volumes=[{source='/srv',target='/data/'},\n\
    \  {target='/dev/pts2',type='devpts'}]"

(* A container with bind mounts at /data and /dev/pts2. *)
let with_binds = { c with mounts = [ bind "/data"; bind "/dev/pts2" ] }

let compared =
  {
    with_binds with
    labels =
      with_binds.labels
      @ [ (Create_settings.label, Create_settings.of_loaded configured) ];
  }

let with_pid pid =
  {
    loaded with
    effective =
      {
        loaded.effective with
        container =
          {
            loaded.effective.container with
            namespaces = { loaded.effective.container.namespaces with pid };
          };
      };
  }

let digest value =
  { c with labels = c.labels @ [ (Create_settings.label, value) ] }

let current = digest (Create_settings.of_loaded loaded)

let settings =
  "Container settings differ from the configuration; run deco refresh"

let with_namespaces namespaces =
  {
    loaded with
    effective =
      {
        loaded.effective with
        container = { loaded.effective.container with namespaces };
      };
  }

let unset : Config.Effective.namespaces =
  { pid = None; ipc = None; uts = None; cgroup = None; user = None }

let root = { loaded with identity = User_identity.Root }

let mounted =
  {
    loaded with
    effective =
      {
        loaded.effective with
        mounts =
          {
            workspace =
              Some
                {
                  source = ".";
                  target = "/workspace";
                  relabel = Config.Private;
                  protect_git = true;
                };
            volumes = [];
          };
      };
    host_paths = { loaded.host_paths with workspace_source = Some "/project" };
  }

let mounted_c =
  {
    c with
    mounts =
      [
        {
          Podman.kind = "bind";
          source = "/project";
          destination = "/workspace";
          options = [ "rbind" ];
        };
      ];
  }

(* The fixture's container is compatible with its project. *)
let compatible () =
  assert (Assemble.compatibility loaded image c = Ok ());
  assert (Container_runtime.incompatibilities loaded image c = [])

(* Without a workspace, only bind mounts at configured volume targets are
   expected; Podman reports devpts mounts as bind mounts too. The volumes
   themselves are compared through the create-settings digest. *)
let bind_mounts () =
  Alcotest.(check (list string))
    "unexpected bind mount"
    [ "Unexpected bind mount" ]
    (Container_runtime.incompatibilities loaded image with_binds);
  assert (Container_runtime.incompatibilities configured image compared = [])

(* The mounts themselves compare through the digest: a container created
   before they were configured, or with different ones, needs recreating. *)
let mount_digest () =
  Alcotest.(check (list string))
    "settings differ"
    [ "Container settings differ from the configuration; run deco refresh" ]
    (Container_runtime.incompatibilities configured image with_binds);
  Alcotest.(check (list string))
    "other mounts differ"
    [ "Container settings differ from the configuration; run deco refresh" ]
    (Container_runtime.incompatibilities
       (with_volumes
          "mounts.volumes=[{source='/srv',target='/data/',readonly=true},\n\
          \  {target='/dev/pts2',type='devpts'}]")
       image compared);
  Alcotest.(check (list string))
    "extra bind mount"
    [ "Unexpected bind mount" ]
    (Container_runtime.incompatibilities configured image
       { compared with mounts = compared.mounts @ [ bind "/other" ] })

(* In a shared PID namespace Podman cannot add its init, so the container
   must run without it; a private one still requires it. *)
let shared_pid () =
  (* Each container records the configuration's digest, so only init is
     compared. *)
  let created_for loaded (c : Podman.container) =
    {
      c with
      labels =
        c.labels @ [ (Create_settings.label, Create_settings.of_loaded loaded) ];
    }
  in
  List.iter
    (fun pid ->
      let shared = with_pid (Some pid) in
      Alcotest.(check (list string))
        "init in a shared PID namespace"
        [ "Container init is enabled" ]
        (Container_runtime.incompatibilities shared image (created_for shared c));
      assert (
        Container_runtime.incompatibilities shared image
          (created_for shared { c with init = false })
        = []))
    [ "host"; "container:other"; "ns:/proc/1/ns/pid" ];
  let private_pid = with_pid (Some "private") in
  assert (
    Container_runtime.incompatibilities private_pid image
      (created_for private_pid c)
    = []);
  Alcotest.(check (list string))
    "no init in a private PID namespace"
    [ "Container init is disabled" ]
    (Container_runtime.incompatibilities private_pid image
       (created_for private_pid { c with init = false }))

(* Every mismatch is reported, in a fixed order, and compatibility joins
   them. *)
let every_mismatch () =
  let broken = { c with image_id = "other"; init = false; workdir = "/tmp" } in
  let expected =
    [
      "Container image differs";
      "Container init is disabled";
      "Working directory differs";
    ]
  in
  assert (Container_runtime.incompatibilities loaded image broken = expected);
  assert (
    Assemble.compatibility loaded image broken
    = Error (String.concat "; " expected))

(* The create-settings digest: no label means every setting was unset, which
   matches while no setting contributes; a recorded digest must match. *)
let create_digest () =
  assert (Container_runtime.incompatibilities loaded image current = []);
  assert (
    Container_runtime.incompatibilities loaded image
      (digest (Create_settings.digest [ ("container.cap_drop", "ALL") ]))
    = [ settings ]);
  assert (
    Container_runtime.incompatibilities loaded image (digest "garbage")
    = [ settings ]);
  Alcotest.(check (list string))
    "duplicated digest label"
    [ "Create-settings label is duplicated" ]
    (Container_runtime.incompatibilities loaded image
       {
         current with
         labels =
           current.labels
           @ [ (Create_settings.label, Create_settings.of_loaded loaded) ];
       })

(* A container created before a variable was configured, or with another
   value, needs recreating; editing env file contents does not. *)
let environment_digest () =
  let with_environment environment =
    {
      loaded with
      effective =
        {
          loaded.effective with
          container = { loaded.effective.container with environment };
        };
    }
  in
  assert (
    Container_runtime.incompatibilities
      (with_environment [ ("TOKEN", "new") ])
      image current
    = [ settings ]);
  assert (
    Container_runtime.incompatibilities
      (with_environment [ ("TOKEN", "new") ])
      image
      (digest
         (Create_settings.of_loaded (with_environment [ ("TOKEN", "old") ])))
    = [ settings ]);
  assert (
    Container_runtime.incompatibilities
      (with_environment [ ("TOKEN", "new") ])
      image
      (digest
         (Create_settings.of_loaded (with_environment [ ("TOKEN", "new") ])))
    = [])

(* A container created with another network mode or DNS servers needs
   recreating, and so does one created before a mode was configured. *)
let network_digest () =
  let with_network mode dns =
    {
      loaded with
      effective = { loaded.effective with network = { mode; dns; ports = [] } };
    }
  in
  let pasta = with_network (Some Config.Pasta) [] in
  assert (Container_runtime.incompatibilities pasta image current = [ settings ]);
  assert (
    Container_runtime.incompatibilities pasta image
      { current with labels = List.remove_assoc Create_settings.label c.labels }
    = [ settings ]);
  assert (
    Container_runtime.incompatibilities
      (with_network (Some Config.Bridge) [])
      image
      (digest (Create_settings.of_loaded pasta))
    = [ settings ]);
  assert (
    Container_runtime.incompatibilities pasta image
      (digest (Create_settings.of_loaded pasta))
    = []);
  assert (
    Container_runtime.incompatibilities
      (with_network None [ "1.1.1.1" ])
      image
      (digest (Create_settings.of_loaded (with_network None [ "9.9.9.9" ])))
    = [ settings ]);
  assert (
    Container_runtime.incompatibilities (with_network None []) image current
    = [])

(* Adding, changing or removing a published port needs recreating too. *)
let ports_digest () =
  let with_ports ports =
    {
      loaded with
      effective =
        { loaded.effective with network = { mode = None; dns = []; ports } };
    }
  in
  let port host : Config.Effective.port =
    { host; container = 80; protocol = Config.Tcp; bind = "127.0.0.1" }
  in
  let published = with_ports [ port 3000 ] in
  assert (
    Container_runtime.incompatibilities published image current = [ settings ]);
  assert (
    Container_runtime.incompatibilities published image
      (digest (Create_settings.of_loaded published))
    = []);
  assert (
    Container_runtime.incompatibilities
      (with_ports [ port 3001 ])
      image
      (digest (Create_settings.of_loaded published))
    = [ settings ]);
  assert (
    Container_runtime.incompatibilities (with_ports []) image
      (digest (Create_settings.of_loaded published))
    = [ settings ])

(* Namespaces compare through the digest. In image mode a user namespace
   other than Podman's default is accepted only when one is configured. *)
let namespaces_digest () =
  let host_ipc = with_namespaces { unset with ipc = Some "host" } in
  assert (
    Container_runtime.incompatibilities host_ipc image current = [ settings ]);
  assert (
    Container_runtime.incompatibilities host_ipc image
      (digest (Create_settings.of_loaded host_ipc))
    = []);
  assert (
    Container_runtime.incompatibilities
      (with_namespaces { unset with ipc = Some "private" })
      image
      (digest (Create_settings.of_loaded host_ipc))
    = [ settings ])

(* Adding, changing or removing a secret needs recreating too. *)
let secrets_digest () =
  let with_secrets secrets =
    {
      loaded with
      effective =
        {
          loaded.effective with
          container = { loaded.effective.container with secrets };
        };
    }
  in
  let secret name : Config.Effective.secret =
    {
      name;
      kind = Config.Secret_mount;
      target = None;
      uid = None;
      gid = None;
      mode = None;
    }
  in
  let npmrc = with_secrets [ secret "npmrc" ] in
  assert (Container_runtime.incompatibilities npmrc image current = [ settings ]);
  assert (
    Container_runtime.incompatibilities npmrc image
      (digest (Create_settings.of_loaded npmrc))
    = []);
  assert (
    Container_runtime.incompatibilities
      (with_secrets [ { (secret "npmrc") with mode = Some "0400" } ])
      image
      (digest (Create_settings.of_loaded npmrc))
    = [ settings ]);
  assert (
    Container_runtime.incompatibilities (with_secrets []) image
      (digest (Create_settings.of_loaded npmrc))
    = [ settings ])

(* A user namespace of auto is compatible with the container Podman created
  for it, whatever user the image has. *)
let auto_userns () =
  let auto = with_namespaces { unset with user = Some "auto" } in
  let auto_container =
    { (digest (Create_settings.of_loaded auto)) with userns = "auto:size=1024" }
  in
  assert (Container_runtime.incompatibilities auto image auto_container = []);
  Alcotest.(check (list string))
    "image user strategy"
    [ "Image user strategy differs" ]
    (Container_runtime.incompatibilities loaded image
       { auto_container with labels = current.labels })

(* Root mode requires the 0:0 user; switching between image and root mode in
   either direction makes the container incompatible. *)
let root_mode () =
  let as_root = { current with user = "0:0" } in
  assert (Container_runtime.incompatibilities root image as_root = []);
  Alcotest.(check (list string))
    "root mode user"
    [ "Container user differs" ]
    (Container_runtime.incompatibilities root image current);
  Alcotest.(check (list string))
    "image mode against a root container"
    [ "Image user strategy differs" ]
    (Container_runtime.incompatibilities loaded image as_root)

(* Reported after the field-by-field checks. *)
let digest_reported_last () =
  assert (
    Container_runtime.incompatibilities loaded image
      { (digest "garbage") with init = false }
    = [ "Container init is disabled"; settings ])

(* A mounted workspace is compatible when its relabel option matches; with
  SELinux enabled, unknown, or another relabel option, it is not. *)
let workspace_relabel () =
  assert (
    Assemble.compatibility ~selinux_enabled:false mounted image mounted_c
    = Ok ());
  assert (
    Result.is_error
      (Assemble.compatibility ~selinux_enabled:true mounted image mounted_c));
  assert (Result.is_error (Assemble.compatibility mounted image mounted_c));
  assert (
    Result.is_error
      (Assemble.compatibility ~selinux_enabled:false mounted image
         {
           mounted_c with
           mounts = [ { (List.hd mounted_c.mounts) with options = [ "z" ] } ];
         }))

(* A container created without protection, or before .git existed, is
   incompatible once paths are protected; one created with them is not. *)
let protection () =
  let protecting protected =
    { mounted with host_paths = { mounted.host_paths with protected } }
  in
  let deco_path : Host_paths.protected_path =
    { source = "/project/.deco"; target = "/workspace/.deco" }
  and git_path : Host_paths.protected_path =
    { source = "/project/.git"; target = "/workspace/.git" }
  in
  let protected = protecting [ deco_path; git_path ] in
  let incompatible =
    Container_runtime.incompatibilities ~selinux_enabled:false protected image
  in
  assert (incompatible mounted_c = [ settings ]);
  assert (
    incompatible
      {
        mounted_c with
        labels =
          mounted_c.labels
          @ [
              ( Create_settings.label,
                Create_settings.of_loaded (protecting [ deco_path ]) );
            ];
      }
    = [ settings ]);
  assert (
    incompatible
      {
        mounted_c with
        labels =
          mounted_c.labels
          @ [ (Create_settings.label, Create_settings.of_loaded protected) ];
      }
    = [])

(* Read-only protection mounts under the workspace do not count as workspace
   mounts. *)
let read_only_protection () =
  assert (
    Assemble.compatibility ~selinux_enabled:false mounted image
      {
        mounted_c with
        mounts =
          mounted_c.mounts
          @ List.map
              (fun name ->
                {
                  Podman.kind = "bind";
                  source = "/project/" ^ name;
                  destination = "/workspace/" ^ name;
                  options = [ "ro"; "rbind" ];
                })
              [ ".deco"; ".git" ];
      }
    = Ok ())

(* Assemble refuses a container whose init, image, workdir or user differ. *)
let mismatches_refused () =
  List.iter
    (fun c -> assert (Result.is_error (Assemble.compatibility loaded image c)))
    [
      { c with init = false };
      { c with image_id = "other" };
      { c with workdir = "/bad" };
      { c with user = "dev" };
    ]

(* Assemble against a fake Podman: an existing compatible container is
   started; reads are batched; failed starts and inspections are reported. *)
let run_and_reads () =
  let calls = ref [] in
  let execute output argv =
    calls := (output, argv) :: !calls;
    let stdout =
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> ""
      | [ "podman"; "--remote=false"; _; "exists"; "--"; _ ] -> ""
      | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
          {|[{"Id":"iid","Labels":{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":"/project"},"Config":{"User":"","WorkingDir":"/"}}]|}
      | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
          {|[{"Id":"cid","Image":"iid","Config":{"Labels":{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":"/project"},"User":"","WorkingDir":"/"},"HostConfig":{"Init":true,"UsernsMode":""},"State":{"Status":"running"},"Mounts":[]}]|}
      | _ -> failwith "Unexpected mutation"
    in
    Ok { Process.status = Unix.WEXITED 0; stdout; stderr = "" }
  in
  assert (
    Assemble.run ~execute loaded
    = Ok
        {
          Assemble.image_id = "iid";
          container_id = "cid";
          created = false;
          started = false;
        });
  Alcotest.(check int) "three calls" 3 (List.length !calls);
  (* Concurrent reads: the two initial inspections are batched once, after
     the availability check, and their results are used without re-running
     them. *)
  calls := [];
  let batches = ref [] in
  let read_many commands =
    batches := commands :: !batches;
    List.map (execute Process.Capture) commands
  in
  let initial =
    [
      Podman_command.inspect "image" "example-dev-image:latest";
      Podman_command.inspect "container" "example-dev-container";
    ]
  in
  assert (Result.is_ok (Assemble.run ~execute ~read_many loaded));
  assert (!batches = [ initial ]);
  assert (List.rev_map snd !calls = Podman_command.version :: initial);
  let error =
    Assemble.run
      ~execute:(fun _ _ ->
        Error { Process.operation = "launch"; message = "missing" })
      loaded
  in
  assert (
    match error with
    | Error { cause = Podman (Unavailable _); completed = [] } -> true
    | _ -> false);

  let stopped = ref true in
  let restart output argv =
    match argv with
    | [ "podman"; "--remote=false"; "start"; "--"; "cid" ] ->
        stopped := false;
        Ok { Process.status = Unix.WEXITED 0; stdout = "cid"; stderr = "" }
    | _ -> (
        match execute output argv with
        | Ok r
          when !stopped && List.mem "container" argv && List.mem "inspect" argv
          ->
            let json = Yojson.Basic.from_string r.stdout in
            let json =
              match json with
              | `List [ `Assoc fields ] ->
                  `List
                    [
                      `Assoc
                        (("State", `Assoc [ ("Status", `String "exited") ])
                        :: List.remove_assoc "State" fields);
                    ]
              | _ -> assert false
            in
            Ok { r with stdout = Yojson.Basic.to_string json }
        | r -> r)
  in
  assert (
    match Assemble.run ~execute:restart loaded with
    | Ok o -> o.started && not o.created
    | _ -> false);
  let fail_start output argv =
    match argv with
    | [ "podman"; "--remote=false"; "start"; "--"; "cid" ] ->
        Ok
          {
            Process.status = Unix.WSIGNALED Sys.sigterm;
            stdout = "";
            stderr = "interrupted";
          }
    | _ -> restart output argv
  in
  stopped := true;
  assert (
    match Assemble.run ~execute:fail_start loaded with
    | Error { cause = Runtime _; completed = [] } -> true
    | _ -> false)

(* Scripted scenarios assert every command, output mode, and early stop. The
   fixture and its cases are kept in a module of their own. *)
module Scripted = struct
  let source =
    Result.get_ok (Config.Decode.from_string "[project]\nname='example'\n")

  let loaded : Config_loader.t =
    {
      ignored_paths = [];
      contents = "";
      source;
      effective = Result.get_ok (Config.Resolve.apply source);
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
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
      identity = Image;
    }

  let plan = Result.get_ok (Assemble_plan.make loaded)
  let id = String.make 64 'a'

  let labels =
    `Assoc
      [
        ("dev.deco.managed", `String "true");
        ("dev.deco.project", `String "example");
        ("dev.deco.project-root", `String "/project");
      ]

  let image ?(labels = labels) () =
    Yojson.Basic.to_string
      (`List
         [
           `Assoc
             [
               ("Id", `String "iid");
               ("Labels", labels);
               ("Config", `Assoc [ ("WorkingDir", `String "/") ]);
             ];
         ])

  let container ?(state = "created") ?(image_id = "iid") ?(labels = labels)
      ?(cid = id) () =
    Yojson.Basic.to_string
      (`List
         [
           `Assoc
             [
               ("Id", `String cid);
               ("Image", `String image_id);
               ( "Config",
                 `Assoc
                   [
                     ("Labels", labels);
                     ("User", `String "");
                     ("WorkingDir", `String "/");
                   ] );
               ( "HostConfig",
                 `Assoc [ ("Init", `Bool true); ("UsernsMode", `String "host") ]
               );
               ("State", `Assoc [ ("Status", `String state) ]);
               ("Mounts", `List []);
             ];
         ])

  let response ?(code = 0) stdout =
    Ok { Process.status = Unix.WEXITED code; stdout; stderr = "" }

  let read args r = (Process.Capture, args, r)
  let info = read Podman_command.version (response "")
  let ie r = read (Podman_command.exists "image" "example-dev-image:latest") r

  let ii ?(labels = labels) () =
    read
      (Podman_command.inspect "image" "example-dev-image:latest")
      (response (image ~labels ()))

  let ce r = read (Podman_command.exists "container" "example-dev-container") r

  let ci ?(state = "created") ?(image_id = "iid") ?(labels = labels) () =
    read
      (Podman_command.inspect "container" "example-dev-container")
      (response (container ~state ~image_id ~labels ()))

  (* The clock the runs below use, for the build time label. *)
  let now () = 1_800_000_000.

  let build r =
    ( Process.Inherit,
      Assemble_plan.resolve ~now ~image_id:"" ~container_id:"" plan.build,
      r )

  let create r =
    read (Assemble_plan.resolve ~image_id:"iid" ~container_id:"" plan.create) r

  let post state =
    [
      read (Podman_command.exists "container" id) (response "");
      read
        (Podman_command.inspect "container" id)
        (response (container ~state ()));
    ]

  let start r = read [ "podman"; "--remote=false"; "start"; "--"; id ] r
  let executed = ref []

  let run script =
    (* Expand resource-presence fixtures into the inspect-first protocol. *)
    let rec inspection_script = function
      | ((mode, [ p; flag; kind; "exists"; sep; name ], _) as original) :: rest
        -> (
          let command = [ p; flag; kind; "inspect"; sep; name ] in
          match rest with
          | (next_mode, expected, _) :: tail when expected = command ->
              ( next_mode,
                expected,
                let _, _, r = List.hd rest in
                r )
              :: inspection_script tail
          | _ ->
              (mode, command, response ~code:125 "")
              :: original :: inspection_script rest)
      | item :: rest -> item :: inspection_script rest
      | [] -> []
    in
    let script = inspection_script script in
    let pending = ref script in
    executed := [];
    let execute output argv =
      executed := argv :: !executed;
      match !pending with
      | (mode, expected, r) :: rest ->
          assert (mode = output);
          assert (argv = expected);
          pending := rest;
          r
      | [] -> failwith ("Unexpected command: " ^ String.concat " " argv)
    in
    let result =
      Assemble.run ~now ~execute ~root_gone:(fun _ -> false) loaded
    in
    assert (!pending = []);
    result

  let missing = [ info; ie (response ~code:1 ""); ce (response ~code:1 "") ]
  let built = missing @ [ build (response ""); ie (response ""); ii () ]
  let existing = [ info; ie (response ""); ii (); ce (response ~code:1 "") ]

  let conflict script =
    assert (
      match run script with
      | Error { cause = Conflict _; completed = [] } -> true
      | _ -> false)

  let owned_by ?(managed = "true") ?(project = "example") root =
    `Assoc
      [
        ("dev.deco.managed", `String managed);
        ("dev.deco.project", `String project);
        ("dev.deco.project-root", `String root);
      ]

  let refused resource summary script =
    match run script with
    | Error { cause = Conflict message; completed = [] } ->
        let expected = resource ^ " " ^ summary in
        let actual =
          match String.index_opt message '\n' with
          | Some i -> String.sub message 0 i
          | None -> message
        in
        if actual <> expected then failwith (actual ^ " <> " ^ expected)
    | _ -> failwith "expected an ownership conflict before any mutation"

  let copy = owned_by "/old/project"

  let at =
    "belongs to the copy of this project at /old/project, which still exists \
     or cannot be checked."

  let expect ?(completed = []) cause script =
    match run script with
    | Error e when e.Assemble.cause = cause && e.completed = completed -> ()
    | Error { cause = Conflict m | Runtime m | Planning m; completed = c } ->
        failwith (Printf.sprintf "got %S after [%s]" m (String.concat "; " c))
    | Error _ -> failwith "unexpected Podman error"
    | Ok _ -> failwith "expected a failure"

  let invalid ?(completed = []) operation script =
    match run script with
    | Error
        {
          cause = Podman (Invalid_response { operation = o; _ });
          completed = c;
        }
      when o = operation && c = completed ->
        ()
    | _ -> failwith ("expected an invalid " ^ operation ^ " response")

  let created = [ "podman --remote=false create" ]
  let built_only = [ "podman --remote=false build" ]
  let new_container = existing @ [ create (response id) ] @ post "created"
  let failed_inspect = "exit 125; existence check: exit 125"

  (* A missing image is built and a container created and started; an existing
   image is used; unowned or incompatible resources are conflicts. *)
  let full_paths () =
    assert (
      match
        run
          (built
          @ [ create (response (id ^ "\n")) ]
          @ post "created"
          @ [ start (response id) ]
          @ post "running")
      with
      | Ok o ->
          o.created && o.started && o.image_id = "iid" && o.container_id = id
      | _ -> false);
    assert (
      match
        run
          (existing
          @ [ create (response id) ]
          @ post "created"
          @ [ start (response id) ]
          @ post "running")
      with
      | Ok o -> o.created && o.started
      | _ -> false);
    conflict [ info; ie (response ""); ii ~labels:(`Assoc []) () ];
    conflict
      [
        info;
        ie (response "");
        ii ();
        ce (response "");
        ci ~labels:(`Assoc []) ();
      ];
    conflict
      [
        info; ie (response ""); ii (); ce (response ""); ci ~image_id:"other" ();
      ];
    conflict
      [ info; ie (response ""); ii (); ce (response ""); ci ~state:"paused" () ];
    conflict [ info; ie (response ~code:1 ""); ce (response ""); ci () ]

  (* Ownership refusals: the script ends at the failing inspection, so any
   build, create or start would be an unexpected command. A moved project
   and another project with the same name both differ only in the root. *)
  let ownership_conflicts () =
    List.iter
      (fun (labels, summary) ->
        refused "image example-dev-image:latest" summary
          [ info; ie (response ""); ii ~labels () ];
        refused "container example-dev-container" summary
          [ info; ie (response ""); ii (); ce (response ""); ci ~labels () ])
      [
        (owned_by ~project:"other" "/other", "belongs to Deco project \"other\"");
        ( owned_by ~managed:"false" "/project",
          "exists but was not created by Deco" );
      ]

  (* A copy of this project whose root still exists: the configured container
   and image are inspected again, and the copy is reported by what it
   holds. *)
  let copy_root_exists () =
    refused "image example-dev-image:latest" at
      [
        info;
        ie (response "");
        ii ~labels:copy ();
        ce (response ~code:1 "");
        ii ~labels:copy ();
      ];
    refused "container example-dev-container" at
      [
        info;
        ie (response "");
        ii ();
        ce (response "");
        ci ~labels:copy ();
        ci ~labels:copy ();
        ii ();
      ];
    List.iter
      (fun bad ->
        assert (
          match run (existing @ [ create (response bad) ]) with
          | Error
              {
                cause = Runtime _;
                completed = [ "podman --remote=false create" ];
              } ->
              true
          | _ -> false))
      [ ""; "short"; String.make 64 'z' ];
    assert (
      match run (missing @ [ build (response ~code:125 "") ]) with
      | Error { cause = Runtime _; completed = [] } -> true
      | _ -> false);
    assert (
      match run (built @ [ create (response ~code:125 "") ]) with
      | Error
          { cause = Runtime _; completed = [ "podman --remote=false build" ] }
        ->
          true
      | _ -> false);
    assert (
      match
        run
          (existing
          @ [ create (response id) ]
          @ post "created"
          @ [ start (response ~code:125 "") ])
      with
      | Error
          { cause = Runtime _; completed = [ "podman --remote=false create" ] }
        ->
          true
      | _ -> false)

  (* Characterization: exact causes and completed mutations for every failure
   path, so restructuring the executor cannot change them silently. *)
  let missing_configured_image () =
    (* A container whose configured image is missing is refused before any
     build. *)
    expect (Conflict "Existing container has no configured image")
      [ info; ie (response ~code:1 ""); ce (response ""); ci () ]

  (* Resources that vanish after a mutation. *)
  let vanishing_resources () =
    expect ~completed:built_only (Runtime "Resource missing after mutation")
      (missing @ [ build (response ""); ie (response ~code:1 "") ]);
    expect ~completed:created (Runtime "Resource missing after mutation")
      (existing
      @ [
          create (response id);
          read (Podman_command.exists "container" id) (response ~code:1 "");
        ]);
    expect
      ~completed:(created @ [ "podman --remote=false start" ])
      (Runtime "Resource missing after mutation")
      (new_container
      @ [
          start (response id);
          read (Podman_command.exists "container" id) (response ~code:1 "");
        ])

  (* Post-mutation inspections re-check identity, compatibility and state. *)
  let post_mutation_checks () =
    expect ~completed:created (Conflict "Container ID differs")
      (existing
      @ [
          create (response id);
          read
            (Podman_command.inspect "container" id)
            (response (container ~cid:(String.make 64 'b') ()));
        ]);
    expect ~completed:created (Conflict "Container image differs")
      (existing
      @ [
          create (response id);
          read
            (Podman_command.inspect "container" id)
            (response (container ~image_id:"other" ()));
        ]);
    expect
      ~completed:(created @ [ "podman --remote=false start" ])
      (Runtime "Container is not running after start")
      (new_container @ [ start (response id) ] @ post "exited")

  (* Undecodable inspections. *)
  let undecodable_inspections () =
    invalid "image inspect"
      [
        info;
        read
          (Podman_command.inspect "image" "example-dev-image:latest")
          (response "bad");
      ];
    invalid "container inspect"
      [
        info;
        ie (response "");
        ii ();
        read
          (Podman_command.inspect "container" "example-dev-container")
          (response "bad");
      ];
    invalid ~completed:created "container inspect"
      (existing
      @ [
          create (response id);
          read (Podman_command.inspect "container" id) (response "bad");
        ])

  (* A failed initial inspection asks Podman whether it is reachable: down is
   reported as unavailable, up as the inspection failure. *)
  let failed_inspection () =
    let podman_info r = read Podman_command.info r in
    expect (Podman (Unavailable "exit 125"))
      [ info; ie (response ~code:125 ""); podman_info (response ~code:125 "") ];
    expect (Runtime failed_inspect)
      [ info; ie (response ~code:125 ""); podman_info (response "") ];
    expect (Runtime failed_inspect)
      [
        info;
        ie (response "");
        ii ();
        ce (response ~code:125 "");
        podman_info (response "");
      ]

  (* After a mutation there is no reachability probe: the script ends at the
   failed inspection. *)
  let no_probe_after_mutation () =
    expect ~completed:built_only (Runtime failed_inspect)
      (missing @ [ build (response ""); ie (response ~code:125 "") ])

  (* Sequence guard: on the full path, the commands run, ignoring the
   existence fallbacks, are exactly the planned steps in order. This keeps
   --dry-run and execution in step. *)
  let sequence_guard () =
    assert (
      Result.is_ok
        (run
           (built
           @ [ create (response id) ]
           @ post "created"
           @ [ start (response id) ]
           @ post "running")));
    let ran =
      List.rev !executed
      |> List.filter (fun argv -> not (List.mem "exists" argv))
    in
    let planned =
      List.map
        (fun (step : Assemble_plan.step) ->
          Assemble_plan.resolve ~now ~image_id:"iid" ~container_id:id
            step.command)
        plan.steps
    in
    assert (ran = planned)

  (* A keep-id container is compatible only with the configured user, IDs and
    user namespace. *)
  let keep_id_compatibility () =
    let parsed_image = Result.get_ok (Podman.decode_image (image ())) in
    let base = Result.get_ok (Podman.decode_container (container ())) in
    let keep =
      {
        loaded with
        identity =
          Keep_id
            {
              name = "dev";
              host = { uid = 42; gid = 43 };
              container = { uid = 1000; gid = 1001 };
            };
      }
    in
    let c =
      {
        base with
        user = "dev";
        userns = "keep-id:gid=1001,uid=1000";
        labels =
          ("dev.deco.user-identity", "uid:1000,gid:1001")
          ::
          (match labels with
          | `Assoc xs ->
              List.map (fun (k, v) -> (k, Yojson.Basic.Util.to_string v)) xs
          | _ -> assert false);
      }
    in
    assert (Assemble.compatibility keep parsed_image c = Ok ());
    List.iter
      (fun c ->
        assert (Result.is_error (Assemble.compatibility keep parsed_image c)))
      [
        { c with user = "other" };
        { c with labels = [] };
        { c with userns = "host" };
        { c with userns = "keep-id:uid=1000,gid=2" };
        { c with userns = "keep-id:uid=1000" };
        { c with userns = "keep-id:uid=1000,gid=1001,uid=1000" };
      ]
end

(* Hooks: post_create once after a creation, then post_start after any start,
   both after on_ready and in the verified container; nothing for a running
   container; a failed hook stops later hooks and leaves the container
   running. *)
let hooks () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "project.name='example'\n\
          hooks={post_create='echo created',post_start='echo started'}\n")
  in
  let loaded : Config_loader.t =
    {
      ignored_paths = [];
      contents = "";
      source;
      effective = Result.get_ok (Config.Resolve.apply source);
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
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
      identity = Image;
    }
  in
  let id = String.make 64 'b' in
  let labels =
    {|{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":"/project"}|}
  in
  let scenario ?(fail = "") initial =
    let state = ref initial and events = ref [] in
    let response ?(code = 0) stdout =
      Ok { Process.status = Unix.WEXITED code; stdout; stderr = "" }
    in
    let container () =
      Printf.sprintf
        {|[{"Id":"%s","Image":"iid","Config":{"Labels":%s,"User":"","WorkingDir":"/"},"HostConfig":{"Init":true,"UsernsMode":""},"State":{"Status":"%s"},"Mounts":[]}]|}
        id labels !state
    in
    let execute _ argv =
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> response ""
      | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
          response
            (Printf.sprintf
               {|[{"Id":"iid","Labels":%s,"Config":{"User":"","WorkingDir":"/"}}]|}
               labels)
      | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
          if !state = "absent" then response ~code:125 ""
          else response (container ())
      | [ "podman"; "--remote=false"; "container"; "exists"; "--"; _ ] ->
          response ~code:(if !state = "absent" then 1 else 0) ""
      | "podman" :: "--remote=false" :: "create" :: _ ->
          events := "create" :: !events;
          state := "created";
          response (id ^ "\n")
      | [ "podman"; "--remote=false"; "start"; "--"; _ ] ->
          events := "start" :: !events;
          state := "running";
          response id
      | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
    in
    let hook argv =
      let name =
        match List.rev argv with
        | "echo created" :: "-c" :: "sh" :: container :: "--" :: _ ->
            assert (container = id);
            "post_create"
        | "echo started" :: "-c" :: "sh" :: container :: "--" :: _ ->
            assert (container = id);
            "post_start"
        | _ -> failwith ("Unexpected hook: " ^ String.concat " " argv)
      in
      events := name :: !events;
      let code = if name = fail then 4 else 0 in
      Ok { Process.status = Unix.WEXITED code; stdout = ""; stderr = "" }
    in
    let on_ready (_ : Assemble.outcome) =
      events := "ready" :: !events;
      Ok ()
    in
    let result = Assemble.run ~execute ~hook ~on_ready loaded in
    (result, List.rev !events, !state)
  in
  (match scenario "absent" with
  | ( Ok { created = true; started = true; _ },
      [ "create"; "start"; "ready"; "post_create"; "post_start" ],
      "running" ) ->
      ()
  | _ -> assert false);
  (match scenario "exited" with
  | ( Ok { created = false; started = true; _ },
      [ "start"; "ready"; "post_start" ],
      "running" ) ->
      ()
  | _ -> assert false);
  (* A container an earlier run created but never started still gets
     post_create before post_start. *)
  (match scenario "created" with
  | ( Ok { created = false; started = true; _ },
      [ "start"; "ready"; "post_create"; "post_start" ],
      "running" ) ->
      ()
  | _ -> assert false);
  (match scenario "running" with
  | Ok { created = false; started = false; _ }, [ "ready" ], "running" -> ()
  | _ -> assert false);
  (match scenario ~fail:"post_create" "absent" with
  | ( Error
        {
          cause =
            Hook (Hook.Exited { hook = Post_create; status = Unix.WEXITED 4 });
          _;
        },
      [ "create"; "start"; "ready"; "post_create" ],
      "running" ) ->
      ()
  | _ -> assert false);
  match scenario ~fail:"post_start" "exited" with
  | ( Error
        {
          cause =
            Hook (Hook.Exited { hook = Post_start; status = Unix.WEXITED 4 });
          _;
        },
      [ "start"; "ready"; "post_start" ],
      "running" ) ->
      ()
  | _ -> assert false

(* An image whose io.containers.capabilities label excludes a cap_add entry:
   Podman would not apply it, so assemble refuses before podman create. *)
let capabilities_label () =
  let loaded text : Config_loader.t =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("project.name='example'\n" ^ text))
    in
    {
      ignored_paths = [];
      contents = "";
      source;
      effective = Result.get_ok (Config.Resolve.apply source);
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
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
      identity = Image;
    }
  in
  let image label : Podman.image =
    {
      id = "iid";
      labels =
        [
          ("dev.deco.managed", "true");
          ("dev.deco.project", "example");
          ("dev.deco.project-root", "/project");
        ]
        @ Option.to_list
            (Option.map
               (fun v -> (Container_runtime.capabilities_label, v))
               label);
      user = "";
      workdir = "/";
      created = None;
    }
  in
  let unapplied text label =
    Container_runtime.unapplied_capabilities (loaded text) (image label)
  in
  let add = "container.cap_add=['SYS_ADMIN','cap_mknod']" in
  (* Nothing to check without cap_add or without the label. *)
  assert (unapplied "" (Some "CHOWN") = None);
  assert (unapplied add None = None);
  (* Names compare as Podman does: any case, optional CAP_ prefix. *)
  assert (unapplied add (Some "chown,CAP_SYS_ADMIN,mknod") = None);
  (match unapplied add (Some "CHOWN,SETUID") with
  | Some message ->
      assert (
        message
        = "Image example-dev-image:latest sets io.containers.capabilities, \
           which limits containers to these capabilities: CHOWN, SETUID\n\
          \  Podman does not apply container.cap_add entries outside it: \
           SYS_ADMIN, cap_mknod\n\
          \  Remove them from container.cap_add, or build from an image \
           without that label.")
  | None -> assert false);
  (* An empty label allows nothing; ALL is never in the list; values are
     escaped. *)
  (match unapplied add (Some "") with
  | Some message ->
      assert (
        String.length message > 0
        && List.exists
             (String.equal
                "  Podman does not apply container.cap_add entries outside it: \
                 SYS_ADMIN, cap_mknod")
             (String.split_on_char '\n' message))
  | None -> assert false);
  assert (unapplied "container.cap_add=['ALL']" (Some "SYS_ADMIN") <> None);
  (match unapplied add (Some "CHOWN\027[2J") with
  | Some message -> assert (not (String.contains message '\027'))
  | None -> assert false);
  (* Assemble refuses before creating anything, and creates when the label
     allows every entry. *)
  let run text label =
    let created = ref false in
    let execute _ argv =
      let ok stdout =
        Ok { Process.status = Unix.WEXITED 0; stdout; stderr = "" }
      in
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> ok ""
      | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
          ok
            (Printf.sprintf
               {|[{"Id":"iid","Labels":{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":"/project","io.containers.capabilities":"%s"},"Config":{"User":"","WorkingDir":"/"}}]|}
               label)
      | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
          Ok { Process.status = Unix.WEXITED 125; stdout = ""; stderr = "" }
      | [ "podman"; "--remote=false"; "container"; "exists"; "--"; _ ] ->
          Ok { Process.status = Unix.WEXITED 1; stdout = ""; stderr = "" }
      | "podman" :: "--remote=false" :: "create" :: _ ->
          created := true;
          (* Stop here: this test is only about reaching create. *)
          Error { Process.operation = "create"; message = "reached" }
      | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
    in
    let result = Assemble.run ~execute (loaded text) in
    (result, !created)
  in
  (match run add "CHOWN" with
  | Error { cause = Conflict message; completed = [] }, false ->
      assert (
        String.starts_with ~prefix:"Image example-dev-image:latest" message)
  | _ -> assert false);
  match run add "CHOWN,SYS_ADMIN,MKNOD" with
  | Error { cause = Runtime _; _ }, true -> ()
  | _ -> assert false

(* Podman create receives env files and actual variable values. *)
let environment_values () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "project.name='example'\n\
          container.env_files=['.env']\n\
          container.environment.TOKEN='SECRET_VALUE'\n")
  in
  let loaded : Config_loader.t =
    {
      ignored_paths = [];
      contents = "";
      source;
      effective = Result.get_ok (Config.Resolve.apply source);
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
      host_paths =
        {
          build_context = "/project/.deco/build";
          containerfile = "/project/.deco/build/Containerfile";
          workspace_source = None;
          env_files = [ "/project/.env" ];
          protected = [];
          deco_protection = Not_applicable;
          git_protection = Not_applicable;
          volume_sources = [];
        };
      identity = Image;
    }
  in
  let created = ref [] in
  let execute _ argv =
    let ok stdout =
      Ok { Process.status = Unix.WEXITED 0; stdout; stderr = "" }
    in
    match argv with
    | [ "podman"; "--remote=false"; "version" ] -> ok ""
    | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
        ok
          {|[{"Id":"iid","Labels":{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":"/project"},"Config":{"User":"","WorkingDir":"/"}}]|}
    | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
        Ok { Process.status = Unix.WEXITED 125; stdout = ""; stderr = "" }
    | [ "podman"; "--remote=false"; "container"; "exists"; "--"; _ ] ->
        Ok { Process.status = Unix.WEXITED 1; stdout = ""; stderr = "" }
    | "podman" :: "--remote=false" :: "create" :: _ ->
        created := argv;
        Error { Process.operation = "create"; message = "reached" }
    | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
  in
  (match Assemble.run ~execute loaded with
  | Error { cause = Runtime _; _ } -> ()
  | _ -> assert false);
  let rec sublist needle = function
    | [] -> false
    | _ :: rest as list ->
        List.filteri (fun i _ -> i < List.length needle) list = needle
        || sublist needle rest
  in
  assert (
    sublist
      [ "--env-file"; "/project/.env"; "--env"; "TOKEN=SECRET_VALUE" ]
      !created)

(* Assemble warns about an unprotected .git just before creating a container,
   and only then. *)
let unprotected_git_warning () =
  let source =
    Result.get_ok (Config.Decode.from_string "project.name='example'\n")
  in
  let loaded : Config_loader.t =
    {
      ignored_paths = [];
      contents = "";
      source;
      effective = Result.get_ok (Config.Resolve.apply source);
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
      host_paths =
        {
          build_context = "/project/.deco/build";
          containerfile = "/project/.deco/build/Containerfile";
          workspace_source = None;
          env_files = [];
          protected = [];
          deco_protection = Not_applicable;
          git_protection = Unprotected;
          volume_sources = [];
        };
      identity = Image;
    }
  in
  let events = ref [] in
  let execute _ argv =
    let ok stdout =
      Ok { Process.status = Unix.WEXITED 0; stdout; stderr = "" }
    in
    match argv with
    | [ "podman"; "--remote=false"; "version" ] -> ok ""
    | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
        ok
          {|[{"Id":"iid","Labels":{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":"/project"},"Config":{"User":"","WorkingDir":"/"}}]|}
    | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
        Ok { Process.status = Unix.WEXITED 125; stdout = ""; stderr = "" }
    | [ "podman"; "--remote=false"; "container"; "exists"; "--"; _ ] ->
        Ok { Process.status = Unix.WEXITED 1; stdout = ""; stderr = "" }
    | "podman" :: "--remote=false" :: "create" :: _ ->
        events := "create" :: !events;
        Error { Process.operation = "create"; message = "reached" }
    | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
  in
  let warn message = events := ("warn " ^ message) :: !events in
  ignore (Assemble.run ~execute ~warn loaded);
  (match List.rev !events with
  | [ warning; "create" ] ->
      assert (String.starts_with ~prefix:"warn /project/.git is not" warning)
  | _ -> assert false);
  (* No warning when protection is not affected. *)
  events := [];
  ignore
    (Assemble.run ~execute ~warn
       {
         loaded with
         host_paths = { loaded.host_paths with git_protection = Disabled };
       });
  Alcotest.(check (list string)) "only the create" [ "create" ] !events

(* A failed create under pasta networking explains what pasta needs; other
   modes report Podman's error as it is. *)
let pasta_create_failure () =
  let loaded text : Config_loader.t =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("project.name='example'\n" ^ text))
    in
    {
      ignored_paths = [];
      contents = "";
      source;
      effective = Result.get_ok (Config.Resolve.apply source);
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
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
      identity = Image;
    }
  in
  let execute _ argv =
    let ok stdout =
      Ok { Process.status = Unix.WEXITED 0; stdout; stderr = "" }
    in
    match argv with
    | [ "podman"; "--remote=false"; "version" ] -> ok ""
    | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
        ok
          {|[{"Id":"iid","Labels":{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":"/project"},"Config":{"User":"","WorkingDir":"/"}}]|}
    | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
        Ok { Process.status = Unix.WEXITED 125; stdout = ""; stderr = "" }
    | [ "podman"; "--remote=false"; "container"; "exists"; "--"; _ ] ->
        Ok { Process.status = Unix.WEXITED 1; stdout = ""; stderr = "" }
    | "podman" :: "--remote=false" :: "create" :: _ ->
        Ok
          {
            Process.status = Unix.WEXITED 125;
            stdout = "";
            stderr = "Error: could not find pasta\n";
          }
    | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
  in
  let failure text =
    match Assemble.run ~execute (loaded text) with
    | Error { cause = Runtime message; completed = [] } -> message
    | _ -> assert false
  in
  let podman = "exit 125: Error: could not find pasta" in
  assert (failure "network.mode='pasta'" = podman ^ "\n" ^ Assemble.pasta_hint);
  assert (
    String.starts_with ~prefix:"  network.mode is \"pasta\"" Assemble.pasta_hint);
  List.iter
    (fun text -> assert (failure text = podman))
    [ ""; "network.mode='bridge'"; "network.mode='host'" ]

(* Before building a missing image for a new container, assemble checks that
   every configured secret exists: a missing one stops before any mutation. *)
let secrets_exist () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "project.name='example'\n[[container.secrets]]\nname='npmrc'\n")
  in
  let loaded : Config_loader.t =
    {
      ignored_paths = [];
      contents = "";
      source;
      effective = Result.get_ok (Config.Resolve.apply source);
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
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
      identity = Image;
    }
  in
  let run existing =
    let mutated = ref [] in
    let execute _ argv =
      let status n =
        Ok { Process.status = Unix.WEXITED n; stdout = ""; stderr = "" }
      in
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> status 0
      | [
       "podman"; "--remote=false"; ("image" | "container"); "inspect"; "--"; _;
      ] ->
          status 125
      | [
       "podman"; "--remote=false"; ("image" | "container"); "exists"; "--"; _;
      ] ->
          status 1
      | [ "podman"; "--remote=false"; "secret"; "exists"; "--"; name ] ->
          status (if List.mem name existing then 0 else 1)
      | "podman" :: "--remote=false" :: verb :: _ ->
          mutated := verb :: !mutated;
          (* Stop here: this test is only about reaching the mutations. *)
          Error { Process.operation = verb; message = "reached" }
      | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
    in
    (* Bind first: a tuple's components are evaluated right to left. *)
    let result = Assemble.run ~execute loaded in
    (result, List.rev !mutated)
  in
  (match run [] with
  | Error { cause = Conflict message; completed = [] }, [] ->
      assert (
        message
        = "Secret npmrc does not exist; create it with podman secret create")
  | _ -> assert false);
  match run [ "npmrc" ] with
  | Error { cause = Runtime _; _ }, [ "build" ] -> ()
  | _ -> assert false

(* A missing image mount source stops assemble before any mutation; the
   project image is never checked, since assemble builds it. *)
let image_mount_sources () =
  let loaded text : Config_loader.t =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("project.name='example'\n" ^ text))
    in
    let effective = Result.get_ok (Config.Resolve.apply source) in
    {
      ignored_paths = [];
      contents = "";
      source;
      effective;
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
      host_paths =
        {
          build_context = "/project/.deco/build";
          containerfile = "/project/.deco/build/Containerfile";
          workspace_source = None;
          env_files = [];
          volume_sources = List.map (fun _ -> None) effective.mounts.volumes;
          protected = [];
          deco_protection = Not_applicable;
          git_protection = Not_applicable;
        };
      identity = Image;
    }
  in
  let run text =
    let mutated = ref [] and asked = ref [] in
    let execute _ argv =
      let status n =
        Ok { Process.status = Unix.WEXITED n; stdout = ""; stderr = "" }
      in
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> status 0
      | [
       "podman"; "--remote=false"; ("image" | "container"); "inspect"; "--"; _;
      ] ->
          status 125
      | [ "podman"; "--remote=false"; "container"; "exists"; "--"; _ ] ->
          status 1
      | [ "podman"; "--remote=false"; "image"; "exists"; "--"; name ] ->
          asked := name :: !asked;
          status 1
      | "podman" :: "--remote=false" :: verb :: _ ->
          mutated := verb :: !mutated;
          Error { Process.operation = verb; message = "reached" }
      | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
    in
    let result = Assemble.run ~execute (loaded text) in
    (result, List.rev !asked, List.rev !mutated)
  in
  (match
     run "mounts.volumes=[{source='alpine',target='/opt/alpine',type='image'}]"
   with
  | Error { cause = Conflict message; completed = [] }, asked, [] ->
      assert (
        message
        = "Image alpine does not exist locally; pull or build it, since Deco \
           does not pull mount sources");
      (* The configured image is inspected first, then alpine is checked. *)
      assert (List.mem "alpine" asked)
  | _ -> assert false);
  match
    run
      "mounts.volumes=[{source='example-dev-image',target='/self',type='image'}]"
  with
  | Error { cause = Runtime _; _ }, asked, [ "build" ] ->
      assert (not (List.mem "example-dev-image" asked))
  | _ -> assert false

(* Named volumes: an unowned one stops assemble before any mutation; a missing
   one is created with the ownership labels, and verified, just before the
   container; an owned one is reused. *)
let named_volumes () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "project.name='example'\n\
          mounts.volumes=[{source='cache',target='/cache',type='volume'}]\n")
  in
  let effective = Result.get_ok (Config.Resolve.apply source) in
  let loaded : Config_loader.t =
    {
      ignored_paths = [];
      contents = "";
      source;
      effective;
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
      host_paths =
        {
          build_context = "/project/.deco/build";
          containerfile = "/project/.deco/build/Containerfile";
          workspace_source = None;
          env_files = [];
          protected = [];
          deco_protection = Not_applicable;
          git_protection = Not_applicable;
          volume_sources = [ None ];
        };
      identity = Image;
    }
  in
  let owned =
    {|{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":"/project"}|}
  in
  let run ~image ~volume =
    let volume = ref volume and mutated = ref [] in
    let execute _ argv =
      let reply ?(stdout = "") n =
        Ok { Process.status = Unix.WEXITED n; stdout; stderr = "" }
      in
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> reply 0
      | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
          if image then
            reply 0
              ~stdout:
                (Printf.sprintf {|[{"Id":"iid","Labels":%s,"Config":{}}]|} owned)
          else reply 125
      | [ "podman"; "--remote=false"; "volume"; "inspect"; "--"; "cache" ] -> (
          match !volume with
          | Some labels ->
              reply 0
                ~stdout:
                  (Printf.sprintf {|[{"Name":"cache","Labels":%s}]|} labels)
          | None -> reply 125)
      | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
          reply 125
      | [
       "podman";
       "--remote=false";
       ("image" | "container" | "volume");
       "exists";
       "--";
       _;
      ] ->
          reply 1
      | "podman" :: "--remote=false" :: "volume" :: "create" :: _ ->
          mutated := argv :: !mutated;
          volume := Some owned;
          reply 0
      | "podman" :: "--remote=false" :: verb :: _ ->
          mutated := [ verb ] :: !mutated;
          Error { Process.operation = verb; message = "reached" }
      | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
    in
    let result = Assemble.run ~execute loaded in
    (result, List.rev !mutated)
  in
  (match run ~image:false ~volume:(Some "{}") with
  | Error { cause = Conflict message; completed = [] }, [] ->
      assert (
        String.starts_with
          ~prefix:"volume cache exists but was not created by Deco" message)
  | _ -> assert false);
  (match run ~image:true ~volume:None with
  | Error { cause = Runtime _; completed }, [ create_volume; [ "create" ] ] ->
      Alcotest.(check (list string))
        "create_volume"
        [
          "podman";
          "--remote=false";
          "volume";
          "create";
          "--label";
          "dev.deco.managed=true";
          "--";
          "cache";
        ]
        create_volume;
      Alcotest.(check (list string))
        "completed"
        [ "podman --remote=false volume" ]
        completed
  | _ -> assert false);
  match run ~image:true ~volume:(Some owned) with
  | Error { cause = Runtime _; completed = [] }, [ [ "create" ] ] -> ()
  | _ -> assert false

(* Resource limits: checked against podman info right after the availability
   check, before anything is inspected or built, on every run; applied as
   create flags when Podman can apply them. *)
let resource_limits () =
  let loaded text : Config_loader.t =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("project.name='example'\n" ^ text))
    in
    let effective = Result.get_ok (Config.Resolve.apply source) in
    {
      ignored_paths = [];
      contents = "";
      source;
      effective;
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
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
      identity = Image;
    }
  in
  let owned =
    {|{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":"/project"}|}
  in
  let host ?(status = 0) controllers =
    ( status,
      Printf.sprintf
        {|{"host":{"cgroupVersion":"v2","cgroupControllers":[%s],"cpus":4,"security":{"rootless":true}}}|}
        (String.concat "," (List.map (Printf.sprintf "%S") controllers)) )
  in
  let run ?(info = host [ "cpu"; "memory"; "pids" ]) text =
    let calls = ref [] in
    let execute _ argv =
      calls := argv :: !calls;
      let reply ?(stdout = "") n =
        Ok { Process.status = Unix.WEXITED n; stdout; stderr = "" }
      in
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> reply 0
      | [ "podman"; "--remote=false"; "info"; "--format"; "json" ] ->
          reply (fst info) ~stdout:(snd info)
      | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
          reply 0
            ~stdout:
              (Printf.sprintf {|[{"Id":"iid","Labels":%s,"Config":{}}]|} owned)
      | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
          reply 125
      | [ "podman"; "--remote=false"; "container"; "exists"; "--"; _ ] ->
          reply 1
      | "podman" :: "--remote=false" :: verb :: _ ->
          Error { Process.operation = verb; message = "reached" }
      | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
    in
    let result = Assemble.run ~execute (loaded text) in
    (result, List.rev !calls)
  in
  let info_argv = [ "podman"; "--remote=false"; "info"; "--format"; "json" ] in
  let create calls =
    List.find (function _ :: _ :: "create" :: _ -> true | _ -> false) calls
  in
  (* Applied: the flags reach podman create, in a fixed order. *)
  (match
     run "container.resources={pids=64,memory_swap='1g',memory='512m',cpus=1.5}"
   with
  | Error { cause = Runtime _; completed = [] }, calls ->
      Alcotest.(check int)
        "one info call" 1
        (List.length (List.filter (( = ) info_argv) calls));
      assert (List.nth calls 1 = info_argv);
      let flags =
        List.filter
          (fun arg ->
            List.exists
              (fun prefix -> String.starts_with ~prefix arg)
              [ "--cpus"; "--memory"; "--pids" ])
          (create calls)
      in
      Alcotest.(check (list string))
        "flags"
        [ "--cpus=1.5"; "--memory=512m"; "--memory-swap=1g"; "--pids-limit=64" ]
        flags
  | _ -> assert false);
  (* Refused before any inspection, naming each limit. *)
  (match
     run ~info:(host [ "memory" ])
       "container.resources={cpus=2,memory='512m',pids=64}"
   with
  | Error { cause = Planning message; completed = [] }, calls ->
      Alcotest.(check string)
        "message"
        "container.resources.cpus requires the cpu cgroup controller, which \
         Podman cannot use on this host; container.resources.pids requires the \
         pids cgroup controller, which Podman cannot use on this host"
        message;
      assert (calls = [ [ "podman"; "--remote=false"; "version" ]; info_argv ])
  | _ -> assert false);
  (* A failed info query is reported as Podman's. *)
  (match run ~info:(125, "") "container.resources.pids=64" with
  | Error { cause = Podman (Podman.Unavailable _); completed = [] }, _ -> ()
  | _ -> assert false);
  (* Without limits, info is not queried and no flag is added. *)
  match run "" with
  | Error { cause = Runtime _; _ }, calls ->
      assert (not (List.mem info_argv calls));
      assert (
        not
          (List.exists
             (fun arg -> String.starts_with ~prefix:"--pids" arg)
             (create calls)))
  | _ -> assert false

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "assemble"
    [
      ( "compatibility",
        [
          case "matching container" compatible;
          case "bind mounts" bind_mounts;
          case "mounts through the digest" mount_digest;
          case "shared PID namespace" shared_pid;
          case "every mismatch" every_mismatch;
          case "create-settings digest" create_digest;
          case "environment" environment_digest;
          case "network" network_digest;
          case "ports" ports_digest;
          case "namespaces" namespaces_digest;
          case "user namespace auto" auto_userns;
          case "secrets" secrets_digest;
          case "root mode" root_mode;
          case "digest reported last" digest_reported_last;
          case "workspace relabel" workspace_relabel;
          case "protected paths" protection;
          case "read-only protection mounts" read_only_protection;
          case "mismatches refused" mismatches_refused;
          case "keep-id" Scripted.keep_id_compatibility;
        ] );
      ( "run",
        [
          case "existing container and batched reads" run_and_reads;
          case "full paths and conflicts" Scripted.full_paths;
          case "sequence guard" Scripted.sequence_guard;
        ] );
      ( "refusals",
        [
          case "ownership" Scripted.ownership_conflicts;
          case "copy whose root exists" Scripted.copy_root_exists;
          case "missing configured image" Scripted.missing_configured_image;
        ] );
      ( "failures",
        [
          case "resources vanishing" Scripted.vanishing_resources;
          case "post-mutation checks" Scripted.post_mutation_checks;
          case "undecodable inspections" Scripted.undecodable_inspections;
          case "failed inspection" Scripted.failed_inspection;
          case "no probe after mutation" Scripted.no_probe_after_mutation;
          case "pasta create failure" pasta_create_failure;
        ] );
      ( "hooks",
        [
          case "post_create and post_start" hooks;
          case "unprotected .git warning" unprotected_git_warning;
        ] );
      ( "checks",
        [
          case "capabilities label" capabilities_label;
          case "env files and values" environment_values;
          case "secrets exist" secrets_exist;
          case "image mount sources" image_mount_sources;
          case "named volumes" named_volumes;
          case "resource limits" resource_limits;
        ] );
    ]
