module S = Deco.Trust_store
module D = Deco.Trust_digest

let rec cleanup path =
  if (Unix.lstat path).st_kind = Unix.S_DIR then (
    Array.iter
      (fun name -> cleanup (Filename.concat path name))
      (Sys.readdir path);
    Unix.rmdir path)
  else Unix.unlink path

let write path contents =
  Out_channel.with_open_bin path (fun channel -> output_string channel contents)

let read_file path = In_channel.with_open_bin path In_channel.input_all
let perm path = (Unix.stat path).Unix.st_perm land 0o777
let env pairs name = List.assoc_opt name pairs

let digest n : D.t =
  {
    digest = Printf.sprintf "blake2b-256:%064d" n;
    entries = [ { path = "config.toml"; digest = Printf.sprintf "e%d" n } ];
  }

let ok = function Ok v -> v | Error message -> failwith message

let location () =
  assert (
    S.dir ~getenv:(env [ ("XDG_STATE_HOME", "/state"); ("HOME", "/home/u") ]) ()
    = Ok "/state/deco/trust");
  List.iter
    (fun xdg ->
      assert (
        S.dir ~getenv:(env (xdg @ [ ("HOME", "/home/u") ])) ()
        = Ok "/home/u/.local/state/deco/trust"))
    [ []; [ ("XDG_STATE_HOME", "") ]; [ ("XDG_STATE_HOME", "relative") ] ];
  (match S.dir ~getenv:(env [ ("HOME", "relative") ]) () with
  | Ok path -> assert (String.ends_with ~suffix:"/.local/state/deco/trust" path)
  | Error _ -> ());
  let name = Filename.basename (S.record_path ~dir:"/d" ~root:"/p") in
  assert (String.length name = 64 + String.length ".json");
  assert (
    S.record_path ~dir:"/d" ~root:"/p" <> S.record_path ~dir:"/d" ~root:"/q")

(* Fixture: a temporary directory, removed at exit. Each case keeps its store
   in a directory of its own there. *)
let temp =
  let dir = Filename.temp_file "deco-trust-store-" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  at_exit (fun () -> cleanup dir);
  dir

let root = "/home/u/project"

(* A store directory for one case, not yet created. *)
let store name = Filename.concat temp (name ^ "/state/deco/trust")

let approve ~dir ?(root = root) n now =
  ok
    (S.approve ~dir ~root ~name:"project" ~deco_version:"0.3.0" ~now (digest n))

let digests ~dir =
  match S.read ~dir ~root with
  | Some record, None ->
      List.map (fun (a : S.approval) -> a.digest) record.approved
  | _ -> assert false

(* Created directories are private; existing ones are left alone. *)
let first_approval () =
  let parent = Filename.concat temp "first" in
  Unix.mkdir parent 0o700;
  Unix.chmod parent 0o755;
  let dir = store "first" in
  assert (S.read ~dir ~root = (None, None));
  approve ~dir 1 1000.75;
  Alcotest.(check int) "existing directory mode" 0o755 (perm parent);
  List.iter
    (fun path ->
      Alcotest.(check int) "created directory mode" 0o700 (perm path))
    [ Filename.concat parent "state"; Filename.concat parent "state/deco"; dir ];
  let path = S.record_path ~dir ~root in
  Alcotest.(check int) "record mode" 0o600 (perm path);
  match S.read ~dir ~root with
  | Some record, None -> (
      Alcotest.(check string) "project root" root record.project_root;
      Alcotest.(check string) "project name" "project" record.project_name;
      match record.approved with
      | [ a ] ->
          Alcotest.(check string) "digest" (digest 1).digest a.digest;
          Alcotest.(check (float 0.)) "whole seconds" 1000. a.trusted_at;
          Alcotest.(check string) "deco version" "0.3.0" a.deco_version;
          assert (a.entries = (digest 1).entries)
      | _ -> assert false)
  | _ -> assert false

(* Re-approving moves an approval to the front without duplicating it. *)
let reapproval () =
  let dir = store "reapproval" in
  approve ~dir 1 1000.;
  approve ~dir 2 2000.;
  approve ~dir 1 3000.;
  Alcotest.(check (list string))
    "newest first"
    [ (digest 1).digest; (digest 2).digest ]
    (digests ~dir)

(* At most max_approvals are kept, newest first. *)
let max_approvals () =
  let dir = store "max" in
  approve ~dir 1 1000.;
  approve ~dir 2 2000.;
  approve ~dir 1 3000.;
  for n = 3 to 20 do
    approve ~dir n (float_of_int (n * 1000))
  done;
  let kept = digests ~dir in
  Alcotest.(check int) "approvals kept" S.max_approvals (List.length kept);
  Alcotest.(check string) "newest" (digest 20).digest (List.hd kept);
  assert (not (List.mem (digest 2).digest kept))

(* Other roots have their own records. *)
let other_roots () =
  let dir = store "roots" in
  approve ~dir 1 1000.;
  approve ~dir ~root:"/other" 7 1.;
  assert (fst (S.read ~dir ~root:"/other") <> None);
  Alcotest.(check (list string))
    "own record" [ (digest 1).digest ] (digests ~dir)

(* Unusable records are ignored with a warning and left untouched; approval
   replaces them. *)
let unusable_records () =
  let dir = store "unusable" in
  approve ~dir 1 1000.;
  approve ~dir ~root:"/other" 7 1.;
  let path = S.record_path ~dir ~root in
  let ignored contents =
    write path contents;
    (match S.read ~dir ~root with
    | None, Some warning ->
        assert (String.starts_with ~prefix:"Ignoring trust record " warning)
    | _ -> assert false);
    Alcotest.(check string) "record untouched" contents (read_file path)
  in
  ignored "not json";
  ignored "[]";
  ignored "{}";
  ignored
    {|{"version":2,"project_root":"/home/u/project","project_name":"p","approved":[]}|};
  ignored
    {|{"version":1,"project_root":"/home/u/project","project_name":"p","approved":[{"digest":"d","trusted_at":"yesterday","deco_version":"v","entries":{}}]}|};
  ignored (read_file (S.record_path ~dir ~root:"/other"));
  approve ~dir 5 5000.;
  Alcotest.(check (list string)) "replaced" [ (digest 5).digest ] (digests ~dir)

(* No temporary files are left behind, including when approvals are dropped
   at the limit and when an unusable record is replaced. *)
let no_temporary_files () =
  let dir = store "temporary" in
  for n = 1 to S.max_approvals + 4 do
    approve ~dir n (float_of_int n)
  done;
  approve ~dir ~root:"/other" 7 1.;
  write (S.record_path ~dir ~root) "corrupt";
  approve ~dir 5 5000.;
  Array.iter
    (fun name -> assert (Filename.check_suffix name ".json"))
    (Sys.readdir dir)

let revocation () =
  let dir = store "revocation" in
  approve ~dir 1 1000.;
  approve ~dir ~root:"/other" 7 1.;
  assert (S.revoke ~dir ~root = Ok true);
  assert (S.revoke ~dir ~root = Ok false);
  assert (S.read ~dir ~root = (None, None));
  assert (fst (S.read ~dir ~root:"/other") <> None)

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "trust_store"
    [
      ("location", [ case "store and record paths" location ]);
      ( "approvals",
        [
          case "first approval" first_approval;
          case "re-approval" reapproval;
          case "max approvals" max_approvals;
          case "other roots" other_roots;
          case "unusable records" unusable_records;
          case "no temporary files" no_temporary_files;
        ] );
      ("revocation", [ case "revoke" revocation ]);
    ]
