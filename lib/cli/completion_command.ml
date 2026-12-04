let execute `Bash =
  print_string Completion_script.bash;
  0

let command =
  let module Arg = Cmdliner.Arg in
  let module Cmd = Cmdliner.Cmd in
  let module Term = Cmdliner.Term in
  let shell =
    Arg.(
      required
      & pos 0 (some (enum [ ("bash", `Bash) ])) None
      & info [] ~docv:"SHELL"
          ~doc:"The shell to generate a script for: $(b,bash).")
  in
  Cmd.v
    (Cmd.info "completion" ~exits:Cli_common.exits
       ~doc:"Generate a shell completion script."
       ~man:
         [
           `S Cmdliner.Manpage.s_description;
           `P "Print a completion script for $(i,SHELL) to standard output.";
           `P
             "To enable completion in Bash 4 or later, add this line to \
              ~/.bashrc:";
           `Pre "  source <(deco completion bash)";
         ])
    Term.(const execute $ shell)
