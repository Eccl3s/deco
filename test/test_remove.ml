open Deco

let get = function Ok x -> x | Error e -> failwith e

let container_and_image () =
  let source =
    Result.get_ok (Config.Decode.from_string "[project]\nname = 'example'\n")
  in
  let effective = Result.get_ok (Config.Resolve.apply source) in
  let loaded : Config_loader.t =
    {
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
  in
  let test mode keep_image batch =
    let c_exists = ref (mode <> "missing" && mode <> "container-missing")
    and i_exists = ref (mode <> "missing" && mode <> "image-missing") in
    let stopped = ref false
    and c_removed = ref false
    and i_removed = ref false in
    let calls = ref [] in
    (* [<kind>-owner] is another project, [<kind>-root] a moved project (or
       another project with the same name elsewhere), [<kind>-unlabelled] a
       resource Deco did not create. *)
    let labels kind =
      if mode = kind ^ "-unlabelled" then `Assoc []
      else
        `Assoc
          [
            ("dev.deco.managed", `String "true");
            ( "dev.deco.project",
              `String (if mode = kind ^ "-owner" then "foreign" else "example")
            );
            ( "dev.deco.project-root",
              `String
                (if mode = kind ^ "-root" then "/old/project" else "/project")
            );
          ]
    in
    let ownership_modes kind =
      List.map (( ^ ) (kind ^ "-")) [ "owner"; "root"; "unlabelled" ]
    in
    let json value = Yojson.Basic.to_string (`List [ value ]) in
    let response ?(code = 0) stdout =
      Ok { Process.status = Unix.WEXITED code; stdout; stderr = "" }
    in
    let run argv =
      calls := argv :: !calls;
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> response ""
      | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; target ] ->
          if !c_removed then assert (target = "cid");
          if not !c_exists then response ~code:125 ""
          else
            response
              (json
                 (`Assoc
                    [
                      ("Id", `String "cid");
                      ("Image", `String "different-image");
                      ( "State",
                        `Assoc
                          [
                            ( "Status",
                              `String
                                (if mode = "paused" then "paused"
                                 else if !stopped || mode = "stopped" then
                                   "exited"
                                 else "running") );
                          ] );
                      ("Config", `Assoc [ ("Labels", labels "container") ]);
                      ("HostConfig", `Assoc [ ("UsernsMode", `String "") ]);
                      ("Mounts", `List []);
                    ]))
      | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; target ] ->
          assert (not keep_image);
          if not !i_exists then response ~code:125 ""
          else
            response
              (json
                 (`Assoc
                    [
                      ( "Id",
                        `String
                          (if mode = "retag" && !c_removed && target <> "iid"
                           then "new-id"
                           else "iid") );
                      ("Labels", labels "image");
                      ("Config", `Assoc []);
                    ]))
      | [ "podman"; "--remote=false"; kind; "exists"; "--"; _ ] ->
          response
            ~code:
              (if if kind = "container" then !c_exists else !i_exists then 0
               else 1)
            ""
      | [ "podman"; "--remote=false"; "stop"; "--"; "cid" ] ->
          if mode = "stop-failure" then response ~code:125 ""
          else (
            stopped := true;
            response "")
      | [ "podman"; "--remote=false"; "container"; "rm"; "--"; "cid" ] ->
          if mode = "container-failure" then response ~code:125 ""
          else (
            c_removed := true;
            c_exists := mode = "container-verification";
            response "")
      | [ "podman"; "--remote=false"; "image"; "rm"; "--no-prune"; "--"; "iid" ]
        ->
          if mode = "image-failure" then response ~code:125 ""
          else (
            i_removed := true;
            i_exists := mode = "image-verification";
            response "")
      | argv when argv = Podman_command.list_containers ->
          assert (not keep_image);
          if mode = "bad-list" then response "bad"
          else if mode = "dependencies" then
            response
              {|[{"Id":"z","ImageID":"iid","Names":["stopped"]},{"Id":"a","ImageID":"iid","Names":["running"]}]|}
          else
            response
              {|[{"Id":"other","ImageID":"child-image","Names":["unrelated"]}]|}
      | _ -> failwith ("Unexpected remove command " ^ String.concat " " argv)
    in
    let read_many commands =
      assert (
        commands
        = [
            Podman_command.version;
            Podman_command.inspect "container" "example-dev-container";
          ]
          @
          if keep_image then []
          else [ Podman_command.inspect "image" "example-dev-image:latest" ]);
      List.map run commands
    in
    let result =
      Remove.run ~run
        ?read_many:(if batch then Some read_many else None)
        loaded ~keep_image
    in
    Alcotest.(check int)
      "one availability check" 1
      (List.length (List.filter (( = ) Podman_command.version) !calls));
    (if
       (keep_image && List.mem mode (ownership_modes "image"))
       || mode = "ok" || mode = "stopped" || mode = "missing"
       || mode = "container-missing" || mode = "image-missing"
     then (
       let outcome = Result.get_ok result in
       assert (
         outcome.Remove.container_removed = !c_removed
         && outcome.image_removed = !i_removed);
       assert (outcome.stopped = !stopped))
     else
       match result with
       | Ok _ -> failwith ("Expected failure: " ^ mode)
       | Error e -> (
           let expected =
             (if !stopped then [ Remove.Stop_container ] else [])
             @ (if !c_removed then [ Remove.Remove_container ] else [])
             @ if !i_removed then [ Remove.Remove_image ] else []
           in
           assert (e.Remove.completed = expected);
           if
             List.mem mode
               (ownership_modes "container" @ ownership_modes "image")
           then (
             assert (not (!stopped || !c_removed || !i_removed));
             let prefix =
               if List.mem mode (ownership_modes "image") then
                 "image example-dev-image:latest "
               else "container example-dev-container "
             in
             match e.cause with
             | Remove.Conflict message when String.starts_with ~prefix message
               ->
                 ()
             | _ -> failwith ("Expected an ownership conflict: " ^ mode));
           if mode = "dependencies" then
             match e.cause with
             | Remove.Image_in_use [ a; b ] ->
                 Alcotest.(check string) "first dependent" "a" a.Podman.id;
                 Alcotest.(check string) "last dependent" "z" b.Podman.id
             | _ -> assert false));
    if keep_image then
      List.iter
        (fun args ->
          assert (
            (not (List.mem "image" args))
            && args <> Podman_command.list_containers))
        !calls
  in
  List.iter
    (fun mode -> List.iter (test mode false) [ false; true ])
    [
      "ok";
      "stopped";
      "missing";
      "container-missing";
      "image-missing";
      "paused";
      "container-owner";
      "container-root";
      "container-unlabelled";
      "image-owner";
      "image-root";
      "image-unlabelled";
      "stop-failure";
      "container-failure";
      "container-verification";
      "bad-list";
      "dependencies";
      "retag";
      "image-failure";
      "image-verification";
    ];
  List.iter
    (fun mode -> List.iter (test mode true) [ false; true ])
    [ "ok"; "missing"; "image-owner"; "image-root"; "image-unlabelled" ];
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
      (Remove.run
         ~run:(fun _ -> failwith "Invalid plan invoked runner")
         invalid ~keep_image:false));
  List.iter
    (fun stdout ->
      assert (
        Result.is_error
          (Podman.list_containers
             ~run:(fun command ->
               assert (command = Podman_command.list_containers);
               Ok { Process.status = Unix.WEXITED 0; stdout; stderr = "" })
             ())))
    [ "bad"; "{}"; "[{}]"; {|[{"Id":"c","ImageID":"i","Names":42}]|} ]

(* pre_stop runs before a running container is stopped and removed; a failure
   prevents both, and hooks:false skips it. *)
let pre_stop_hook () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "project.name='example'\nhooks.pre_stop='echo bye'\n")
  in
  let effective = Result.get_ok (Config.Resolve.apply source) in
  let loaded : Config_loader.t =
    {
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
  in
  let scenario ?(hooks = true) ?(hook_status = Unix.WEXITED 0) () =
    let events = ref [] and stopped = ref false and removed = ref false in
    let response ?(code = 0) stdout =
      Ok { Process.status = Unix.WEXITED code; stdout; stderr = "" }
    in
    let container state =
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
                             ("dev.deco.project-root", `String "/project");
                           ] );
                     ] );
                 ("HostConfig", `Assoc [ ("UsernsMode", `String "") ]);
                 ("Mounts", `List []);
               ];
           ])
    in
    let run argv =
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> response ""
      | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
          if !removed then response ~code:125 ""
          else response (container (if !stopped then "exited" else "running"))
      | [ "podman"; "--remote=false"; "container"; "exists"; "--"; _ ] ->
          response ~code:1 ""
      | [ "podman"; "--remote=false"; "stop"; "--"; "cid" ] ->
          events := "stop" :: !events;
          stopped := true;
          response ""
      | [ "podman"; "--remote=false"; "container"; "rm"; "--"; "cid" ] ->
          events := "rm" :: !events;
          removed := true;
          response ""
      | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
    in
    let hook _ =
      events := "pre_stop" :: !events;
      Ok { Process.status = hook_status; stdout = ""; stderr = "" }
    in
    let result = Remove.run ~run ~hooks ~hook loaded ~keep_image:true in
    (result, List.rev !events)
  in
  (match scenario () with
  | ( Ok { container_removed = true; stopped = true; _ },
      [ "pre_stop"; "stop"; "rm" ] ) ->
      ()
  | _ -> assert false);
  (match scenario ~hooks:false () with
  | Ok { container_removed = true; _ }, [ "stop"; "rm" ] -> ()
  | _ -> assert false);
  match scenario ~hook_status:(Unix.WEXITED 6) () with
  | ( Error
        {
          cause =
            Remove.Hook (Hook.Exited { hook = Pre_stop; status = WEXITED 6 });
          completed = [];
        },
      [ "pre_stop" ] ) ->
      ()
  | _ -> assert false

(* Named volumes: checked before anything changes, removed after the container
   and before the image, and kept with --keep-volumes. *)
let named_volumes () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "[project]\n\
          name = 'example'\n\
          [[mounts.volumes]]\n\
          source = 'cache'\n\
          target = '/cache'\n\
          type = 'volume'\n\
          [[mounts.volumes]]\n\
          source = 'absent'\n\
          target = '/absent'\n\
          type = 'volume'\n")
  in
  let effective = Result.get_ok (Config.Resolve.apply source) in
  let loaded : Config_loader.t =
    {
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
          volume_sources = [ None; None ];
        };
      identity = User_identity.Image;
    }
  in
  let owned =
    {|{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":"/project"}|}
  in
  let test ?(keep_volumes = false) ?(volume_labels = owned) ?(users = [ "cid" ])
      () =
    let container = ref true and image = ref true and cache = ref true in
    let mutations = ref [] in
    let reply ?(code = 0) stdout =
      Ok { Process.status = Unix.WEXITED code; stdout; stderr = "" }
    in
    let run argv =
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> reply ""
      | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
          if !container then
            reply
              (Printf.sprintf
                 {|[{"Id":"cid","Image":"iid","State":{"Status":"exited"},"Config":{"Labels":%s},"HostConfig":{"UsernsMode":""},"Mounts":[]}]|}
                 owned)
          else reply ~code:125 ""
      | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
          if !image then
            reply
              (Printf.sprintf {|[{"Id":"iid","Labels":%s,"Config":{}}]|} owned)
          else reply ~code:125 ""
      | [ "podman"; "--remote=false"; "volume"; "inspect"; "--"; "cache" ] ->
          if !cache then
            reply
              (Printf.sprintf {|[{"Name":"cache","Labels":%s}]|} volume_labels)
          else reply ~code:125 ""
      | [ "podman"; "--remote=false"; "volume"; "inspect"; "--"; "absent" ] ->
          reply ~code:125 ""
      | [ "podman"; "--remote=false"; kind; "exists"; "--"; name ] ->
          reply
            ~code:
              (match (kind, name) with
              | "container", _ -> if !container then 0 else 1
              | "image", _ -> if !image then 0 else 1
              | "volume", "cache" -> if !cache then 0 else 1
              | _ -> 1)
            ""
      | [
       "podman";
       "--remote=false";
       "container";
       "ls";
       "--all";
       "--no-trunc";
       "--filter";
       "volume=cache";
       "--format";
       "json";
      ] ->
          reply
            ("["
            ^ String.concat ","
                (List.map
                   (fun id ->
                     Printf.sprintf
                       {|{"Id":"%s","ImageID":"iid","Names":["n-%s"]}|} id id)
                   (if !container then users
                    else List.filter (( <> ) "cid") users))
            ^ "]")
      | "podman" :: "--remote=false" :: "container" :: "ls" :: _ -> reply "[]"
      | [ "podman"; "--remote=false"; "container"; "rm"; "--"; "cid" ] ->
          container := false;
          mutations := "container rm" :: !mutations;
          reply ""
      | [ "podman"; "--remote=false"; "volume"; "rm"; "--"; "cache" ] ->
          cache := false;
          mutations := "volume rm" :: !mutations;
          reply ""
      | "podman" :: "--remote=false" :: "image" :: "rm" :: _ ->
          image := false;
          mutations := "image rm" :: !mutations;
          reply ""
      | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
    in
    let result = Remove.run ~run ~keep_volumes loaded ~keep_image:false in
    (result, List.rev !mutations)
  in
  (match test () with
  | Ok outcome, mutations ->
      Alcotest.(check (list string))
        "mutations"
        [ "container rm"; "volume rm"; "image rm" ]
        mutations;
      Alcotest.(check (list string))
        "outcome.volumes_removed" [ "cache" ] outcome.volumes_removed
  | Error _, _ -> assert false);
  (match test ~keep_volumes:true () with
  | Ok outcome, mutations ->
      Alcotest.(check (list string))
        "mutations"
        [ "container rm"; "image rm" ]
        mutations;
      assert (outcome.volumes_removed = [])
  | Error _, _ -> assert false);
  (match test ~volume_labels:"{}" () with
  | Error { cause = Conflict message; completed = [] }, [] ->
      assert (
        String.starts_with
          ~prefix:"volume cache exists but was not created by Deco" message)
  | _ -> assert false);
  (* Even with --keep-volumes, an unowned volume is a conflict. *)
  (match test ~keep_volumes:true ~volume_labels:"{}" () with
  | Error { cause = Conflict _; completed = [] }, [] -> ()
  | _ -> assert false);
  (match test ~users:[ "cid"; "other" ] () with
  | Error { cause = Conflict message; completed = [] }, [] ->
      assert (
        String.starts_with
          ~prefix:"Volume cache is used by another container: n-other (other)"
          message)
  | _ -> assert false);
  match test ~keep_volumes:true ~users:[ "cid"; "other" ] () with
  | Ok _, [ "container rm"; "image rm" ] -> ()
  | _ -> assert false

(* --force stops and removes every container using the image, announcing each
   first and running no hooks, then removes the image; failures and dependents
   that remain retain it. *)
let force_dependents () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "project.name='example'\nhooks.pre_stop='echo bye'\n")
  in
  let effective = Result.get_ok (Config.Resolve.apply source) in
  let loaded : Config_loader.t =
    {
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
  in
  let scenario ?(force = true) ?(fail_rm = "") ?(stays = "") ?(vanish = "") () =
    let events = ref [] and present = ref [ "a"; "z" ] in
    let image_removed = ref false in
    let response ?(code = 0) stdout =
      Ok { Process.status = Unix.WEXITED code; stdout; stderr = "" }
    in
    let summary id =
      Printf.sprintf {|{"Id":"%s","ImageID":"iid","Names":["%s-name"]%s}|} id id
        (if id = "a" then {|,"Labels":{"dev.deco.managed":"true"}|} else "")
    in
    let run argv =
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> response ""
      | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
          response ~code:125 ""
      | [ "podman"; "--remote=false"; "container"; "exists"; "--"; id ] ->
          response ~code:(if List.mem id !present then 0 else 1) ""
      | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
          if !image_removed then response ~code:125 ""
          else
            response
              (Yojson.Basic.to_string
                 (`List
                    [
                      `Assoc
                        [
                          ("Id", `String "iid");
                          ( "Labels",
                            `Assoc
                              [
                                ("dev.deco.managed", `String "true");
                                ("dev.deco.project", `String "example");
                                ("dev.deco.project-root", `String "/project");
                              ] );
                          ("Config", `Assoc []);
                        ];
                    ]))
      | [ "podman"; "--remote=false"; "image"; "exists"; "--"; _ ] ->
          response ~code:(if !image_removed then 1 else 0) ""
      | [ "podman"; "--remote=false"; "stop"; "--"; id ] ->
          events := ("stop " ^ id) :: !events;
          if id = vanish then (
            present := List.filter (( <> ) id) !present;
            response ~code:125 "")
          else response ""
      | [ "podman"; "--remote=false"; "container"; "rm"; "--"; id ] ->
          events := ("rm " ^ id) :: !events;
          if id = fail_rm then response ~code:125 ""
          else (
            if id <> stays then present := List.filter (( <> ) id) !present;
            response "")
      | [ "podman"; "--remote=false"; "image"; "rm"; "--no-prune"; "--"; "iid" ]
        ->
          events := "image rm" :: !events;
          image_removed := true;
          response ""
      | argv when argv = Podman_command.list_containers ->
          response ("[" ^ String.concat "," (List.map summary !present) ^ "]")
      | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
    in
    let on_dependent (d : Remove.dependent) =
      events :=
        Printf.sprintf "notice %s %s %b" d.id
          (String.concat "," d.names)
          d.managed
        :: !events
    in
    let hook _ = failwith "No hook may run for a dependent container" in
    let result =
      Remove.run ~run ~force ~on_dependent ~hook loaded ~keep_image:false
    in
    (result, List.rev !events)
  in
  (match scenario () with
  | ( Ok { image_removed = true; container_removed = false; _ },
      [
        "notice a a-name true";
        "stop a";
        "rm a";
        "notice z z-name false";
        "stop z";
        "rm z";
        "image rm";
      ] ) ->
      ()
  | _ -> assert false);
  (* Without force, nothing is announced or changed. *)
  (match scenario ~force:false () with
  | Error { cause = Remove.Image_in_use [ a; z ]; completed = [] }, [] ->
      Alcotest.(check string) "first dependent" "a" a.Podman.id;
      Alcotest.(check string) "last dependent" "z" z.Podman.id
  | _ -> assert false);
  (match scenario ~fail_rm:"z" () with
  | ( Error
        {
          cause = Remove.Runtime _;
          completed =
            [
              Remove.Stop_dependent;
              Remove.Remove_dependent;
              Remove.Stop_dependent;
            ];
        },
      [
        "notice a a-name true";
        "stop a";
        "rm a";
        "notice z z-name false";
        "stop z";
        "rm z";
      ] ) ->
      ()
  | _ -> assert false);
  (* A dependent that has gone by the time it is stopped is skipped. *)
  (match scenario ~vanish:"a" () with
  | ( Ok { image_removed = true; _ },
      [
        "notice a a-name true";
        "stop a";
        "notice z z-name false";
        "stop z";
        "rm z";
        "image rm";
      ] ) ->
      ()
  | _ -> assert false);
  (match scenario ~stays:"z" () with
  | Error { cause = Remove.Image_in_use [ z ]; completed }, events ->
      Alcotest.(check string) "failed dependent" "z" z.Podman.id;
      Alcotest.(check int) "completed steps" 4 (List.length completed);
      assert (not (List.mem "image rm" events))
  | _ -> assert false);
  match
    Remove.run
      ~run:(fun _ -> failwith "Invalid plan invoked runner")
      ~force:true loaded ~keep_image:true
  with
  | Error { cause = Remove.Planning _; completed = [] } -> ()
  | _ -> assert false

(* --force removes the container and image left by a moved copy of the project
   whose old root is gone, announcing each and running no hook, and refuses
   them when the old root is not confirmed gone or without --force. Named
   volumes belong to no root: they are removed like owned ones, or kept with
   --keep-volumes. *)
let force_moved_copy () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "project.name='example'\n\
          hooks.pre_stop='echo bye'\n\
          [[mounts.volumes]]\n\
          source = 'cache'\n\
          target = '/cache'\n\
          type = 'volume'\n")
  in
  let effective = Result.get_ok (Config.Resolve.apply source) in
  let loaded : Config_loader.t =
    {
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
  in
  let contains text fragment =
    let rec loop i =
      i + String.length fragment <= String.length text
      && (String.sub text i (String.length fragment) = fragment || loop (i + 1))
    in
    loop 0
  in
  let scenario ?(force = true) ?(keep_volumes = false) ?(gone = fun _ -> true)
      ?(volume_users = "[]") ?(state = "running") () =
    let events = ref [] in
    let container = ref true and volume = ref true and image = ref true in
    let stopped = ref false in
    let labels =
      `Assoc
        [
          ("dev.deco.managed", `String "true");
          ("dev.deco.project", `String "example");
          ("dev.deco.project-root", `String "/old/project");
        ]
    in
    let json value = Yojson.Basic.to_string (`List [ value ]) in
    let response ?(code = 0) stdout =
      Ok { Process.status = Unix.WEXITED code; stdout; stderr = "" }
    in
    let run argv =
      match argv with
      | [ "podman"; "--remote=false"; "version" ] -> response ""
      | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
          if not !container then response ~code:125 ""
          else
            response
              (json
                 (`Assoc
                    [
                      ("Id", `String "cid");
                      ("Image", `String "iid");
                      ( "State",
                        `Assoc
                          [
                            ( "Status",
                              `String (if !stopped then "exited" else state) );
                          ] );
                      ("Config", `Assoc [ ("Labels", labels) ]);
                      ("HostConfig", `Assoc [ ("UsernsMode", `String "") ]);
                      ("Mounts", `List []);
                    ]))
      | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
          if not !image then response ~code:125 ""
          else
            response
              (json
                 (`Assoc
                    [
                      ("Id", `String "iid");
                      ("Labels", labels);
                      ("Config", `Assoc []);
                    ]))
      | [ "podman"; "--remote=false"; "volume"; "inspect"; "--"; "cache" ] ->
          if not !volume then response ~code:125 ""
          else
            response
              (json (`Assoc [ ("Name", `String "cache"); ("Labels", labels) ]))
      | [ "podman"; "--remote=false"; kind; "exists"; "--"; _ ] ->
          let present =
            match kind with
            | "container" -> !container
            | "image" -> !image
            | _ -> !volume
          in
          response ~code:(if present then 0 else 1) ""
      | [ "podman"; "--remote=false"; "stop"; "--"; "cid" ] ->
          events := "stop" :: !events;
          stopped := true;
          response ""
      | [ "podman"; "--remote=false"; "container"; "rm"; "--"; "cid" ] ->
          events := "rm container" :: !events;
          container := false;
          response ""
      | [ "podman"; "--remote=false"; "volume"; "rm"; "--"; "cache" ] ->
          events := "rm volume" :: !events;
          volume := false;
          response ""
      | [ "podman"; "--remote=false"; "image"; "rm"; "--no-prune"; "--"; "iid" ]
        ->
          events := "rm image" :: !events;
          image := false;
          response ""
      | argv when argv = Podman_command.list_volume_users "cache" ->
          response volume_users
      | argv when argv = Podman_command.list_containers -> response "[]"
      | _ -> failwith ("Unexpected command: " ^ String.concat " " argv)
    in
    let on_moved (m : Remove.moved) =
      events :=
        Printf.sprintf "moved %s %s %s"
          (match m.kind with `Container -> "container" | `Image -> "image")
          m.name m.old_root
        :: !events
    in
    let hook _ = failwith "No hook may run for a moved container" in
    let result =
      Remove.run ~run ~force ~keep_volumes ~on_moved ~root_gone:gone ~hook
        loaded ~keep_image:false
    in
    (result, List.rev !events)
  in
  (match scenario () with
  | ( Ok
        {
          stopped = true;
          container_removed = true;
          volumes_removed = [ "cache" ];
          image_removed = true;
        },
      [
        "moved container example-dev-container /old/project";
        "stop";
        "rm container";
        "rm volume";
        "moved image example-dev-image:latest /old/project";
        "rm image";
      ] ) ->
      ()
  | _ -> assert false);
  let refused ?force ?keep_volumes ?gone ?volume_users ?state fragment =
    match scenario ?force ?keep_volumes ?gone ?volume_users ?state () with
    | Error { cause = Remove.Conflict message; completed = [] }, [] ->
        assert (contains message fragment)
    | _ -> assert false
  in
  (* The old root is checked with the injected predicate; when it exists, the
     whole copy is reported. *)
  refused
    ~gone:(fun path ->
      Alcotest.(check string) "path" "/old/project" path;
      false)
    "container example-dev-container and image example-dev-image:latest belong \
     to the copy of this project at /old/project, which still exists or cannot \
     be checked.";
  (* Without --force (accept_moved defaults to it), a moved resource is
     refused before anything changes: with its old root gone, the message says
     to trust the configuration first. *)
  refused ~force:false
    "container example-dev-container was left by this project at /old/project, \
     which no longer exists.\n\
    \  Run deco trust, then deco assemble or deco remove.";
  (match scenario ~keep_volumes:true () with
  | ( Ok
        {
          container_removed = true;
          volumes_removed = [];
          image_removed = true;
          _;
        },
      [
        "moved container example-dev-container /old/project";
        "stop";
        "rm container";
        "moved image example-dev-image:latest /old/project";
        "rm image";
      ] ) ->
      ()
  | _ -> assert false);
  (* A moved container is held to the states Stop.run accepts, before it is
     announced; a stopped one is removed without a stop. *)
  List.iter
    (fun state -> refused ~state "Unsupported container state")
    [ "paused"; "stopping"; "removing" ];
  (match scenario ~state:"exited" () with
  | ( Ok { stopped = false; container_removed = true; _ },
      "moved container example-dev-container /old/project" :: "rm container"
      :: _ ) ->
      ()
  | _ -> assert false);
  refused ~volume_users:{|[{"Id":"other","ImageID":"x","Names":["other"]}]|}
    "other";
  (* A root that reappears after the container is removed stops the run before
     the image changes. *)
  let calls = ref 0 in
  match
    scenario
      ~gone:(fun _ ->
        incr calls;
        (* Gone for the two initial inspections, the check before the stop and
           the inspections before and after the removal, then present. *)
        !calls <= 5)
      ()
  with
  | ( Error
        {
          cause = Remove.Conflict message;
          completed =
            [
              Remove.Stop_container;
              Remove.Remove_container;
              Remove.Remove_volume;
            ];
        },
      [
        "moved container example-dev-container /old/project";
        "stop";
        "rm container";
        "rm volume";
      ] ) ->
      assert (contains message "/old/project still exists or cannot be checked")
  | _ -> assert false

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "remove"
    [
      ( "remove",
        [
          case "container and image" container_and_image;
          case "pre_stop hook" pre_stop_hook;
        ] );
      ("volumes", [ case "named volumes" named_volumes ]);
      ( "force",
        [
          case "dependent containers" force_dependents;
          case "moved copy" force_moved_copy;
        ] );
    ]
