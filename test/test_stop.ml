open Deco

let get = function Ok x -> x | Error e -> failwith e

(* Fixture: a loaded project, container inspection output, and a stop run
  against a scripted Podman: each command must come in order with its answer. *)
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

let response ?(status = Unix.WEXITED 0) stdout =
  Ok { Process.status; stdout; stderr = "" }

let labels =
  [
    ("dev.deco.managed", `String "true");
    ("dev.deco.project", `String "example");
    ("dev.deco.project-root", `String "/project");
  ]

let container ?(id = "cid") ?(labels = labels) state =
  Yojson.Basic.to_string
    (`List
       [
         `Assoc
           [
             ("Id", `String id);
             ("Image", `String "missing-image");
             ("State", `Assoc [ ("Status", `String state) ]);
             ("Config", `Assoc [ ("Labels", `Assoc labels) ]);
             ("HostConfig", `Assoc [ ("UsernsMode", `String "") ]);
             ("Mounts", `List []);
           ];
       ])

let inspect target = Podman_command.inspect "container" target
let initial = inspect "example-dev-container"
let version = (Podman_command.version, response "")

(* No old root is gone unless a test says so. *)
let run ?(batch = false) ?(root_gone = fun _ -> false) script =
  let remaining = ref script in
  let read argv =
    match !remaining with
    | (expected, result) :: rest ->
        assert (argv = expected);
        remaining := rest;
        result
    | [] -> failwith "Unexpected operation"
  in
  let read_many commands =
    assert (commands = [ Podman_command.version; initial ]);
    List.map read commands
  in
  let result =
    Stop.run ~run:read
      ?read_many:(if batch then Some read_many else None)
      ~root_gone loaded
  in
  assert (!remaining = []);
  result

let error completed result =
  match result with
  | Error e ->
      assert (e.Stop.stop_completed = completed);
      e.cause
  | Ok _ -> failwith "Expected failure"

(* The script up to a running container, and on to its stop. *)
let prefix = [ version; (initial, response (container "running")) ]
let stopped = prefix @ [ (Podman_command.stop "cid", response "") ]

(* Stopped states need no stop; a running container is stopped and
   verified; unsupported states and other owners are conflicts. *)
let states_and_ownership () =
  List.iter
    (fun state ->
      let outcome =
        Result.get_ok
          (run ~batch:true [ version; (initial, response (container state)) ])
      in
      assert (outcome.container_id = "cid" && not outcome.stopped))
    [ "created"; "configured"; "exited"; "stopped" ];
  let outcome =
    Result.get_ok
      (run ~batch:true
         (stopped @ [ (inspect "cid", response (container "exited")) ]))
  in
  assert outcome.stopped;
  Alcotest.(check string) "outcome.container_id" "cid" outcome.container_id;
  List.iter
    (fun state ->
      match
        error false (run [ version; (initial, response (container state)) ])
      with
      | Stop.Conflict _ -> ()
      | _ -> assert false)
    [ "paused"; "removing"; "unknown" ];
  List.iter
    (fun labels ->
      match
        error false
          (run [ version; (initial, response (container ~labels "running")) ])
      with
      | Stop.Conflict message ->
          assert (
            String.starts_with ~prefix:"container example-dev-container "
              message)
      | _ -> assert false)
    [
      [];
      ("dev.deco.managed", `String "true") :: labels;
      List.remove_assoc "dev.deco.project" labels;
      ("dev.deco.project", `String "other")
      :: List.remove_assoc "dev.deco.project" labels;
    ]

(* A copy of this project whose root still exists: the configured container
   and image are inspected again so the message reports the whole copy; the
   image is absent here, so only the container is named. *)
let copy_root_exists () =
  let labels =
    ("dev.deco.project-root", `String "/old/project")
    :: List.remove_assoc "dev.deco.project-root" labels
  in
  let image = "example-dev-image:latest" in
  match
    error false
      (run
         [
           version;
           (initial, response (container ~labels "running"));
           (initial, response (container ~labels "running"));
           ( Podman_command.inspect "image" image,
             response ~status:(Unix.WEXITED 125) "" );
           ( Podman_command.exists "image" image,
             response ~status:(Unix.WEXITED 1) "" );
         ])
  with
  | Stop.Conflict message ->
      assert (
        String.starts_with
          ~prefix:
            "container example-dev-container belongs to the copy of this \
             project at /old/project, which still exists"
          message)
  | _ -> assert false

(* A missing container, an unreachable Podman and undecodable inspections
   are reported, before or after the stop. *)
let failed_inspection () =
  let absent target =
    [
      (inspect target, response ~status:(Unix.WEXITED 125) "");
      ( Podman_command.exists "container" target,
        response ~status:(Unix.WEXITED 1) "" );
    ]
  in
  (match error false (run (version :: absent "example-dev-container")) with
  | Stop.Conflict _ -> ()
  | _ -> assert false);
  List.iter
    (fun result ->
      match
        error false (run (prefix @ [ (Podman_command.stop "cid", result) ]))
      with
      | Stop.Runtime _ -> ()
      | _ -> assert false)
    [
      response ~status:(Unix.WEXITED 125) "";
      response ~status:(Unix.WSIGNALED Sys.sigterm) "";
      Error { Process.operation = "launch"; message = "failed" };
    ];
  List.iter
    (fun tail -> ignore (error true (run (stopped @ tail))))
    [
      absent "cid";
      [ (inspect "cid", response (container ~id:"other" "exited")) ];
      [ (inspect "cid", response (container ~labels:[] "exited")) ];
      [ (inspect "cid", response (container "running")) ];
      [ (inspect "cid", response "bad") ];
    ];
  (match
     error false
       (run
          [ (Podman_command.version, response ~status:(Unix.WEXITED 125) "") ])
   with
  | Stop.Podman (Podman.Unavailable _) -> ()
  | _ -> assert false);
  List.iter
    (fun info_result ->
      match
        error false
          (run
             [
               version;
               (initial, response ~status:(Unix.WEXITED 125) "inspection failed");
               ( Podman_command.exists "container" "example-dev-container",
                 response "" );
               (Podman_command.info, info_result);
             ])
      with
      | Stop.Podman _ -> ()
      | _ -> assert false)
    [ response "{}"; response ~status:(Unix.WEXITED 125) "unavailable" ];
  ignore (error false (run [ version; (initial, response "bad") ]));
  ignore
    (error true
       (run (stopped @ [ (inspect "cid", response (container "paused")) ])))

(* Podman failing to launch for verification is reported as unavailable
   without a further availability probe. *)
let failed_verification () =
  (match
     error true
       (run
          (stopped
          @ [
              ( inspect "cid",
                Error { Process.operation = "launch"; message = "failed" } );
            ]))
   with
  | Stop.Podman (Podman.Unavailable _) -> ()
  | _ -> assert false);
  let outcome =
    Result.get_ok
      (Stop.run ~container_id:"cid" ~check_availability:false
         ~read_many:(fun _ -> failwith "Unexpected batch without availability")
         ~run:(fun argv ->
           assert (argv = inspect "cid");
           response (container "exited"))
         loaded)
  in
  assert (not outcome.Stop.stopped);
  let invalid =
    {
      loaded with
      effective =
        {
          loaded.effective with
          container = { loaded.effective.container with name = "bad\000name" };
        };
    }
  in
  assert (
    Result.is_error
      (Stop.run ~run:(fun _ -> failwith "Invalid plan touched runtime") invalid))

(* pre_stop runs before stopping a running container, never for a stopped one
   or with hooks disabled; a failure prevents the stop; a container that cannot
   run the hook as configured is stopped with a warning instead. *)
let pre_stop_hook () =
  let load text =
    let source = Result.get_ok (Config.Decode.from_string text) in
    let effective = Result.get_ok (Config.Resolve.apply source) in
    ({
       ignored_paths = [];
       contents = "";
       project =
         { root = "/project"; config_path = "/project/.deco/config.toml" };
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
  in
  let hooked = load "project.name='example'\nhooks.pre_stop='echo bye'\n" in
  let contains text fragment =
    let rec loop i =
      i + String.length fragment <= String.length text
      && (String.sub text i (String.length fragment) = fragment || loop (i + 1))
    in
    loop 0
  in
  let container ?(workdir = "/") ?(root = "/project") state =
    Yojson.Basic.to_string
      (`List
         [
           `Assoc
             [
               ("Id", `String "cid");
               ("Image", `String "iid");
               ("State", `Assoc [ ("Status", `String state) ]);
               ( "Config",
                 `Assoc
                   [
                     ( "Labels",
                       `Assoc
                         [
                           ("dev.deco.managed", `String "true");
                           ("dev.deco.project", `String "example");
                           ("dev.deco.project-root", `String root);
                         ] );
                     ("WorkingDir", `String workdir);
                   ] );
               ("HostConfig", `Assoc [ ("UsernsMode", `String "") ]);
               ("Mounts", `List []);
             ];
         ])
  in
  let scenario ?(hooks = true) ?(hook_status = Unix.WEXITED 0) ?workdir ?root
      ?(root_gone = fun _ -> false) loaded state =
    let events = ref [] and warnings = ref [] and stopped = ref false in
    let response stdout =
      Ok { Process.status = Unix.WEXITED 0; stdout; stderr = "" }
    in
    let run argv =
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> response ""
      | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
          response
            (container ?workdir ?root (if !stopped then "exited" else state))
      | [ "podman"; "--remote=false"; "stop"; "--"; "cid" ] ->
          events := "stop" :: !events;
          stopped := true;
          response ""
      | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
          Ok { Process.status = Unix.WEXITED 125; stdout = ""; stderr = "" }
      | [ "podman"; "--remote=false"; "image"; "exists"; "--"; _ ] ->
          Ok { Process.status = Unix.WEXITED 1; stdout = ""; stderr = "" }
      | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
    in
    let hook argv =
      (match List.rev argv with
      | "echo bye" :: "-c" :: "sh" :: "cid" :: "--" :: _ -> ()
      | _ -> assert false);
      events := "pre_stop" :: !events;
      Ok { Process.status = hook_status; stdout = ""; stderr = "" }
    in
    let result =
      Stop.run ~run ~hooks ~hook ~root_gone
        ~warn:(fun message -> warnings := message :: !warnings)
        loaded
    in
    (result, List.rev !events, !warnings)
  in
  (match scenario hooked "running" with
  | Ok { stopped = true; _ }, [ "pre_stop"; "stop" ], [] -> ()
  | _ -> assert false);
  (match scenario hooked "exited" with
  | Ok { stopped = false; _ }, [], [] -> ()
  | _ -> assert false);
  (match scenario ~hooks:false hooked "running" with
  | Ok { stopped = true; moved_from = None; _ }, [ "stop" ], [] -> ()
  | _ -> assert false);
  (* A container left by a moved copy whose old root is gone is stopped
     without its hook, checked at both inspections; one whose old root exists
     is a conflict. *)
  let checked = ref [] in
  let gone path =
    checked := path :: !checked;
    true
  in
  (match scenario ~root:"/old/project" ~root_gone:gone hooked "running" with
  | Ok { stopped = true; moved_from = Some "/old/project"; _ }, [ "stop" ], []
    ->
      Alcotest.(check (list string))
        "old root checked for each resource"
        [ "/old/project"; "/old/project" ]
        !checked
  | _ -> assert false);
  (match scenario ~root:"/old/project" ~root_gone:gone hooked "exited" with
  | Ok { stopped = false; moved_from = Some "/old/project"; _ }, [], [] -> ()
  | _ -> assert false);
  (* When the old root is not confirmed gone, the copy is reported, naming no
     command that would change it: stop must not suggest remove --force. *)
  (match
     scenario ~root:"/old/project" ~root_gone:(fun _ -> false) hooked "running"
   with
  | Error { cause = Stop.Conflict message; stop_completed = false }, [], [] ->
      assert (
        message
        = "container example-dev-container belongs to the copy of this project \
           at /old/project, which still exists or cannot be checked.\n\
          \  To use both, set [project].name in .deco/config.toml (the default \
           container name follows [project].name).\n\
          \  Or, if that copy is no longer needed, run deco remove in it, then \
           run this command again.");
      assert (not (contains message "remove --force"))
  | _ -> assert false);
  (match scenario ~hook_status:(Unix.WEXITED 5) hooked "running" with
  | ( Error
        {
          cause =
            Stop.Hook (Hook.Exited { hook = Pre_stop; status = WEXITED 5 });
          stop_completed = false;
        },
      [ "pre_stop" ],
      [] ) ->
      ()
  | _ -> assert false);
  let workdir =
    load
      "project.name='example'\n\
       container.workdir='/workspace'\n\
       hooks.pre_stop='echo bye'\n"
  in
  (match scenario ~workdir:"/workspace" workdir "running" with
  | Ok { stopped = true; _ }, [ "pre_stop"; "stop" ], [] -> ()
  | _ -> assert false);
  match scenario ~workdir:"/old" workdir "running" with
  | Ok { stopped = true; _ }, [ "stop" ], [ warning ] ->
      Alcotest.(check string)
        "warning"
        "Skipping the pre_stop hook: the container cannot run it as configured \
         (Working directory differs)"
        warning
  | _ -> assert false

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "stop"
    [
      ( "stop",
        [
          case "states and ownership" states_and_ownership;
          case "copy whose root exists" copy_root_exists;
          case "failed inspection" failed_inspection;
          case "failed verification" failed_verification;
        ] );
      ("hooks", [ case "pre_stop" pre_stop_hook ]);
    ]
