let rec cleanup path =
  if (Unix.lstat path).st_kind = Unix.S_DIR then (
    Array.iter
      (fun name -> cleanup (Filename.concat path name))
      (Sys.readdir path);
    Unix.rmdir path)
  else Unix.unlink path

let write path text =
  Out_channel.with_open_bin path (fun c -> output_string c text)

let binary = Unix.realpath Sys.argv.(1)

(* A temporary directory for the whole run, removed at exit. *)
let temp =
  let temp = Filename.temp_file "deco-cli-" "" in
  Unix.unlink temp;
  Unix.mkdir temp 0o700;
  at_exit (fun () -> cleanup temp);
  temp

(* The standard error of the last [run]. *)
let last_errors = ref ""

(* Run deco in CWD with ARGS, without Podman on PATH. Check the exit status,
   that output goes to the right stream, and that no ESC byte is written;
   return standard output. *)
let run ?(env = []) cwd args expected =
  let out = Filename.concat temp "stdout"
  and err = Filename.concat temp "stderr" in
  let fd path =
    Unix.openfile path [ Unix.O_CREAT; Unix.O_TRUNC; Unix.O_WRONLY ] 0o600
  in
  let stdout = fd out and stderr = fd err in
  let pid = Unix.fork () in
  (if pid = 0 then
     try
       Unix.chdir cwd;
       Unix.dup2 stdout Unix.stdout;
       Unix.dup2 stderr Unix.stderr;
       Unix.close stdout;
       Unix.close stderr;
       Unix.putenv "PATH" "/nonexistent";
       Unix.putenv "XDG_STATE_HOME" (temp ^ "/state");
       List.iter (fun (name, value) -> Unix.putenv name value) env;
       Unix.execv binary (Array.of_list (binary :: args))
     with _ -> Unix._exit 127);
  Unix.close stdout;
  Unix.close stderr;
  let _, status = Unix.waitpid [] pid in
  assert (status = Unix.WEXITED expected);
  let read p = In_channel.with_open_bin p In_channel.input_all in
  let output, errors = (read out, read err) in
  last_errors := errors;
  if String.contains output '\027' || String.contains errors '\027' then
    failwith
      (Printf.sprintf
         "Unexpected ESC byte: cwd=%S argv=[%s]\nstdout=%S\nstderr=%S" cwd
         (String.concat "; " (List.map (Printf.sprintf "%S") args))
         output errors);
  if expected = 0 then assert (errors = "")
  else assert (output = "" && errors <> "");
  output

let contains text fragment =
  let rec loop i =
    i + String.length fragment <= String.length text
    && (String.sub text i (String.length fragment) = fragment || loop (i + 1))
  in
  loop 0

(* Template names, init's output, and the trust state that trust --show
   reports for a project. *)
let names =
  [
    "alpine"; "debian"; "fedora"; "go"; "podman"; "python"; "rust"; "tumbleweed";
  ]

let initialized template root =
  Printf.sprintf
    "Initialized Deco configuration using template '%s' in %s.\nTrusted %s\n"
    template root root

let trust_state path =
  let show = run temp [ "trust"; "--show"; "--project-dir"; path ] 0 in
  List.find_map
    (fun line ->
      String.split_on_char ':' line |> function
      | [ "State"; value ] -> Some (String.trim value)
      | _ -> None)
    (String.split_on_char '\n' show)

(* A valid project in a root with spaces, with a nested directory, reset to
   the same files on every call: returns its root, config file, build
   directory and nested directory. *)
let project () =
  let mkdir path = if not (Sys.file_exists path) then Unix.mkdir path 0o700 in
  let root = Filename.concat temp "project with spaces" in
  mkdir root;
  let deco = Filename.concat root ".deco" in
  mkdir deco;
  let build = Filename.concat deco "build" in
  mkdir build;
  let file = Filename.concat deco "config.toml" in
  write file "project.name='demo'";
  write (Filename.concat build "Containerfile") "FROM scratch";
  let nested = Filename.concat root "validate" in
  mkdir nested;
  (root, file, build, nested)

(* deco exec needs a command after the -- separator: none, or a command
  without the separator, is a usage error. *)
let exec_usage () =
  ignore (run temp [ "exec"; "--help" ] 0);
  ignore (run temp [ "exec" ] 2);
  ignore (run temp [ "exec"; "echo" ] 2);
  ignore (run temp [ "exec"; "--" ] 2)

(* Styled terminals must not leak ANSI escapes into pipes. *)
let no_ansi_escapes () =
  List.iter
    (fun (args, expected) ->
      ignore (run ~env:[ ("TERM", "xterm") ] temp args expected))
    [
      ([ "frobnicate" ], 2);
      ([ "--help" ], 0);
      ([ "validate"; "--help" ], 0);
      ([ "exec"; "echo" ], 2);
      ([ "init"; "-t" ], 2);
    ]

(* init lists its templates; each one previews without writing anything, then
  initializes and trusts a project. *)
let templates () =
  let listing = run temp [ "init"; "--list-templates" ] 0 in
  Alcotest.(check string)
    "listing"
    "alpine      Alpine development container\n\
     debian      Debian development container\n\
     fedora      Fedora development container\n\
     go          Go development container\n\
     podman      Podman development container\n\
     python      Python uv development container\n\
     rust        Rust development container\n\
     tumbleweed  Tumbleweed development container\n"
    listing;
  List.iter
    (fun name ->
      let path = Filename.concat temp ("generated-" ^ name) in
      let preview = run temp [ "init"; path; "-t"; name; "-d" ] 0 in
      assert (
        contains preview "Runtime: Podman"
        && contains preview "Trust: approve the resulting .deco/\n"
        && contains preview "--- contents ---");
      assert (not (Sys.file_exists path));
      Alcotest.(check string)
        "init output"
        (initialized name
           (Filename.concat (Unix.realpath temp) ("generated-" ^ name)))
        (run temp [ "init"; path; "--template=" ^ name ] 0);
      Alcotest.(check (option string))
        "trust state after init" (Some "trusted") (trust_state path);
      let validation = run temp [ "validate"; "--project-dir"; path ] 0 in
      (* Every setting the templates enable is applied. *)
      assert (not (contains validation "Ignored planned settings"));
      List.iter
        (fun value -> assert (not (contains validation value)))
        [ "pasta"; "SYS_ADMIN"; "label=disable" ];
      let preview = run temp [ "assemble"; "-d"; "--project-dir"; path ] 0 in
      (* Security options are applied; settings still planned are not. *)
      let configured =
        let text =
          In_channel.with_open_bin
            (Filename.concat path ".deco/config.toml")
            In_channel.input_all
        in
        (Result.get_ok
           (Config.Resolve.apply
              (Result.get_ok (Config.Decode.from_string text))))
          .container
      in
      List.iter
        (fun (flag, values) ->
          List.iter
            (fun value -> assert (contains preview (flag ^ "=" ^ value)))
            values)
        [
          ("--device", configured.devices);
          ("--cap-add", configured.cap_add);
          ("--cap-drop", configured.cap_drop);
          ("--security-opt", configured.security_options);
        ];
      assert (contains preview "--privileged" = configured.privileged);
      (* Environment variables are applied, but previews hide values. *)
      List.iter
        (fun (name, value) ->
          assert (contains preview ("--env '" ^ name ^ "=<hidden>'"));
          assert (not (contains preview (name ^ "=" ^ value))))
        configured.environment;
      assert (contains preview "--env " = (configured.environment <> []));
      assert (contains preview "--env-file" = (configured.env_files <> []));
      (* Every template selects pasta networking, which is applied. *)
      assert (contains preview "--network=pasta");

      let file = Filename.concat path ".deco/config.toml" in
      let original = In_channel.with_open_bin file In_channel.input_all in
      ignore (run temp [ "init"; path ] 2);
      assert (In_channel.with_open_bin file In_channel.input_all = original);
      (* --replace approves all of .deco/, unrelated files included. *)
      let extra = Filename.concat path ".deco/notes" in
      write extra "unrelated\n";
      Alcotest.(check (option string))
        "trust state after a change" (Some "changed") (trust_state path);
      ignore (run temp [ "init"; path; "-R"; "-d" ] 0);
      Alcotest.(check (option string))
        "trust state after a dry run" (Some "changed") (trust_state path);
      Alcotest.(check string)
        "replace output"
        (initialized "debian"
           (Filename.concat (Unix.realpath temp) ("generated-" ^ name)))
        (run temp [ "init"; path; "-R" ] 0);
      Alcotest.(check (option string))
        "trust state after replacing" (Some "trusted") (trust_state path);
      Sys.remove extra)
    names

(* Invalid init arguments are usage errors. *)
let init_usage () =
  List.iter
    (fun args -> ignore (run temp ("init" :: args) 2))
    [
      [ "--list-templates"; "." ];
      [ "--list-templates"; "-t"; "debian" ];
      [ "--list-templates"; "-R" ];
      [ "--list-templates"; "-d" ];
      [ "--template"; "unknown" ];
      [ "--template"; "-V" ];
      [ "--templates"; "debian" ];
      [ "--project-dir"; temp ];
    ]

(* init with no arguments uses the debian template in the current directory,
  and the result validates. *)
let default_init () =
  let default_root = Filename.concat temp "default-init" in
  Unix.mkdir default_root 0o700;
  Alcotest.(check string)
    "init output"
    (initialized "debian" (Unix.realpath default_root))
    (run default_root [ "init" ] 0);
  ignore (run default_root [ "validate" ] 0)

(* A trust store that cannot be written leaves the files in place. *)
let unwritable_trust_store () =
  let unrecorded = Filename.concat temp "unrecorded" in
  let blocked = Filename.concat temp "blocked" in
  write blocked "";
  ignore
    (run ~env:[ ("XDG_STATE_HOME", blocked) ] temp [ "init"; unrecorded ] 1);
  assert (
    contains !last_errors
      ("deco: initialized Deco configuration using template 'debian' in "
     ^ Unix.realpath unrecorded ^ ", but could not trust it: "));
  assert (contains !last_errors "Run 'deco trust' to review and approve it.\n");
  assert (Sys.file_exists (Filename.concat unrecorded ".deco/config.toml"));
  Alcotest.(check (option string))
    "trust state without a store" (Some "untrusted") (trust_state unrecorded)

(* Roots are escaped in every line init prints; [run] rejects ESC. *)
let escaped_roots () =
  let hostile_parent = Filename.concat temp "esc\027[2J" in
  Unix.mkdir hostile_parent 0o700;
  let blocked = Filename.concat temp "blocked" in
  write blocked "";
  let hostile_root = Filename.concat hostile_parent "project" in
  let shown = Filename.concat (Unix.realpath temp) "esc\\x1b[2J/project" in
  assert (
    contains
      (run temp [ "init"; hostile_root; "-d" ] 0)
      ("Target: " ^ shown ^ "\n"));
  Alcotest.(check string)
    "init output"
    (initialized "debian" shown)
    (run temp [ "init"; hostile_root ] 0);
  let hostile_retry = Filename.concat hostile_parent "retry" in
  ignore
    (run ~env:[ ("XDG_STATE_HOME", blocked) ] temp [ "init"; hostile_retry ] 1);
  assert (
    contains !last_errors
      ("in "
      ^ Filename.concat (Unix.realpath temp) "esc\\x1b[2J/retry"
      ^ ", but could not trust it: "))

(* Ignored setting paths include author-chosen names, which are escaped
   like any other reported text; [run] rejects raw ESC bytes. *)
let escaped_setting_paths () =
  let hostile = Filename.concat temp "hostile" in
  Unix.mkdir hostile 0o700;
  Unix.mkdir (Filename.concat hostile ".deco") 0o700;
  Unix.mkdir (Filename.concat hostile ".deco/build") 0o700;
  Out_channel.with_open_bin
    (Filename.concat hostile ".deco/build/Containerfile") (fun c ->
      output_string c "FROM scratch\n");
  Out_channel.with_open_bin (Filename.concat hostile ".deco/config.toml")
    (fun c ->
      output_string c
        "[project]\n\
         name = 'hostile'\n\
         [container.environment]\n\
         \"x\\u001b[31my\" = 'true'\n");
  ignore (run temp [ "validate"; "--project-dir"; hostile ] 2);
  assert (contains !last_errors "container.environment.\"x\\027[31my\"")

(* A project directory whose name has spaces initializes and validates. *)
let spaced_project_name () =
  let spaced = Filename.concat temp "Another Project" in
  ignore (run temp [ "init"; spaced ] 0);
  ignore (run temp [ "validate"; "--project-dir"; spaced ] 0)

(* validate finds the project from its root, from a subdirectory or through
  --project-dir in every spelling, and changes nothing. *)
let validate_selection () =
  let root, file, _, nested = project () in
  let rec snapshot dir =
    Sys.readdir dir |> Array.to_list |> List.sort String.compare
    |> List.concat_map (fun name ->
        let path = Filename.concat dir name in
        if Sys.is_directory path then (path, "directory") :: snapshot path
        else [ (path, In_channel.with_open_bin path In_channel.input_all) ])
  in
  let before = snapshot root in
  let expected = "Configuration valid: " ^ Unix.realpath file ^ "\n" in
  List.iter
    (fun (cwd, args) ->
      Alcotest.(check string) "validate output" expected (run cwd args 0))
    [
      (root, [ "validate" ]);
      (nested, [ "validate" ]);
      (temp, [ "--project-dir"; root; "validate" ]);
      (temp, [ "validate"; "--project-dir"; root ]);
      (temp, [ "validate"; "--project-dir=" ^ root ]);
    ];
  assert (snapshot root = before)

(* Help goes to stdout for the root and each command, and does not mention
  Cmdliner's internal exit codes. *)
let help () =
  let root, _, _, _ = project () in
  List.iter
    (fun args -> ignore (run temp args 0))
    [
      [];
      [ "-h" ];
      [ "--help" ];
      [ "validate"; "--help" ];
      [ "--help=plain" ];
      [ "validate"; "--help=plain" ];
      [ "init"; "--help=plain" ];
    ];
  let root_help = run temp [ "--help=plain" ] 0 in
  let command_help = run temp [ "validate"; "--help=plain" ] 0 in
  assert (contains command_help "deco validate");
  assert (root_help <> command_help);
  List.iter
    (fun help ->
      List.iter
        (fun code -> assert (not (contains help code)))
        [ "123"; "124"; "125" ];
      assert (contains help "Invalid command usage"))
    [ root_help; command_help ];
  Alcotest.(check string)
    "help with a project" command_help
    (run temp [ "--project-dir"; root; "validate"; "-h" ] 0);
  Alcotest.(check string)
    "help before the command" command_help
    (run temp [ "-h"; "validate" ] 0)

(* Misplaced or repeated validate options are usage errors. *)
let validate_usage () =
  let root, _, _, _ = project () in
  ignore (run temp [ "validate"; "--"; "-h" ] 2);
  ignore (run temp [ "validate"; "--project-dir"; "-V" ] 2);
  ignore
    (run temp [ "validate"; "--project-dir"; root; "--project-dir"; root ] 2)

(* -V and --version print the version. *)
let version () =
  List.iter
    (fun args ->
      Alcotest.(check string) "version" (Sys.argv.(2) ^ "\n") (run temp args 0))
    [ [ "-V" ]; [ "--version" ] ]

(* Unknown commands, extra arguments, and options validate does not take are
  usage errors. *)
let usage_errors () =
  List.iter
    (fun args -> ignore (run temp args 2))
    [
      [ "bad" ];
      [ "validate"; "extra" ];
      [ "validate"; "--project-dir" ];
      [ "validate"; "--project" ];
      [ "validate"; "-p"; "demo"; "--project-dir"; "." ];
      [ "validate"; "--format=json" ];
      [ "validate"; "-v" ];
      [ "validate"; "--dry-run" ];
      [ "--project-dir"; "validate"; "validate" ];
    ]

(* Named selection needs Podman, which is not on PATH here. *)
let named_selection () =
  ignore (run temp [ "validate"; "--project"; "demo" ] 3);
  assert (contains !last_errors "Podman")

(* A --project-dir without .deco/config.toml is a configuration error. *)
let missing_configuration () =
  let root, _, _, nested = project () in
  ignore (run root [ "validate"; "--project-dir"; nested ] 2);
  Alcotest.(check string)
    "error"
    ("deco: Missing configuration: "
    ^ Filename.concat (Unix.realpath nested) ".deco/config.toml"
    ^ "\n")
    !last_errors

(* Each invalid configuration is reported under a header naming the file,
  with the setting path or position of each problem. *)
let invalid_configuration () =
  let root, file, build, _ = project () in
  List.iter
    (fun text ->
      write file text;
      ignore (run root [ "validate" ] 2))
    [
      "project = ";
      "project.name=1";
      "project.name='demo'\nimage.tag=''";
      "project.name='demo'\nuser.uid=1";
      "project.name='demo'\nbuild.containerfile='../../outside'";
    ];
  write file
    "project.name='demo'\nactions={}\nnetwork={}\nuser.mode='host-user'";
  ignore (run root [ "validate" ] 2);
  let header = "Invalid configuration: " ^ Unix.realpath file ^ "\n\n" in
  Alcotest.(check string)
    "error"
    (header
   ^ "  user.mode  Unsupported value \"host-user\" (expected one of: \
      \"keep-id\", \"image\", \"root\")\n")
    !last_errors;
  write file "project = ";
  ignore (run root [ "validate" ] 2);
  assert (contains !last_errors "  Line 1, column");
  write file "project.name='demo'\nbuild.args.'a.b'=1";
  ignore (run root [ "validate" ] 2);
  assert (contains !last_errors "  build.args.\"a.b\"  Expected a string");
  write file "project.name='demo'\nuser.mode='keep-id'";
  ignore (run root [ "validate" ] 2);
  assert (contains !last_errors "  user.name  Required for keep-id mode");
  assert (String.starts_with ~prefix:header !last_errors);
  write file "project.name='demo'";
  Unix.unlink (Filename.concat build "Containerfile");
  ignore (run root [ "validate" ] 2);
  assert (contains !last_errors "  build.containerfile  ");
  assert (
    String.starts_with
      ~prefix:("Host path check failed: " ^ Unix.realpath file ^ "\n\n")
      !last_errors);
  if Unix.geteuid () <> 0 then (
    Unix.chmod file 0;
    Fun.protect
      ~finally:(fun () -> Unix.chmod file 0o600)
      (fun () ->
        ignore (run root [ "validate" ] 2);
        assert (
          String.starts_with
            ~prefix:("Cannot read configuration: " ^ file ^ "\n\n  ")
            !last_errors)))

let () =
  let case name f = Alcotest.test_case name `Quick f in
  (* Arguments after the binary and the version are for Alcotest. *)
  let argv =
    Array.append
      [| Sys.argv.(0) |]
      (Array.sub Sys.argv 3 (Array.length Sys.argv - 3))
  in
  Alcotest.run ~argv "cli"
    [
      ( "output",
        [
          case "no ANSI escapes" no_ansi_escapes;
          case "help" help;
          case "version" version;
          case "usage errors" usage_errors;
        ] );
      ("exec", [ case "usage" exec_usage ]);
      ( "init",
        [
          case "templates" templates;
          case "usage" init_usage;
          case "default template" default_init;
          case "unwritable trust store" unwritable_trust_store;
          case "escaped roots" escaped_roots;
          case "name with spaces" spaced_project_name;
        ] );
      ( "validate",
        [
          case "project selection" validate_selection;
          case "usage" validate_usage;
          case "named selection" named_selection;
          case "missing configuration" missing_configuration;
          case "invalid configuration" invalid_configuration;
          case "escaped setting paths" escaped_setting_paths;
        ] );
    ]
