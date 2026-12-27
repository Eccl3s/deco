open Test_support

let binary = Unix.realpath Sys.argv.(1)

(* A temporary directory for the whole run, removed at exit. *)
let temp = temp_dir "deco-stop-cli"
let config = temp ^ "/.deco/config.toml"
let containerfile = temp ^ "/.deco/build/Containerfile"
let log = temp ^ "/calls"
let fake = temp ^ "/fake/podman"

(* Run deco with ARGS in the child directory against the fake Podman; check
   the exit status, and return standard output and standard error. *)
let run ?(path = temp ^ "/fake") args expected =
  let { status; stdout; stderr } =
    Test_support.run ~cwd:(temp ^ "/child")
      ~env:
        [
          ("PATH", path);
          ("XDG_STATE_HOME", temp ^ "/state");
          ("DECO_TEST_LOG", log);
        ]
      binary args
  in
  if status <> Unix.WEXITED expected then failwith stderr;
  (stdout, stderr)

(* A fake Podman that logs each call and fails it. *)
let failing () =
  write fake "#!/bin/sh\nprintf called >> \"$DECO_TEST_LOG\"\nexit 125\n"

(* A project and a child directory to run deco in, with the failing fake
   Podman. *)
let () =
  let mkdir p = Unix.mkdir (temp ^ p) 0o700 in
  mkdir "/.deco";
  mkdir "/.deco/build";
  mkdir "/fake";
  mkdir "/child";
  failing ();
  Unix.chmod fake 0o700

(* The project with configuration TEXT, the failing fake Podman, and no
   approval or Podman calls. *)
let untrusted ?(text = "[project]\nname='example'\n") () =
  write config text;
  write containerfile "FROM scratch\n";
  failing ();
  if Sys.file_exists (temp ^ "/state") then cleanup (temp ^ "/state");
  try Unix.unlink log with Unix.Unix_error _ -> ()

(* As [untrusted], with the configuration approved. *)
let trusted ?text () =
  untrusted ?text ();
  ignore (run [ "trust"; "--yes" ] 0)

(* The configuration with a pre_stop hook. *)
let hooked = "[project]\nname='example'\n[hooks]\npre_stop='echo bye'\n"

(* Trust is required before Podman is used; a dry run only notes it. *)
let requires_trust () =
  untrusted ();
  let out, err = run [ "stop" ] 5 in
  Alcotest.(check string) "out" "" out;
  assert (contains err "deco: configuration for ");
  assert (
    contains err " is not trusted\nRun 'deco trust' to review and approve it.\n");
  assert (
    contains err
      "Or run 'deco stop --no-hooks' to stop without running hooks.\n");
  assert (not (Sys.file_exists log));
  let _, err = run [ "stop"; "-d" ] 0 in
  Alcotest.(check string)
    "note"
    "Note: configuration is not trusted; 'deco stop' would fail with exit code \
     5.\n"
    err;
  assert (not (Sys.file_exists log))

(* --no-hooks waives trust with a warning and reaches Podman, which the
   fake reports as unusable. *)
let no_hooks_untrusted () =
  untrusted ();
  let warning =
    "deco: proceeding without hooks for configuration that is not trusted \
     (untrusted): "
  in
  let out, err = run [ "stop"; "--no-hooks" ] 3 in
  Alcotest.(check string) "out" "" out;
  assert (String.starts_with ~prefix:warning err);
  assert (contains err "; pre_stop is skipped.\n");
  assert (Sys.file_exists log);
  Unix.unlink log;
  let _, err = run [ "stop"; "--no-hooks"; "-d" ] 0 in
  assert (
    String.starts_with ~prefix:warning err && not (contains err "would fail"));
  assert (not (Sys.file_exists log));
  ignore (run [ "start"; "--no-hooks" ] 2)

(* Trusted: --no-hooks changes nothing visible. *)
let no_hooks_trusted () =
  trusted ();
  let _, err = run [ "stop"; "--no-hooks"; "-d" ] 0 in
  Alcotest.(check string) "err" "" err

(* Usage errors never reach Podman. *)
let usage_errors () =
  trusted ();
  ignore (run [ "stop"; "--help" ] 0);
  ignore (run [ "stop"; "unexpected" ] 2);
  ignore (run [ "stop"; "--force" ] 2);
  ignore (run [ "stop"; "--project-dir"; "/nonexistent/deco" ] 2);
  assert (not (Sys.file_exists log))

(* Dry runs need no Podman. *)
let dry_runs () =
  trusted ();
  List.iter
    (fun args ->
      let out, err = run ~path:"/nonexistent" args 0 in
      assert (contains out "Stop preview");
      Alcotest.(check string) "err" "" err)
    [
      [ "stop"; "-d" ];
      [ "stop"; "--project-dir"; temp; "--dry-run" ];
      [ "--project-dir"; temp; "stop"; "-d" ];
    ];
  assert (not (Sys.file_exists log))

(* A Podman that fails is unavailable. *)
let podman_unavailable () =
  trusted ();
  ignore (run [ "stop" ] 3)

(* Scenarios against the fake Podman. *)
let scenarios () =
  trusted ();
  List.iter
    (fun (mode, expected, output) ->
      Printf.printf "Scenario: %s\n%!" mode;
      let labels =
        Printf.sprintf
          {|"dev.deco.managed":"true","dev.deco.project":"%s","dev.deco.project-root":%s|}
          (if mode = "owner" then "foreign" else "example")
          (Yojson.Basic.to_string
             (`String
                (match mode with
                | "moved" | "moved-noop" -> temp ^ "/old\027[31m"
                | "moved-present" -> temp ^ "/fake"
                | _ -> temp)))
      in
      let fixture state =
        Printf.sprintf
          {|[{"Id":"cid","Image":"unrelated","State":{"Status":"%s"},"Config":{"Labels":{%s}},"HostConfig":{"UsernsMode":""},"Mounts":[]}]|}
          state labels
      in
      let stopped = temp ^ "/stopped" in
      (try Unix.unlink stopped with Unix.Unix_error _ -> ());
      write fake
        ("#!/bin/sh\n\
          shift\n\
          case \"$1 $2\" in\n\
          'version ') exit 0;;\n\
          'container exists') exit 1;;\n\
          'container inspect') "
        ^ (if mode = "missing" then "exit 125"
           else
             "if test -f '" ^ stopped ^ "'; then printf '%s' '"
             ^ (if mode = "verify" then "bad" else fixture "exited")
             ^ "'; else printf '%s' '"
             ^ fixture
                 (if mode = "noop" || mode = "moved-noop" then "exited"
                  else if mode = "paused" then "paused"
                  else "running")
             ^ "'; fi")
        ^ ";;\n'stop --') test \"$3\" = cid || exit 99; "
        ^ (if mode = "failure" then "exit 125" else "touch '" ^ stopped ^ "'")
        ^ ";;\n*) exit 99;;\nesac\n");
      let out, err =
        run ~path:(temp ^ "/fake:/usr/bin:/bin") [ "stop" ] expected
      in
      if expected = 0 then assert (out = output && err = "")
      else if mode = "moved-present" then (
        Alcotest.(check string) "out" "" out;
        assert (
          contains err
            ("  " ^ temp
           ^ "/fake still exists or cannot be checked, so Deco does not change \
              what was left there.\n"));
        assert (not (contains err "remove --force")))
      else (
        assert (out = "" && err <> "");
        assert (contains err "Stop command completed" = (mode = "verify"))))
    [
      ("running", 0, "Stopped example-dev-container\n");
      (* Left at an old root that is gone; its ESC byte arrives escaped. *)
      ( "moved",
        0,
        "Stopped example-dev-container, left by this project at " ^ temp
        ^ "/old\\x1b[31m, which no longer exists; no hooks were run.\n" );
      ( "moved-noop",
        0,
        "Already stopped: example-dev-container, left by this project at "
        ^ temp ^ "/old\\x1b[31m, which no longer exists.\n" );
      ("moved-present", 4, "");
      ("noop", 0, "Already stopped: example-dev-container\n");
      ("owner", 4, "");
      ("missing", 4, "");
      ("paused", 4, "");
      ("failure", 1, "");
      ("verify", 1, "");
    ]

(* pre_stop runs before the stop and its output streams; a failure keeps
   the container running and returns the hook's status; --no-hooks
   skips it. *)
let pre_stop () =
  trusted ~text:hooked ();
  let out, err = run ~path:"/nonexistent" [ "stop"; "-d" ] 0 in
  Alcotest.(check string) "err" "" err;
  assert (contains out "run the pre_stop hook:\n");
  let out, _ = run ~path:"/nonexistent" [ "stop"; "-d"; "--no-hooks" ] 0 in
  assert (not (contains out "pre_stop"));
  assert (not (Sys.file_exists log));
  let labels =
    Printf.sprintf
      {|"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":%s|}
      (Yojson.Basic.to_string (`String temp))
  in
  let fixture state =
    Printf.sprintf
      {|[{"Id":"cid","Image":"unrelated","State":{"Status":"%s"},"Config":{"Labels":{%s}},"HostConfig":{"UsernsMode":""},"Mounts":[]}]|}
      state labels
  in
  let stopped = temp ^ "/stopped" and removed = temp ^ "/removed" in
  List.iter
    (fun (args, hook_status, expected) ->
      (try Unix.unlink stopped with Unix.Unix_error _ -> ());
      (try Unix.unlink removed with Unix.Unix_error _ -> ());
      (try Unix.unlink log with Unix.Unix_error _ -> ());
      write fake
        ("#!/bin/sh\n\
          shift\n\
          case \"$1 $2\" in\n\
          'version ') exit 0;;\n\
          'container exists'|'image exists') exit 1;;\n\
          'image inspect') exit 125;;\n\
          'container inspect') if test -f '" ^ removed
       ^ "'; then exit 125; elif test -f '" ^ stopped ^ "'; then printf '%s' '"
       ^ fixture "exited" ^ "'; else printf '%s' '" ^ fixture "running"
       ^ "'; fi;;\n\
          'exec --') printf 'hook %s\\n' \"$*\" >> \"$DECO_TEST_LOG\"; printf \
          'hook-output\\n'; exit " ^ string_of_int hook_status
       ^ ";;\n'stop --') printf 'stop\\n' >> \"$DECO_TEST_LOG\"; touch '"
       ^ stopped ^ "';;\n*) exit 99;;\nesac\n");
      let out, err =
        run ~path:(temp ^ "/fake:/usr/bin:/bin") ("stop" :: args) expected
      in
      let calls = if Sys.file_exists log then read log else "" in
      match (args, expected) with
      | [], 0 ->
          Alcotest.(check string) "err" "hook-output\n" err;
          Alcotest.(check string) "out" "Stopped example-dev-container\n" out;
          assert (
            String.starts_with ~prefix:"hook exec -- cid sh -c echo bye\nstop\n"
              calls)
      | [ "--no-hooks" ], 0 ->
          Alcotest.(check string) "err" "" err;
          assert (contains out "Stopped example-dev-container\n");
          assert (not (contains calls "hook"))
      | _ ->
          Alcotest.(check string) "out" "" out;
          Alcotest.(check string)
            "err"
            "hook-output\n\
             deco: pre_stop hook failed with exit status 6; the container was \
             not stopped\n"
            err;
          Alcotest.(check string)
            "calls" "hook exec -- cid sh -c echo bye\n" calls)
    [ ([], 0, 0); ([ "--no-hooks" ], 0, 0); ([], 6, 6) ]

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    ~argv:(Test_support.alcotest_argv 1)
    "stop_cli"
    [
      ( "trust",
        [
          case "trust required" requires_trust;
          case "--no-hooks, untrusted" no_hooks_untrusted;
          case "--no-hooks, trusted" no_hooks_trusted;
        ] );
      ( "stop",
        [
          case "usage errors" usage_errors;
          case "dry runs" dry_runs;
          case "Podman unavailable" podman_unavailable;
          case "Podman scenarios" scenarios;
        ] );
      ("hooks", [ case "pre_stop" pre_stop ]);
    ]
