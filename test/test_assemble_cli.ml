open Test_support

let binary = Unix.realpath Sys.argv.(1)

(* A temporary directory for the whole run, removed at exit. *)
let temp = temp_dir "deco-assemble-cli"
let config = temp ^ "/.deco/config.toml"
let log = temp ^ "/calls"
let fake = temp ^ "/fake/podman"

(* Run deco with ARGS in the child directory against the fake Podman on
   PATH; check the exit status, and return standard output and standard
   error. *)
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

let containerfile = temp ^ "/.deco/build/Containerfile"

(* A fake Podman that logs each call and fails it. *)
let failing () =
  write fake
    "#!/bin/sh\nshift\nprintf 'called\\n' >> \"$DECO_TEST_LOG\"\nexit 125\n"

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

let image =
  Printf.sprintf
    {|[{"Id":"iid","Labels":{"dev.deco.managed":"true","dev.deco.project":"example","dev.deco.project-root":%s},"Config":{}}]|}
    (Yojson.Basic.to_string (`String temp))

let container ?(owner = "example") () =
  Printf.sprintf
    {|[{"Id":"cid","Image":"iid","Config":{"Labels":{"dev.deco.managed":"true","dev.deco.project":%s,"dev.deco.project-root":%s}},"State":{"Status":"running"},"HostConfig":{"Init":true,"UsernsMode":"host"},"Mounts":[]}]|}
    (Yojson.Basic.to_string (`String owner))
    (Yojson.Basic.to_string (`String temp))

(* [image], built long ago. *)
let old_image =
  match Yojson.Basic.from_string image with
  | `List [ `Assoc (id :: ("Labels", `Assoc labels) :: rest) ] ->
      let built = ("dev.deco.built-at", `String "2020-01-01T00:00:00Z") in
      Yojson.Basic.to_string
        (`List [ `Assoc (id :: ("Labels", `Assoc (built :: labels)) :: rest) ])
  | _ -> assert false

let script ?(image = image) c =
  write fake
    ("#!/bin/sh\n\
      shift\n\
      printf 'called\\n' >> \"$DECO_TEST_LOG\"\n\
      case \"$1 $2\" in\n\
      'image inspect') printf '%s' '" ^ image
   ^ "';;\n'container inspect') printf '%s' '" ^ c ^ "';;\nesac\n")

let id = String.make 64 'a'
let json = Yojson.Basic.from_string (container ())

let body state =
  match json with
  | `List [ `Assoc fields ] ->
      Yojson.Basic.to_string
        (`List
           [
             `Assoc
               (("Id", `String id)
               :: ("State", `Assoc [ ("Status", `String state) ])
               :: List.remove_assoc "Id" (List.remove_assoc "State" fields));
           ])
  | _ -> assert false

let creation ?(image = image) ?(hook_status = 0) fail =
  write fake
    ("#!/bin/sh\nshift\ncase \"$1 $2\" in\n'image inspect') printf '%s' '"
   ^ image
   ^ "';;\n\
      'container exists') test -f \"$DECO_TEST_LOG.created\";;\n\
      'container inspect') test -f \"$DECO_TEST_LOG.created\" || exit 125; if \
      test -f \"$DECO_TEST_LOG.started\"; then printf '%s' '" ^ body "running"
   ^ "'; else printf '%s' '" ^ body "created"
   ^ "'; fi;;\ncreate*) printf x > \"$DECO_TEST_LOG.created\"; printf '%s' '"
   ^ id
   ^ "';;\n\
      exec*) printf '%s\\n' \"$*\" >> \"$DECO_TEST_LOG.hooks\"; printf \
      'hook-output\\n'; exit " ^ string_of_int hook_status ^ ";;\nstart*) "
    ^ (if fail then "exit 125" else "printf x > \"$DECO_TEST_LOG.started\"")
    ^ ";;\nesac\n")

let hooks () =
  let path = log ^ ".hooks" in
  let lines =
    if Sys.file_exists path then (
      let text = In_channel.with_open_bin path In_channel.input_all in
      Unix.unlink path;
      String.split_on_char '\n' (String.trim text))
    else []
  in
  List.map
    (fun line ->
      match List.rev (String.split_on_char ' ' line) with
      | last :: _ -> last
      | [] -> "")
    lines

let reset () =
  List.iter
    (fun suffix ->
      try Unix.unlink (log ^ suffix) with Unix.Unix_error _ -> ())
    [ ".created"; ".started"; ".hooks" ]

(* The configuration with hooks after creation and after the start. *)
let hooked =
  "[project]\n\
   name='example'\n\
   [hooks]\n\
   post_create='echo created'\n\
   post_start='echo started'\n"

(* The project with configuration TEXT, the failing fake Podman, and no
   approval, Podman calls or container. *)
let untrusted ?(text = "[project]\nname='example'\n") () =
  write config text;
  write containerfile "FROM scratch\n";
  failing ();
  if Sys.file_exists (temp ^ "/state") then cleanup (temp ^ "/state");
  (try Unix.unlink log with Unix.Unix_error _ -> ());
  reset ()

(* As [untrusted], with the configuration approved. *)
let trusted ?text () =
  untrusted ?text ();
  ignore (run [ "trust"; "--yes" ] 0)

(* Trust is required before Podman is used; a dry run only notes it. *)
let requires_trust () =
  untrusted ();
  let out, err = run [ "assemble" ] 5 in
  Alcotest.(check string) "out" "" out;
  assert (contains err "deco: configuration for ");
  assert (
    contains err " is not trusted\nRun 'deco trust' to review and approve it.\n");
  assert (not (Sys.file_exists log));
  let _, err = run [ "assemble"; "-d" ] 0 in
  Alcotest.(check string)
    "note"
    "Note: configuration is not trusted; 'deco assemble' would fail with exit \
     code 5.\n"
    err;
  assert (not (Sys.file_exists log))

(* A changed configuration lists what changed, and reverting it restores
   the earlier approval. *)
let changed_configuration () =
  trusted ();
  write containerfile "FROM alpine\n";
  let out, err = run [ "assemble" ] 5 in
  Alcotest.(check string) "out" "" out;
  assert (
    contains err
      " has changed since it was trusted\n\
      \  modified  build/Containerfile\n\
       Run 'deco trust' to review and approve it.\n");
  assert (not (Sys.file_exists log));
  write containerfile "FROM scratch\n";
  let _, err = run [ "assemble"; "-d" ] 0 in
  Alcotest.(check string) "approval restored" "" err

(* Help, and every spelling of a dry run, which needs no Podman. *)
let help_and_dry_run () =
  trusted ();
  let out, err = run [ "assemble"; "--help" ] 0 in
  assert (contains out "--dry-run");
  Alcotest.(check string) "err" "" err;
  List.iter
    (fun args ->
      let out, err = run args 0 in
      assert (contains out "podman --remote=false build");
      assert (contains out "'<image-id>'");
      Alcotest.(check string) "err" "" err)
    [
      [ "assemble"; "--dry-run" ];
      [ "assemble"; "-d" ];
      [ "--project-dir"; temp; "assemble"; "-d" ];
      [ "assemble"; "--project-dir"; temp; "-d" ];
    ];
  assert (not (Sys.file_exists log))

(* A missing Podman is named, not reported as a raw system call; a failing
   one is unavailable too. *)
let podman_unavailable () =
  trusted ();
  let _, err = run ~path:"/nonexistent" [ "assemble" ] 3 in
  Alcotest.(check string) "error" "deco: Podman was not found on PATH.\n" err;
  ignore (run [ "assemble" ] 3);
  assert (Sys.file_exists log);
  Unix.unlink log

(* An invalid configuration stops before Podman is used. *)
let invalid_configuration () =
  trusted ();
  write config "[project]\nname=3\n";
  ignore (run [ "assemble" ] 2);
  assert (not (Sys.file_exists log));
  write config "[project]\nname='example'\n"

(* An existing container is started; one another project owns is a
   conflict. *)
let existing_container () =
  trusted ();
  script (container ());
  let out, err = run [ "assemble" ] 0 in
  assert (contains out "example-dev-container");
  Alcotest.(check string) "err" "" err;
  script (container ~owner:"foreign" ());
  ignore (run [ "assemble" ] 4)

(* A new container is created and started. A failure after the creation says
   the container was created; any other failure is a runtime failure. *)
let creation_failures () =
  trusted ();
  creation false;
  let out, err = run [ "assemble" ] 0 in
  assert (contains out "Created and started");
  Alcotest.(check string) "err" "" err;
  Unix.unlink (log ^ ".created");
  Unix.unlink (log ^ ".started");
  creation true;
  let _, err = run [ "assemble" ] 1 in
  assert (contains err "was created" && contains err "could not be prepared");
  write fake
    "#!/bin/sh\n\
     shift\n\
     case \"$1\" in version|info) exit 0;; *) exit 125;; esac\n";
  ignore (run [ "assemble" ] 1)

(* Dry runs list the configured hooks after the start. *)
let dry_run_hooks () =
  trusted ~text:hooked ();
  let out, err = run [ "assemble"; "-d" ] 0 in
  Alcotest.(check string) "err" "" err;
  assert (
    contains out
      "5. If the container is new or had never been started, run the \
       post_create hook:");
  assert (
    contains out
      "6. If the container was created or started, run the post_start hook:");
  assert (not (Sys.file_exists log))

(* A new container runs post_create then post_start, after the status line;
   a running one runs no hook; a failed hook returns its status and stops
   later hooks. *)
let hooks_after_creation () =
  trusted ~text:hooked ();
  creation false;
  let out, err = run [ "assemble" ] 0 in
  Alcotest.(check string) "err" "hook-output\nhook-output\n" err;
  Alcotest.(check string)
    "out" "Created and started example-dev-container\n" out;
  Alcotest.(check (list string))
    "hooks after creation" [ "created"; "started" ] (hooks ());
  let out, err = run [ "assemble" ] 0 in
  Alcotest.(check string) "out" "Already running: example-dev-container\n" out;
  Alcotest.(check string) "err" "" err;
  assert (hooks () = []);
  reset ();
  creation ~hook_status:3 false;
  let out, err = run [ "assemble" ] 3 in
  Alcotest.(check string)
    "out" "Created and started example-dev-container\n" out;
  Alcotest.(check string)
    "err"
    "hook-output\n\
     deco: post_create hook failed with exit status 3\n\
     deco: Container example-dev-container was left running.\n"
    err;
  Alcotest.(check (list string))
    "hooks before the failure" [ "created" ] (hooks ())

(* A stale image is reported on stderr, whether the container is created or
   already running, after the outcome and before any hook's output. *)
let stale_image () =
  let check name expected err =
    match String.split_on_char '\n' err with
    | warning :: rest ->
        assert (
          String.starts_with ~prefix:"deco: warning: image built " warning
          && String.ends_with
               ~suffix:" days ago; run 'deco refresh' to rebuild it" warning);
        Alcotest.(check string) name expected (String.concat "\n" rest)
    | [] -> assert false
  in
  trusted ~text:hooked ();
  creation ~image:old_image false;
  let out, err = run [ "assemble" ] 0 in
  Alcotest.(check string)
    "out" "Created and started example-dev-container\n" out;
  check "created" "hook-output\nhook-output\n" err;
  let out, err = run [ "assemble" ] 0 in
  Alcotest.(check string) "out" "Already running: example-dev-container\n" out;
  check "running" "" err;
  let _, err = run [ "assemble"; "-d" ] 0 in
  Alcotest.(check string) "dry run" "" err

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    ~argv:(Test_support.alcotest_argv 1)
    "assemble_cli"
    [
      ( "trust",
        [
          case "trust required" requires_trust;
          case "changed configuration" changed_configuration;
        ] );
      ( "assemble",
        [
          case "stale image" stale_image;
          case "help and dry run" help_and_dry_run;
          case "Podman unavailable" podman_unavailable;
          case "invalid configuration" invalid_configuration;
          case "existing container" existing_container;
          case "creation and failures" creation_failures;
        ] );
      ( "hooks",
        [
          case "in a dry run" dry_run_hooks;
          case "after creation" hooks_after_creation;
        ] );
    ]
