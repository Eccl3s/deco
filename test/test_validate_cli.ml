(* CLI tests for deco validate's resource limit check against a fake Podman
   that answers only podman info; any other command fails the run. *)

let write p s = Out_channel.with_open_bin p (fun c -> output_string c s)
let read p = In_channel.with_open_bin p In_channel.input_all

let rec cleanup p =
  if (Unix.lstat p).st_kind = Unix.S_DIR then (
    Array.iter (fun n -> cleanup (Filename.concat p n)) (Sys.readdir p);
    Unix.rmdir p)
  else Unix.unlink p

let contains s fragment =
  let rec loop i =
    i + String.length fragment <= String.length s
    && (String.sub s i (String.length fragment) = fragment || loop (i + 1))
  in
  loop 0

(* Only shell builtins are used, since PATH may hold just the fake. *)
let script ?(status = 0) info =
  String.concat "\n"
    [
      "#!/bin/sh";
      "shift";
      "printf '%s\\n' \"$*\" >> \"$DECO_TEST_LOG\"";
      "case \"$*\" in";
      "'info --format json') printf '%s' '" ^ info ^ "'; exit "
      ^ string_of_int status ^ " ;;";
      "*) exit 99 ;;";
      "esac";
      "";
    ]

let host controllers =
  Printf.sprintf
    {|{"host":{"cgroupVersion":"v2","cgroupControllers":[%s],"cpus":4,"security":{"rootless":true}}}|}
    (String.concat "," (List.map (Printf.sprintf "%S") controllers))

let () =
  let binary = Unix.realpath Sys.argv.(1) in
  let temp = Filename.temp_file "deco-validate-cli" "" in
  Unix.unlink temp;
  Unix.mkdir temp 0o700;
  Fun.protect
    ~finally:(fun () -> cleanup temp)
    (fun () ->
      let temp = Unix.realpath temp in
      let mkdir p = Unix.mkdir (temp ^ p) 0o700 in
      mkdir "/.deco";
      mkdir "/.deco/build";
      mkdir "/fake";
      let config = temp ^ "/.deco/config.toml" in
      write (temp ^ "/.deco/build/Containerfile") "FROM scratch\n";
      let log = temp ^ "/calls" in
      let fake = temp ^ "/fake/podman" in
      let run ?(path = temp ^ "/fake") ?term expected =
        (try Unix.unlink log with Unix.Unix_error _ -> ());
        let out = temp ^ "/out" and err = temp ^ "/err" in
        let fd p =
          Unix.openfile p [ Unix.O_CREAT; Unix.O_TRUNC; Unix.O_WRONLY ] 0o600
        in
        let o = fd out and e = fd err in
        let pid = Unix.fork () in
        if pid = 0 then (
          let inherited =
            Array.to_list (Unix.environment ())
            |> List.filter (fun entry ->
                not
                  (List.exists
                     (fun prefix -> String.starts_with ~prefix entry)
                     [ "PATH="; "TERM="; "DECO_TEST_"; "XDG_STATE_HOME=" ]))
          in
          let env =
            [
              "PATH=" ^ path;
              "XDG_STATE_HOME=" ^ temp ^ "/state";
              "DECO_TEST_LOG=" ^ log;
            ]
            @ Option.to_list (Option.map (fun term -> "TERM=" ^ term) term)
            @ inherited
          in
          Unix.dup2 o Unix.stdout;
          Unix.dup2 e Unix.stderr;
          Unix.close o;
          Unix.close e;
          Unix.execve binary
            [| binary; "validate"; "--project-dir"; temp |]
            (Array.of_list env));
        Unix.close o;
        Unix.close e;
        let _, status = Unix.waitpid [] pid in
        let stdout = read out and stderr = read err in
        if status <> Unix.WEXITED expected then
          failwith
            (Printf.sprintf "expected exit %d\nstdout: %s\nstderr: %s" expected
               stdout stderr);
        assert (not (String.contains stdout '\027'));
        assert (not (String.contains stderr '\027'));
        (stdout, stderr)
      in
      let calls () = if Sys.file_exists log then read log else "" in
      let valid = "Configuration valid: " ^ config ^ "\n" in
      List.iter
        (fun term ->
          (* Without limits, Podman is never asked. *)
          write config "[project]\nname='example'\n";
          write fake (script ~status:99 "");
          Unix.chmod fake 0o700;
          assert (run ?term 0 = (valid, ""));
          assert (calls () = "");
          write config
            "[project]\n\
             name='example'\n\
             [container.resources]\n\
             cpus=2\n\
             memory='512m'\n\
             pids=64\n";
          (* Every limit can be applied. *)
          write fake (script (host [ "cpu"; "memory"; "pids" ]));
          assert (run ?term 0 = (valid, ""));
          assert (calls () = "info --format json\n");
          (* This host's shape: rootless cgroups v2 without cpu. *)
          write fake (script (host [ "memory" ]));
          let out, err = run ?term 2 in
          assert (out = "");
          assert (
            err
            = "Invalid configuration: " ^ config
              ^ "\n\n\
                \  container.resources.cpus requires the cpu cgroup \
                 controller, which Podman cannot use on this host\n\
                \  container.resources.pids requires the pids cgroup \
                 controller, which Podman cannot use on this host\n");
          (* cpus above the online CPU count. *)
          write fake (script (host [ "cpu"; "memory"; "pids" ]));
          write config
            "[project]\nname='example'\n[container.resources]\ncpus=4.5\n";
          let _, err = run ?term 2 in
          assert (
            contains err
              "  container.resources.cpus is 4.5, more than the host's 4 \
               online CPUs\n");
          (* Podman unavailable: valid, with the skipped check noted. *)
          List.iter
            (fun run ->
              let out, err = run () in
              assert (out = valid);
              assert (
                String.starts_with
                  ~prefix:
                    "deco: Resource limits were not checked against Podman: "
                  err))
            [
              (fun () -> run ~path:"/nonexistent" ?term 0);
              (fun () ->
                write fake (script ~status:125 "");
                run ?term 0);
            ];
          let out, err = run ~path:"/nonexistent" ?term 0 in
          assert (out = valid);
          assert (contains err "Podman was not found on PATH"))
        [ None; Some "xterm-256color" ])
