open Deco

let result ?(status = Unix.WEXITED 0) stdout =
  Ok { Process.status; stdout; stderr = "" }

let container ?project ?(root = Some "/src/project") id =
  let labels =
    ("dev.deco.managed", `String "true")
    :: List.filter_map
         (fun (key, value) -> Option.map (fun v -> (key, `String v)) value)
         [ ("dev.deco.project", project); ("dev.deco.project-root", root) ]
  in
  `Assoc
    [
      ("Id", `String id);
      ("Names", `List [ `String id ]);
      ("State", `String "exited");
      ("Image", `String "");
      ("ImageID", `String "");
      ("Labels", `Assoc labels);
    ]

let names response =
  let calls = ref 0 in
  let run _ =
    incr calls;
    response
  in
  let names = Completion.project_names ~run () in
  Alcotest.(check int) "one Podman call" 1 !calls;
  names

let listing containers = result (Yojson.Basic.to_string (`List containers))

(* Sorted, without duplicates or containers that have no project label. *)
let sorted_unique () =
  assert (names (listing []) = []);
  Alcotest.(check (list string))
    "project names" [ "alpha"; "zeta" ]
    (names
       (listing
          [
            container ~project:"zeta" "c1";
            container ~project:"alpha" "c2";
            container "c3";
            container ~project:"zeta" "c4";
          ]))

(* A project can only be selected through an absolute root label. One usable
   container is enough. *)
let absolute_root () =
  Alcotest.(check (list string))
    "usable project" [ "usable" ]
    (names
       (listing
          [
            container ~project:"missing" ~root:None "c1";
            container ~project:"empty" ~root:(Some "") "c2";
            container ~project:"relative" ~root:(Some "src/project") "c3";
            container ~project:"usable" ~root:None "c4";
            container ~project:"usable" "c5";
          ]))

(* Labels that are not valid project names are never offered. *)
let valid_names () =
  let invalid =
    [
      "";
      "-d";
      "two words";
      "$(id)";
      "a;b";
      "line\nitem";
      "esc\027[31m";
      "h\xc3\xa9";
      String.make 129 'a';
    ]
  in
  assert (
    names
      (listing
         (List.mapi
            (fun i project -> container ~project (Printf.sprintf "c%d" i))
            ("a.b_c-1" :: invalid)))
    = [ "a.b_c-1" ])

(* Failures give no candidates. *)
let failures () =
  assert (names (Error { Process.operation = "launch"; message = "x" }) = []);
  assert (names (result ~status:(Unix.WEXITED 125) "[]") = []);
  assert (names (result "nope") = []);
  assert (names (result "[{}]") = [])

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "completion"
    [
      ( "projects",
        [
          case "sorted and unique" sorted_unique;
          case "absolute root label" absolute_root;
          case "valid names only" valid_names;
          case "failures" failures;
        ] );
    ]
