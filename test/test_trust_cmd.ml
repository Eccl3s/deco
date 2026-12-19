module C = Deco.Trust_cmd
module T = Deco.Trust

let rec cleanup path =
  if (Unix.lstat path).st_kind = Unix.S_DIR then (
    Array.iter
      (fun name -> cleanup (Filename.concat path name))
      (Sys.readdir path);
    Unix.rmdir path)
  else Unix.unlink path

let write path contents =
  Out_channel.with_open_bin path (fun channel -> output_string channel contents)

let contains s fragment =
  let rec loop i =
    i + String.length fragment <= String.length s
    && (String.sub s i (String.length fragment) = fragment || loop (i + 1))
  in
  loop 0

let count s fragment =
  let n = String.length fragment in
  let rec loop i acc =
    if i + n > String.length s then acc
    else loop (i + 1) (if String.sub s i n = fragment then acc + 1 else acc)
  in
  loop 0 0

(* Fixture: a temporary directory, removed at exit. Each case creates its own
   project in it, with a trust store beside it. *)
let temp =
  let dir = Filename.temp_file "deco-trust-cmd-" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  at_exit (fun () -> cleanup dir);
  Unix.realpath dir

let project name =
  let root = Filename.concat temp name in
  Unix.mkdir root 0o700;
  Unix.mkdir (Filename.concat root ".deco") 0o700;
  Unix.mkdir (Filename.concat root ".deco/build") 0o700;
  write (Filename.concat root ".deco/config.toml") "project.name='demo'\n";
  write (Filename.concat root ".deco/build/Containerfile") "FROM scratch\n";
  root

let containerfile root = Filename.concat root ".deco/build/Containerfile"
let store_dir root = root ^ "-store"

let load root =
  match Deco.Project.select ~directory:root with
  | Error e -> failwith (Deco.Project.error_to_string e)
  | Ok p -> (
      match Deco.Config_loader.load p with
      | Ok loaded -> loaded
      | Error e -> failwith (Deco.Config_loader.error_to_string e))

let state root =
  match T.check ~store_dir:(store_dir root) (load root) with
  | Ok status -> status.state
  | Error e -> failwith (T.error_to_string e)

(* Run the command; [prompts] collects the questions asked, newest first. *)
let run ?(prompts = ref []) ?(interactive = false) ?(answer = fun () -> None)
    root mode =
  let out = Buffer.create 256 and err = Buffer.create 64 in
  let result =
    C.run ~store_dir:(store_dir root)
      ~now:(fun () -> 7200.)
      ~interactive
      ~prompt:(fun question ->
        prompts := question :: !prompts;
        answer ())
      ~out:(Buffer.add_string out) ~err:(Buffer.add_string err)
      ~deco_version:"test" mode (load root)
  in
  (result, Buffer.contents out, Buffer.contents err)

let approve ?prompts ?(yes = false) ?(dry_run = false) ?interactive ?answer root
    =
  run ?prompts ?interactive ?answer root (C.Approve { yes; dry_run })

(* A project approved with --yes. *)
let trusted_project name =
  let root = project name in
  let result, _, _ = approve ~yes:true root in
  assert (result = Ok ());
  root

(* --show and --revoke without a record. *)
let show_untrusted () =
  let root = project "show" in
  let result, out, _ = run root C.Show in
  assert (result = Ok ());
  assert (contains out "State:          untrusted\n");
  assert (contains out ("Root:           " ^ root ^ "\n"));
  assert (contains out "Digest:         blake2b-256:");
  assert (contains out "Last approved:  -\n");
  assert (not (contains out "Changes:"));
  assert (not (contains out "Prior approval"));
  (* An approval of the same digest at a root that no longer exists is
     shown, without making the project trusted. *)
  let gone_root = Filename.concat temp "moved-away" in
  (match T.check ~store_dir:(store_dir root) (load root) with
  | Ok status -> (
      match
        Deco.Trust_store.approve ~dir:(store_dir root) ~root:gone_root
          ~name:"demo" ~deco_version:"test" ~now:3600. status.digest
      with
      | Ok () -> ()
      | Error e -> failwith e)
  | Error e -> failwith (T.error_to_string e));
  let _, out, _ = run root C.Show in
  assert (contains out "State:          untrusted\n");
  assert (
    contains out
      ("Prior approval: " ^ gone_root
     ^ ", 1970-01-01 01:00 UTC (1 hour ago); that location no longer exists\n"));
  assert (
    Deco.Trust_store.revoke ~dir:(store_dir root) ~root:gone_root = Ok true);
  let result, out, _ = run root C.Revoke in
  assert (result = Ok ());
  Alcotest.(check string)
    "revoke output"
    ("Configuration was not trusted: " ^ root ^ "\n")
    out

(* Outside a terminal without --yes nothing is approved. *)
let not_interactive () =
  let root = project "not-interactive" in
  let prompts = ref [] in
  let result, out, _ = approve ~prompts root in
  assert (result = Error C.Not_interactive);
  assert (contains out "\nPlanned settings");
  Alcotest.(check (list string)) "no prompt" [] !prompts;
  assert (state root = T.Untrusted)

(* A dry run prints the review and approves nothing, even in a terminal. *)
let dry_run () =
  let root = project "dry-run" in
  let prompts = ref [] in
  let result, out, _ = approve ~prompts ~dry_run:true ~interactive:true root in
  assert (result = Ok () && contains out "Trust state:    untrusted");
  Alcotest.(check (list string)) "no prompt" [] !prompts;
  assert (state root = T.Untrusted)

(* Declining, including at end of input. *)
let declining () =
  let root = project "declining" in
  let prompts = ref [] in
  List.iter
    (fun answer ->
      let result, _, _ =
        approve ~prompts ~interactive:true ~answer:(fun () -> answer) root
      in
      assert (result = Error C.Declined);
      assert (state root = T.Untrusted))
    [ None; Some ""; Some "n"; Some "yess"; Some "no" ];
  Alcotest.(check (list string))
    "one prompt per answer"
    (List.init 5 (fun _ -> "Trust this configuration? [y/N] "))
    !prompts

let confirming () =
  let root = project "confirming" in
  let result, out, _ =
    approve ~interactive:true ~answer:(fun () -> Some "  YES \n") root
  in
  assert (result = Ok ());
  assert (String.ends_with ~suffix:("\nTrusted " ^ root ^ "\n") out);
  assert (state root = T.Trusted);
  let result, out, _ = approve ~interactive:true root in
  assert (result = Ok ());
  Alcotest.(check string)
    "already trusted"
    ("Configuration is already trusted: " ^ root ^ "\n")
    out;
  let _, out, _ = run root C.Show in
  assert (contains out "State:          trusted\n");
  assert (contains out "Last approved:  1970-01-01 02:00 UTC (just now)\n")

(* Changed: --show lists changes; --yes approves without a prompt. *)
let changed () =
  let root = trusted_project "changed" in
  write (containerfile root) "FROM alpine\n";
  let _, out, _ = run root C.Show in
  assert (contains out "State:          changed\n");
  assert (contains out "Changes:\n  modified  build/Containerfile\n");
  let prompts = ref [] in
  let result, out, _ = approve ~prompts ~yes:true root in
  assert (result = Ok ());
  Alcotest.(check (list string)) "no prompt" [] !prompts;
  assert (contains out "Changed since the last approval");
  assert (state root = T.Trusted)

(* .deco/ changing during review is refused. *)
let changed_during_review () =
  let root = trusted_project "during-review" in
  write (containerfile root) "FROM busybox\n";
  let result, _, _ =
    approve ~interactive:true
      ~answer:(fun () ->
        write (containerfile root) "FROM busybox:edited\n";
        Some "y")
      root
  in
  assert (result = Error C.Changed_during_review);
  assert (state root = T.Changed)

(* Store warnings are reported once. *)
let store_warnings () =
  let root = trusted_project "warnings" in
  write (Deco.Trust_store.record_path ~dir:(store_dir root) ~root) "corrupt";
  let result, _, err = approve ~yes:true root in
  assert (result = Ok ());
  assert (String.starts_with ~prefix:"deco: Ignoring trust record " err);
  Alcotest.(check int) "warnings" 1 (count err "Ignoring trust record")

let revoking () =
  let root = trusted_project "revoking" in
  let result, out, _ = run root C.Revoke in
  assert (result = Ok ());
  Alcotest.(check string) "output" ("Trust revoked: " ^ root ^ "\n") out;
  assert (state root = T.Untrusted)

let digest_errors () =
  let root = project "digest-errors" in
  Unix.mkfifo (Filename.concat root ".deco/pipe") 0o600;
  match approve ~yes:true root with
  | Error (C.Trust (T.Digest _)), _, _ -> ()
  | _ -> assert false

let unwritable_store () =
  let root = project "unwritable" in
  let blocked = Filename.concat temp "blocked" in
  write blocked "";
  match
    C.run
      ~store_dir:(Filename.concat blocked "store")
      ~out:ignore ~err:ignore ~deco_version:"test"
      (C.Approve { yes = true; dry_run = false })
      (load root)
  with
  | Error (C.Store _) -> ()
  | _ -> assert false

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "trust_cmd"
    [
      ("show", [ case "untrusted" show_untrusted ]);
      ( "approve",
        [
          case "not interactive" not_interactive;
          case "dry run" dry_run;
          case "declining" declining;
          case "confirming" confirming;
          case "changed" changed;
          case "changed during review" changed_during_review;
        ] );
      ("revoke", [ case "revoke" revoking ]);
      ( "errors",
        [
          case "store warnings" store_warnings;
          case "digest errors" digest_errors;
          case "unwritable store" unwritable_store;
        ] );
    ]
