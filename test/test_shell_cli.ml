open Test_support

let binary = Unix.realpath Sys.argv.(1)

(* A temporary directory for the whole run, removed at exit. *)
let temp = temp_dir "deco-shell-cli"
let config = temp ^ "/.deco/config.toml"
let log = temp ^ "/calls"
let fake = temp ^ "/fake/podman"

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

(* A project, a child directory to run deco in, and the fake Podman. *)
let () =
  let mkdir p = Unix.mkdir (temp ^ p) 0o700 in
  mkdir "/.deco";
  mkdir "/.deco/build";
  mkdir "/fake";
  mkdir "/child";
  write config "[project]\nname='example'\n";
  write (temp ^ "/.deco/build/Containerfile") "FROM scratch\n";
  write fake "#!/bin/sh\nprintf called >> \"$DECO_TEST_LOG\"\nexit 125\n";
  Unix.chmod fake 0o700

(* Restore the default configuration, with no approval and no Podman calls
   recorded. *)
let untrusted () =
  write config "[project]\nname='example'\n";
  if Sys.file_exists (temp ^ "/state") then cleanup (temp ^ "/state");
  if Sys.file_exists log then Sys.remove log

(* The default configuration, approved. *)
let trusted () =
  untrusted ();
  ignore (run [ "trust"; "--yes" ] 0)

(* Trust is required before Podman is used; a dry run only notes it. *)
let requires_trust () =
  untrusted ();
  let _, err = run [ "shell"; "-d" ] 0 in
  Alcotest.(check string)
    "note"
    "Note: configuration is not trusted; 'deco shell' would fail with exit \
     code 5.\n"
    err;
  assert (not (Sys.file_exists log))

(* With trust, usage errors never reach Podman, and every spelling of a dry
  run previews the shell without it. *)
let usage_and_preview () =
  trusted ();
  ignore (run [ "shell"; "--help" ] 0);
  ignore (run [ "shell"; "unexpected" ] 2);
  ignore (run [ "shell"; "--project-dir"; "/nonexistent/deco" ] 2);
  assert (not (Sys.file_exists log));
  List.iter
    (fun args ->
      let out, err = run ~path:"/nonexistent" args 0 in
      assert (contains out "Shell preview");
      assert (contains out "--tty");
      Alcotest.(check string) "err" "" err)
    [
      [ "shell"; "-d" ];
      [ "shell"; "--dry-run"; "--project-dir"; temp ];
      [ "--project-dir"; temp; "shell"; "-d" ];
    ];
  assert (not (Sys.file_exists log))

(* Dry runs list the hooks in order without invoking Podman. *)
let dry_run_hooks () =
  untrusted ();
  write config
    "[project]\n\
     name='example'\n\
     [hooks]\n\
     post_start='echo a'\n\
     pre_enter='echo b'\n";
  ignore (run [ "trust"; "--yes" ] 0);
  let out, err = run ~path:"/nonexistent" [ "shell"; "-d" ] 0 in
  Alcotest.(check string) "err" "" err;
  assert (
    contains out "4. If the container was started, run the post_start hook:\n");
  assert (
    contains out "5. Immediately before entering, run the pre_enter hook:\n");
  assert (contains out "6. Enter the configured interactive shell:\n");
  assert (not (Sys.file_exists log))

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    ~argv:(Test_support.alcotest_argv 1)
    "shell_cli"
    [
      ( "shell",
        [
          case "trust required" requires_trust;
          case "usage and preview" usage_and_preview;
          case "hooks in a dry run" dry_run_hooks;
        ] );
    ]
