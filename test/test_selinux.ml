open Deco

let get = function Ok x -> x | Error e -> failwith e

(* Fixture: a loaded project with a private-relabelled workspace, and Podman
   inspection output for its image and container. *)
let source =
  Result.get_ok (Config.Decode.from_string "[project]\nname = 'example'\n")

let effective = Result.get_ok (Config.Resolve.apply source)

let loaded : Config_loader.t =
  {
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

let labels =
  `Assoc
    [
      ("dev.deco.managed", `String "true");
      ("dev.deco.project", `String "example");
      ("dev.deco.project-root", `String "/project");
    ]

let json state =
  Yojson.Basic.to_string
    (`List
       [
         `Assoc
           [
             ("Id", `String "cid");
             ("Image", `String "iid");
             ("State", `Assoc [ ("Status", `String state) ]);
             ( "Config",
               `Assoc [ ("Labels", labels); ("WorkingDir", `String "/") ] );
             ( "HostConfig",
               `Assoc [ ("UsernsMode", `String ""); ("Init", `Bool true) ] );
             ("Mounts", `List []);
           ];
       ])

let image =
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

let loaded =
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

(* Exec and assemble probe SELinux, and read podman info, only when the
   workspace relabel option does not settle the question. *)
let probes () =
  List.iter
    (fun (create, options, detected, expected_probes, expected_info, success) ->
      let probes = ref 0 and infos = ref 0 and started = ref false in
      let probe () =
        incr probes;
        detected
      in
      let execute _ argv =
        let stdout =
          match argv with
          | [ "podman"; "--remote=false"; "version" ] -> ""
          | [ "podman"; "--remote=false"; "info"; "--format"; "json" ] ->
              incr infos;
              "{\"host\":{\"security\":{\"selinuxEnabled\":false}}}"
          | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] -> image
          | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] -> (
              let raw =
                Yojson.Basic.from_string
                  (json (if !started then "running" else "exited"))
              in
              match raw with
              | `List [ `Assoc fields ] ->
                  Yojson.Basic.to_string
                    (`List
                       [
                         `Assoc
                           (( "Mounts",
                              `List
                                [
                                  `Assoc
                                    [
                                      ("Type", `String "bind");
                                      ("Source", `String "/project");
                                      ("Destination", `String "/workspace");
                                      ( "Options",
                                        `List
                                          (List.map
                                             (fun x -> `String x)
                                             options) );
                                    ];
                                ] )
                           :: ( "Config",
                                `Assoc
                                  ([
                                     ("Labels", labels);
                                     ("WorkingDir", `String "/");
                                   ]
                                  @
                                  match create with
                                  | None -> []
                                  | Some volume ->
                                      [
                                        ( "CreateCommand",
                                          `List
                                            (List.map
                                               (fun x -> `String x)
                                               [
                                                 "podman";
                                                 "create";
                                                 "--volume";
                                                 volume;
                                                 "--";
                                                 "iid";
                                               ]) );
                                      ]) )
                           :: List.remove_assoc "Config"
                                (List.remove_assoc "Mounts" fields));
                       ])
              | _ -> assert false)
          | [ "podman"; "--remote=false"; "start"; "--"; "cid" ] ->
              started := true;
              ""
          | "podman" :: "--remote=false" :: "exec" :: _ -> ""
          | [
           "podman";
           "--remote=false";
           ("image" | "container");
           "exists";
           "--";
           _;
          ] ->
              ""
          | _ -> failwith "Unexpected command"
        in
        Ok { Process.status = Unix.WEXITED 0; stdout; stderr = "" }
      in
      let result =
        Exec.run ~execute
          ~read_many:(List.map (execute Process.Capture))
          ~probe loaded ~tty:false [ "true" ]
      in
      assert (Result.is_ok result = success);
      assert (!probes = expected_probes && !infos = expected_info);
      probes := 0;
      infos := 0;
      started := false;
      let assembled =
        Assemble.run ~execute
          ~read_many:(List.map (execute Process.Capture))
          ~probe loaded
      in
      assert (Result.is_ok assembled = success);
      assert (!probes = expected_probes && !infos = expected_info))
    [
      (None, [ "Z" ], Some true, 0, 0, true);
      (None, [], Some false, 1, 0, true);
      (None, [], Some true, 1, 0, false);
      (None, [], None, 1, 1, true);
      (None, [ "z" ], Some false, 0, 0, false);
      (* A started container on Podman 6.2 keeps the relabel option only in
         the create command. *)
      (Some "/project:/workspace:Z", [ "rbind" ], Some true, 0, 0, true);
      (Some "/project:/workspace:z", [ "rbind" ], Some true, 0, 0, false);
      (Some "/project:/workspace", [ "rbind" ], Some true, 1, 0, false);
    ]

let compatibility () =
  (* A container incompatible for another reason still resolves SELinux, so
     the relabel mismatch is reported only where it applies. *)
  let container ~init options =
    Result.get_ok
      (Podman.decode_container
         (Yojson.Basic.to_string
            (`List
               [
                 `Assoc
                   [
                     ("Id", `String "cid");
                     ("Image", `String "iid");
                     ("State", `Assoc [ ("Status", `String "running") ]);
                     ( "Config",
                       `Assoc
                         [ ("Labels", labels); ("WorkingDir", `String "/") ] );
                     ( "HostConfig",
                       `Assoc
                         [ ("UsernsMode", `String ""); ("Init", `Bool init) ] );
                     ( "Mounts",
                       `List
                         [
                           `Assoc
                             [
                               ("Type", `String "bind");
                               ("Source", `String "/project");
                               ("Destination", `String "/workspace");
                               ( "Options",
                                 `List (List.map (fun x -> `String x) options)
                               );
                             ];
                         ] );
                   ];
               ])))
  in
  let image = Result.get_ok (Podman.decode_image image) in
  let check ~init options enabled =
    let asked = ref 0 in
    let selinux () =
      incr asked;
      Ok enabled
    in
    let result =
      Container_runtime.check_compatibility ~selinux loaded image
        (container ~init options)
    in
    (result, !asked)
  in
  let relabel = "Mount relabel policy differs or cannot be verified" in
  let init = "Container init is disabled" in
  assert (
    check ~init:false [] false = (Error (Container_runtime.Conflict init), 1));
  assert (
    check ~init:false [] true
    = (Error (Container_runtime.Conflict (init ^ "; " ^ relabel)), 1));
  (* Labelled correctly for SELinux: no probe is needed either way. *)
  assert (
    check ~init:false [ "Z" ] false
    = (Error (Container_runtime.Conflict init), 0));
  (* A failed probe is Podman's error, not a guess. *)
  match
    Container_runtime.check_compatibility
      ~selinux:(fun () -> Error (Podman.Unavailable "gone"))
      loaded image (container ~init:false [])
  with
  | Error (Container_runtime.Podman (Podman.Unavailable "gone")) -> ()
  | _ -> assert false

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "selinux"
    [
      ( "selinux",
        [
          case "probes by relabel state" probes;
          case "compatibility" compatibility;
        ] );
    ]
