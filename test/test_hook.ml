open Deco

let load ?(identity = User_identity.Image) text =
  let source = Result.get_ok (Config.Decode.from_string text) in
  let effective = Result.get_ok (Config.Resolve.apply source) in
  ({
     ignored_paths = [];
     contents = "";
     project = { root = "/project"; config_path = "/project/.deco/config.toml" };
     source;
     effective;
     host_paths =
       {
         build_context = "/project/.deco/build";
         containerfile = "/project/.deco/build/Containerfile";
         workspace_source = None;
         env_files = [];
         protected = [];
         deco_protection = Not_applicable;
         git_protection = Not_applicable;
         volume_sources = [];
       };
     identity;
   }
    : Config_loader.t)

let keep_id =
  User_identity.Keep_id
    {
      name = "dev";
      host = { uid = 1000; gid = 1000 };
      container = { uid = 1000; gid = 1000 };
    }

(* Configurations shared by the cases: image mode without a workdir, root
   mode, and keep-id with a workdir and a custom shell. *)
let plain = load "project.name='example'\nhooks.post_start='echo ready'\n"

let root =
  load ~identity:User_identity.Root
    "project.name='example'\nuser.mode='root'\nhooks.post_start='id'\n"

let configured =
  load ~identity:keep_id
    "project.name='example'\n\
     user={mode='keep-id',name='dev'}\n\
     container={workdir='/workspace',shell='/bin/bash'}\n\
     hooks.pre_stop='make clean'\n"

let ok status = Ok { Process.status; stdout = ""; stderr = "" }

(* A runner returning [result] that records each argv in [calls]. *)
let recorder () =
  let calls = ref [] in
  let runner result argv =
    calls := argv :: !calls;
    result
  in
  (calls, runner)

let labels identity =
  [
    ("dev.deco.managed", "true");
    ("dev.deco.project", "example");
    ("dev.deco.project-root", "/project");
  ]
  @
  match identity with
  | None -> []
  | Some v -> [ ("dev.deco.user-identity", v) ]

let container ?(user = "dev") ?(workdir = "/workspace")
    ?(identity = Some "uid:1000,gid:1000") () : Podman.container =
  {
    id = "cid";
    labels = labels identity;
    state = "running";
    image_id = "old-image";
    user;
    userns = "";
    workdir;
    init = false;
    mounts = [];
    created = None;
  }

let check = Container_runtime.hook_incompatibilities configured

(* Names follow the configuration keys. *)
let names () =
  Alcotest.(check (list string))
    "names"
    [ "post_create"; "post_start"; "pre_enter"; "pre_stop" ]
    (List.map Hook.to_string
       [ Hook.Post_create; Post_start; Pre_enter; Pre_stop ])

(* Image mode without a workdir: no --user, no --workdir, no stdin, no TTY. *)
let image_mode () =
  Alcotest.(check (option string))
    "configured hook" (Some "echo ready")
    (Hook.configured plain Hook.Post_start);
  assert (Hook.configured plain Hook.Post_create = None);
  assert (Hook.command plain Hook.Pre_stop = None);
  let command = Option.get (Hook.command plain Hook.Post_start) in
  assert (
    command
    = Command_plan.
        [
          Literal "podman";
          Literal "--remote=false";
          Literal "exec";
          Literal "--";
          Container_id;
          Literal "sh";
          Literal "-c";
          Literal "echo ready";
        ]);
  assert (
    Hook.render_step ~condition:"If the container was started" Hook.Post_start
      command
    = "If the container was started, run the post_start hook:\n"
      ^ Command_plan.render_multiline command);
  let escaped =
    load "project.name='example'\nhooks.post_start=\"printf '\\u001b[2J'\"\n"
  in
  assert (
    not
      (String.contains
         (Hook.render_step ~condition:"If" Hook.Post_start
            (Option.get (Hook.command escaped Hook.Post_start)))
         '\027'))

(* Root mode runs hooks as 0:0. *)
let root_mode () =
  assert (
    Option.get (Hook.command root Hook.Post_start)
    = Command_plan.
        [
          Literal "podman";
          Literal "--remote=false";
          Literal "exec";
          Literal "--user";
          Literal "0:0";
          Literal "--";
          Container_id;
          Literal "sh";
          Literal "-c";
          Literal "id";
        ])

(* keep-id with a workdir and a custom shell. *)
let keep_id_run () =
  let calls, runner = recorder () in
  assert (
    Hook.run
      ~run:(runner (ok (Unix.WEXITED 0)))
      configured ~container_id:"cid" Hook.Pre_stop
    = Ok ());
  assert (
    !calls
    = [
        [
          "podman";
          "--remote=false";
          "exec";
          "--user";
          "dev";
          "--workdir";
          "/workspace";
          "--";
          "cid";
          "/bin/bash";
          "-c";
          "make clean";
        ];
      ]);
  assert (
    Command_plan.resolve ~image_id:"" ~container_id:"cid"
      (Option.get (Hook.command configured Hook.Pre_stop))
    = List.hd !calls)

(* An unconfigured hook runs nothing. *)
let unconfigured () =
  let calls, runner = recorder () in
  assert (
    Hook.run
      ~run:(runner (ok (Unix.WEXITED 0)))
      configured ~container_id:"cid" Hook.Post_start
    = Ok ());
  assert (!calls = [])

(* Failures keep the hook and its status. *)
let failures () =
  let _, runner = recorder () in
  let failure =
    match
      Hook.run
        ~run:(runner (ok (Unix.WEXITED 7)))
        configured ~container_id:"cid" Hook.Pre_stop
    with
    | Error failure -> failure
    | Ok () -> assert false
  in
  assert (failure = Hook.Exited { hook = Pre_stop; status = WEXITED 7 });
  Alcotest.(check int) "exit status" 7 (Hook.exit_status failure);
  Alcotest.(check string)
    "message" "pre_stop hook failed with exit status 7"
    (Hook.failure_message failure);
  let signalled =
    Hook.Exited { hook = Post_start; status = Unix.WSIGNALED Sys.sigterm }
  in
  Alcotest.(check int) "signalled exit status" 1 (Hook.exit_status signalled);
  Alcotest.(check string)
    "signalled message"
    "post_start hook terminated without a normal exit status"
    (Hook.failure_message signalled);
  let launch =
    match
      Hook.run
        ~run:
          (runner
             (Error
                {
                  Process.operation = "launch";
                  message = "podman: command not found";
                }))
        configured ~container_id:"cid" Hook.Pre_stop
    with
    | Error failure -> failure
    | Ok () -> assert false
  in
  Alcotest.(check int) "launch exit status" 1 (Hook.exit_status launch);
  Alcotest.(check string)
    "launch message"
    "pre_stop hook could not be run: launch: podman: command not found"
    (Hook.failure_message launch)

(* NUL bytes in hook commands are configuration errors. *)
let nul_bytes () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "project.name='example'\nhooks.pre_enter=\"a\\u0000b\"\n")
  in
  match Config.Validate.check source with
  | Error [ { path = [ "hooks"; "pre_enter" ]; _ } ] -> ()
  | _ -> assert false

(* Only the user, identity and workdir decide whether a hook can run. *)
let incompatibilities () =
  assert (check (container ()) = []);
  Alcotest.(check (list string))
    "user differs"
    [ "Container user differs" ]
    (check (container ~user:"root" ()));
  Alcotest.(check (list string))
    "identity differs"
    [ "Identity label differs" ]
    (check (container ~identity:None ()));
  Alcotest.(check (list string))
    "workdir differs"
    [ "Working directory differs" ]
    (check (container ~workdir:"/" ()));
  (* Root mode needs the 0:0 user and no identity label. *)
  let root_check = Container_runtime.hook_incompatibilities root in
  assert (root_check (container ~user:"0:0" ~workdir:"/" ~identity:None ()) = []);
  Alcotest.(check (list string))
    "root mode user"
    [ "Container user differs" ]
    (root_check (container ~workdir:"/" ~identity:None ()));
  (* Image mode with no configured workdir never refuses. *)
  assert (
    Container_runtime.hook_incompatibilities plain
      (container ~user:"root" ~workdir:"/" ~identity:None ())
    = [])

(* The recorded shell must match the configured one; containers without the
   label are not compared. configured uses /bin/bash. *)
let shell_label () =
  let shell value =
    {
      (container ()) with
      labels =
        (container ()).labels @ [ (Container_runtime.shell_label, value) ];
    }
  in
  assert (check (shell "/bin/bash") = []);
  Alcotest.(check (list string))
    "shell differs"
    [ "Container shell differs" ]
    (check (shell "sh"));
  Alcotest.(check (list string))
    "duplicated shell label"
    [ "Shell label is duplicated" ]
    (check
       {
         (shell "/bin/bash") with
         labels =
           (shell "/bin/bash").labels @ [ (Container_runtime.shell_label, "x") ];
       })

(* Hooks do not depend on the create-settings digest. *)
let create_settings_digest () =
  assert (
    check
      {
        (container ()) with
        labels =
          (container ()).labels @ [ (Create_settings.label, "blake2b-256:x") ];
      }
    = [])

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "hook"
    [
      ( "command",
        [
          case "names" names;
          case "image mode" image_mode;
          case "root mode" root_mode;
          case "NUL bytes" nul_bytes;
        ] );
      ( "run",
        [
          case "keep-id" keep_id_run;
          case "unconfigured hook" unconfigured;
          case "failures" failures;
        ] );
      ( "compatibility",
        [
          case "user, identity and workdir" incompatibilities;
          case "shell label" shell_label;
          case "create-settings digest" create_settings_digest;
        ] );
    ]
