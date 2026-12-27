let run ?execute ?read_many ?probe ?hook ?on_image (loaded : Config_loader.t)
    ~tty =
  if not tty then
    Error
      {
        Exec.cause =
          Exec.Planning "Shell entry requires stdin and stdout to be terminals";
        started = false;
      }
  else
    Exec.run ?execute ?read_many ?probe ?hook ?on_image
      ~before_exec:(fun ~container_id ->
        Hook.run ?run:hook loaded ~container_id Hook.Pre_enter)
      loaded ~tty:true
      [ loaded.effective.container.shell ]
