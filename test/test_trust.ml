module T = Deco.Trust
module D = Deco.Trust_digest
module S = Deco.Trust_store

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

(* Fixture: a temporary directory, removed at exit. Each case creates its own
   project and trust store in it. *)
let temp =
  let dir = Filename.temp_file "deco-trust-" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  at_exit (fun () -> cleanup dir);
  Unix.realpath dir

(* A project root with the default layout, and a store directory beside it. *)
let project name =
  let root = Filename.concat temp name in
  Unix.mkdir root 0o700;
  Unix.mkdir (Filename.concat root ".deco") 0o700;
  Unix.mkdir (Filename.concat root ".deco/build") 0o700;
  write (Filename.concat root ".deco/config.toml") "project.name='demo'\n";
  write (Filename.concat root ".deco/build/Containerfile") "FROM scratch\n";
  (root, Filename.concat temp (name ^ "-store"))

let containerfile root = Filename.concat root ".deco/build/Containerfile"

let loaded root =
  match Deco.Project.select ~directory:root with
  | Error e -> failwith (Deco.Project.error_to_string e)
  | Ok project -> (
      match Deco.Config_loader.load project with
      | Ok loaded -> loaded
      | Error e -> failwith (Deco.Config_loader.error_to_string e))

let check ?root_gone ~store_dir root =
  match T.check ~store_dir ?root_gone (loaded root) with
  | Ok status -> status
  | Error e -> failwith (T.error_to_string e)

let record ~dir ~root ?(name = "demo") (digest : D.t) now =
  match S.approve ~dir ~root ~name ~deco_version:"test" ~now digest with
  | Ok () -> ()
  | Error e -> failwith e

let approve ~store_dir root (status : T.status) now =
  record ~dir:store_dir ~root status.digest now

(* No record, approved, changed, and reverted to an earlier approval. *)
let lifecycle () =
  let root, store_dir = project "lifecycle" in
  let check () = check ~store_dir root in
  (* No record. *)
  let initial = check () in
  assert (initial.state = T.Untrusted);
  Alcotest.(check string) "root" root initial.root;
  Alcotest.(check string)
    "deco directory"
    (Filename.concat root ".deco")
    initial.deco_dir;
  assert (initial.trusted_at = None && initial.changes = []);
  Alcotest.(check (list string)) "no warnings" [] initial.warnings;
  (* Approved. *)
  approve ~store_dir root initial 1000.;
  let trusted = check () in
  assert (trusted.state = T.Trusted && trusted.trusted_at = Some 1000.);
  assert (trusted.digest = initial.digest);
  (* Changed: reported against the most recent approval. *)
  write (containerfile root) "FROM alpine\n";
  let changed = check () in
  assert (changed.state = T.Changed && changed.trusted_at = Some 1000.);
  assert (changed.changes = [ ("build/Containerfile", D.Modified) ]);
  approve ~store_dir root changed 2000.;
  assert ((check ()).trusted_at = Some 2000.);
  (* Reverting to an earlier approval is trusted with that approval's time. *)
  write (containerfile root) "FROM scratch\n";
  let reverted = check () in
  assert (reverted.state = T.Trusted && reverted.trusted_at = Some 1000.);
  write (Filename.concat root ".deco/notes") "";
  let added = check () in
  assert (added.state = T.Changed && added.trusted_at = Some 2000.);
  assert (
    added.changes = [ ("build/Containerfile", D.Modified); ("notes", D.Added) ])

(* An unusable record is untrusted with a warning. *)
let unusable_record () =
  let root, store_dir = project "unusable" in
  approve ~store_dir root (check ~store_dir root) 1000.;
  write (S.record_path ~dir:store_dir ~root) "corrupt";
  let corrupt = check ~store_dir root in
  assert (corrupt.state = T.Untrusted);
  Alcotest.(check int) "one warning" 1 (List.length corrupt.warnings)

(* A symlinked .deco resolves to its target. *)
let symlinked_deco () =
  let root, store_dir = project "symlinked" in
  let moved = Filename.concat temp "moved-deco" in
  Unix.rename (Filename.concat root ".deco") moved;
  Unix.symlink moved (Filename.concat root ".deco");
  Alcotest.(check string)
    "deco directory" (Unix.realpath moved) (check ~store_dir root).deco_dir

(* Digest errors are reported. *)
let digest_errors () =
  let root, store_dir = project "digest-errors" in
  Unix.mkfifo (Filename.concat root ".deco/pipe") 0o600;
  match T.check ~store_dir (loaded root) with
  | Error (T.Digest (D.Unsupported_entry _) as e) ->
      assert (contains (T.error_to_string e) "pipe")
  | Ok _ | Error _ -> assert false

(* approve digests the current .deco/ and records it. *)
let approve_current () =
  let root, store_dir = project "approve" in
  Unix.mkfifo (Filename.concat root ".deco/pipe") 0o600;
  (match T.approve ~store_dir ~deco_version:"test" ~now:3000. (loaded root) with
  | Error (T.Digest (D.Unsupported_entry _)) -> ()
  | Ok () | Error _ -> assert false);
  Unix.unlink (Filename.concat root ".deco/pipe");
  assert (
    T.approve ~store_dir ~deco_version:"test" ~now:3000. (loaded root) = Ok ());
  let approved = check ~store_dir root in
  assert (approved.state = T.Trusted && approved.trusted_at = Some 3000.);
  (match S.read ~dir:store_dir ~root with
  | Some { project_name = "demo"; approved = latest :: _; _ }, None ->
      Alcotest.(check string) "deco version" "test" latest.deco_version
  | _ -> assert false);
  let blocked = Filename.concat temp "blocked" in
  write blocked "";
  match
    T.approve
      ~store_dir:(Filename.concat blocked "store")
      ~deco_version:"test" ~now:3000. (loaded root)
  with
  | Error (T.Store _) -> ()
  | Ok () | Error _ -> assert false

let messages () =
  let root, store_dir = project "messages" in
  let initial = check ~store_dir root in
  approve ~store_dir root initial 1000.;
  write (containerfile root) "FROM alpine\n";
  write (Filename.concat root ".deco/notes") "";
  let added = check ~store_dir root in
  Alcotest.(check string)
    "changed"
    ("deco: configuration for " ^ root
   ^ " has changed since it was trusted\n\
     \  modified  build/Containerfile\n\
     \  added     notes\n\
      Run 'deco trust' to review and approve it.\n")
    (T.failure_message ~command:"assemble" added);
  let untrusted = T.failure_message ~command:"exec" initial in
  assert (contains untrusted "is not trusted\n");
  assert (not (contains untrusted "--no-hooks"));
  List.iter
    (fun command ->
      assert (
        contains
          (T.failure_message ~command initial)
          ("Or run 'deco " ^ command ^ " --no-hooks'")))
    [ "stop"; "remove" ];
  let forced = T.failure_message ~force:true ~command:"remove" initial in
  assert (
    contains forced
      "'deco remove --force' requires trust; --no-hooks does not waive it.\n");
  assert (not (contains forced "Or run"));
  let volumes = T.failure_message ~volumes:true ~command:"remove" initial in
  assert (
    contains volumes
      "Or run 'deco remove --no-hooks --keep-volumes' to remove the container \
       and image without running hooks; removing named volumes requires trust.\n");
  Alcotest.(check string)
    "--force wins over --volumes" forced
    (T.failure_message ~force:true ~volumes:true ~command:"remove" initial);
  Alcotest.(check string)
    "no-hooks warning"
    ("deco: proceeding without hooks for configuration that is not trusted \
      (changed): " ^ root ^ "; pre_stop is skipped.\n")
    (T.no_hooks_warning added);
  Alcotest.(check string)
    "no-hooks warning escapes the root"
    "deco: proceeding without hooks for configuration that is not trusted \
     (untrusted): /p\\x1b[2J; pre_stop is skipped.\n"
    (T.no_hooks_warning { initial with root = "/p\027[2J" });
  Alcotest.(check string)
    "dry-run note"
    "Note: configuration is not trusted; 'deco start' would fail with exit \
     code 5.\n"
    (T.dry_run_note ~command:"start");
  Alcotest.(check (list string))
    "changes escaped"
    [ "  removed   evil\\x1b[2J" ]
    (T.render_changes [ ("evil\027[2J", D.Removed) ]);
  Alcotest.(check (list string))
    "state names"
    [ "trusted"; "changed"; "untrusted" ]
    (List.map T.state_to_string [ T.Trusted; T.Changed; T.Untrusted ])

(* An approval of the same digest at another root that is gone is reported as
   earlier, the most recent one winning; it never makes the configuration
   trusted. *)
let earlier_approval () =
  let root, store_dir = project "earlier" in
  (* With no records, whether a root is gone is never asked. *)
  let current =
    (check ~root_gone:(fun _ -> failwith "root_gone") ~store_dir root).digest
  in
  record ~dir:store_dir ~root:"/gone/older" current 1000.;
  record ~dir:store_dir ~root:"/gone/newer" current 2000.;
  record ~dir:store_dir ~root:"/present" current 3000.;
  record ~dir:store_dir ~root:"/gone/x"
    { current with digest = "blake2b-256:other" }
    4000.;
  (* A record stored under another root's file name is not used. *)
  let elsewhere = Filename.concat temp "elsewhere" in
  record ~dir:elsewhere ~root:"/gone/misplaced" current 5000.;
  write
    (Filename.concat store_dir "misplaced.json")
    (In_channel.with_open_bin
       (S.record_path ~dir:elsewhere ~root:"/gone/misplaced")
       In_channel.input_all);
  write (Filename.concat store_dir "junk.json") "not json";
  let gone root = root <> "/present" in
  let status = check ~root_gone:gone ~store_dir root in
  assert (status.state = T.Untrusted);
  assert (status.earlier = Some { root = "/gone/newer"; trusted_at = 2000. });
  Alcotest.(check string)
    "message"
    ("deco: configuration for " ^ root
   ^ " is not trusted\n\
      The same configuration was approved at /gone/newer, which no longer \
      exists; if the project was moved, approve it here.\n\
      Run 'deco trust' to review and approve it.\n")
    (T.failure_message ~command:"shell" status);
  (* remove would refuse what the old location left until trusted, so
     --no-hooks is not suggested; stop accepts it, so it still is. *)
  List.iter
    (fun volumes ->
      let message = T.failure_message ~volumes ~command:"remove" status in
      assert (not (contains message "--no-hooks"));
      assert (contains message "approve it here"))
    [ false; true ];
  assert (
    contains
      (T.failure_message ~command:"stop" status)
      "Or run 'deco stop --no-hooks'");
  assert (
    contains
      (T.failure_message ~command:"shell"
         { status with earlier = Some { root = "/a\027"; trusted_at = 0. } })
      "approved at /a\\x1b,");
  assert ((check ~root_gone:(fun _ -> false) ~store_dir root).earlier = None)

(* A changed project already has a record here, so a move did not produce
   it: no earlier approval is looked for. *)
let no_earlier_when_changed () =
  let root, store_dir = project "changed-here" in
  let current = (check ~store_dir root).digest in
  record ~dir:store_dir ~root:"/gone/newer" current 2000.;
  let root_gone _ = failwith "root_gone" in
  record ~dir:store_dir ~root
    { current with digest = "blake2b-256:older" }
    5500.;
  let changed = check ~root_gone ~store_dir root in
  assert (changed.state = T.Changed && changed.earlier = None);
  record ~dir:store_dir ~root current 6000.;
  let trusted = check ~root_gone ~store_dir root in
  assert (trusted.state = T.Trusted && trusted.earlier = None)

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "trust"
    [
      ( "check",
        [
          case "lifecycle" lifecycle;
          case "unusable record" unusable_record;
          case "symlinked .deco" symlinked_deco;
          case "digest errors" digest_errors;
        ] );
      ("approve", [ case "current .deco" approve_current ]);
      ("messages", [ case "messages" messages ]);
      ( "moved projects",
        [
          case "earlier approval" earlier_approval;
          case "none when changed" no_earlier_when_changed;
        ] );
    ]
