open Test_support

(* Fake Podman for one scenario. [project] is the container's project label,
   [label_root] its project-root label (default [root]), [image_root] the
   image's (default [root]), [init] its init
   setting, [built_at] the image's build time label (default none), [before] its state until [marker] exists, [after] its state once
   it does, and [start] the shell action for podman start. *)
let script ~root ~marker ?(project = "example") ?label_root ?image_root
    ?(init = true) ?(missing = false) ?(hook = "exit 96") ?built_at ~before
    ~after ~start () =
  let labels ?(root = root) project =
    Printf.sprintf
      {|{"dev.deco.managed":"true","dev.deco.project":"%s","dev.deco.project-root":%s}|}
      project
      (Yojson.Basic.to_string (`String root))
  in
  let container state =
    Printf.sprintf
      {|[{"Id":"cid","Image":"iid","State":{"Status":"%s"},"Config":{"Labels":%s,"WorkingDir":"/"},"HostConfig":{"UsernsMode":"","Init":%b},"Mounts":[]}]|}
      state
      (labels ?root:label_root project)
      init
  in
  let image =
    let labels =
      match Yojson.Basic.from_string (labels ?root:image_root "example") with
      | `Assoc labels ->
          `Assoc
            (labels
            @ Option.to_list
                (Option.map
                   (fun t -> ("dev.deco.built-at", `String t))
                   built_at))
      | _ -> assert false
    in
    Printf.sprintf {|[{"Id":"iid","Labels":%s,"Config":{"WorkingDir":"/"}}]|}
      (Yojson.Basic.to_string labels)
  in
  String.concat "\n"
    [
      "#!/bin/sh";
      "shift";
      "printf '%s\\n' \"$*\" >> \"$DECO_TEST_LOG\"";
      "case \"$1 $2\" in";
      "'version ') exit 0 ;;";
      "'image inspect') printf '%s' '" ^ image ^ "' ;;";
      "'image exists') exit 0 ;;";
      "'container exists') exit 1 ;;";
      "'container inspect')";
      (if missing then "  exit 125 ;;"
       else
         "  if test -f '" ^ marker ^ "'; then printf '%s' '" ^ container after
         ^ "'; else printf '%s' '" ^ container before ^ "'; fi ;;");
      "'start --') test \"$3\" = cid || exit 98; " ^ start ^ " ;;";
      "'exec --') test \"$3 $4 $5\" = 'cid sh -c' || exit 95; " ^ hook ^ " ;;";
      "*) exit 99 ;;";
      "esac";
      "";
    ]

let binary = Unix.realpath Sys.argv.(1)

(* A temporary directory for the whole run, removed at exit. *)
let temp = temp_dir "deco-start-cli"
let config = temp ^ "/.deco/config.toml"
let containerfile = temp ^ "/.deco/build/Containerfile"
let log = temp ^ "/calls"
let fake = temp ^ "/fake/podman"

(* The file the fake Podman's start writes. *)
let marker = temp ^ "/started"

(* Run deco with ARGS in the child directory against the fake Podman, after
   clearing its log; check the exit status and that no ESC byte is written,
   and return standard output and standard error. *)
let run ?(path = temp ^ "/fake") ?term args expected =
  (try Unix.unlink log with Unix.Unix_error _ -> ());
  let { status; stdout; stderr } =
    Test_support.run ~cwd:(temp ^ "/child") ~unset:[ "TERM"; "DECO_TEST_*" ]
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

(* The fake Podman's start command, which marks the container started. *)
let touch = "touch '" ^ marker ^ "'"

(* The configuration with a post_start hook. *)
let hooked = "[project]\nname='example'\n[hooks]\npost_start='echo ready'\n"

(* Trust is required before Podman is used; a dry run only notes it. *)
let requires_trust () =
  untrusted ();
  let out, err = run [ "start" ] 5 in
  Alcotest.(check string) "out" "" out;
  assert (contains err "deco: configuration for ");
  assert (
    contains err " is not trusted\nRun 'deco trust' to review and approve it.\n");
  assert (not (Sys.file_exists log));
  let _, err = run [ "start"; "-d" ] 0 in
  Alcotest.(check string)
    "note"
    "Note: configuration is not trusted; 'deco start' would fail with exit \
     code 5.\n"
    err;
  assert (not (Sys.file_exists log))

(* Usage errors never reach Podman. *)
let usage_errors () =
  trusted ();
  List.iter
    (fun (args, code) ->
      ignore (run args code);
      Alcotest.(check string) "no Podman calls" "" (calls ()))
    [
      ([ "start"; "--help" ], 0);
      ([ "start"; "unexpected" ], 2);
      ([ "start"; "--force" ], 2);
      ([ "start"; "--project-dir"; "/nonexistent/deco" ], 2);
    ]

(* Dry runs need no Podman. *)
let dry_runs () =
  trusted ();
  each_term (fun term ->
      List.iter
        (fun args ->
          let out, err = run ~path:"/nonexistent" ?term args 0 in
          assert (contains out "Start preview");
          Alcotest.(check string) "err" "" err;
          assert (contains out "example-dev-container");
          assert (not (contains out "post_start")))
        [
          [ "start"; "-d" ];
          [ "start"; "--dry-run" ];
          [ "start"; "--project-dir"; temp; "--dry-run" ];
          [ "--project-dir"; temp; "start"; "-d" ];
        ]);
  Alcotest.(check string) "no Podman calls" "" (calls ())

(* A missing Podman is reported as unavailable. *)
let podman_missing () =
  trusted ();
  let _, err = run ~path:"/nonexistent" [ "start" ] 3 in
  assert (contains err "Podman")

(* Scenarios against the fake Podman. *)
let scenarios () =
  trusted ();
  List.iter
    (fun (name, script, expected, output, fragment) ->
      (try Unix.unlink marker with Unix.Unix_error _ -> ());
      write fake script;
      Printf.printf "Scenario: %s\n%!" name;
      each_term (fun term ->
          (try Unix.unlink marker with Unix.Unix_error _ -> ());
          let out, err =
            run ~path:(temp ^ "/fake:/usr/bin:/bin") ?term [ "start" ] expected
          in
          let started = contains (calls ()) "start -- cid" in
          if expected = 0 then (
            Alcotest.(check string) "out" output out;
            Alcotest.(check string) "err" "" err;
            assert (started = (output = "Started example-dev-container\n")))
          else (
            Alcotest.(check string) "out" "" out;
            if not (contains err fragment) then failwith (name ^ ": " ^ err);
            assert (contains err "Start command completed" = (name = "verify"));
            assert (started = List.mem name [ "failure"; "verify" ]))))
    [
      ( "running",
        script ~root:temp ~marker ~before:"running" ~after:"running"
          ~start:"exit 97" (),
        0,
        "Already running: example-dev-container\n",
        "" );
      ( "stopped",
        script ~root:temp ~marker ~before:"exited" ~after:"running" ~start:touch
          (),
        0,
        "Started example-dev-container\n",
        "" );
      ( "missing",
        script ~root:temp ~marker ~missing:true ~before:"exited"
          ~after:"running" ~start:"exit 97" (),
        4,
        "",
        "run deco assemble" );
      ( "owner",
        script ~root:temp ~marker ~project:"foreign" ~before:"exited"
          ~after:"running" ~start:"exit 97" (),
        4,
        "",
        "deco: container example-dev-container belongs to Deco project \
         \"foreign\"\n\
        \  dev.deco.project: expected \"example\", found \"foreign\"\n" );
      (* A moved project; the old root's ESC byte must arrive escaped. *)
      ( "moved",
        script ~root:temp ~marker ~label_root:"/old/\027[31mproject"
          ~before:"exited" ~after:"running" ~start:"exit 97" (),
        4,
        "",
        "deco: container example-dev-container was left by this project at \
         /old/\\x1b[31mproject, which no longer exists.\n\
        \  Run deco assemble to replace it, or deco stop --no-hooks to stop it.\n"
      );
      (* After a real move both carry the old root: the container, which
             start acts on, is reported, with how to stop it. *)
      ( "moved-both",
        script ~root:temp ~marker ~label_root:"/old/project"
          ~image_root:"/old/project" ~before:"exited" ~after:"running"
          ~start:"exit 97" (),
        4,
        "",
        "deco: container example-dev-container was left by this project at \
         /old/project, which no longer exists.\n\
        \  Run deco assemble to replace it, or deco stop --no-hooks to stop it.\n"
      );
      ( "moved-image",
        script ~root:temp ~marker ~image_root:"/old/project" ~before:"exited"
          ~after:"running" ~start:"exit 97" (),
        4,
        "",
        "deco: image example-dev-image:latest was left by this project at \
         /old/project, which no longer exists.\n\
        \  Run deco assemble to replace it.\n" );
      ( "incompatible",
        script ~root:temp ~marker ~init:false ~before:"exited" ~after:"running"
          ~start:"exit 97" (),
        4,
        "",
        "init is disabled" );
      ( "paused",
        script ~root:temp ~marker ~before:"paused" ~after:"running"
          ~start:"exit 97" (),
        4,
        "",
        "Unsupported container state" );
      ( "failure",
        script ~root:temp ~marker ~before:"exited" ~after:"running"
          ~start:"printf 'boom\\n' >&2; exit 125" (),
        1,
        "",
        "boom" );
      ( "verify",
        script ~root:temp ~marker ~before:"exited" ~after:"exited" ~start:touch
          (),
        1,
        "",
        "not running after start" );
    ]

(* post_start runs after Deco starts the container, never for one that is
   already running; a failure keeps the container running and its exit
   status becomes Deco's. *)
let post_start () =
  trusted ~text:hooked ();
  each_term (fun term ->
      let out, err = run ~path:"/nonexistent" ?term [ "start"; "-d" ] 0 in
      Alcotest.(check string) "err" "" err;
      Alcotest.(check string) "no Podman calls" "" (calls ());
      assert (
        contains out
          "5. If the container was started, run the post_start hook:\n");
      assert (contains out "'echo ready'");
      let scenario ~before ~hook expected =
        (try Unix.unlink marker with Unix.Unix_error _ -> ());
        write fake
          (script ~root:temp ~marker ~before ~after:"running" ~start:touch ~hook
             ());
        run ~path:(temp ^ "/fake:/usr/bin:/bin") ?term [ "start" ] expected
      in
      let out, err =
        scenario ~before:"exited" ~hook:"echo hook-output; exit 0" 0
      in
      Alcotest.(check string) "err" "hook-output\n" err;
      Alcotest.(check string) "out" "Started example-dev-container\n" out;
      assert (contains (calls ()) "exec -- cid sh -c echo ready");
      let out, err =
        scenario ~before:"running" ~hook:"echo hook-output; exit 0" 0
      in
      Alcotest.(check string)
        "out" "Already running: example-dev-container\n" out;
      Alcotest.(check string) "err" "" err;
      assert (not (contains (calls ()) "exec"));
      let out, err = scenario ~before:"exited" ~hook:"exit 7" 7 in
      Alcotest.(check string) "out" "" out;
      Alcotest.(check string)
        "err"
        "deco: post_start hook failed with exit status 7\n\
         deco: Started example-dev-container; it remains running.\n"
        err;
      assert (not (contains (calls ()) "stop")))

(* The build time label of an image built DAYS ago. *)
let ago days =
  let t = Unix.gmtime (Unix.gettimeofday () -. (days *. 86400.)) in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ" (t.tm_year + 1900)
    (t.tm_mon + 1) t.tm_mday t.tm_hour t.tm_min t.tm_sec

(* An image older than image.max_age is reported on stderr, before any hook
   and whether or not the container was running; nothing else changes. *)
let stale_image () =
  let start ?(text = "[project]\nname='example'\n") ?built_at before =
    trusted ~text ();
    (try Unix.unlink marker with Unix.Unix_error _ -> ());
    write fake
      (script ~root:temp ~marker ?built_at ~before ~after:"running" ~start:touch
         ~hook:"echo hook-output; exit 0" ());
    run ~path:(temp ^ "/fake:/usr/bin:/bin") [ "start" ] 0
  in
  let limit age =
    "[project]\nname='example'\n[image]\nmax_age='" ^ age ^ "'\n"
  in
  let warning =
    "deco: warning: image built 31 days ago; run 'deco refresh' to rebuild it\n"
  in
  let old = ago 31.5 in
  let out, err = start ~built_at:old "running" in
  Alcotest.(check string) "out" "Already running: example-dev-container\n" out;
  Alcotest.(check string) "running" warning err;
  let out, err = start ~text:hooked ~built_at:old "exited" in
  Alcotest.(check string) "out" "Started example-dev-container\n" out;
  Alcotest.(check string) "stopped" (warning ^ "hook-output\n") err;
  let quiet name ?text ?built_at () =
    Alcotest.(check string) name "" (snd (start ?text ?built_at "running"))
  in
  quiet "within the default limit" ~built_at:(ago 29.5) ();
  quiet "within a longer limit" ~text:(limit "5w") ~built_at:old ();
  quiet "off" ~text:(limit "off") ~built_at:old ();
  quiet "no label" ();
  Alcotest.(check string)
    "past a shorter limit"
    "deco: warning: image built 1 day ago; run 'deco refresh' to rebuild it\n"
    (snd (start ~text:(limit "12h") ~built_at:(ago 1.5) "running"))

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    ~argv:(Test_support.alcotest_argv 1)
    "start_cli"
    [
      ( "start",
        [
          case "stale image" stale_image;
          case "trust required" requires_trust;
          case "usage errors" usage_errors;
          case "dry runs" dry_runs;
          case "Podman missing" podman_missing;
          case "Podman scenarios" scenarios;
        ] );
      ("hooks", [ case "post_start" post_start ]);
    ]
