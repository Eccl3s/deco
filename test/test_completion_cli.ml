(* CLI tests for shell completion. Requests use Cmdliner's completion protocol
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
