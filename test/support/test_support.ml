let alcotest_argv n =
  Array.append
    [| Sys.argv.(0) |]
    (Array.sub Sys.argv (n + 1) (Array.length Sys.argv - n - 1))

let each_term f =
  List.iter
    (fun term ->
      Printf.printf "TERM: %s\n%!" (Option.value term ~default:"(unset)");
      f term)
    [ None; Some "xterm-256color" ]

let rec cleanup path =
  if (Unix.lstat path).st_kind = Unix.S_DIR then (
    Array.iter
      (fun name -> cleanup (Filename.concat path name))
      (Sys.readdir path);
    Unix.rmdir path)
  else Unix.unlink path

let temp_dir prefix =
  let dir = Filename.temp_file prefix "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  at_exit (fun () -> if Sys.file_exists dir then cleanup dir);
  Unix.realpath dir

let write path text =
  Out_channel.with_open_bin path (fun c -> output_string c text)

let read path = In_channel.with_open_bin path In_channel.input_all

let contains text fragment =
  let n = String.length fragment in
  let rec loop i =
    i + n <= String.length text
    && (String.sub text i n = fragment || loop (i + 1))
  in
  loop 0

type output = { status : Unix.process_status; stdout : string; stderr : string }

let removed unset entry =
  let name =
    match String.index_opt entry '=' with
    | Some i -> String.sub entry 0 i
    | None -> entry
  in
  List.exists
    (fun pattern ->
      if String.ends_with ~suffix:"*" pattern then
        String.starts_with
          ~prefix:(String.sub pattern 0 (String.length pattern - 1))
          name
      else name = pattern)
    unset

(* PROGRAM itself if it names a file, else its first match on PATH, which
   is the child's. *)
let resolve environment program =
  if String.contains program '/' then program
  else
    let path =
      List.find_map
        (fun entry ->
          String.starts_with ~prefix:"PATH=" entry |> function
          | true -> Some (String.sub entry 5 (String.length entry - 5))
          | false -> None)
        environment
      |> Option.value ~default:""
    in
    String.split_on_char ':' path
    |> List.map (fun dir -> Filename.concat dir program)
    |> List.find_opt Sys.file_exists
    |> Option.value ~default:program

let run ?cwd ?(env = []) ?(unset = []) ?stdin program args =
  let out = Filename.temp_file "deco-test-out" ""
  and err = Filename.temp_file "deco-test-err" "" in
  Fun.protect
    ~finally:(fun () ->
      Sys.remove out;
      Sys.remove err)
    (fun () ->
      let fd path =
        Unix.openfile path [ Unix.O_CREAT; Unix.O_TRUNC; Unix.O_WRONLY ] 0o600
      in
      let o = fd out and e = fd err in
      let i =
        Option.map (fun path -> Unix.openfile path [ Unix.O_RDONLY ] 0) stdin
      in
      let env =
        List.rev
          (List.fold_left
             (fun acc (name, value) ->
               (name, value) :: List.remove_assoc name acc)
             [] env)
      in
      let set = List.map fst env in
      let environment =
        List.map (fun (name, value) -> name ^ "=" ^ value) env
        @ List.filter
            (fun entry -> not (removed (set @ unset) entry))
            (Array.to_list (Unix.environment ()))
      in
      let pid = Unix.fork () in
      if pid = 0 then (
        try
          Option.iter Unix.chdir cwd;
          Option.iter
            (fun i ->
              Unix.dup2 i Unix.stdin;
              Unix.close i)
            i;
          Unix.dup2 o Unix.stdout;
          Unix.dup2 e Unix.stderr;
          Unix.close o;
          Unix.close e;
          Unix.execve
            (resolve environment program)
            (Array.of_list (program :: args))
            (Array.of_list environment)
        with e ->
          (try prerr_endline (Printexc.to_string e) with _ -> ());
          Unix._exit 127);
      Option.iter Unix.close i;
      Unix.close o;
      Unix.close e;
      let _, status = Unix.waitpid [] pid in
      { status; stdout = read out; stderr = read err })
