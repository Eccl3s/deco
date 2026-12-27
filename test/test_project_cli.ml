(* CLI tests for selecting a project by name with -p/--project. A fake Podman
   answers the availability probe, the managed-container listing and the
   read-only queries of deco info, and fails every other command, so a passing
   run proves that only read-only lookups happened. *)

open Test_support

(* DECO_TEST_LISTING names a one-line file printed for the listing;
   DECO_TEST_FAIL makes the listing fail. Only shell builtins are used, since
   PATH holds just the fake. *)
let script =
  {|#!/bin/sh
shift
printf '%s\n' "$*" >> "$DECO_TEST_LOG"
case "$1 $2" in
  'version ') exit 0 ;;
  'version --format') printf '%s' '{"Client":{"Version":"5.7.0"}}' ;;
  'image inspect'|'container inspect') exit 125 ;;
  'image exists'|'container exists') exit 1 ;;
  'container ls')
    if test -n "$DECO_TEST_FAIL"; then printf 'boom\n' >&2; exit 125; fi
    IFS= read -r listing < "$DECO_TEST_LISTING"
    printf '%s' "$listing" ;;
  *) exit 99 ;;
esac
|}

let container ~project ~root id =
  Printf.sprintf
    {|{"Id":"%s","Names":["%s-dev-container"],"State":"exited","Image":"localhost/i:latest","ImageID":"iid","Labels":{"dev.deco.managed":"true","dev.deco.project":%s,"dev.deco.project-root":%s}}|}
    id project
    (Yojson.Basic.to_string (`String project))
    (Yojson.Basic.to_string (`String root))

let project root name =
  Unix.mkdir root 0o700;
  Unix.mkdir (root ^ "/.deco") 0o700;
  Unix.mkdir (root ^ "/.deco/build") 0o700;
  write (root ^ "/.deco/config.toml") ("[project]\nname='" ^ name ^ "'\n");
  write (root ^ "/.deco/build/Containerfile") "FROM scratch\n"

let binary = Unix.realpath Sys.argv.(1)

(* A temporary directory for the whole run, removed at exit. *)
let temp = temp_dir "deco-project-cli"
let zeta = temp ^ "/zeta"

let log = temp ^ "/calls"
and listing = temp ^ "/listing"

let fake = temp ^ "/fake/podman"

let set_listing containers =
  write listing ("[" ^ String.concat "," containers ^ "]")

let calls () = if Sys.file_exists log then read log else ""

(* Run deco with ARGS in the work directory against the fake Podman, which
   fails the listing if FAIL is set; check the exit status and that no ESC
   byte is written, and return standard output and standard error. *)
let run ?(path = temp ^ "/fake") ?(fail = false) ?term args expected =
  (try Unix.unlink log with Unix.Unix_error _ -> ());
  let { status; stdout; stderr } =
    Test_support.run ~cwd:(temp ^ "/work") ~unset:[ "TERM"; "DECO_TEST_*" ]
      ~env:
        ([
           ("PATH", path);
           ("XDG_STATE_HOME", temp ^ "/state");
           ("DECO_TEST_LOG", log);
           ("DECO_TEST_LISTING", listing);
           ("DECO_TEST_FAIL", if fail then "1" else "");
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

let lookup_only () =
  Alcotest.(check string)
    "only the lookup"
    "version\n\
     container ls --all --no-trunc --filter label=dev.deco.managed=true \
     --format json\n"
    (calls ())

(* A second project named zeta, at another root. *)
let second = temp ^ "/second"

(* The fake Podman, the projects, and an unrelated working directory, where
   discovery would find nothing. *)
let () =
  Unix.mkdir (temp ^ "/fake") 0o700;
  Unix.mkdir (temp ^ "/work") 0o700;
  project zeta "zeta";
  project second "zeta";
  write fake script;
  Unix.chmod fake 0o700

(* zeta's configuration. *)
let config = zeta ^ "/.deco/config.toml"

(* zeta's container listed, zeta untrusted, and second's configuration
   valid. *)
let reset () =
  set_listing [ container ~project:"zeta" ~root:zeta "c1" ];
  if Sys.file_exists (temp ^ "/state") then cleanup (temp ^ "/state");
  write (second ^ "/.deco/config.toml") "[project]\nname='zeta'\n"

(* As [reset], with zeta approved. *)
let trusted () =
  reset ();
  ignore (run [ "trust"; "--yes"; "--project-dir"; zeta ] 0)

(* A located project is checked for trust after the lookup and before
       any further Podman operation. *)
let trust_after_lookup () =
  reset ();
  let stdout, stderr = run [ "stop"; "-p"; "zeta" ] 5 in
  assert (
    stdout = ""
    && contains stderr ("deco: configuration for " ^ zeta ^ " is not trusted"));
  lookup_only ()

(* Every project command accepts the option before or after the command
       and, with --dry-run, performs only the read-only lookup. *)
let before_or_after () =
  trusted ();
  each_term (fun term ->
      List.iter
        (fun (command, rest, expected_output) ->
          List.iter
            (fun args ->
              let stdout, stderr = run ?term args 0 in
              assert (List.for_all (contains stdout) expected_output);
              Alcotest.(check string) "stderr" "" stderr;
              lookup_only ())
            [
              command :: "-p" :: "zeta" :: rest;
              "-p" :: "zeta" :: command :: rest;
              command :: "--project" :: "zeta" :: rest;
              "--project=zeta" :: command :: rest;
            ])
        [
          ("validate", [], [ "Configuration valid: " ^ config ]);
          ("assemble", [ "--dry-run" ], [ "Assemble preview"; zeta ]);
          ("refresh", [ "--dry-run" ], [ "Refresh preview"; zeta ]);
          ("remove", [ "--dry-run" ], [ "Remove preview" ]);
          ("stop", [ "--dry-run" ], [ "Stop preview" ]);
          ("start", [ "--dry-run" ], [ "Start preview" ]);
          ("shell", [ "--dry-run" ], [ "Shell preview" ]);
          ("exec", [ "--dry-run"; "--"; "true" ], [ "Exec preview" ]);
        ])

(* info reports the located project, beyond the lookup itself. *)
let info_report () =
  trusted ();
  each_term (fun term ->
      List.iter
        (fun args ->
          let stdout, stderr = run ?term args 0 in
          Alcotest.(check string) "stderr" "" stderr;
          let j = Yojson.Basic.from_string stdout in
          let project = Yojson.Basic.Util.member "project" j in
          assert (Yojson.Basic.Util.member "root" project = `String zeta);
          assert (Yojson.Basic.Util.member "config" project = `String config);
          assert (contains (calls ()) "container inspect -- zeta-dev-container"))
        [
          [ "info"; "-p"; "zeta"; "--format"; "json" ];
          [ "-p"; "zeta"; "--format=json"; "info" ];
        ])

(* Without Podman the lookup itself fails, so there is no report. *)
let info_without_podman () =
  reset ();
  let stdout, stderr = run ~path:"/nonexistent" [ "info"; "-p"; "zeta" ] 3 in
  Alcotest.(check string) "stdout" "" stdout;
  assert (contains stderr "Podman")

(* The option is not accepted with --project-dir, empty, or by init. *)
let rejected () =
  reset ();
  List.iter
    (fun args ->
      let _, stderr = run args 2 in
      assert (stderr <> "");
      Alcotest.(check string) "no Podman calls" "" (calls ()))
    [
      [ "stop"; "-p"; "zeta"; "--project-dir"; zeta; "--dry-run" ];
      [ "--project-dir"; zeta; "-p"; "zeta"; "validate" ];
      [ "validate"; "--project-dir=" ^ zeta; "--project=zeta" ];
      [ "validate"; "-p"; "" ];
      [ "init"; "-p"; "zeta" ];
      [ "-p"; "zeta"; "init" ];
    ];
  let _, stderr = run [ "validate"; "-p"; "zeta"; "--project-dir"; zeta ] 2 in
  assert (contains stderr "mutually exclusive")

(* No match. *)
let no_match () =
  reset ();
  let _, stderr = run [ "stop"; "-p"; "nope"; "--dry-run" ] 2 in
  assert (contains stderr "No assembled project named \"nope\"");
  lookup_only ()

(* Duplicates of one root are a single match; distinct roots are
       ambiguous. *)
let duplicates () =
  reset ();
  set_listing
    [
      container ~project:"zeta" ~root:zeta "c1";
      container ~project:"zeta" ~root:zeta "c2";
    ];
  ignore (run [ "validate"; "-p"; "zeta" ] 0);
  set_listing
    [
      container ~project:"zeta" ~root:zeta "c1";
      container ~project:"zeta" ~root:second "c2";
    ];
  let _, stderr = run [ "stop"; "-p"; "zeta"; "--dry-run" ] 2 in
  assert (contains stderr "--project-dir");
  assert (contains stderr zeta && contains stderr second)

(* A deleted root, and a root naming another project. *)
let wrong_roots () =
  reset ();
  set_listing [ container ~project:"gone" ~root:(temp ^ "/gone") "c3" ];
  let _, stderr = run [ "stop"; "-p"; "gone"; "--dry-run" ] 2 in
  assert (contains stderr (temp ^ "/gone"));
  set_listing [ container ~project:"beta" ~root:zeta "c4" ];
  let _, stderr = run [ "stop"; "-p"; "beta"; "--dry-run" ] 2 in
  assert (contains stderr "names project \"zeta\"")

(* An invalid configuration at the matching root is reported with its
       path before any further Podman operation. *)
let invalid_configuration () =
  reset ();
  write (second ^ "/.deco/config.toml") "[project]\nname='zeta'\nbogus=1\n";
  set_listing [ container ~project:"zeta" ~root:second "c2" ];
  let _, stderr = run [ "stop"; "-p"; "zeta" ] 2 in
  assert (contains stderr (second ^ "/.deco/config.toml"));
  lookup_only ()

(* Podman unavailable is 3; a failing listing is a runtime failure. *)
let podman_failures () =
  reset ();
  let _, stderr = run ~path:"/nonexistent" [ "stop"; "-p"; "zeta" ] 3 in
  assert (contains stderr "Podman");
  let _, stderr = run ~fail:true [ "stop"; "-p"; "zeta"; "--dry-run" ] 1 in
  assert (contains stderr "boom")

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    ~argv:(Test_support.alcotest_argv 1)
    "project_cli"
    [
      ( "lookup",
        [
          case "trust after the lookup" trust_after_lookup;
          case "before or after the command" before_or_after;
          case "info" info_report;
          case "info without Podman" info_without_podman;
        ] );
      ( "errors",
        [
          case "rejected options" rejected;
          case "no match" no_match;
          case "duplicates and ambiguity" duplicates;
          case "deleted or foreign root" wrong_roots;
          case "invalid configuration" invalid_configuration;
          case "Podman failures" podman_failures;
        ] );
    ]
