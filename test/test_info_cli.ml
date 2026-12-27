(* CLI tests for deco info against a fake Podman that answers only read-only
   queries; any other command fails the run. *)

open Test_support
open Yojson.Basic.Util

(* One scenario. [image] and [container] are the inspection JSON, or [None]
   when the resource is missing; [inspect_fails] makes the container
   inspection fail while the container still exists. Only shell builtins are
   used, since PATH may hold just the fake. *)
let script ?image ?container ?(inspect_fails = false) () =
  let answer = function
    | Some json -> "printf '%s' '" ^ json ^ "' ;;"
    | None -> "exit 125 ;;"
  in
  String.concat "\n"
    [
      "#!/bin/sh";
      "shift";
      "printf '%s\\n' \"$*\" >> \"$DECO_TEST_LOG\"";
      "case \"$1 $2\" in";
      "'version --format') printf '%s' '{\"Client\":{\"Version\":\"5.7.0\"}}' \
       ;;";
      "'version ') exit 0 ;;";
      "'image inspect') " ^ answer image;
      "'image exists') exit 1 ;;";
      ("'container inspect') "
      ^
      if inspect_fails then "printf 'boom\\n' >&2; exit 125 ;;"
      else answer container);
      ("'container exists') "
      ^ if inspect_fails then "exit 0 ;;" else "exit 1 ;;");
      "*) exit 99 ;;";
      "esac";
      "";
    ]

let labels ?(extra = "") ~root project =
  Printf.sprintf
    {|{%s"dev.deco.managed":"true","dev.deco.project":"%s","dev.deco.project-root":%s}|}
    extra project
    (Yojson.Basic.to_string (`String root))

let image ~root =
  Printf.sprintf
    {|[{"Id":"iid","Created":"2020-01-01T10:00:00.5Z","Labels":%s,"Config":{"WorkingDir":"/"}}]|}
    (labels ~extra:{|"dev.deco.built-at":"2020-01-03T10:00:00Z",|} ~root
       "example")

let container ~root ?(project = "example") ?(init = true) state =
  Printf.sprintf
    {|[{"Id":"cid","Image":"iid","Created":"2020-01-02T11:30:00+01:00","State":{"Status":"%s"},"Config":{"Labels":%s,"WorkingDir":"/"},"HostConfig":{"UsernsMode":"","Init":%b},"Mounts":[]}]|}
    state (labels ~root project) init

let binary = Unix.realpath Sys.argv.(1)

(* A temporary directory for the whole run, removed at exit. *)
let temp = temp_dir "deco-info-cli"
let config = temp ^ "/.deco/config.toml"
let log = temp ^ "/calls"
let fake = temp ^ "/fake/podman"

(* Run deco with ARGS in CWD against the fake Podman, after clearing its log;
   check the exit status and that no ESC byte is written, and return standard
   output and standard error. *)
let run ?(cwd = temp ^ "/child") ?(path = temp ^ "/fake") ?term args expected =
  (try Unix.unlink log with Unix.Unix_error _ -> ());
  let { status; stdout; stderr } =
    Test_support.run ~cwd ~unset:[ "TERM"; "DECO_TEST_*" ]
      ~env:
        ([
           ("PATH", path);
           ("XDG_STATE_HOME", temp ^ "/state");
           ("DECO_TEST_LOG", log);
         ]
        @ Option.to_list (Option.map (fun term -> ("TERM", term)) term))
      binary args
  in
  if status <> Unix.WEXITED expected then
    failwith
      (Printf.sprintf "%s: expected exit %d\nstdout: %s\nstderr: %s"
         (String.concat " " args) expected stdout stderr);
  assert (not (String.contains stdout '\027'));
  assert (not (String.contains stderr '\027'));
  (stdout, stderr)

let calls () = if Sys.file_exists log then read log else ""
let json text = Yojson.Basic.from_string text
let at path j = List.fold_left (fun j key -> member key j) j path
let terms = [ None; Some "xterm-256color" ]

let scenario ?image ?container ?inspect_fails () =
  write fake (script ?image ?container ?inspect_fails ())

let report ?term args =
  let out, err = run ?term args 0 in
  Alcotest.(check string) "err" "" err;
  json out

let containerfile = temp ^ "/.deco/build/Containerfile"

(* A fake Podman that logs each call and fails it. *)
let failing () =
  write fake "#!/bin/sh\nprintf called >> \"$DECO_TEST_LOG\"\nexit 125\n"

(* A project, a child directory to run deco in and an unrelated one, and the
   failing fake Podman. *)
let () =
  let mkdir p = Unix.mkdir (temp ^ p) 0o700 in
  mkdir "/.deco";
  mkdir "/.deco/build";
  mkdir "/fake";
  mkdir "/child";
  mkdir "/other";
  write config "[project]\nname='example'\n[actions]\ntest='true'\n";
  write (temp ^ "/.deco/build/Containerfile") "FROM scratch\n";
  failing ();
  Unix.chmod fake 0o700

(* The project's original files, the failing fake Podman, and no approval. *)
let fresh () =
  write config "[project]\nname='example'\n[actions]\ntest='true'\n";
  write containerfile "FROM scratch\n";
  failing ();
  if Sys.file_exists (temp ^ "/state") then cleanup (temp ^ "/state")

(* A fake Podman with the owned image and a running container. *)
let running () =
  scenario ~image:(image ~root:temp)
    ~container:(container ~root:temp "running")
    ()

(* Usage errors never reach Podman. *)
let usage_errors () =
  fresh ();
  List.iter
    (fun (args, code) ->
      ignore (run args code);
      Alcotest.(check string) "no Podman calls" "" (calls ()))
    [
      ([ "info"; "--help" ], 0);
      ([ "info"; "--format"; "yaml" ], 2);
      ([ "info"; "unexpected" ], 2);
      ([ "info"; "--dry-run" ], 2);
      ([ "info"; "--project-dir"; "/nonexistent/deco" ], 2);
    ]

(* Every scenario, with TERM set and unset. *)
let scenarios () =
  fresh ();
  List.iter
    (fun (name, fake_script, check) ->
      write fake fake_script;
      List.iter
        (fun term ->
          let j = report ?term [ "info"; "--format"; "json" ] in
          (try check j
           with e ->
             failwith
               (name ^ ": " ^ Printexc.to_string e ^ "\n"
               ^ Yojson.Basic.pretty_to_string j));
          (* Podman was only queried. *)
          List.iter
            (fun line ->
              if
                line <> ""
                && not
                     (List.exists
                        (fun prefix -> String.starts_with ~prefix line)
                        [
                          "version";
                          "image inspect";
                          "image exists";
                          "container inspect";
                          "container exists";
                        ])
              then failwith (name ^ ": unexpected call " ^ line))
            (String.split_on_char '\n' (calls ())))
        terms)
    [
      ( "running",
        script ~image:(image ~root:temp)
          ~container:(container ~root:temp "running")
          (),
        fun j ->
          assert (at [ "project"; "name" ] j = `String "example");
          assert (at [ "project"; "root" ] j = `String temp);
          assert (at [ "project"; "config" ] j = `String config);
          assert (at [ "podman"; "available" ] j = `Bool true);
          assert (at [ "podman"; "version" ] j = `String "5.7.0");
          assert (at [ "volumes" ] j = `List []);
          assert (
            at [ "resources" ] j
            = `Assoc
                [
                  ("cpus", `Null);
                  ("memory", `Null);
                  ("memory_swap", `Null);
                  ("pids", `Null);
                ]);
          assert (at [ "image"; "id" ] j = `String "iid");
          assert (at [ "image"; "created" ] j = `String "2020-01-01T10:00:00Z");
          assert (at [ "image"; "built_at" ] j = `String "2020-01-03T10:00:00Z");
          assert (at [ "image"; "stale" ] j = `Bool true);
          assert (at [ "image"; "owned" ] j = `Bool true);
          assert (at [ "container"; "id" ] j = `String "cid");
          assert (at [ "container"; "state" ] j = `String "running");
          assert (
            at [ "container"; "created" ] j = `String "2020-01-02T10:30:00Z");
          assert (at [ "container"; "compatible" ] j = `Bool true);
          assert (at [ "runtime"; "workdir" ] j = `String "/");
          assert (at [ "actions" ] j = `List [ `String "test" ]) );
      ( "stopped",
        script ~image:(image ~root:temp)
          ~container:(container ~root:temp "exited")
          (),
        fun j ->
          assert (at [ "container"; "state" ] j = `String "stopped");
          assert (at [ "container"; "podman_state" ] j = `String "exited") );
      ( "missing",
        script (),
        fun j ->
          assert (at [ "image"; "exists" ] j = `Bool false);
          assert (at [ "image"; "id" ] j = `Null);
          assert (at [ "image"; "built_at" ] j = `Null);
          assert (at [ "image"; "stale" ] j = `Null);
          assert (at [ "container"; "exists" ] j = `Bool false);
          assert (at [ "container"; "state" ] j = `Null);
          assert (at [ "container"; "compatible" ] j = `Null) );
      ( "foreign",
        script ~image:(image ~root:temp)
          ~container:(container ~root:temp ~project:"other" "running")
          (),
        fun j ->
          assert (at [ "container"; "owned" ] j = `Bool false);
          assert (at [ "container"; "compatible" ] j = `Null) );
      ( "incompatible",
        script ~image:(image ~root:temp)
          ~container:(container ~root:temp ~init:false "exited")
          (),
        fun j ->
          assert (at [ "container"; "compatible" ] j = `Bool false);
          assert (
            at [ "container"; "incompatibilities" ] j
            = `List [ `String "Container init is disabled" ]) );
    ]

(* Human output, the option on either side of the command, and
   --project-dir from an unrelated directory. *)
let human_output () =
  fresh ();
  scenario ~image:(image ~root:temp)
    ~container:(container ~root:temp ~init:false "exited")
    ();
  List.iter
    (fun term ->
      let out, err = run ?term [ "info" ] 0 in
      Alcotest.(check string) "err" "" err;
      List.iter
        (fun fragment ->
          if not (contains out fragment) then failwith (fragment ^ "\n" ^ out))
        [
          "Project\n  Name:        example\n";
          "  Root:        " ^ temp ^ "\n";
          "  Created:     2020-01-01 10:00 UTC (";
          " days ago)\n";
          "  Built:       2020-01-03 10:00 UTC (";
          " days ago), stale; run deco refresh\n";
          "  State:       stopped (exited)\n";
          "  Compatible:  no\n    - Container init is disabled\n";
          "\nVolumes\n  none\n\nNetwork\n";
          "\nResources\n  CPUs:        -\n";
          "Actions\n  test\n";
        ];
      assert (not (contains out "Ignored planned settings"));
      let expected = run ?term [ "info"; "--format"; "json" ] 0 in
      List.iter
        (fun args ->
          Alcotest.(check (pair string string))
            "same output elsewhere" expected
            (run ~cwd:(temp ^ "/other") ?term args 0))
        [
          [ "--format"; "json"; "info"; "--project-dir"; temp ];
          [ "--format=json"; "--project-dir"; temp; "info" ];
          [ "info"; "--project-dir=" ^ temp; "--format=json" ];
        ])
    terms

(* Podman unavailable: the full report, the reason, and exit 3. *)
let podman_unavailable () =
  fresh ();
  List.iter
    (fun term ->
      let out, err =
        run ~path:"/nonexistent" ?term [ "info"; "--format"; "json" ] 3
      in
      let j = json out in
      assert (contains err "Podman was not found on PATH");
      assert (at [ "podman"; "available" ] j = `Bool false);
      assert (at [ "podman"; "version" ] j = `Null);
      assert (at [ "project"; "name" ] j = `String "example");
      assert (at [ "image"; "exists" ] j = `Null);
      assert (at [ "container"; "exists" ] j = `Null);
      let out, _ = run ~path:"/nonexistent" ?term [ "info" ] 3 in
      assert (contains out "  Available:   no\n"))
    terms

(* Trust is reported without being required. *)
let trust_reported () =
  fresh ();
  scenario ~image:(image ~root:temp)
    ~container:(container ~root:temp "running")
    ();
  let trust () = at [ "trust" ] (report [ "info"; "--format"; "json" ]) in
  let t = trust () in
  assert (at [ "state" ] t = `String "untrusted");
  assert (
    String.starts_with ~prefix:"blake2b-256:" (to_string (at [ "digest" ] t)));
  assert (at [ "trusted_at" ] t = `Null);
  assert (at [ "changed" ] t = `List []);
  ignore (run [ "trust"; "--yes" ] 0);
  let t = trust () in
  assert (at [ "state" ] t = `String "trusted");
  assert (at [ "trusted_at" ] t <> `Null);
  assert (at [ "changed" ] t = `List []);
  write containerfile "FROM alpine\n";
  let t = trust () in
  assert (at [ "state" ] t = `String "changed");
  assert (at [ "trusted_at" ] t <> `Null);
  assert (
    at [ "changed" ] t
    = `List
        [
          `Assoc
            [
              ("path", `String "build/Containerfile");
              ("change", `String "modified");
            ];
        ]);
  List.iter
    (fun term ->
      let out, err = run ?term [ "info" ] 0 in
      Alcotest.(check string) "err" "" err;
      let section =
        "  Config:      " ^ config
        ^ "\n\nTrust\n  State:       changed\n  Digest:      blake2b-256:"
      in
      if not (contains out section) then failwith out;
      assert (contains out "    - modified build/Containerfile\n\nPodman\n"))
    terms

(* An unusable record is reported once on stderr; info still succeeds. *)
let unusable_record () =
  fresh ();
  running ();
  ignore (run [ "trust"; "--yes" ] 0);
  let records = temp ^ "/state/deco/trust" in
  Array.iter
    (fun name -> write (Filename.concat records name) "corrupt")
    (Sys.readdir records);
  let out, err = run [ "info"; "--format"; "json" ] 0 in
  assert (at [ "trust"; "state" ] (json out) = `String "untrusted");
  assert (String.starts_with ~prefix:"deco: Ignoring trust record " err)

(* A digest failure still prints the report, with trust unknown, and
   exits 2. *)
let digest_failure () =
  fresh ();
  running ();
  let pipe = temp ^ "/.deco/pipe" in
  Unix.mkfifo pipe 0o600;
  List.iter
    (fun term ->
      let out, err = run ?term [ "info"; "--format"; "json" ] 2 in
      assert (at [ "trust" ] (json out) = `Null);
      assert (at [ "container"; "state" ] (json out) = `String "running");
      assert (contains err "unsupported file type");
      let out, _ = run ?term [ "info" ] 2 in
      assert (contains out "Trust\n  State:       -\n"))
    terms;
  Unix.unlink pipe;
  write containerfile "FROM scratch\n"

(* Any other Podman failure: no report, exit 1. *)
let other_failure () =
  fresh ();
  scenario ~image:(image ~root:temp) ~inspect_fails:true ();
  let out, err = run [ "info" ] 1 in
  Alcotest.(check string) "out" "" out;
  assert (contains err "boom")

(* Invalid configuration: no report, exit 2, no Podman. *)
let invalid_configuration () =
  fresh ();
  write config "[project]\nname='example'\nbogus=1\n";
  let out, err = run [ "info"; "--format"; "json" ] 2 in
  Alcotest.(check string) "out" "" out;
  assert (contains err config);
  Alcotest.(check string) "no Podman calls" "" (calls ())

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    ~argv:(Test_support.alcotest_argv 1)
    "info_cli"
    [
      ( "info",
        [
          case "usage errors" usage_errors;
          case "every scenario" scenarios;
          case "human output" human_output;
          case "Podman unavailable" podman_unavailable;
          case "other Podman failure" other_failure;
          case "invalid configuration" invalid_configuration;
        ] );
      ( "trust",
        [
          case "reported, not required" trust_reported;
          case "unusable record" unusable_record;
          case "digest failure" digest_failure;
        ] );
    ]
