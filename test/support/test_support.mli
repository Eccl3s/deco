(** Helpers shared by test executables, mainly the CLI tests. *)

val alcotest_argv : int -> string array
(** [alcotest_argv n] is the command line for [Alcotest.run ~argv] when the
    first [n] arguments are the test's own: the executable name followed by
    every argument after them, such as [test suite 2]. *)

val each_term : (string option -> unit) -> unit
(** [each_term f] runs [f None], for no [TERM], then
    [f (Some "xterm-256color")], for a colour terminal. Each pass first prints
    its value, so the output of a failed case shows which pass failed. *)

(** {1 Files} *)

val temp_dir : string -> string
(** [temp_dir prefix] creates a new directory in the system temporary directory,
    named with [prefix], and returns its real path. It is removed with
    everything in it when the program exits. *)

val cleanup : string -> unit
(** [cleanup path] removes [path], and everything in it if it is a directory.
    Symbolic links are removed, not followed. *)

val write : string -> string -> unit
(** [write path text] replaces the contents of [path] with [text]. *)

val read : string -> string
(** [read path] is the contents of [path]. *)

val contains : string -> string -> bool
(** [contains text fragment] is whether [fragment] occurs in [text]. *)

(** {1 Processes} *)

type output = { status : Unix.process_status; stdout : string; stderr : string }

val run :
  ?cwd:string ->
  ?env:(string * string) list ->
  ?unset:string list ->
  ?stdin:string ->
  string ->
  string list ->
  output
(** [run program args] runs [program] with [args] and waits for it. A [program]
    without a [/] is looked up on the child's [PATH]. Standard input is
    inherited, or read from the file [stdin]; standard output and error are
    collected.

    The child starts in [cwd] (default: the current directory). Its environment
    is inherited without the variables named in [unset], where a name ending in
    [*] matches every variable it is a prefix of, and with each [env] binding
    set, replacing any inherited value; when [env] binds a name twice, the later
    binding is used. If anything fails before [program] starts, the child exits
    with status 127 without running [at_exit] handlers, so it never continues
    the test or removes its files. *)
