(* CLI tests for deco validate's resource limit check against a fake Podman
   that answers only podman info; any other command fails the run. *)

open Test_support

(* Only shell builtins are used, since PATH may hold just the fake. *)
let script ?(status = 0) info =
  String.concat "\n"
    [
      "#!/bin/sh";
      "shift";
      "printf '%s\\n' \"$*\" >> \"$DECO_TEST_LOG\"";
      "case \"$*\" in";
      "'info --format json') printf '%s' '" ^ info ^ "'; exit "
      ^ string_of_int status ^ " ;;";
      "*) exit 99 ;;";
      "esac";
      "";
    ]

let host controllers =
  Printf.sprintf
    {|{"host":{"cgroupVersion":"v2","cgroupControllers":[%s],"cpus":4,"security":{"rootless":true}}}|}
    (String.concat "," (List.map (Printf.sprintf "%S") controllers))

let binary = Unix.realpath Sys.argv.(1)

(* A temporary directory for the whole run, removed at exit. *)
let temp = temp_dir "deco-validate-cli"
let config = temp ^ "/.deco/config.toml"
let log = temp ^ "/calls"
let fake = temp ^ "/fake/podman"

let run ?(path = temp ^ "/fake") ?term expected =
  (try Unix.unlink log with Unix.Unix_error _ -> ());
  let { status; stdout; stderr } =
    Test_support.run ~unset:[ "TERM"; "DECO_TEST_*" ]
      ~env:
        ([
           ("PATH", path);
           ("XDG_STATE_HOME", temp ^ "/state");
           ("DECO_TEST_LOG", log);
         ]
        @ Option.to_list (Option.map (fun term -> ("TERM", term)) term))
      binary
      [ "validate"; "--project-dir"; temp ]
  in
  if status <> Unix.WEXITED expected then
    failwith
      (Printf.sprintf "expected exit %d\nstdout: %s\nstderr: %s" expected stdout
         stderr);
  assert (not (String.contains stdout '\027'));
  assert (not (String.contains stderr '\027'));
  (stdout, stderr)

let calls () = if Sys.file_exists log then read log else ""
let valid = "Configuration valid: " ^ config ^ "\n"

(* A project with a Containerfile, and a fake Podman whose podman info fails
   with status 99 until a case writes its own. *)
let () =
  let mkdir p = Unix.mkdir (temp ^ p) 0o700 in
  mkdir "/.deco";
  mkdir "/.deco/build";
  mkdir "/fake";
  write (temp ^ "/.deco/build/Containerfile") "FROM scratch\n";
  write fake (script ~status:99 "");
  Unix.chmod fake 0o700

(* A configuration with every resource limit. *)
let limits =
  "[project]\n\
   name='example'\n\
   [container.resources]\n\
   cpus=2\n\
   memory='512m'\n\
   pids=64\n"

(* Without limits, Podman is never asked. *)
let no_limits () =
  each_term (fun term ->
      write config "[project]\nname='example'\n";
      write fake (script ~status:99 "");
      Unix.chmod fake 0o700;
      Alcotest.(check (pair string string)) "output" (valid, "") (run ?term 0);
      Alcotest.(check string) "no Podman calls" "" (calls ()))

(* Every limit can be applied. *)
let every_limit () =
  each_term (fun term ->
      write config limits;
      write fake (script (host [ "cpu"; "memory"; "pids" ]));
      Alcotest.(check (pair string string)) "output" (valid, "") (run ?term 0);
      Alcotest.(check string)
        "only podman info" "info --format json\n" (calls ()))

(* This host's shape: rootless cgroups v2 without cpu. *)
let missing_controllers () =
  each_term (fun term ->
      write config limits;
      write fake (script (host [ "memory" ]));
      let out, err = run ?term 2 in
      Alcotest.(check string) "out" "" out;
      Alcotest.(check string)
        "error"
        ("Invalid configuration: " ^ config
       ^ "\n\n\
         \  container.resources.cpus requires the cpu cgroup controller, which \
          Podman cannot use on this host\n\
         \  container.resources.pids requires the pids cgroup controller, \
          which Podman cannot use on this host\n")
        err)

(* cpus above the online CPU count. *)
let too_many_cpus () =
  each_term (fun term ->
      write fake (script (host [ "cpu"; "memory"; "pids" ]));
      write config
        "[project]\nname='example'\n[container.resources]\ncpus=4.5\n";
      let _, err = run ?term 2 in
      assert (
        contains err
          "  container.resources.cpus is 4.5, more than the host's 4 online CPUs\n"))

(* Podman unavailable: valid, with the skipped check noted. *)
let podman_unavailable () =
  each_term (fun term ->
      write config
        "[project]\nname='example'\n[container.resources]\ncpus=4.5\n";
      List.iter
        (fun run ->
          let out, err = run () in
          Alcotest.(check string) "out" valid out;
          assert (
            String.starts_with
              ~prefix:"deco: Resource limits were not checked against Podman: "
              err))
        [
          (fun () -> run ~path:"/nonexistent" ?term 0);
          (fun () ->
            write fake (script ~status:125 "");
            run ?term 0);
        ];
      let out, err = run ~path:"/nonexistent" ?term 0 in
      Alcotest.(check string) "out" valid out;
      assert (contains err "Podman was not found on PATH"))

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    ~argv:(Test_support.alcotest_argv 1)
    "validate_cli"
    [
      ( "validate",
        [
          case "no limits" no_limits;
          case "every limit applies" every_limit;
          case "missing controllers" missing_controllers;
          case "more CPUs than online" too_many_cpus;
          case "Podman unavailable" podman_unavailable;
        ] );
    ]
