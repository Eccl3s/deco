let write p s = Out_channel.with_open_bin p (fun c -> output_string c s)

let rec cleanup p =
  if (Unix.lstat p).st_kind = Unix.S_DIR then (
    Array.iter (fun n -> cleanup (Filename.concat p n)) (Sys.readdir p);
    Unix.rmdir p)
  else Unix.unlink p

let binary = Unix.realpath Sys.argv.(1)

(* A temporary directory for the whole run, removed at exit. *)
let temp =
  let temp = Filename.temp_file "deco-assemble-cli" "" in
  Unix.unlink temp;
  Unix.mkdir temp 0o700;
  at_exit (fun () -> cleanup temp);
  temp

let config = temp ^ "/.deco/config.toml"
let log = temp ^ "/calls"
let fake = temp ^ "/fake/podman"

let run ?(path = temp ^ "/fake") ?(env = []) args expected =
  let out = temp ^ "/out" and err = temp ^ "/err" in
  let fd p =
    Unix.openfile p [ Unix.O_CREAT; Unix.O_TRUNC; Unix.O_WRONLY ] 0o600
  in
  let o = fd out and e = fd err in
  let pid = Unix.fork () in
  (if pid = 0 then
     try
       Unix.chdir (temp ^ "/child");
       Unix.putenv "PATH" path;
       Unix.putenv "XDG_STATE_HOME" (temp ^ "/state");
       Unix.putenv "DECO_TEST_LOG" log;
       List.iter (fun (key, value) -> Unix.putenv key value) env;
       Unix.dup2 o Unix.stdout;
       Unix.dup2 e Unix.stderr;
       Unix.close o;
       Unix.close e;
       Unix.execv binary (Array.of_list (binary :: args))
     with _ -> Unix._exit 127);
  Unix.close o;
  Unix.close e;
  let _, status = Unix.waitpid [] pid in
  if status <> Unix.WEXITED expected then
    failwith (In_channel.with_open_bin err In_channel.input_all);
  ( In_channel.with_open_bin out In_channel.input_all,
    In_channel.with_open_bin err In_channel.input_all )

let contains s fragment =
  let rec loop i =
    i + String.length fragment <= String.length s
    && (String.sub s i (String.length fragment) = fragment || loop (i + 1))
  in
  loop 0

(* A project, a child directory to run deco in, and the fake Podman. *)
let () =
  let mkdir p = Unix.mkdir (temp ^ p) 0o700 in
  mkdir "/.deco";
  mkdir "/.deco/build";
  mkdir "/fake";
  mkdir "/child";
  write config "[project]\nname='example'\n";
  write (temp ^ "/.deco/build/Containerfile") "FROM scratch\n";
  write fake
    {|#!/bin/sh
shift
case "$1 $2" in
  'version ') exit 0;;
  'info --format') printf '{}';;
  'image exists'|'container exists') exit 0;;
  'image inspect') printf '%s' '[{"Id":"iid","Labels":{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":"ROOT"},"Config":{"WorkingDir":"/"}}]';;
  'container inspect') state=running; if [ -n "$DECO_TEST_STOPPED" ] && [ ! -f "$DECO_TEST_LOG.started" ]; then state=exited; fi; printf '%s' '[{"Id":"cid","Image":"iid","State":{"Status":"'"$state"'"},"Config":{"Labels":{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":"ROOT"},"WorkingDir":"/"},"HostConfig":{"UsernsMode":"","Init":true},"Mounts":[]}]';;
  'start --') [ "$3" = cid ] || exit 93; : > "$DECO_TEST_LOG.started";;
  'exec --') printf '%s\n' "$*" >> "$DECO_TEST_LOG"; printf 'hook-output\n'; exit "${DECO_TEST_HOOK_STATUS:-0}";;
  'exec --interactive') shift; shift; [ "$1" = -- ] || exit 90; shift; [ "$1" = cid ] || exit 91; shift; exec "$@";;
  *) exit 92;;
esac
|};
  let script = In_channel.with_open_bin fake In_channel.input_all in
  let script =
    String.concat temp
      (String.split_on_char '\001'
         (let rec replace offset =
            if offset + 4 > String.length script then
              String.sub script offset (String.length script - offset)
            else if String.sub script offset 4 = "ROOT" then
              "\001" ^ replace (offset + 4)
            else String.make 1 script.[offset] ^ replace (offset + 1)
          in
          replace 0))
  in
  write fake script;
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
  let out, err = run [ "exec"; "--"; "true" ] 5 in
  Alcotest.(check string) "out" "" out;
  assert (contains err "deco: configuration for ");
  assert (
    contains err " is not trusted\nRun 'deco trust' to review and approve it.\n");
  assert (not (Sys.file_exists log));
  let _, err = run [ "exec"; "-d"; "--"; "true" ] 0 in
  Alcotest.(check string)
    "note"
    "Note: configuration is not trusted; 'deco exec' would fail with exit code \
     5.\n"
    err;
  assert (not (Sys.file_exists log))

(* With trust, the command's output, exit status and arguments pass through
  unchanged; a dry run needs no Podman. *)
let command_passthrough () =
  trusted ();
  let out, err =
    run
      [
        "exec";
        "--";
        "/bin/sh";
        "-c";
        "printf output; printf error >&2; exit 17";
      ]
      17
  in
  Alcotest.(check string) "out" "output" out;
  Alcotest.(check string) "err" "error" err;
  let out, err = run [ "exec"; "--"; "/bin/printf"; "%s"; "--project-dir" ] 0 in
  Alcotest.(check string) "out" "--project-dir" out;
  Alcotest.(check string) "err" "" err;
  let out, err =
    run ~path:"/nonexistent" [ "exec"; "-d"; "--"; "echo"; "-h"; "" ] 0
  in
  assert (contains out "Exec preview");
  Alcotest.(check string) "err" "" err

(* A stopped container is started and post_start runs before the
       command; a failed hook prevents it and its status is returned. *)
let post_start_hook () =
  write config "[project]\nname='example'\n[hooks]\npost_start='echo ready'\n";
  ignore (run [ "trust"; "--yes" ] 0);
  let out, err = run ~path:"/nonexistent" [ "exec"; "-d"; "--"; "true" ] 0 in
  Alcotest.(check string) "err" "" err;
  assert (
    contains out "4. If the container was started, run the post_start hook:\n");
  assert (contains out "5. Execute the command:");
  let scenario ?(stopped = true) status args expected =
    (try Unix.unlink log with Unix.Unix_error _ -> ());
    (try Unix.unlink (log ^ ".started") with Unix.Unix_error _ -> ());
    run
      ~env:
        ((if stopped then [ ("DECO_TEST_STOPPED", "1") ] else [])
        @ [ ("DECO_TEST_HOOK_STATUS", string_of_int status) ])
      ("exec" :: "--" :: args) expected
  in
  let hook_calls () =
    if Sys.file_exists log then
      List.length
        (List.filter
           (fun line -> String.starts_with ~prefix:"exec -- cid" line)
           (String.split_on_char '\n'
              (In_channel.with_open_bin log In_channel.input_all)))
    else 0
  in
  let out, err = scenario 0 [ "/bin/printf"; "command" ] 0 in
  (* Hook output goes to stderr, leaving stdout to the command. *)
  Alcotest.(check string) "out" "command" out;
  Alcotest.(check string) "err" "hook-output\n" err;
  Alcotest.(check int) "post_start ran" 1 (hook_calls ());
  let out, err = scenario ~stopped:false 0 [ "/bin/printf"; "command" ] 0 in
  Alcotest.(check string) "out" "command" out;
  Alcotest.(check string) "err" "" err;
  Alcotest.(check int) "post_start skipped" 0 (hook_calls ());
  let out, err = scenario 4 [ "/bin/printf"; "command" ] 4 in
  Alcotest.(check string) "out" "" out;
  Alcotest.(check string)
    "err"
    "hook-output\n\
     deco: post_start hook failed with exit status 4\n\
     deco: Container was started and remains available.\n"
    err

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    ~argv:(Test_support.alcotest_argv 1)
    "exec_cli"
    [
      ( "exec",
        [
          case "trust required" requires_trust;
          case "command passthrough" command_passthrough;
          case "post_start hook" post_start_hook;
        ] );
    ]
