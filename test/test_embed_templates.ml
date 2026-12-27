let executable = Unix.realpath Sys.argv.(1)

(* A temporary directory with a sample Containerfile and configuration
   template, removed at exit. *)
let dir =
  let dir = Filename.temp_file "deco-embed-" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  at_exit (fun () ->
      Array.iter
        (fun name -> Unix.unlink (Filename.concat dir name))
        (Sys.readdir dir);
      Unix.rmdir dir);
  dir

let write path text =
  Out_channel.with_open_bin path (fun c -> output_string c text)

let cf = Filename.concat dir "sample.Containerfile"
let toml = Filename.concat dir "sample.toml"
let output = Filename.concat dir "output"

(* Run the embedder on FILES: it must succeed, or fail with a message, as
   SUCCESS says. *)
let run files success =
  let fd =
    Unix.openfile output [ Unix.O_CREAT; Unix.O_TRUNC; Unix.O_WRONLY ] 0o600
  in
  let pid =
    Unix.create_process executable
      (Array.of_list (executable :: files))
      Unix.stdin fd fd
  in
  Unix.close fd;
  let _, status = Unix.waitpid [] pid in
  assert (status = Unix.WEXITED 0 = success);
  if not success then
    assert (
      String.length (In_channel.with_open_bin output In_channel.input_all) > 0)

let valid () =
  write cf "FROM scratch\n";
  write toml "project.name='{{project_name}}'\n"

(* A Containerfile and a configuration template together are embedded. *)
let pair () =
  valid ();
  run [ cf; toml ] true

(* Each template needs both files, once each. *)
let wrong_files () =
  valid ();
  run [ cf ] false;
  run [ toml ] false;
  run [ cf; toml; toml ] false

(* A placeholder must be known and closed. *)
let bad_placeholders () =
  valid ();
  write toml "project.name='{{unknown}}'";
  run [ cf; toml ] false;
  write toml "project.name='{{project_name'";
  run [ cf; toml ] false

let () =
  let case name f = Alcotest.test_case name `Quick f in
  (* Arguments after the embedder are for Alcotest. *)
  let argv =
    Array.append
      [| Sys.argv.(0) |]
      (Array.sub Sys.argv 2 (Array.length Sys.argv - 2))
  in
  Alcotest.run ~argv "embed_templates"
    [
      ( "embed",
        [
          case "Containerfile and template" pair;
          case "missing or repeated files" wrong_files;
          case "unknown or unclosed placeholder" bad_placeholders;
        ] );
    ]
