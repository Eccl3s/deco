let alcotest_argv n =
  Array.append
    [| Sys.argv.(0) |]
    (Array.sub Sys.argv (n + 1) (Array.length Sys.argv - n - 1))
