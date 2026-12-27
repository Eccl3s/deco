open Test_support

let replace ~pattern ~by text =
  let n = String.length pattern in
  let buffer = Buffer.create (String.length text) in
  let rec loop i =
    if i > String.length text - n then
      Buffer.add_string buffer (String.sub text i (String.length text - i))
    else if String.sub text i n = pattern then (
      Buffer.add_string buffer by;
      loop (i + n))
    else (
      Buffer.add_char buffer text.[i];
      loop (i + 1))
  in
  loop 0;
  Buffer.contents buffer

(* Fake Podman keeping state in marker files next to the call log. MODE selects
   the scenario: ok, nocontainer, noimage, foreign, buildfail, startfail,
   appear (another running container takes the name right after removal), or
   moved (the old container was left at a root that no longer exists). *)
let script =
  {|#!/bin/sh
shift
L="$DECO_TEST_LOG"
printf '%s\n' "$*" >> "$L"
MODE='@MODE@'
LABELS='"dev.deco.managed":"true","dev.deco.project":"@PROJECT@","dev.deco.project-root":"@ROOT@"'
NEW=00000000000000000000000000000000000000000000000000000000000000ab
if test -f "$L.built"; then IID=iid2; else IID=iid; fi
image_present() { test -f "$L.built" || test "$MODE" != noimage; }
container_present() {
  test -f "$L.created" && return 0
  test ! -f "$L.removed" && test "$MODE" != nocontainer
}
container_json() {
  if test -f "$L.created"; then
    ID=$NEW; IMG=$IID
    if test -f "$L.started"; then S=running; else S=created; fi
  else
    ID=cid; IMG=iid
    if test -f "$L.stopped"; then S=exited; else S=running; fi
  fi
  CL=$LABELS
  if test "$MODE" = moved && test ! -f "$L.created"; then
    CL='"dev.deco.managed":"true","dev.deco.project":"@PROJECT@","dev.deco.project-root":"/nonexistent-deco-old-root/project"'
  fi
  printf '[{"Id":"%s","Image":"%s","Config":{"Labels":{%s},"User":"","WorkingDir":"/"},"HostConfig":{"Init":true,"UsernsMode":""},"State":{"Status":"%s"},"Mounts":[]}]' "$ID" "$IMG" "$CL" "$S"
}
case "$1 $2" in
 'version ') exit 0;;
 'info --format') printf '{}';;
 'image inspect') image_present || exit 125
   printf '[{"Id":"%s","Labels":{%s,"dev.deco.built-at":"2020-01-01T00:00:00Z"},"Config":{"User":"","WorkingDir":"/"}}]' "$IID" "$LABELS";;
 'image exists') image_present || exit 1;;
 'container inspect') container_present || exit 125
   if test "$4" = cid && test -f "$L.removed"; then exit 125; fi; container_json;;
 'container exists') container_present || exit 1
   if test "$4" = cid && test -f "$L.removed"; then exit 1; fi;;
 'stop --') touch "$L.stopped";;
 'container rm') touch "$L.removed"
   if test "$MODE" = appear; then touch "$L.created" "$L.started"; fi;;
 'build --file') test "$MODE" = buildfail && exit 1; touch "$L.built";;
 'create --name') touch "$L.created"; printf '%s\n' "$NEW";;
 'start --') test "$MODE" = startfail && exit 125; touch "$L.started";;
 'exec --') case "$MODE:$6" in prestopfail:a|postcreatefail:b) exit 8;; esac
   printf 'hook-%s\n' "$6";;
 *) exit 99;;
esac
|}

let binary = Unix.realpath Sys.argv.(1)

(* A temporary directory for the whole run, removed at exit. *)
let temp = temp_dir "deco-refresh-cli"
let config = temp ^ "/.deco/config.toml"
let containerfile = temp ^ "/.deco/build/Containerfile"
let log = temp ^ "/calls"
let fake = temp ^ "/fake/podman"

(* Run deco with ARGS in the child directory against the fake Podman; check
   the exit status and that no ESC byte is written, and return standard
   output and standard error. *)
let run ?(path = temp ^ "/fake:/usr/bin:/bin") args expected =
  let { status; stdout = output; stderr = errors } =
    Test_support.run ~cwd:(temp ^ "/child")
      ~env:
        [
          ("PATH", path);
          ("XDG_STATE_HOME", temp ^ "/state");
          ("DECO_TEST_LOG", log);
        ]
      binary args
  in
  if status <> Unix.WEXITED expected then
    failwith
      (Printf.sprintf "deco %s: expected exit %d\nstdout=%s\nstderr=%s"
         (String.concat " " args) expected output errors);
  if String.contains output '\027' || String.contains errors '\027' then
    failwith "Unexpected ESC byte";
  (output, errors)

let reset () =
  List.iter
    (fun suffix ->
      try Unix.unlink (log ^ suffix) with Unix.Unix_error _ -> ())
    [ ""; ".stopped"; ".removed"; ".built"; ".created"; ".started" ]

let calls () = if Sys.file_exists log then read log else ""

(* Mutating calls in order, as logged by the fake. *)
let mutations () =
  String.split_on_char '\n' (calls ())
  |> List.filter_map (fun line ->
      match String.split_on_char ' ' line with
      | "stop" :: _ -> Some "stop"
      | "container" :: "rm" :: _ -> Some "rm"
      | "build" :: _ -> Some "build"
      | "create" :: _ -> Some "create"
      | "start" :: _ -> Some "start"
      | "exec" :: rest -> Some ("hook:" ^ List.hd (List.rev rest))
      | _ -> None)

let install mode =
  reset ();
  write fake
    (script
    |> replace ~pattern:"@MODE@" ~by:mode
    |> replace ~pattern:"@PROJECT@"
         ~by:(if mode = "foreign" then "foreign" else "example")
    |> replace ~pattern:"@ROOT@" ~by:temp);
  Unix.chmod fake 0o700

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
  reset ()

(* As [untrusted], with the configuration approved. *)
let trusted ?text () =
  untrusted ?text ();
  ignore (run [ "trust"; "--yes" ] 0)

(* The configuration with a hook at each step. *)
let hooked =
  "[project]\n\
   name='example'\n\
   [hooks]\n\
   pre_stop='a'\n\
   post_create='b'\n\
   post_start='c'\n"

(* Trust is required before Podman is used; a dry run only notes it. *)
let requires_trust () =
  untrusted ();
  let out, err = run [ "refresh" ] 5 in
  Alcotest.(check string) "out" "" out;
  assert (contains err "deco: configuration for ");
  assert (
    contains err " is not trusted\nRun 'deco trust' to review and approve it.\n");
  assert (not (Sys.file_exists log));
  let _, err = run [ "refresh"; "-d" ] 0 in
  Alcotest.(check string)
    "note"
    "Note: configuration is not trusted; 'deco refresh' would fail with exit \
     code 5.\n"
    err;
  assert (not (Sys.file_exists log))

(* Help and usage errors never reach Podman. *)
let usage_errors () =
  trusted ();
  ignore (run [ "refresh"; "--help" ] 0);
  List.iter
    (fun args -> ignore (run args 2))
    [
      [ "refresh"; "--volumes=yes" ];
      [ "refresh"; "unexpected" ];
      [ "refresh"; "--project-dir"; "/nonexistent/deco" ];
    ];
  assert (not (Sys.file_exists log))

(* Dry runs never invoke Podman. *)
let dry_runs () =
  trusted ();
  List.iter
    (fun args ->
      let out, err = run ~path:"/nonexistent" args 0 in
      assert (contains out "Refresh preview");
      Alcotest.(check string) "err" "" err;
      assert (contains out "podman --remote=false create");
      assert (contains out "podman --remote=false container")
      (* container rm *))
    [
      [ "refresh"; "-d" ];
      [ "--project-dir"; temp; "refresh"; "--dry-run" ];
      [ "refresh"; "--volumes"; "-d" ];
    ];
  let full, _ = run ~path:"/nonexistent" [ "refresh"; "-d" ] 0 in
  let kept, _ =
    run ~path:"/nonexistent" [ "refresh"; "-d"; "--keep-image" ] 0
  in
  assert (contains full "podman --remote=false build");
  assert (not (contains kept "podman --remote=false build"));
  assert (contains kept "Keep the existing image");
  assert (not (Sys.file_exists log))

(* Podman missing. *)
let podman_missing () =
  trusted ();
  ignore (run ~path:"/nonexistent" [ "refresh" ] 3)

(* Full refresh of a running container. *)
let full_refresh () =
  trusted ();
  install "ok";
  let out, err = run [ "refresh" ] 0 in
  Alcotest.(check string) "err" "" err;
  (* Lines follow the real order: build, remove, then create and start. *)
  Alcotest.(check string)
    "out"
    "Rebuilt image example-dev-image:latest\n\
     Stopped and removed container example-dev-container\n\
     Created and started example-dev-container\n"
    out;
  Alcotest.(check (list string))
    "mutations"
    [ "build"; "stop"; "rm"; "create"; "start" ]
    (mutations ())

(* A container left at a root that no longer exists is announced once,
   without the usual removal line. *)
let moved () =
  trusted ();
  install "moved";
  let out, _ = run [ "refresh" ] 0 in
  Alcotest.(check string)
    "out"
    "Rebuilt image example-dev-image:latest\n\
     Removing container example-dev-container left by this project at \
     /nonexistent-deco-old-root/project, which no longer exists.\n\
     Created and started example-dev-container\n"
    out;
  Alcotest.(check (list string))
    "mutations"
    [ "build"; "stop"; "rm"; "create"; "start" ]
    (mutations ())

(* --keep-image recreates the container without building. *)
let keep_image () =
  trusted ();
  install "ok";
  let out, err = run [ "refresh"; "--keep-image" ] 0 in
  (* The fake image is years old, but refresh does not suggest itself. *)
  Alcotest.(check string) "no stale image warning" "" err;
  Alcotest.(check string)
    "out"
    "Kept image example-dev-image:latest (--keep-image)\n\
     Stopped and removed container example-dev-container\n\
     Created and started example-dev-container\n"
    out;
  Alcotest.(check (list string))
    "mutations"
    [ "stop"; "rm"; "create"; "start" ]
    (mutations ())

(* No container: continue from the image step. *)
let no_container () =
  trusted ();
  install "nocontainer";
  let out, _ = run [ "refresh" ] 0 in
  Alcotest.(check string)
    "out"
    "Rebuilt image example-dev-image:latest\n\
     No existing container: example-dev-container\n\
     Created and started example-dev-container\n"
    out;
  Alcotest.(check (list string))
    "mutations"
    [ "build"; "create"; "start" ]
    (mutations ())

(* Refusals: exit 4 with nothing changed. *)
let refusals () =
  trusted ();
  install "noimage";
  let _, err = run [ "refresh"; "--keep-image" ] 4 in
  assert (contains err "Configured image is missing");
  Alcotest.(check (list string)) "nothing changed" [] (mutations ());
  install "foreign";
  ignore (run [ "refresh" ] 4);
  Alcotest.(check (list string)) "nothing changed for foreign" [] (mutations ())

(* A failed build leaves the old container untouched. *)
let build_failure () =
  trusted ();
  install "buildfail";
  let out, err = run [ "refresh" ] 1 in
  Alcotest.(check string) "out" "" out;
  assert (not (contains err "Completed command"));
  assert (not (contains err "Refresh is incomplete"));
  (* The build is attempted, and nothing happens after it. *)
  Alcotest.(check (list string)) "mutations" [ "build" ] (mutations ())

(* A failed start after removal is reported as partial. *)
let start_failure () =
  trusted ();
  install "startfail";
  let out, err = run [ "refresh" ] 1 in
  (* The lines already printed show how far the refresh got. *)
  Alcotest.(check string)
    "out"
    "Rebuilt image example-dev-image:latest\n\
     Stopped and removed container example-dev-container\n"
    out;
  List.iter
    (fun step -> assert (contains err ("Completed command: " ^ step)))
    [
      "image build.";
      "container stop.";
      "container removal.";
      "container creation.";
    ];
  assert (contains err "Refresh is incomplete");
  assert (contains err "run deco refresh again");
  Alcotest.(check (list string))
    "mutations"
    [ "build"; "stop"; "rm"; "create"; "start" ]
    (mutations ())

(* A container that takes the name after removal is refused, not
   reported as created. *)
let name_taken () =
  trusted ();
  install "appear";
  let out, err = run [ "refresh" ] 4 in
  assert (not (contains out "Created and started"));
  assert (contains err "appeared during refresh and was not replaced");
  assert (not (contains err "Refresh is incomplete"));
  Alcotest.(check (list string))
    "mutations" [ "build"; "stop"; "rm" ] (mutations ())

(* Hooks: pre_stop before the stop, post_create and post_start after the
   replacement is reported. *)
let hooks () =
  trusted ~text:hooked ();
  let out, err = run ~path:"/nonexistent" [ "refresh"; "-d" ] 0 in
  assert (err = "" && not (Sys.file_exists log));
  List.iter
    (fun text -> if not (contains out text) then failwith (text ^ "\n" ^ out))
    [
      "3. If the container is running, run the pre_stop hook:\n";
      "4. If the container is running, stop it";
      "5. If the container exists, remove it";
      "8. After creating the replacement, run the post_create hook:\n";
      "9. After starting the replacement, run the post_start hook:\n";
      "steps 3 to 5 are skipped";
      "A failed pre_stop hook leaves the existing container running";
      "A failure after step 5 is a partial refresh";
    ];
  install "ok";
  let out, err = run [ "refresh" ] 0 in
  Alcotest.(check string) "err" "hook-a\nhook-b\nhook-c\n" err;
  Alcotest.(check string)
    "out"
    "Rebuilt image example-dev-image:latest\n\
     Stopped and removed container example-dev-container\n\
     Created and started example-dev-container\n"
    out;
  Alcotest.(check (list string))
    "mutations"
    [ "build"; "hook:a"; "stop"; "rm"; "create"; "start"; "hook:b"; "hook:c" ]
    (mutations ())

(* A failed pre_stop changes no container. *)
let pre_stop_failure () =
  trusted ~text:hooked ();
  install "prestopfail";
  let out, err = run [ "refresh" ] 8 in
  Alcotest.(check string) "out" "Rebuilt image example-dev-image:latest\n" out;
  Alcotest.(check string)
    "err"
    "deco: pre_stop hook failed with exit status 8\n\
     deco: Completed command: image build.\n\
     deco: The old container example-dev-container was not stopped or removed.\n"
    err;
  Alcotest.(check (list string))
    "mutations" [ "build"; "hook:a" ] (mutations ())

(* A failed post_create after the removal is a partial refresh. *)
let post_create_failure () =
  trusted ~text:hooked ();
  install "postcreatefail";
  let out, err = run [ "refresh" ] 8 in
  Alcotest.(check string)
    "out"
    "Rebuilt image example-dev-image:latest\n\
     Stopped and removed container example-dev-container\n\
     Created and started example-dev-container\n"
    out;
  assert (String.starts_with ~prefix:"hook-a\n" err);
  assert (contains err "deco: post_create hook failed with exit status 8\n");
  assert (
    contains err
      "deco: Refresh is incomplete: the old container example-dev-container \
       was removed and the replacement is running, but its post_create hook \
       failed. Fix the problem and run deco refresh again.\n");
  Alcotest.(check (list string))
    "mutations"
    [ "build"; "hook:a"; "stop"; "rm"; "create"; "start"; "hook:b" ]
    (mutations ())

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    ~argv:(Test_support.alcotest_argv 1)
    "refresh_cli"
    [
      ( "refresh",
        [
          case "trust required" requires_trust;
          case "usage errors" usage_errors;
          case "dry runs" dry_runs;
          case "Podman missing" podman_missing;
          case "full refresh" full_refresh;
          case "moved project" moved;
          case "--keep-image" keep_image;
          case "no container" no_container;
        ] );
      ( "failures",
        [
          case "refusals" refusals;
          case "failed build" build_failure;
          case "failed start" start_failure;
          case "name taken" name_taken;
        ] );
      ( "hooks",
        [
          case "order" hooks;
          case "failed pre_stop" pre_stop_failure;
          case "failed post_create" post_create_failure;
        ] );
    ]
