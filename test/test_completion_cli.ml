(* CLI tests for shell completion: the candidates the binary reports, and the
   Bash script that asks for them. Requests use Cmdliner's completion protocol
   against the real binary, so a Cmdliner release that changes it fails here. *)

open Test_support

let binary = Unix.realpath Sys.argv.(1)

(* The output lines of a completion request, which must succeed. *)
let request args =
  let command = Array.of_list (binary :: "--__complete" :: args) in
  let channel = Unix.open_process_args_in binary command in
  let lines = In_channel.input_lines channel in
  if Unix.close_process_in channel <> Unix.WEXITED 0 then
    failwith (String.concat " " args ^ ": expected exit 0");
  lines

(* The candidates in a response: each follows an [item] line. *)
let rec candidates = function
  | "item" :: name :: rest -> name :: candidates rest
  | _ :: rest -> candidates rest
  | [] -> []

let check args expected =
  let lines = request args in
  let actual = List.sort String.compare (candidates lines) in
  if List.hd lines <> "1" || actual <> expected then
    failwith
      (Printf.sprintf "%s: expected [%s], got:\n%s" (String.concat " " args)
         (String.concat "; " expected)
         (String.concat "\n" lines))

(* Candidates from the binary itself. *)
let binary_candidates () =
  check [ "--__complete=st" ] [ "start"; "stop" ];
  (* Global options before the command do not hide the commands. *)
  check [ "-p"; "zeta"; "--__complete=st" ] [ "start"; "stop" ];
  check [ "--format"; "json"; "--__complete=li" ] [ "list" ];
  check [ "list"; "--format"; "--__complete=" ] [ "human"; "json" ];
  (* The container command of exec has no candidates, and is not an error. *)
  check [ "exec"; "--"; "ls"; "--__complete=" ] []

(* Exit status and output of PROGRAM, run in CWD with exactly the
   environment ENV: standard output followed by standard error, so anything
   written to either is seen. *)
let run ?cwd ~env program args =
  let env =
    List.map
      (fun entry ->
        match String.index_opt entry '=' with
        | Some i ->
            ( String.sub entry 0 i,
              String.sub entry (i + 1) (String.length entry - i - 1) )
        | None -> (entry, ""))
      (Array.to_list env)
  in
  let { status; stdout; stderr } =
    Test_support.run ?cwd ~unset:[ "*" ] ~env program args
  in
  (status, stdout ^ stderr)

(* Calls the completion function as Bash would, with the cursor at the end of
   the last word. The words are given as Bash splits them. compopt only works
   during a real completion, so it is replaced by one that reports its
   arguments. *)
let driver =
  {|source "$1"
COMP_WORDBREAKS=$2
shift 2
compopt() { printf 'compopt %s\n' "$*"; }
COMP_WORDS=("$@")
COMP_CWORD=$(($# - 1))
cur=${COMP_WORDS[COMP_CWORD]}
if [[ $cur == = ]]; then cur=; fi
_deco "$1" "$cur" "${COMP_WORDS[COMP_CWORD - 1]}"
for reply in "${COMPREPLY[@]}"; do printf '%s\n' "$reply"; done
|}

(* A directory with no project in any parent; children run in it. *)
let temp = temp_dir "deco-completion-cli"
let script_path = temp ^ "/deco.bash"

(* Fake Podman: lists $DECO_TEST_LISTING, or fails with a message when it is
   unset. Selecting a project by name also checks the version. *)
let podman = temp ^ "/podman"

let () =
  write podman
    {|#!/bin/sh
case "$*" in
  *version) exit 0 ;;
  *'container ls'*) ;;
  *) echo "unexpected: $*" >&2; exit 99 ;;
esac
if [ -z "$DECO_TEST_LISTING" ]; then echo broken; echo broken >&2; exit 125; fi
printf '%s' "$DECO_TEST_LISTING"
|};
  Unix.chmod podman 0o700

(* A deco completion request in [temp], with only PATH and HOME set and no
   Podman on PATH. *)
let completion args =
  run ~cwd:temp
    ~env:[| "PATH=/nonexistent"; "HOME=" ^ temp |]
    binary ("completion" :: args)

(* The Bash script, written by deco completion bash the first time it is
   needed. *)
let script () =
  if not (Sys.file_exists script_path) then begin
    let status, script = completion [ "bash" ] in
    assert (status = Unix.WEXITED 0);
    write script_path script
  end;
  script_path

(* Complete WORDS in Bash, in CWD, with the fake Podman first on PATH, and
   check the candidates, sorted. *)
let complete ?(cwd = temp) ?(deco = binary) ?(breaks = " \t\n\"'><=;|&(:")
    ?(listing = "") words expected =
  let env =
    Array.of_list
      (("PATH=" ^ temp ^ ":" ^ Sys.getenv "PATH")
      :: ("DECO_TEST_LISTING=" ^ listing)
      :: List.filter
           (fun entry -> not (String.starts_with ~prefix:"PATH=" entry))
           (Array.to_list (Unix.environment ())))
  in
  let status, output =
    run ~cwd ~env "bash"
      ([ "--norc"; "--noprofile"; "-c"; driver; "bash" ]
      @ [ script (); breaks; deco ]
      @ words)
  in
  let actual =
    String.split_on_char '\n' output
    |> List.filter (( <> ) "")
    |> List.sort String.compare
  in
  if status <> Unix.WEXITED 0 || actual <> expected then
    failwith
      (Printf.sprintf "deco %s: expected [%s], got (%s):\n%s"
         (String.concat " " words)
         (String.concat "; " expected)
         (match status with
         | Unix.WEXITED n -> Printf.sprintf "exit %d" n
         | Unix.WSIGNALED n -> Printf.sprintf "signal %d" n
         | Unix.WSTOPPED n -> Printf.sprintf "stopped %d" n)
         output)

(* What deco completes with directory names. *)
let dirs = [ "compopt -o dirnames" ]

(* A project NAME in [temp] with CONFIG and a subdirectory; never trusted. *)
let project name config =
  let root = temp ^ "/" ^ name in
  List.iter
    (fun p -> Unix.mkdir p 0o700)
    [ root; root ^ "/.deco"; root ^ "/.deco/build"; root ^ "/sub" ];
  write (root ^ "/.deco/build/Containerfile") "FROM scratch\n";
  write (root ^ "/.deco/config.toml") config;
  root

(* Projects with actions, and an invalid one. *)
let here =
  project "here"
    "[project]\n\
     name='here'\n\
     [actions]\n\
     test='make test'\n\
     build='make'\n\
     bench='make bench'\n"

let other =
  project "my other"
    "[project]\n\
     name='other'\n\
     [actions]\n\
     deploy='make deploy'\n\
     backup='make backup'\n"

let invalid =
  project "invalid"
    "[project]\nname='invalid'\nunknown=1\n[actions]\nbuild='make'\n"

(* A listing with a container of the project "other". *)
let actions_listing =
  Printf.sprintf
    {|[{"Id":"c1","Names":["c1"],"State":"exited","Image":"","ImageID":"","Labels":{"dev.deco.managed":"true","dev.deco.project":"other","dev.deco.project-root":"%s"}}]|}
    other

(* A fake deco program running BODY. *)
let fake body =
  let path = temp ^ "/fake" in
  write path ("#!/bin/sh\n" ^ body);
  Unix.chmod path 0o700;
  path

(* deco completion prints the script, and takes exactly one shell. *)
let completion_script () =
  let status, script = completion [ "bash" ] in
  assert (status = Unix.WEXITED 0);
  assert (String.ends_with ~suffix:"\ncomplete -F _deco deco\n" script);
  List.iter
    (fun args -> assert (fst (completion args) = Unix.WEXITED 2))
    [
      [];
      [ "zsh" ];
      [ "bash"; "bash" ];
      [ "bash"; "-p"; "zeta" ];
      [ "bash"; "--project-dir"; temp ];
    ]

(* Commands, also after a global option; nothing for an unknown command. *)
let commands () =
  complete [ "st" ] [ "start"; "stop" ];
  complete [ "-p"; "zeta"; "st" ] [ "start"; "stop" ];
  complete [ "completion"; "" ] [ "bash" ];
  complete [ "unknown"; "x" ] []

(* Options are offered only after a dash. *)
let options () =
  complete [ "validate"; "" ] [];
  complete [ "validate"; "--pro" ] [ "--project"; "--project-dir" ]

(* Option values, separate and joined. Bash replaces only the part after
  "=" when that is a word break, and the whole word otherwise. *)
let option_values () =
  complete [ "list"; "--format"; "" ] [ "human"; "json" ];
  complete [ "list"; "--format"; "=" ] [ "human"; "json" ];
  complete [ "list"; "--format"; "="; "j" ] [ "json" ];
  complete ~breaks:" \t\n" [ "list"; "--format=j" ] [ "--format=json" ];
  complete [ "--format"; "="; "json"; "li" ] [ "list" ]

(* Directories, including in the arguments of the real commands. *)
let directories () =
  complete [ "init"; "src" ] dirs;
  complete [ "init"; "" ] dirs;
  complete [ "--project-dir"; "src" ] dirs;
  complete [ "validate"; "--project-dir"; "src" ] dirs;
  complete [ "validate"; "--project-dir"; "=" ] dirs;
  complete [ "validate"; "--project-dir"; "="; "src" ] dirs

(* Built-in templates. test_cli checks the full list. *)
let templates () =
  complete [ "init"; "-t"; "p" ] [ "podman"; "python" ];
  complete [ "init"; "--template"; "="; "de" ] [ "debian" ];
  complete [ "init"; "-tru" ] [ "-trust" ];
  complete [ "init"; "-t"; "go"; "src" ] dirs

(* Project names, before and after the command, from the labels of managed
  containers. Labels that are not project names are not offered, nor are
  projects without an absolute root. *)
let project_names () =
  let listing =
    let container (id, project, root) =
      Printf.sprintf
        {|{"Id":"%s","Names":["%s"],"State":"exited","Image":"","ImageID":"","Labels":{"dev.deco.managed":"true","dev.deco.project":"%s"%s}}|}
        id id project
        (match root with
        | None -> ""
        | Some root -> Printf.sprintf {|,"dev.deco.project-root":"%s"|} root)
    in
    [
      ("c1", "zeta", Some "/src/zeta");
      ("c2", "alpha", Some "/src/alpha");
      ("c3", "zeal", Some "/src/zeal");
      ("c4", "ze $(id)", Some "/src/ze");
      ("c5", "zero", None);
      ("c6", "zest", Some "src/zest");
    ]
    |> List.map container |> String.concat "," |> Printf.sprintf "[%s]"
  in
  complete ~listing [ "-p"; "" ] [ "alpha"; "zeal"; "zeta" ];
  complete ~listing [ "-p"; "ze" ] [ "zeal"; "zeta" ];
  complete ~listing [ "--project"; "a" ] [ "alpha" ];
  complete ~listing [ "stop"; "-p"; "ze" ] [ "zeal"; "zeta" ];
  complete ~listing [ "stop"; "-pze" ] [ "-pzeal"; "-pzeta" ];
  complete ~listing [ "stop"; "--project"; "=" ] [ "alpha"; "zeal"; "zeta" ];
  complete ~listing [ "--project"; "="; "a" ] [ "alpha" ];
  complete ~listing [ "list"; "-p"; "" ] []

(* A failing Podman gives nothing, and neither does a missing one. The
  request is made directly, so errors would be seen. *)
let failing_podman () =
  complete [ "-p"; "" ] [];
  List.iter
    (fun path ->
      let env = [| "PATH=" ^ path; "HOME=" ^ temp |] in
      let response =
        run ~cwd:temp ~env binary [ "--__complete"; "-p"; "--__complete=" ]
      in
      assert (response = (Unix.WEXITED 0, "1\n")))
    [ "/nonexistent"; temp ]

(* Action names, from the project that deco run would use. The project is
  not trusted, and Podman is needed only for -p. *)
let action_names () =
  let listing = actions_listing in
  List.iter
    (fun directory ->
      let complete = complete ~cwd:directory in
      complete [ "run"; "" ] [ "bench"; "build"; "test" ];
      complete [ "run"; "b" ] [ "bench"; "build" ];
      complete [ "run"; "-d"; "t" ] [ "test" ];
      complete [ "run"; "build"; "" ] [];
      complete
        [ "run"; "--project-dir"; {|"|} ^ other ^ {|"|}; "" ]
        [ "backup"; "deploy" ];
      complete
        [ "--project-dir"; "="; "../my\\ other"; "run"; "" ]
        (if directory = here then [ "backup"; "deploy" ] else []);
      complete ~listing [ "-p"; "other"; "run"; "" ] [ "backup"; "deploy" ];
      complete ~listing [ "run"; "-p"; "other"; "d" ] [ "deploy" ])
    [ here; here ^ "/sub" ]

(* No project, an invalid one, conflicting options, an unknown name and an
  unusable Podman all give nothing. The requests are made directly, so
  errors would be seen. *)
let nothing_without_project () =
  let listing = actions_listing in
  List.iter
    (fun (path, args) ->
      let env =
        [| "PATH=" ^ path; "HOME=" ^ temp; "DECO_TEST_LISTING=" ^ listing |]
      in
      let response =
        run ~cwd:temp ~env binary
          (("--__complete" :: args) @ [ "--__complete=b" ])
      in
      if response <> (Unix.WEXITED 0, "1\n") then
        failwith (String.concat " " args ^ ": " ^ snd response))
    [
      ("/nonexistent", [ "run" ]);
      ("/nonexistent", [ "run"; "--project-dir"; temp ]);
      ("/nonexistent", [ "run"; "--project-dir"; invalid ]);
      ("/nonexistent", [ "run"; "--project-dir"; temp ^ "/missing" ]);
      ("/nonexistent", [ "run"; "-p"; "other" ]);
      (temp, [ "run"; "-p"; "unknown" ]);
      (temp, [ "run"; "-p"; "other"; "--project-dir"; here ]);
    ]

(* Combined flags cannot be extended, and must not be replaced. *)
let combined_flags () = complete [ "stop"; "-dp" ] []

(* The container command and redirections complete filenames. *)
let filenames () =
  complete [ "exec"; "--"; "cat"; "sr" ] [ "compopt -o default" ];
  complete [ "list"; ">"; "ou" ] [ "compopt -o default" ]

(* Typed words are never evaluated. *)
let never_evaluated () =
  complete [ "-p"; "$(touch evaluated)"; "st" ] [ "start"; "stop" ];
  complete [ "`touch evaluated`" ] [];
  assert (not (Sys.file_exists (temp ^ "/evaluated")))

(* Fake deco programs: directives, glued short options, errors and other
  protocol versions. *)
let fake_programs () =
  let deco = fake "printf '1\\ndirs\\nfiles\\n'\n" in
  complete ~deco [ "init"; "" ] [ "compopt -o default"; "compopt -o dirnames" ];
  let deco =
    fake
      "printf '1\\nmessage\\nitem\\nno\\nmessage-end\\n'\n\
       printf 'group\\nValues\\nitem\\nzeta\\nitem\\nitem-end\\n'\n"
  in
  complete ~deco [ "stop"; "-pze" ] [ "-pzeta" ];
  complete ~deco [ "stop"; "-p"; "ze" ] [ "zeta" ];
  let deco = fake "echo broken >&2\nexit 1\n" in
  complete ~deco [ "" ] [];
  let deco = fake "printf '2\\nitem\\nzeta\\nitem-end\\n'\n" in
  complete ~deco [ "" ] [];
  complete ~deco:(temp ^ "/missing") [ "" ] []

(* Quotes are removed from words before they are passed on. *)
let quotes_removed () =
  let arguments = temp ^ "/arguments" in
  let deco =
    fake (Printf.sprintf "printf '%%s\\n' \"$@\" > '%s'\n" arguments)
  in
  List.iter
    (fun (words, expected) ->
      complete ~deco words [];
      let actual = In_channel.with_open_bin arguments In_channel.input_lines in
      if actual <> "--__complete" :: expected then
        failwith (String.concat " " words ^ ": got " ^ String.concat "; " actual))
    [
      ( [ "--project-dir"; {|"my dir"|}; "run"; "" ],
        [ "--project-dir"; "my dir"; "run"; "--__complete=" ] );
      ( [ "--project-dir"; "="; {|'my dir'|}; "run"; "b" ],
        [ "--project-dir=my dir"; "run"; "--__complete=b" ] );
      ( [ {|my\ dir|}; {|"a\"b\c"|}; {|'a\b'"'"|}; "" ],
        [ "my dir"; {|a"b\c|}; {|a\b'|}; "--__complete=" ] );
      ( [ "~/src"; {|"~/src"|}; "$HOME"; {|"ze|} ],
        [ Sys.getenv "HOME" ^ "/src"; "~/src"; "$HOME"; "--__complete=ze" ] );
    ]

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    ~argv:(Test_support.alcotest_argv 1)
    "completion_cli"
    [
      ( "completion",
        [
          case "candidates from the binary" binary_candidates;
          case "completion script" completion_script;
          case "commands" commands;
          case "options" options;
          case "option values" option_values;
          case "directories" directories;
          case "templates" templates;
          case "project names" project_names;
          case "failing Podman" failing_podman;
          case "action names" action_names;
          case "nothing without a project" nothing_without_project;
          case "combined flags" combined_flags;
          case "filenames" filenames;
          case "never evaluated" never_evaluated;
          case "fake programs" fake_programs;
          case "quotes removed" quotes_removed;
        ] );
    ]
