open Deco

let result ?(stdout = "") ?(stderr = "") status : Process.result =
  { status; stdout; stderr }

let ok = result (Unix.WEXITED 0)
let ok' stdout = result ~stdout (Unix.WEXITED 0)

let runner responses =
  (* Expand resource-presence fixtures into the inspect-first protocol. *)
  let rec inspection_script = function
    | (([ p; flag; kind; "exists"; sep; name ], response) as original) :: rest
      -> (
        let command = [ p; flag; kind; "inspect"; sep; name ] in
        match (response, rest) with
        | Error e, _ -> (command, Error e) :: inspection_script rest
        | _, (expected, (Ok r as inspected)) :: tail when expected = command ->
            (expected, inspected)
            ::
            (if r.Process.status = Unix.WEXITED 0 then inspection_script tail
             else original :: inspection_script tail)
        | _, _ ->
            (command, Ok (result (Unix.WEXITED 125)))
            :: original :: inspection_script rest)
    | item :: rest -> item :: inspection_script rest
    | [] -> []
  in
  let responses = inspection_script responses in
  let remaining = ref responses in
  ( (fun argv ->
      match !remaining with
      | (expected, response) :: rest ->
          assert (argv = expected);
          remaining := rest;
          response
      | [] -> failwith "Unexpected invocation"),
    fun () -> assert (!remaining = []) )

let available () =
  let run, done_ = runner [ (Podman_command.version, Ok ok) ] in
  assert (Podman.available ~run () = Ok ());
  done_ ();
  assert (
    match
      Podman.available
        ~run:(fun _ ->
          Error { Process.operation = "launch"; message = "missing" })
        ()
    with
    | Error (Podman.Unavailable _) -> true
    | _ -> false);
  assert (
    match
      Podman.available ~run:(fun _ -> Ok (result (Unix.WEXITED 125))) ()
    with
    | Error (Podman.Unavailable _) -> true
    | _ -> false);
  let inspect response =
    let run, done_ =
      runner
        [
          ( [ "podman"; "--remote=false"; "image"; "exists"; "--"; "test" ],
            Ok ok );
          ( [ "podman"; "--remote=false"; "image"; "inspect"; "--"; "test" ],
            Ok response );
        ]
    in
    let value = Podman.inspect_image ~run "test" in
    done_ ();
    value
  in
  assert (
    match
      inspect
        (result
           ~stdout:
             "[{\"Id\":\"abc\",\"Labels\":null,\"Config\":{\"User\":\"\",\"WorkingDir\":\"/\"},\"Extra\":true}]"
           (Unix.WEXITED 0))
    with
    | Ok (Present i) -> i.id = "abc" && i.labels = []
    | _ -> false);
  List.iter
    (fun stdout ->
      assert (
        match inspect (result ~stdout (Unix.WEXITED 0)) with
        | Error (Invalid_response _) -> true
        | _ -> false))
    [ "bad"; "[]"; "[{}]"; "[{},{}]" ];
  assert (
    match inspect (result (Unix.WEXITED 125)) with
    | Error (Runtime _) -> true
    | _ -> false);
  List.iter
    (fun code ->
      let run, done_ =
        runner
          [
            ( [ "podman"; "--remote=false"; "container"; "exists"; "--"; "test" ],
              Ok (result (Unix.WEXITED code)) );
          ]
      in
      let r = Podman.inspect_container ~run "test" in
      done_ ();
      assert (
        match (code, r) with
        | 1, Ok Absent -> true
        | 125, Error (Runtime _) -> true
        | _ -> false))
    [ 1; 125 ];
  let fixture ?(init = ",\"Init\":true") state =
    Printf.sprintf
      {|[{"Id":"cid","Image":"iid","State":{"Status":"%s"},"Config":{"Labels":{},"User":"dev","WorkingDir":"/workspace"},"HostConfig":{"UsernsMode":"keep-id:uid=1000,gid=1000"%s},"Mounts":[{"Type":"bind","Source":"/project","Destination":"/workspace","Options":["rw","rprivate"]}]}]|}
      state init
  in
  List.iter
    (fun state ->
      let run, done_ =
        runner
          [
            ( [ "podman"; "--remote=false"; "container"; "exists"; "--"; "c" ],
              Ok ok );
            ( [ "podman"; "--remote=false"; "container"; "inspect"; "--"; "c" ],
              Ok (result ~stdout:(fixture state) (Unix.WEXITED 0)) );
          ]
      in
      assert (
        match Podman.inspect_container ~run "c" with
        | Ok (Present c) ->
            c.state = state && c.init && List.length c.mounts = 1
        | _ -> false);
      done_ ())
    [ "running"; "exited"; "created"; "paused"; "removing" ];
  let inspect_fixture stdout =
    let run, done_ =
      runner
        [
          ( [ "podman"; "--remote=false"; "container"; "exists"; "--"; "c" ],
            Ok ok );
          ( [ "podman"; "--remote=false"; "container"; "inspect"; "--"; "c" ],
            Ok (result ~stdout (Unix.WEXITED 0)) );
        ]
    in
    let response = Podman.inspect_container ~run "c" in
    done_ ();
    response
  in
  List.iter
    (fun (init, expected) ->
      assert (
        match inspect_fixture (fixture ~init "running") with
        | Ok (Present c) -> c.init = expected
        | _ -> false))
    [
      ("", false);
      (",\"Init\":null", false);
      (",\"Init\":false", false);
      (",\"Init\":true", true);
    ];
  assert (
    match inspect_fixture (fixture ~init:",\"Init\":1" "running") with
    | Error (Invalid_response _) -> true
    | _ -> false);
  List.iter
    (fun host ->
      let json = Yojson.Basic.from_string (fixture "running") in
      let json =
        match json with
        | `List [ `Assoc fields ] ->
            `List
              [
                `Assoc
                  ((match host with
                     | None -> []
                     | Some value -> [ ("HostConfig", value) ])
                  @ List.remove_assoc "HostConfig" fields);
              ]
        | _ -> assert false
      in
      assert (
        match inspect_fixture (Yojson.Basic.to_string json) with
        | Error (Invalid_response _) -> true
        | _ -> false))
    [ None; Some `Null; Some (`String "bad") ];
  List.iter
    (fun kind ->
      let run, done_ =
        runner
          [
            ( [ "podman"; "--remote=false"; kind; "exists"; "--"; "test" ],
              Error
                { Process.operation = "launch"; message = "missing executable" }
            );
          ]
      in
      let response =
        if kind = "image" then
          Result.map (fun _ -> ()) (Podman.inspect_image ~run "test")
        else Result.map (fun _ -> ()) (Podman.inspect_container ~run "test")
      in
      done_ ();
      (* A launch failure means Podman is unusable, not a failed inspection. *)
      assert (
        match response with
        | Error (Unavailable message) ->
            message = "Podman could not be started: missing executable"
        | _ -> false))
    [ "image"; "container" ];
  let labels =
    [
      ("dev.deco.managed", "true");
      ("dev.deco.project", "p");
      ("dev.deco.project-root", "/p");
    ]
  in
  let verify = Ownership.verify ~project:"p" ~project_root:"/p" in
  assert (verify labels = Ok ());
  List.iter
    (fun (key, _) ->
      assert (Result.is_error (verify (List.remove_assoc key labels)));
      assert (
        Result.is_error
          (verify ((key, "wrong") :: List.remove_assoc key labels))))
    labels;
  List.iter
    (fun (key, expected) ->
      List.iter
        (fun duplicate ->
          assert (
            match verify ((key, duplicate) :: labels) with
            | Error [ conflict ] ->
                conflict.label = key
                && conflict.expected = expected
                && conflict.actual = [ duplicate; expected ]
            | _ -> false))
        [ expected; "different" ])
    labels;
  assert (
    Ownership.identity [ ("dev.deco.user-identity", "uid:0,gid:0") ]
    = Ok (Some { Ownership.uid = 0; gid = 0 }));
  assert (Ownership.identity [] = Ok None);
  assert (
    Ownership.identity [ ("dev.deco.user-identity", "uid:1000,gid:1001") ]
    = Ok (Some { Ownership.uid = 1000; gid = 1001 }));
  List.iter
    (fun v ->
      assert (
        Result.is_error (Ownership.identity [ ("dev.deco.user-identity", v) ])))
    [
      "";
      "uid:-1,gid:1";
      "uid:4294967295,gid:1";
      "uid:1";
      "uid:x,gid:1";
      "uid:1,gid:2,extra:3";
    ];
  assert (
    Result.is_error
      (Ownership.identity
         [
           ("dev.deco.user-identity", "uid:1,gid:1");
           ("dev.deco.user-identity", "uid:1,gid:1");
         ]))

let decode_image () =
  List.iter
    (fun text ->
      assert (
        match Podman.decode_image text with
        | Ok i -> i.user = "" && i.workdir = "" && i.labels = []
        | _ -> false))
    [
      {|[{"Id":"iid","Config":{}}]|};
      {|[{"Id":"iid","Labels":null,"Config":{"User":null,"WorkingDir":null}}]|};
    ];
  assert (
    Result.is_error
      (Podman.decode_image {|[{"Id":"iid","Config":{"User":42}}]|}))

let decode_container () =
  let text =
    {|[{"Id":"cid","Image":"iid","Config":{"Labels":{}},"State":{"Status":"created"},"HostConfig":{"Init":true,"UsernsMode":"private","Annotations":{"io.podman.annotations.userns":"keep-id:uid=1000,gid=1000"},"Binds":["/tmp/test:/workspace:Z,rprivate"]},"Mounts":[{"Type":"bind","Source":"/tmp/test","Destination":"/workspace","Options":["rw"]}]}]|}
  in
  let c = Result.get_ok (Podman.decode_container text) in
  Alcotest.(check string)
    "userns from the annotation" "keep-id:uid=1000,gid=1000" c.userns;
  assert (List.mem "Z" (List.hd c.mounts).options)

(* Once a container has been started, Podman 6.2 reports the relabel option in
   neither the mount nor the binds, so it is recovered from the recorded create
   command. *)
let relabel_from_create_command () =
  let decode create =
    Podman.decode_container
      (Printf.sprintf
         {|[{"Id":"cid","Image":"iid","Config":{"Labels":{}%s},"State":{"Status":"running"},"HostConfig":{"Init":true,"UsernsMode":"","Binds":["/tmp/test:/workspace:rprivate,rbind"]},"Mounts":[{"Type":"bind","Source":"/tmp/test","Destination":"/workspace","Options":["rbind"]}]}]|}
         create)
  in
  let options create =
    (List.hd (Result.get_ok (decode create)).mounts).options
  in
  let command args =
    Printf.sprintf {|,"CreateCommand":[%s]|}
      (String.concat "," (List.map (Printf.sprintf "%S") args))
  in
  let create args =
    command
      ([ "podman"; "--remote=false"; "create"; "--name"; "c" ]
      @ args @ [ "--"; "iid" ])
  in
  Alcotest.(check (list string))
    "--volume with Z" [ "rbind"; "Z" ]
    (options (create [ "--volume"; "/tmp/test:/workspace:Z" ]));
  Alcotest.(check (list string))
    "-v with z" [ "rbind"; "z" ]
    (options (create [ "-v"; "/tmp/test:/workspace:z" ]));
  Alcotest.(check (list string))
    "--volume= with options" [ "rbind"; "Z" ]
    (options (create [ "--volume=/tmp/test:/workspace:Z,ro" ]));
  Alcotest.(check (list string))
    "no relabel option" [ "rbind" ]
    (options (create [ "--volume"; "/tmp/test:/workspace" ]));
  (* Other mounts and a missing or null command contribute nothing. *)
  Alcotest.(check (list string))
    "another mount" [ "rbind" ]
    (options (create [ "--volume"; "/tmp/other:/workspace:Z" ]));
  Alcotest.(check (list string)) "no create command" [ "rbind" ] (options "");
  Alcotest.(check (list string))
    "null create command" [ "rbind" ]
    (options {|,"CreateCommand":null|});
  (* Arguments after [--] belong to the image and command. *)
  Alcotest.(check (list string))
    "after --" [ "rbind" ]
    (options
       (command
          [
            "podman";
            "create";
            "--";
            "iid";
            "--volume";
            "/tmp/test:/workspace:Z";
          ]));
  assert (
    Result.is_error
      (decode
         (create
            [
              "--volume";
              "/tmp/test:/workspace:Z";
              "--volume";
              "/tmp/test:/workspace:z";
            ])))

(* Creation times are kept exactly as reported, and are optional. *)
let creation_times () =
  let image text = Result.get_ok (Podman.decode_image text) in
  Alcotest.(check (option string))
    "image creation time" (Some "2026-11-20T08:39:25.440792071Z")
    (image
       {|[{"Id":"i","Created":"2026-11-20T08:39:25.440792071Z","Config":{}}]|})
      .created;
  assert ((image {|[{"Id":"i","Config":{}}]|}).created = None);
  assert ((image {|[{"Id":"i","Created":null,"Config":{}}]|}).created = None);
  assert (
    Result.is_error
      (Podman.decode_image {|[{"Id":"i","Created":1,"Config":{}}]|}));
  let container created =
    Result.get_ok
      (Podman.decode_container
         ({|[{"Id":"c","Image":"i",|} ^ created
        ^ {|"Config":{"Labels":{}},"State":{"Status":"exited"},"HostConfig":{"UsernsMode":""},"Mounts":[]}]|}
         ))
  in
  Alcotest.(check (option string))
    "container creation time" (Some "2026-11-12T08:30:45.1+01:00")
    (container {|"Created":"2026-11-12T08:30:45.1+01:00",|}).created;
  assert ((container "").created = None);
  assert ((container {|"Created":null,|}).created = None)

(* The client version comes from JSON version output. *)
let client_version () =
  Alcotest.(check (list string))
    "version command"
    [ "podman"; "--remote=false"; "version"; "--format"; "json" ]
    Podman_command.version_json;
  let answer response argv =
    assert (argv = Podman_command.version_json);
    response
  in
  let version response = Podman.version ~run:(answer response) () in
  assert (
    version (Ok (ok' {|{"Client":{"APIVersion":"5.7.0","Version":"5.7.0"}}|}))
    = Ok "5.7.0");
  List.iter
    (fun stdout ->
      match version (Ok (ok' stdout)) with
      | Error (Podman.Invalid_response { operation = "version"; _ }) -> ()
      | _ -> failwith ("Expected invalid version response: " ^ stdout))
    [ ""; "{}"; {|{"Client":{}}|}; {|{"Client":{"Version":5}}|} ];
  (match version (Ok (result ~stderr:"boom" (Unix.WEXITED 125))) with
  | Error (Podman.Unavailable _) -> ()
  | _ -> assert false);
  match
    version
      (Error
         { Process.operation = "launch"; message = "podman: command not found" })
  with
  | Error (Podman.Unavailable "Podman was not found on PATH.") -> ()
  | _ -> assert false

let selinux_info () =
  List.iter
    (fun text -> assert (Container_runtime.selinux_enabled text))
    [ ""; "{}"; "null"; "{\"host\":{\"security\":{\"selinuxEnabled\":true}}}" ];
  assert (
    not
      (Container_runtime.selinux_enabled
         "{\"host\":{\"security\":{\"selinuxEnabled\":false}}}"));
  let run, done_ =
    runner
      [
        ( Podman_command.info,
          Ok
            (result
               ~stdout:"{\"host\":{\"security\":{\"selinuxEnabled\":false}}}"
               (Unix.WEXITED 0)) );
      ]
  in
  assert (Container_runtime.availability ~run () = Ok false);
  done_ ();
  assert (
    Result.is_error
      (Container_runtime.availability
         ~run:(fun _ -> Ok (result (Unix.WEXITED 1)))
         ()))

let supported_states () =
  List.iter
    (fun state -> assert (Container_runtime.supported_state state))
    [ "running"; "created"; "configured"; "exited"; "stopped" ];
  List.iter
    (fun state -> assert (not (Container_runtime.supported_state state)))
    [ ""; "paused"; "unknown"; "removing" ]

let local_selinux () =
  let root = Filename.temp_file "deco-selinux" "" in
  Unix.unlink root;
  assert (Container_runtime.local_selinux ~root () = Some false);
  Unix.mkdir root 0o700;
  Fun.protect
    ~finally:(fun () ->
      (try Unix.unlink (Filename.concat root "enforce")
       with Unix.Unix_error _ -> ());
      Unix.rmdir root)
    (fun () ->
      assert (Container_runtime.local_selinux ~root () = None);
      List.iter
        (fun (text, expected) ->
          Out_channel.with_open_bin (Filename.concat root "enforce") (fun ch ->
              output_string ch text);
          assert (Container_runtime.local_selinux ~root () = expected))
        [ ("0\n", Some true); ("1\n", Some true); ("bad", None) ])

let selinux_resolver () =
  let probes = ref 0 and calls = ref 0 in
  let resolve =
    Container_runtime.make_selinux_resolver
      ~probe:(fun () ->
        incr probes;
        None)
      ~run:(fun argv ->
        assert (argv = Podman_command.info);
        incr calls;
        Ok (result (Unix.WEXITED 125)))
      ()
  in
  assert (Result.is_error (resolve ()));
  assert (Result.is_error (resolve ()));
  Alcotest.(check int) "one probe, cached" 1 !probes;
  Alcotest.(check int) "one info call, cached" 1 !calls

(* Failing to run Podman at all is explained in plain words. *)
let launch_failures () =
  let fails operation message _ = Error { Process.operation; message } in
  let unavailable run =
    match Podman.available ~run () with
    | Error (Podman.Unavailable text) -> text
    | _ -> failwith "Expected Podman to be unavailable"
  in
  Alcotest.(check string)
    "not on PATH" "Podman was not found on PATH."
    (unavailable (fails "launch" "podman: command not found"));
  Alcotest.(check string)
    "permission denied" "Podman could not be started: permission denied"
    (unavailable (fails "launch" "podman: permission denied"));
  Alcotest.(check string)
    "other operation" "capture: No space left on device"
    (unavailable (fails "capture" "No space left on device"));
  assert (
    match Podman.info ~run:(fails "launch" "podman: command not found") () with
    | Error (Podman.Unavailable text) ->
        String.starts_with ~prefix:"Podman was not found" text
    | _ -> false)

(* Managed container listing filters by label and decodes ps summaries. *)
let managed_listing () =
  Alcotest.(check (list string))
    "listing command"
    [
      "podman";
      "--remote=false";
      "container";
      "ls";
      "--all";
      "--no-trunc";
      "--filter";
      "label=dev.deco.managed=true";
      "--format";
      "json";
    ]
    Podman_command.list_managed_containers;
  let listing stdout =
    let run, done_ =
      runner
        [
          ( Podman_command.list_managed_containers,
            Ok (result ~stdout (Unix.WEXITED 0)) );
        ]
    in
    let listed = Podman.list_managed_containers ~run () in
    done_ ();
    listed
  in
  assert (listing "[]" = Ok []);
  (match
     listing
       {|[{"Id":"c1","Names":["one"],"State":"running","Image":"localhost/i:latest","ImageID":"i1","Labels":{"dev.deco.managed":"true","dev.deco.project":"p"}},
          {"Id":"c2","Names":null,"State":"exited","Image":"i2","ImageID":"i2","Labels":null},
          {"Id":"c3","State":"created","Image":"i3","ImageID":"i3"},
          {"Id":"c4","Names":["rootfs"],"State":"","Image":"","ImageID":""}]|}
   with
  | Ok
      [
        {
          Podman.id = "c1";
          names = [ "one" ];
          state = "running";
          image = Some "localhost/i:latest";
          image_id = Some "i1";
          labels = [ ("dev.deco.managed", "true"); ("dev.deco.project", "p") ];
        };
        { id = "c2"; names = []; state = "exited"; labels = []; _ };
        { id = "c3"; names = []; state = "created"; labels = []; _ };
        {
          id = "c4";
          names = [ "rootfs" ];
          state = "";
          image = None;
          image_id = None;
          _;
        };
      ] ->
      ()
  | _ -> failwith "Unexpected managed listing");
  let invalid stdout =
    match listing stdout with
    | Error (Podman.Invalid_response { operation = "container list"; _ }) ->
        true
    | _ -> false
  in
  assert (invalid "not json");
  assert (invalid "{}");
  assert (invalid {|[{"Id":"","State":"running","Image":"i","ImageID":"i"}]|});
  assert (invalid {|[{"Id":"c","Image":"i","ImageID":"i"}]|});
  assert (
    invalid
      {|[{"Id":"c","State":"running","Image":"i","ImageID":"i","Labels":{"k":1}}]|})

(* Listing failures distinguish an unusable Podman from a failed listing. *)
let listing_failures () =
  let run response _ = response in
  (match
     Podman.list_managed_containers
       ~run:
         (run
            (Error
               {
                 Process.operation = "launch";
                 message = "podman: command not found";
               }))
       ()
   with
  | Error (Podman.Unavailable "Podman was not found on PATH.") -> ()
  | _ -> failwith "Expected Podman to be unavailable");
  (match
     Podman.list_managed_containers
       ~run:(run (Error { Process.operation = "capture"; message = "full" }))
       ()
   with
  | Error
      (Podman.Runtime
         { operation = "container list"; message = "capture: full" }) ->
      ()
  | _ -> failwith "Expected a runtime failure");
  match
    Podman.list_managed_containers
      ~run:(run (Ok (result ~stderr:"boom\n" (Unix.WEXITED 125))))
      ()
  with
  | Error
      (Podman.Runtime
         { operation = "container list"; message = "exit 125: boom" }) ->
      ()
  | _ -> failwith "Expected a runtime failure"

(* Every non-probe operation maps launch failures to Unavailable and other
   process failures to Runtime. *)
let operation_launch_failures () =
  let launch _ =
    Error
      { Process.operation = "launch"; message = "podman: command not found" }
  and capture _ = Error { Process.operation = "capture"; message = "full" } in
  (match Podman.list_containers ~run:launch () with
  | Error (Podman.Unavailable "Podman was not found on PATH.") -> ()
  | _ -> failwith "Expected Podman to be unavailable");
  (match Podman.list_containers ~run:capture () with
  | Error
      (Podman.Runtime
         { operation = "container list"; message = "capture: full" }) ->
      ()
  | _ -> failwith "Expected a runtime failure");
  match Podman.inspect_container ~run:capture "test" with
  | Error
      (Podman.Runtime
         { operation = "container inspect"; message = "capture: full" }) ->
      ()
  | _ -> failwith "Expected a runtime failure"

(* podman secret exists: 0 is present, 1 absent, anything else an error. *)
let secret_exists () =
  let run status =
   fun argv ->
    Alcotest.(check (list string))
      "argv"
      [ "podman"; "--remote=false"; "secret"; "exists"; "--"; "npmrc" ]
      argv;
    Ok (result status)
  in
  assert (Podman.secret_exists ~run:(run (Unix.WEXITED 0)) "npmrc" = Ok true);
  assert (Podman.secret_exists ~run:(run (Unix.WEXITED 1)) "npmrc" = Ok false);
  (match Podman.secret_exists ~run:(run (Unix.WEXITED 125)) "npmrc" with
  | Error (Podman.Runtime { operation = "secret exists"; _ }) -> ()
  | _ -> assert false);
  match
    Podman.secret_exists
      ~run:(fun _ ->
        Error { Process.operation = "launch"; message = "missing" })
      "npmrc"
  with
  | Error (Podman.Unavailable _) -> ()
  | _ -> assert false

(* Podman reports an image mount with "Options": null; it decodes as no
   options rather than making the container unreadable. *)
let image_mount_options () =
  let c =
    Result.get_ok
      (Podman.decode_container
         {|[{"Id":"cid","Image":"iid","Config":{"Labels":{}},"State":{"Status":"created"},"HostConfig":{"UsernsMode":""},"Mounts":[{"Type":"image","Source":"docker.io/library/alpine:latest","Destination":"/img","Options":null,"RW":false},{"Type":"bind","Source":"/s","Destination":"/b"}]}]|})
  in
  assert (
    List.map (fun (m : Podman.mount) -> (m.kind, m.options)) c.mounts
    = [ ("image", []); ("bind", []) ])

(* podman image exists maps like secret exists and never pulls. *)
let image_exists () =
  let run status argv =
    Alcotest.(check (list string))
      "argv"
      [ "podman"; "--remote=false"; "image"; "exists"; "--"; "alpine" ]
      argv;
    Ok (result status)
  in
  assert (Podman.image_exists ~run:(run (Unix.WEXITED 0)) "alpine" = Ok true);
  assert (Podman.image_exists ~run:(run (Unix.WEXITED 1)) "alpine" = Ok false);
  match Podman.image_exists ~run:(run (Unix.WEXITED 125)) "alpine" with
  | Error (Podman.Runtime { operation = "image exists"; _ }) -> ()
  | _ -> assert false

(* Volume commands pass the name after "--", labels in order. *)
let volume_commands () =
  Alcotest.(check (list string))
    "volume create command"
    [
      "podman";
      "--remote=false";
      "volume";
      "create";
      "--label";
      "dev.deco.managed=true";
      "--label";
      "dev.deco.project=x";
      "--";
      "cache";
    ]
    (Podman_command.create_volume
       ~labels:[ ("dev.deco.managed", "true"); ("dev.deco.project", "x") ]
       "cache");
  Alcotest.(check (list string))
    "volume rm command"
    [ "podman"; "--remote=false"; "volume"; "rm"; "--"; "cache" ]
    (Podman_command.remove_volume "cache");
  assert (List.mem "volume=cache" (Podman_command.list_volume_users "cache"))

(* Volume inspection decodes the name and labels; a null or missing label set
   is empty, and a failed inspect confirmed by "volume exists" is absence. *)
let volume_inspection () =
  assert (
    Podman.decode_volume
      {|[{"Name":"cache","Labels":{"dev.deco.managed":"true"},"Driver":"local"}]|}
    = Ok { Podman.name = "cache"; labels = [ ("dev.deco.managed", "true") ] });
  assert (
    Podman.decode_volume {|[{"Name":"cache","Labels":null}]|}
    = Ok { Podman.name = "cache"; labels = [] });
  assert (Podman.decode_volume {|[{"Labels":{}}]|} |> Result.is_error);
  assert (Podman.decode_volume {|[]|} |> Result.is_error);
  let run = function
    | [ "podman"; "--remote=false"; "volume"; "inspect"; "--"; "cache" ] ->
        Ok (ok' {|[{"Name":"cache","Labels":{}}]|})
    | [ "podman"; "--remote=false"; "volume"; "inspect"; "--"; "gone" ] ->
        Ok (result ~stderr:"no such volume" (Unix.WEXITED 125))
    | [ "podman"; "--remote=false"; "volume"; "exists"; "--"; "gone" ] ->
        Ok (result (Unix.WEXITED 1))
    | argv -> failwith (String.concat " " argv)
  in
  assert (
    Podman.inspect_volume ~run "cache"
    = Ok (Podman.Present { Podman.name = "cache"; labels = [] }));
  assert (Podman.inspect_volume ~run "gone" = Ok Podman.Absent)

(* Volume users decode like the container listing; missing or null labels
   are empty. *)
let volume_users () =
  let run argv =
    assert (argv = Podman_command.list_volume_users "cache");
    Ok
      (ok'
         {|[{"Id":"c1","ImageID":"i1","Names":["dev"]},
            {"Id":"c2","ImageID":"i1","Names":[],"Labels":null},
            {"Id":"c3","ImageID":"i1","Names":[],"Labels":{"dev.deco.managed":"true"}}]|})
  in
  assert (
    Podman.volume_users ~run "cache"
    = Ok
        [
          { Podman.id = "c1"; image_id = "i1"; names = [ "dev" ]; labels = [] };
          { id = "c2"; image_id = "i1"; names = []; labels = [] };
          {
            id = "c3";
            image_id = "i1";
            names = [];
            labels = [ ("dev.deco.managed", "true") ];
          };
        ])

(* The resource-limit facts of [podman info]; anything missing or of another
   type is unknown. *)
let resource_facts () =
  let unknown : Podman.host_resources =
    { cgroup_version = None; controllers = None; cpus = None; rootless = None }
  in
  List.iter
    (fun text -> assert (Podman.host_resources text = unknown))
    [
      "";
      "not json";
      "null";
      "{}";
      {|{"host":null}|};
      {|{"host":{"cgroupVersion":2,"cgroupControllers":["cpu",1],"cpus":"4","security":{"rootless":"yes"}}}|};
    ];
  assert (
    Podman.host_resources
      {|{"host":{"cgroupVersion":"v2","cgroupControllers":["memory","pids"],"cpus":4,"security":{"rootless":true,"selinuxEnabled":false}}}|}
    = {
        cgroup_version = Some "v2";
        controllers = Some [ "memory"; "pids" ];
        cpus = Some 4;
        rootless = Some true;
      });
  assert (
    Podman.host_resources {|{"host":{"cgroupControllers":[]}}|}
    = { unknown with controllers = Some [] })

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "podman"
    [
      ( "availability",
        [
          case "probe and errors" available;
          case "client version" client_version;
          case "launch failures" launch_failures;
          case "operation launch failures" operation_launch_failures;
        ] );
      ( "inspection",
        [
          case "image" decode_image;
          case "container" decode_container;
          case "relabel from create command" relabel_from_create_command;
          case "creation times" creation_times;
          case "image mount options" image_mount_options;
        ] );
      ( "listing",
        [
          case "managed containers" managed_listing;
          case "listing failures" listing_failures;
        ] );
      ( "selinux",
        [
          case "podman info" selinux_info;
          case "local SELinux state" local_selinux;
          case "resolver" selinux_resolver;
        ] );
      ( "runtime",
        [
          case "supported states" supported_states;
          case "resource limit facts" resource_facts;
        ] );
      ( "secrets and images",
        [ case "secret exists" secret_exists; case "image exists" image_exists ]
      );
      ( "volumes",
        [
          case "commands" volume_commands;
          case "inspection" volume_inspection;
          case "users" volume_users;
        ] );
    ]
