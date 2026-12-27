(** Helpers shared by test executables that take arguments of their own. *)

val alcotest_argv : int -> string array
(** [alcotest_argv n] is the command line for [Alcotest.run ~argv] when the
    first [n] arguments are the test's own: the executable name followed by
    every argument after them, such as [test suite 2]. *)
