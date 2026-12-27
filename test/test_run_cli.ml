(* CLI tests for deco run against a fake Podman. *)

open Test_support

(* The image is years old, so every empty stderr below also shows that [run]
   does not warn about it. ROOT is replaced with the JSON-quoted project root. Hooks ([exec --]) are
   logged; the action ([exec --interactive]) runs on the host. *)
let script =
  {|#!/bin/sh
shift
case "$1 $2" in
  'version ') exit 0;;
  'info --format') printf '{}';;
  'image exists') exit 0;;
  'container exists') [ -z "$DECO_TEST_MISSING" ];;
  'container ls') printf '%s' '[{"Id":"cid","Names":["example-dev-container"],"State":"running","Image":"localhost/i:latest","ImageID":"iid","Labels":{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":ROOT}}]';;
  'image inspect') printf '%s' '[{"Id":"iid","Labels":{"dev.deco.built-at":"2020-01-01T00:00:00Z","dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":ROOT},"Config":{"WorkingDir":"/"}}]';;
  'container inspect') [ -z "$DECO_TEST_MISSING" ] || exit 125; state=running; if [ -n "$DECO_TEST_STOPPED" ] && [ ! -f "$DECO_TEST_LOG.started" ]; then state=exited; fi; printf '%s' '[{"Id":"cid","Image":"iid","State":{"Status":"'"$state"'"},"Config":{"Labels":{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":ROOT},"WorkingDir":"/"},"HostConfig":{"UsernsMode":"","Init":true},"Mounts":[]}]';;
  'start --') [ "$3" = cid ] || exit 93; : > "$DECO_TEST_LOG.started";;
  'exec --') printf '%s\n' "$*" >> "$DECO_TEST_LOG"; printf 'hook-output\n'; exit 0;;
  'exec --interactive') shift; shift; [ "$1" = -- ] || exit 90; shift; [ "$1" = cid ] || exit 91; shift; exec "$@";;
  *) exit 92;;
esac
|}

let binary = Unix.realpath Sys.argv.(1)

(* A temporary directory for the whole run, removed at exit. *)
let temp = temp_dir "deco-run-cli"
let root = temp ^ "/project"
let config = root ^ "/.deco/config.toml"
let log = temp ^ "/calls"
let fake = temp ^ "/fake/podman"

(* Run deco with ARGS in CWD against the fake Podman, after clearing its log;
   check the exit status and that no ESC byte is written, and return standard
   output and standard error. *)
let run ?(cwd = root) ?(path = temp ^ "/fake:/usr/bin:/bin") ?term ?(env = [])
    args expected =
  (try Unix.unlink log with Unix.Unix_error _ -> ());
  (try Unix.unlink (log ^ ".started") with Unix.Unix_error _ -> ());
  let { status; stdout; stderr } =
    Test_support.run ~cwd ~unset:[ "TERM"; "DECO_TEST_*" ]
      ~env:
        ([
           ("PATH", path);
           ("XDG_STATE_HOME", temp ^ "/state");
           ("DECO_TEST_LOG", log);
         ]
        @ Option.to_list (Option.map (fun term -> ("TERM", term)) term)
        @ env)
      binary args
  in
  if status <> Unix.WEXITED expected then
    failwith
      (Printf.sprintf "%s: expected exit %d\nstdout: %s\nstderr: %s"
         (String.concat " " args) expected stdout stderr);
  assert (not (String.contains stdout '\027'));
  assert (not (String.contains stderr '\027'));
  (stdout, stderr)

let hook_calls () =
  if Sys.file_exists log then
    List.length
      (List.filter
         (fun line -> String.starts_with ~prefix:"exec -- cid" line)
         (String.split_on_char '\n' (read log)))
  else 0

(* The project directories, a work directory outside it, and the fake Podman
   with ROOT replaced by the project root. *)
let () =
  List.iter
    (fun p -> Unix.mkdir p 0o700)
    [
      temp ^ "/fake";
      temp ^ "/work";
      root;
      root ^ "/.deco";
      root ^ "/.deco/build";
    ];
  write (root ^ "/.deco/build/Containerfile") "FROM scratch\n";
  write fake
    (Str.global_substitute (Str.regexp_string "ROOT")
       (fun _ -> Yojson.Basic.to_string (`String root))
       script);
  Unix.chmod fake 0o700

(* The configuration: a post_start hook, and actions that pass output
   through, fail, and print an escape sequence. *)
let actions =
  "[project]\n\
   name='example'\n\
   [hooks]\n\
   post_start='echo ready'\n\
   [actions]\n\
   ok = 'printf output; printf error >&2'\n\
   fail = 'exit 3'\n\
   hostile = \"printf '\\u001b[31m'\"\n"

(* The configuration, with no approval. *)
let fresh () =
  write config actions;
  if Sys.file_exists (temp ^ "/state") then cleanup (temp ^ "/state")

(* The configuration, approved. *)
let trusted () =
  fresh ();
  ignore (run [ "trust"; "--yes" ] 0)

(* Trust is required; a dry run only notes it. *)
let requires_trust () =
  each_term (fun term ->
      fresh ();
      let out, err = run ?term [ "run"; "ok" ] 5 in
      assert (out = "" && contains err " is not trusted\n");
      assert (not (Sys.file_exists log));
      let out, err = run ~path:"/nonexistent" ?term [ "run"; "-d"; "ok" ] 0 in
      assert (contains out "Run preview");
      Alcotest.(check string)
        "note"
        "Note: configuration is not trusted; 'deco run' would fail with exit \
         code 5.\n"
        err)

(* The dry run needs no Podman, lists the post_start hook and escapes
   the command. *)
let dry_run () =
  each_term (fun term ->
      trusted ();
      let out, err =
        run ~path:"/nonexistent" ?term [ "run"; "--dry-run"; "hostile" ] 0
      in
      Alcotest.(check string) "err" "" err;
      assert (
        contains out
          "4. If the container was started, run the post_start hook:\n");
      assert (contains out "5. Run action hostile:\n");
      assert (contains out "\\x1b[31m"))

(* Output streams and the exit status pass through. *)
let passthrough () =
  each_term (fun term ->
      trusted ();
      let out, err = run ?term [ "run"; "ok" ] 0 in
      Alcotest.(check string) "out" "output" out;
      Alcotest.(check string) "err" "error" err;
      Alcotest.(check int) "no hooks" 0 (hook_calls ());
      ignore (run ?term [ "run"; "fail" ] 3))

(* A stopped container is started and post_start runs first. *)
let stopped_container () =
  each_term (fun term ->
      trusted ();
      let out, err =
        run ?term ~env:[ ("DECO_TEST_STOPPED", "1") ] [ "run"; "ok" ] 0
      in
      Alcotest.(check string) "out" "output" out;
      Alcotest.(check string) "err" "hook-output\nerror" err;
      Alcotest.(check int) "post_start ran" 1 (hook_calls ()))

(* A missing container is a state conflict. *)
let missing_container () =
  each_term (fun term ->
      trusted ();
      let out, err =
        run ?term ~env:[ ("DECO_TEST_MISSING", "1") ] [ "run"; "ok" ] 4
      in
      Alcotest.(check string) "out" "" out;
      assert (contains err "Container is missing"))

(* Unknown actions are usage errors that point at deco actions, in
   both modes; names are case-sensitive. *)
let unknown_actions () =
  each_term (fun term ->
      trusted ();
      List.iter
        (fun args ->
          let out, err = run ?term args 2 in
          Alcotest.(check string) "out" "" out;
          assert (
            contains err
              "deco: Unknown action \"OK\"; run 'deco actions' to list the \
               configured actions.\n"))
        [ [ "run"; "OK" ]; [ "run"; "-d"; "OK" ] ];
      let _, err = run ?term [ "run"; "\027[31m" ] 2 in
      assert (contains err "\\x1b[31m"))

(* A missing ACTION and extra arguments are usage errors. *)
let usage_errors () =
  each_term (fun term ->
      trusted ();
      ignore (run ?term [ "run" ] 2);
      ignore (run ?term [ "run"; "ok"; "extra" ] 2))

(* -p NAME selects the project from anywhere, before or after the
   command. *)
let by_name () =
  each_term (fun term ->
      trusted ();
      List.iter
        (fun args ->
          let out, _ = run ~cwd:(temp ^ "/work") ?term args 0 in
          Alcotest.(check string) "out" "output" out)
        [ [ "run"; "ok"; "-p"; "example" ]; [ "-p"; "example"; "run"; "ok" ] ])

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    ~argv:(Test_support.alcotest_argv 1)
    "run_cli"
    [
      ( "run",
        [
          case "trust required" requires_trust;
          case "dry run" dry_run;
          case "output and status pass through" passthrough;
          case "stopped container" stopped_container;
          case "missing container" missing_container;
          case "unknown actions" unknown_actions;
          case "usage errors" usage_errors;
          case "project by name" by_name;
        ] );
    ]
