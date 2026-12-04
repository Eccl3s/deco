(* CLI tests for shell completion: the candidates the binary reports, and the
   Bash script that asks for them. Requests use Cmdliner's completion protocol
   against the real binary, so a Cmdliner release that changes it fails here. *)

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

let () =
  check [ "--__complete=st" ] [ "start"; "stop" ];
  (* Global options before the command do not hide the commands. *)
  check [ "-p"; "zeta"; "--__complete=st" ] [ "start"; "stop" ];
  check [ "--format"; "json"; "--__complete=li" ] [ "list" ];
  check [ "list"; "--format"; "--__complete=" ] [ "human"; "json" ];
  (* The container command of exec has no candidates, and is not an error. *)
  check [ "exec"; "--"; "ls"; "--__complete=" ] []

let write p s = Out_channel.with_open_bin p (fun c -> output_string c s)

let rec cleanup p =
  if (Unix.lstat p).st_kind = Unix.S_DIR then (
    Array.iter (fun n -> cleanup (Filename.concat p n)) (Sys.readdir p);
    Unix.rmdir p)
  else Unix.unlink p

(* Exit status and combined output of a command. *)
let run ?env program args =
  let read, write = Unix.pipe ~cloexec:true () in
  let argv = Array.of_list (program :: args) in
  let pid =
    match env with
    | None -> Unix.create_process program argv Unix.stdin write write
    | Some env ->
        Unix.create_process_env program argv env Unix.stdin write write
  in
  Unix.close write;
  let output = In_channel.input_all (Unix.in_channel_of_descr read) in
  Unix.close read;
  let _, status = Unix.waitpid [] pid in
  (status, output)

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

let () =
  let temp = Filename.temp_file "deco-completion-cli" "" in
  Unix.unlink temp;
  Unix.mkdir temp 0o700;
  Fun.protect
    ~finally:(fun () -> cleanup temp)
    (fun () ->
      (* No project in any parent, and no Podman on PATH. *)
      Unix.chdir temp;
      let env = [| "PATH=/nonexistent"; "HOME=" ^ temp |] in
      let completion args = run ~env binary ("completion" :: args) in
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
        ];
      let script_path = temp ^ "/deco.bash" in
      write script_path script;
      (* Fake Podman: lists $DECO_TEST_LISTING, or fails with a message when it
         is unset. Selecting a project by name also checks the version. *)
      let podman = temp ^ "/podman" in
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
      Unix.chmod podman 0o700;
      let inherited =
        List.filter
          (fun entry -> not (String.starts_with ~prefix:"PATH=" entry))
          (Array.to_list (Unix.environment ()))
      in
      let complete ?(deco = binary) ?(breaks = " \t\n\"'><=;|&(:")
          ?(listing = "") words expected =
        let env =
          Array.of_list
            (("PATH=" ^ temp ^ ":" ^ Sys.getenv "PATH")
            :: ("DECO_TEST_LISTING=" ^ listing)
            :: inherited)
        in
        let status, output =
          run ~env "bash"
            ([ "--norc"; "--noprofile"; "-c"; driver; "bash" ]
            @ [ script_path; breaks; deco ]
            @ words)
        in
        let actual =
          String.split_on_char '\n' output
          |> List.filter (( <> ) "")
          |> List.sort String.compare
        in
        if status <> Unix.WEXITED 0 || actual <> expected then
          failwith
            (Printf.sprintf "deco %s: expected [%s], got:\n%s"
               (String.concat " " words)
               (String.concat "; " expected)
               output)
      in
      complete [ "st" ] [ "start"; "stop" ];
      complete [ "-p"; "zeta"; "st" ] [ "start"; "stop" ];
      complete [ "completion"; "" ] [ "bash" ];
      complete [ "unknown"; "x" ] [];
      (* Options are offered only after a dash. *)
      complete [ "validate"; "" ] [];
      complete [ "validate"; "--pro" ] [ "--project"; "--project-dir" ];
      (* Option values, separate and joined. Bash replaces only the part after
         "=" when that is a word break, and the whole word otherwise. *)
      complete [ "list"; "--format"; "" ] [ "human"; "json" ];
      complete [ "list"; "--format"; "=" ] [ "human"; "json" ];
      complete [ "list"; "--format"; "="; "j" ] [ "json" ];
      complete ~breaks:" \t\n" [ "list"; "--format=j" ] [ "--format=json" ];
      complete [ "--format"; "="; "json"; "li" ] [ "list" ];
      (* Directories, including in the arguments of the real commands. *)
      let dirs = [ "compopt -o dirnames" ] in
      complete [ "init"; "src" ] dirs;
      complete [ "init"; "" ] dirs;
      complete [ "--project-dir"; "src" ] dirs;
      complete [ "validate"; "--project-dir"; "src" ] dirs;
      complete [ "validate"; "--project-dir"; "=" ] dirs;
      complete [ "validate"; "--project-dir"; "="; "src" ] dirs;
      (* Built-in templates. test_cli checks the full list. *)
      complete [ "init"; "-t"; "p" ] [ "podman"; "python" ];
      complete [ "init"; "--template"; "="; "de" ] [ "debian" ];
      complete [ "init"; "-tru" ] [ "-trust" ];
      complete [ "init"; "-t"; "go"; "src" ] dirs;
      (* Project names, before and after the command, from the labels of managed
         containers. Labels that are not project names are not offered, nor are
         projects without an absolute root. *)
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
      complete ~listing [ "list"; "-p"; "" ] [];
      (* A failing Podman gives nothing, and neither does a missing one. The
         request is made directly, so errors would be seen. *)
      complete [ "-p"; "" ] [];
      List.iter
        (fun path ->
          let env = [| "PATH=" ^ path; "HOME=" ^ temp |] in
          let response =
            run ~env binary [ "--__complete"; "-p"; "--__complete=" ]
          in
          assert (response = (Unix.WEXITED 0, "1\n")))
        [ "/nonexistent"; temp ];
      (* Action names, from the project that deco run would use. The project is
         not trusted, and Podman is needed only for -p. *)
      let project name config =
        let root = temp ^ "/" ^ name in
        List.iter
          (fun p -> Unix.mkdir p 0o700)
          [ root; root ^ "/.deco"; root ^ "/.deco/build"; root ^ "/sub" ];
        write (root ^ "/.deco/build/Containerfile") "FROM scratch\n";
        write (root ^ "/.deco/config.toml") config;
        root
      in
      let here =
        project "here"
          "[project]\n\
           name='here'\n\
           [actions]\n\
           test='make test'\n\
           build='make'\n\
           bench='make bench'\n"
      in
      let other =
        project "my other"
          "[project]\n\
           name='other'\n\
           [actions]\n\
           deploy='make deploy'\n\
           backup='make backup'\n"
      in
      let invalid =
        project "invalid"
          "[project]\nname='invalid'\nunknown=1\n[actions]\nbuild='make'\n"
      in
      let listing =
        Printf.sprintf
          {|[{"Id":"c1","Names":["c1"],"State":"exited","Image":"","ImageID":"","Labels":{"dev.deco.managed":"true","dev.deco.project":"other","dev.deco.project-root":"%s"}}]|}
          other
      in
      List.iter
        (fun directory ->
          Unix.chdir directory;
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
        [ here; here ^ "/sub" ];
      Unix.chdir temp;
      (* No project, an invalid one, conflicting options, an unknown name and an
         unusable Podman all give nothing. The requests are made directly, so
         errors would be seen. *)
      List.iter
        (fun (path, args) ->
          let env =
            [| "PATH=" ^ path; "HOME=" ^ temp; "DECO_TEST_LISTING=" ^ listing |]
          in
          let response =
            run ~env binary (("--__complete" :: args) @ [ "--__complete=b" ])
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
        ];
      (* Combined flags cannot be extended, and must not be replaced. *)
      complete [ "stop"; "-dp" ] [];
      (* The container command and redirections complete filenames. *)
      complete [ "exec"; "--"; "cat"; "sr" ] [ "compopt -o default" ];
      complete [ "list"; ">"; "ou" ] [ "compopt -o default" ];
      (* Typed words are never evaluated. *)
      complete [ "-p"; "$(touch evaluated)"; "st" ] [ "start"; "stop" ];
      complete [ "`touch evaluated`" ] [];
      assert (not (Sys.file_exists (temp ^ "/evaluated")));
      (* Fake deco programs: directives, glued short options, errors and other
         protocol versions. *)
      let fake body =
        let path = temp ^ "/fake" in
        write path ("#!/bin/sh\n" ^ body);
        Unix.chmod path 0o700;
        path
      in
      let deco = fake "printf '1\\ndirs\\nfiles\\n'\n" in
      complete ~deco [ "init"; "" ]
        [ "compopt -o default"; "compopt -o dirnames" ];
      let deco =
        fake
          "printf '1\\nmessage\\nitem\\nno\\nmessage-end\\n'\n\
           printf 'group\\nValues\\nitem\\nzeta\\nitem\\nitem-end\\n'\n"
      in
      complete ~deco [ "stop"; "-pze" ] [ "-pzeta" ];
      complete ~deco [ "stop"; "-p"; "ze" ] [ "zeta" ];
      (* Quotes are removed from words before they are passed on. *)
      let arguments = temp ^ "/arguments" in
      let deco =
        fake (Printf.sprintf "printf '%%s\\n' \"$@\" > '%s'\n" arguments)
      in
      List.iter
        (fun (words, expected) ->
          complete ~deco words [];
          let actual =
            In_channel.with_open_bin arguments In_channel.input_lines
          in
          if actual <> "--__complete" :: expected then
            failwith
              (String.concat " " words ^ ": got " ^ String.concat "; " actual))
        [
          ( [ "--project-dir"; {|"my dir"|}; "run"; "" ],
            [ "--project-dir"; "my dir"; "run"; "--__complete=" ] );
          ( [ "--project-dir"; "="; {|'my dir'|}; "run"; "b" ],
            [ "--project-dir=my dir"; "run"; "--__complete=b" ] );
          ( [ {|my\ dir|}; {|"a\"b\c"|}; {|'a\b'"'"|}; "" ],
            [ "my dir"; {|a"b\c|}; {|a\b'|}; "--__complete=" ] );
          ( [ "~/src"; {|"~/src"|}; "$HOME"; {|"ze|} ],
            [ Sys.getenv "HOME" ^ "/src"; "~/src"; "$HOME"; "--__complete=ze" ]
          );
        ];
      let deco = fake "echo broken >&2\nexit 1\n" in
      complete ~deco [ "" ] [];
      let deco = fake "printf '2\\nitem\\nzeta\\nitem-end\\n'\n" in
      complete ~deco [ "" ] [];
      complete ~deco:(temp ^ "/missing") [ "" ] [])
