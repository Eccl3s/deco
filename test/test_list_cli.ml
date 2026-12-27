let write p s = Out_channel.with_open_bin p (fun c -> output_string c s)
let read p = In_channel.with_open_bin p In_channel.input_all

let rec cleanup p =
  if (Unix.lstat p).st_kind = Unix.S_DIR then (
    Array.iter (fun n -> cleanup (Filename.concat p n)) (Sys.readdir p);
    Unix.rmdir p)
  else Unix.unlink p

let contains s fragment =
  let rec loop i =
    i + String.length fragment <= String.length s
    && (String.sub s i (String.length fragment) = fragment || loop (i + 1))
  in
  loop 0

(* Fake Podman: DECO_TEST_MODE selects ok, empty, fail, or bad output for the
   container listing; version always succeeds. *)
let script =
  {|#!/bin/sh
shift
printf '%s\n' "$*" >> "$DECO_TEST_LOG"
case "$1" in
  version) exit 0 ;;
  container) ;;
  *) exit 125 ;;
esac
case "$DECO_TEST_MODE" in
  empty) printf '[]' ;;
  fail) printf 'boom\n' >&2; exit 125 ;;
  bad) printf 'nope' ;;
  *) printf '%s' '[
{"Id":"c2","Names":["zeta-dev"],"State":"exited","Image":"localhost/zeta:latest","ImageID":"i2","Labels":{"dev.deco.managed":"true","dev.deco.project":"zeta","dev.deco.project-root":"/src/zeta"}},
{"Id":"c3","Names":["stray"],"State":"running","Image":"","ImageID":"","Labels":{"dev.deco.managed":"true"}},
{"Id":"c1","Names":["alpha-dev"],"State":"running","Image":"localhost/alpha:latest","ImageID":"i1","Labels":{"dev.deco.managed":"true","dev.deco.project":"alpha","dev.deco.project-root":"/src/alpha"}}
]' ;;
esac
|}

let binary = Unix.realpath Sys.argv.(1)

(* A temporary directory for the whole run, removed at exit. *)
let temp =
  let temp = Filename.temp_file "deco-list-cli" "" in
  Unix.unlink temp;
  Unix.mkdir temp 0o700;
  at_exit (fun () -> cleanup temp);
  temp

let log = temp ^ "/calls"
let fake = temp ^ "/fake/podman"

(* The fake Podman, and a work directory with no .deco anywhere above it:
   list must not need a project. *)
let () =
  Unix.mkdir (temp ^ "/fake") 0o700;
  Unix.mkdir (temp ^ "/work") 0o700;
  write fake script;
  Unix.chmod fake 0o700

(* Run deco with ARGS in the work directory against the fake Podman in MODE;
   check the exit status and that no ESC byte is written, and return standard
   output and standard error. *)
let run ?(path = temp ^ "/fake") ?(mode = "ok") ?term args expected =
  let out = temp ^ "/out" and err = temp ^ "/err" in
  let fd p =
    Unix.openfile p [ Unix.O_CREAT; Unix.O_TRUNC; Unix.O_WRONLY ] 0o600
  in
  let o = fd out and e = fd err in
  let pid = Unix.fork () in
  (if pid = 0 then
     try
       Unix.chdir (temp ^ "/work");
       Unix.putenv "PATH" path;
       Unix.putenv "XDG_STATE_HOME" (temp ^ "/state");
       Unix.putenv "DECO_TEST_LOG" log;
       Unix.putenv "DECO_TEST_MODE" mode;
       Option.iter (Unix.putenv "TERM") term;
       Unix.dup2 o Unix.stdout;
       Unix.dup2 e Unix.stderr;
       Unix.close o;
       Unix.close e;
       Unix.execv binary (Array.of_list (binary :: args))
     with _ -> Unix._exit 127);
  Unix.close o;
  Unix.close e;
  let _, status = Unix.waitpid [] pid in
  let stdout = read out and stderr = read err in
  if status <> Unix.WEXITED expected then
    failwith (String.concat " " args ^ ": " ^ stderr);
  assert (not (String.contains stdout '\027'));
  assert (not (String.contains stderr '\027'));
  (stdout, stderr)

(* Usage errors never reach Podman. *)
(* Usage errors never reach Podman. *)
let usage_errors () =
  if Sys.file_exists log then Sys.remove log;
  ignore (run [ "list"; "--help" ] 0);
  ignore (run [ "list"; "--format"; "yaml" ] 2);
  ignore (run [ "list"; "unexpected" ] 2);
  ignore (run [ "list"; "--project-dir"; temp ] 2);
  ignore (run [ "--project-dir"; temp; "list" ] 2);
  (* list does not select a project, so --project is rejected too, even
         though its value names a listed project. *)
  List.iter
    (fun term ->
      List.iter
        (fun args ->
          let out, err = run ?term args 2 in
          Alcotest.(check string) "out" "" out;
          assert (contains err "unknown option"))
        [
          [ "list"; "-p"; "zeta" ];
          [ "-p"; "zeta"; "list" ];
          [ "list"; "--project"; "zeta" ];
          [ "--project"; "zeta"; "list" ];
          [ "list"; "--project=zeta" ];
          [ "--project=zeta"; "list"; "--format"; "json" ];
        ])
    [ None; Some "xterm-256color" ];
  assert (not (Sys.file_exists log))

(* Human output: sorted table, missing values shown as -. The listed
       roots do not exist on this host, so they are marked missing, with one
       line after the table. *)
let human_output () =
  List.iter
    (fun term ->
      let out, err = run ?term [ "list" ] 0 in
      Alcotest.(check string) "err" "" err;
      let lines = String.split_on_char '\n' out in
      Alcotest.(check int) "table lines" 9 (List.length lines);
      Alcotest.(check string)
        "missing-root note"
        "(missing): the project root no longer exists. If the project was \
         moved, run deco assemble from its new location; otherwise remove the \
         container with podman rm."
        (List.nth lines 7);
      let row n fragments =
        List.iter (fun f -> assert (contains (List.nth lines n) f)) fragments
      in
      row 1 [ "PROJECT"; "CONTAINER"; "STATE"; "IMAGE"; "PROJECT ROOT" ];
      row 3
        [
          "alpha";
          "alpha-dev";
          "running";
          "localhost/alpha:latest";
          "/src/alpha (missing)";
        ];
      row 4
        [
          "zeta";
          "zeta-dev";
          "exited";
          "localhost/zeta:latest";
          "/src/zeta (missing)";
        ];
      row 5 [ "│ -"; "stray"; "running" ];
      assert (not (contains out "c1")))
    [ None; Some "xterm-256color" ];
  assert (
    contains (read log)
      "container ls --all --no-trunc --filter label=dev.deco.managed=true \
       --format json")

(* JSON output, with the option before or after the command. *)
let json_output () =
  List.iter
    (fun args ->
      let out, err = run args 0 in
      Alcotest.(check string) "err" "" err;
      assert (String.ends_with ~suffix:"]\n" out);
      match Yojson.Basic.from_string out with
      | `List [ a; z; stray ] ->
          let field name json = Yojson.Basic.Util.member name json in
          assert (field "container_id" a = `String "c1");
          assert (field "project_root" a = `String "/src/alpha");
          assert (field "root_gone" a = `Bool true);
          assert (field "root_gone" stray = `Null);
          assert (field "image_id" a = `String "i1");
          assert (field "state" z = `String "exited");
          assert (field "project" stray = `Null);
          assert (field "image" stray = `Null)
      | _ -> failwith "Unexpected JSON listing")
    [
      [ "list"; "--format"; "json" ];
      [ "list"; "--format=json" ];
      [ "--format"; "json"; "list" ];
      [ "--format=json"; "list" ];
    ]

(* Empty results succeed. *)
let empty_results () =
  Alcotest.(check (pair string string))
    "human"
    ("No Deco-managed containers.\n", "")
    (run ~mode:"empty" [ "list" ] 0);
  Alcotest.(check (pair string string))
    "JSON" ("[]\n", "")
    (run ~mode:"empty" [ "list"; "--format"; "json" ] 0)

(* Failures: unavailable Podman, failed listing, malformed response. *)
let failures () =
  let out, err = run ~path:"/nonexistent" [ "list" ] 3 in
  Alcotest.(check string) "out" "" out;
  assert (contains err "Podman was not found");
  let out, err = run ~mode:"fail" [ "list"; "--format"; "json" ] 1 in
  Alcotest.(check string) "out" "" out;
  assert (contains err "container list: exit 125: boom");
  let out, err = run ~mode:"bad" [ "list" ] 1 in
  Alcotest.(check string) "out" "" out;
  assert (contains err "deco: container list:")

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    ~argv:(Test_support.alcotest_argv 1)
    "list_cli"
    [
      ( "list",
        [
          case "usage errors" usage_errors;
          case "table" human_output;
          case "JSON" json_output;
          case "empty results" empty_results;
          case "failures" failures;
        ] );
    ]
