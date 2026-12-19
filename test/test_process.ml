open Deco

(* The test re-runs its own executable as a child in these modes. *)
let helper mode =
  match mode with
  | "echo" -> print_string Sys.argv.(2)
  | "large" ->
      for _ = 1 to 10000 do
        output_string stdout "0123456789";
        output_string stderr "abcdefghij"
      done
  | "exit" -> exit 7
  | "to-stderr" ->
      (* Run a child that writes to stdout with To_stderr, so the parent can
         check where its output went. *)
      ignore
        (Process.run ~output:To_stderr
           [ Sys.executable_name; "echo"; "payload" ])
  | "signal" -> Unix.kill (Unix.getpid ()) Sys.sigterm
  | "hold-silent" | "hold-writing" ->
      (* Leave a descendant holding the output pipes, then exit 7. *)
      let child = Unix.fork () in
      if child = 0 then (
        Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
        let until = Unix.gettimeofday () +. 10. in
        (try
           while Unix.gettimeofday () < until do
             if mode = "hold-writing" then (
               output_string stdout "descendant\n";
               flush stdout);
             ignore (Unix.select [] [] [] 0.01)
           done
         with Sys_error _ -> ());
        Unix._exit 0)
      else (
        Out_channel.with_open_bin Sys.argv.(2) (fun ch ->
            Printf.fprintf ch "%d" child);
        exit 7)
  | "early-eof" ->
      Unix.close Unix.stdout;
      Unix.close Unix.stderr;
      ignore (Unix.select [] [] [] 0.2);
      Unix._exit 7
  | "barrier" ->
      (* Signal readiness at argv.(2), wait for argv.(3), print argv.(4). *)
      Out_channel.with_open_bin Sys.argv.(2) (fun ch ->
          output_string ch "ready");
      let deadline = Unix.gettimeofday () +. 2. in
      while
        (not (Sys.file_exists Sys.argv.(3))) && Unix.gettimeofday () < deadline
      do
        ignore (Unix.select [] [] [] 0.005)
      done;
      if not (Sys.file_exists Sys.argv.(3)) then exit 99;
      print_string Sys.argv.(4)
  | _ -> assert false

let helper_modes =
  [
    "echo";
    "large";
    "exit";
    "to-stderr";
    "signal";
    "hold-silent";
    "hold-writing";
    "early-eof";
    "barrier";
  ]

(* Dispatch helper modes before Alcotest sees the arguments. *)
let () =
  if Array.length Sys.argv > 1 && List.mem Sys.argv.(1) helper_modes then (
    helper Sys.argv.(1);
    exit 0)

let run args =
  match Process.run (Sys.executable_name :: args) with
  | Ok r -> r
  | Error e -> failwith e.message

let status =
  let pp ppf = function
    | Unix.WEXITED n -> Format.fprintf ppf "exited %d" n
    | Unix.WSIGNALED n -> Format.fprintf ppf "killed by signal %d" n
    | Unix.WSTOPPED n -> Format.fprintf ppf "stopped by signal %d" n
  in
  Alcotest.testable pp ( = )

let capture () =
  let literal = "hello ; $(echo bad) ' \" world" in
  Alcotest.(check string)
    "argument passed literally" literal (run [ "echo"; literal ]).stdout;
  let r = run [ "large" ] in
  Alcotest.(check int) "large stdout" 100000 (String.length r.stdout);
  Alcotest.(check int) "large stderr" 100000 (String.length r.stderr);
  assert ((run [ "exit" ]).status = Unix.WEXITED 7);
  assert ((run [ "signal" ]).status = Unix.WSIGNALED Sys.sigterm);
  assert (Result.is_error (Process.run [ "/nonexistent/deco-test-command" ]));
  assert (Result.is_error (Process.run []));
  assert (
    match Process.run ~output:Inherit [ Sys.executable_name; "echo"; "" ] with
    | Ok r -> r.status = Unix.WEXITED 0 && r.stdout = ""
    | _ -> false);
  (* To_stderr sends the child's stdout to Deco's stderr. *)
  let r = run [ "to-stderr" ] in
  Alcotest.(check string) "stdout" "" r.stdout;
  Alcotest.(check string) "stderr" "payload" r.stderr

let stream () =
  let log = Buffer.create 32 in
  let result =
    Process.run_stream ~on_chunk:(Buffer.add_string log)
      ~poll:(fun () -> ())
      [ Sys.executable_name; "large" ]
  in
  assert (match result with Ok r -> r.status = Unix.WEXITED 0 | _ -> false);
  Alcotest.(check int) "streamed bytes" 200000 (Buffer.length log)

let poll_while_capturing () =
  let polls = ref 0 in
  let result =
    Process.run
      ~poll:(fun () -> incr polls)
      [ Sys.executable_name; "echo"; "captured output" ]
  in
  assert (!polls > 0);
  match result with
  | Ok r ->
      assert (r.status = Unix.WEXITED 0);
      Alcotest.(check string) "stdout" "captured output" r.stdout;
      Alcotest.(check string) "stderr" "" r.stderr
  | Error e -> Alcotest.fail e.message

(* Streaming ends when the child exits, even while a descendant holds the
   pipes. Each mode runs in a forked worker under a watchdog. *)
let pipe_holders () =
  List.iter
    (fun mode ->
      let pidfile = Filename.temp_file "deco-descendant-" ".pid" in
      let worker = Unix.fork () in
      if worker = 0 then
        Unix._exit
          (try
             match
               Process.run_stream
                 ~on_chunk:(fun _ -> ())
                 ~poll:(fun () -> ())
                 [ Sys.executable_name; mode; pidfile ]
             with
             | Ok r when r.status = Unix.WEXITED 7 -> 0
             | _ -> 1
           with _ -> 127);
      Fun.protect
        ~finally:(fun () ->
          let contents =
            In_channel.with_open_bin pidfile In_channel.input_all
          in
          (match int_of_string_opt contents with
          | Some pid -> (
              try Unix.kill pid Sys.sigterm
              with Unix.Unix_error (Unix.ESRCH, _, _) -> ())
          | None -> ());
          Sys.remove pidfile)
        (fun () ->
          let until = Unix.gettimeofday () +. 5. in
          let rec wait () =
            let pid, status = Unix.waitpid [ Unix.WNOHANG ] worker in
            if pid <> 0 then
              Alcotest.(check int)
                (mode ^ " worker exit") 0
                (match status with Unix.WEXITED n -> n | _ -> -1)
            else if Unix.gettimeofday () > until then (
              Unix.kill worker Sys.sigkill;
              ignore (Unix.waitpid [] worker);
              failwith "Streaming watchdog expired")
            else (
              ignore (Unix.select [] [] [] 0.02);
              wait ())
          in
          wait ()))
    [ "hold-silent"; "hold-writing"; "early-eof" ]

let stream_status () =
  List.iter
    (fun (mode, expected) ->
      match
        Process.run_stream
          ~on_chunk:(fun _ -> ())
          ~poll:(fun () -> ())
          [ Sys.executable_name; mode ]
      with
      | Ok r -> Alcotest.check status mode expected r.status
      | Error e -> Alcotest.fail e.message)
    [ ("exit", Unix.WEXITED 7); ("signal", Unix.WSIGNALED Sys.sigterm) ]

let stream_callback_raises () =
  Alcotest.check_raises "callback exception" (Failure "callback") (fun () ->
      ignore
        (Process.run_stream
           ~on_chunk:(fun _ -> failwith "callback")
           ~poll:(fun () -> ())
           [ Sys.executable_name; "echo"; "output" ]))

let forward_signals () =
  List.iter
    (fun signal ->
      let previous = Sys.signal signal Sys.Signal_ignore in
      Fun.protect
        ~finally:(fun () -> Sys.set_signal signal previous)
        (fun () ->
          let sent = ref false in
          let result =
            Process.run ~forward_signals:true
              ~poll:(fun () ->
                if not !sent then (
                  sent := true;
                  Unix.kill (Unix.getpid ()) signal))
              [ "/bin/sleep"; "10" ]
          in
          assert (
            match result with
            | Ok r -> r.status = Unix.WSIGNALED signal
            | Error _ -> false);
          let restored = Sys.signal signal Sys.Signal_ignore in
          assert (restored = Sys.Signal_ignore)))
    [ Sys.sigint; Sys.sigterm ]

(* Prefetched commands run concurrently: each barrier waits for the other. *)
let concurrent_batch () =
  let root = Filename.temp_file "deco-batch-barrier" "" in
  Unix.unlink root;
  Unix.mkdir root 0o700;
  Fun.protect
    ~finally:(fun () ->
      Array.iter
        (fun name -> Unix.unlink (Filename.concat root name))
        (Sys.readdir root);
      Unix.rmdir root)
    (fun () ->
      let a = Filename.concat root "a" and b = Filename.concat root "b" in
      let prefetched commands =
        let reader = Result.get_ok (Container_runtime.preflight commands) in
        List.map reader commands
      in
      let results =
        prefetched
          [
            [ Sys.executable_name; "barrier"; a; b; "first" ];
            [ Sys.executable_name; "barrier"; b; a; "second" ];
            [ "/nonexistent/deco-batch-test" ];
            [ Sys.executable_name; "large" ];
          ]
      in
      match results with
      | [ Ok first; Ok second; Error _; Ok large ] ->
          assert (first.status = Unix.WEXITED 0);
          Alcotest.(check string) "first" "first" first.stdout;
          assert (second.status = Unix.WEXITED 0);
          Alcotest.(check string) "second" "second" second.stdout;
          Alcotest.(check int)
            "large stdout" 100000
            (String.length large.stdout);
          Alcotest.(check int)
            "large stderr" 100000
            (String.length large.stderr)
      | _ -> assert false)

let batch_forwards_signals () =
  let sent = ref false in
  let results =
    Process.run_many ~forward_signals:true
      ~poll:(fun () ->
        if not !sent then (
          sent := true;
          Unix.kill (Unix.getpid ()) Sys.sigterm))
      [ [ "/bin/sleep"; "2" ]; [ "/bin/sleep"; "2" ] ]
  in
  List.iter
    (function
      | Ok r ->
          Alcotest.check status "status" (Unix.WSIGNALED Sys.sigterm)
            r.Process.status
      | Error e -> Alcotest.fail e.Process.message)
    results

(* A raising poll stops the batch and reaps every child. *)
let batch_poll_raises () =
  Alcotest.check_raises "poll exception" (Failure "batch poll") (fun () ->
      ignore
        (Process.run_many
           ~poll:(fun () -> failwith "batch poll")
           [ [ "/bin/sleep"; "2" ] ]));
  assert (
    try
      ignore (Unix.waitpid [ Unix.WNOHANG ] (-1));
      false
    with Unix.Unix_error (Unix.ECHILD, _, _) -> true)

(* A program that cannot be started is named in the error, by every runner. *)
let launch_errors () =
  let dir = Filename.temp_dir "deco-process-" "" in
  let missing = Filename.concat dir "missing-program" in
  let blocked = Filename.concat dir "not-executable" in
  Out_channel.with_open_bin blocked (fun c -> output_string c "#!/bin/sh\n");
  Unix.chmod blocked 0o600;
  let expect message = function
    | Error { Process.operation = "launch"; message = actual }
      when actual = message ->
        ()
    | Error e -> failwith ("Unexpected error: " ^ e.operation ^ ": " ^ e.message)
    | Ok _ -> failwith "Expected a launch error"
  in
  Fun.protect
    ~finally:(fun () ->
      Sys.remove blocked;
      Unix.rmdir dir)
    (fun () ->
      List.iter
        (fun (program, reason) ->
          let message = program ^ ": " ^ reason in
          (match Process.run [ program ] with
          | Error e ->
              Alcotest.(check bool)
                (program ^ " not found")
                (reason = "command not found")
                (Process.not_found e)
          | Ok _ -> failwith "Expected a launch error");
          expect message (Process.run [ program ]);
          expect message (Process.run ~output:Inherit [ program ]);
          expect message
            (Process.run_stream ~on_chunk:ignore ~poll:ignore [ program ]);
          (* One failed launch does not affect the rest of a batch. *)
          match
            Process.run_many
              [ [ program ]; [ Sys.executable_name; "echo"; "ok" ] ]
          with
          | [ first; Ok second ] ->
              expect message first;
              Alcotest.(check string) "rest of the batch" "ok" second.stdout
          | _ -> failwith "Expected one result per command")
        [
          (missing, "command not found");
          (blocked, "permission denied");
          ("deco-test-command-not-on-path", "command not found");
        ])

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "process"
    [
      ( "run",
        [
          case "capture" capture;
          case "poll while capturing" poll_while_capturing;
          case "forward signals" forward_signals;
          case "launch errors" launch_errors;
        ] );
      ( "run_stream",
        [
          case "stream output" stream;
          case "descendants holding pipes" pipe_holders;
          case "exit status" stream_status;
          case "callback exception" stream_callback_raises;
        ] );
      ( "run_many",
        [
          case "concurrent batch" concurrent_batch;
          case "forward signals" batch_forwards_signals;
          case "poll exception" batch_poll_raises;
        ] );
    ]
