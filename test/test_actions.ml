open Deco

let actions =
  [ ("build", "make"); ("long-name", "make check"); ("t", "a\027[2J\nb") ]

(* No actions print a message, or an empty JSON list. *)
let empty () =
  Alcotest.(check string)
    "human" "No actions configured.\n" (Actions.render_human []);
  Alcotest.(check string) "JSON" "[]\n" (Actions.render_json [])

(* A framed table; control characters are escaped, so each action stays on
   one row. *)
let table () =
  Alcotest.(check string)
    "table"
    "┌───────────┬───────────────┐\n\
     │ NAME      │ COMMAND       │\n\
     ├───────────┼───────────────┤\n\
     │ build     │ make          │\n\
     │ long-name │ make check    │\n\
     │ t         │ a\\x1b[2J\\x0ab │\n\
     └───────────┴───────────────┘\n"
    (Actions.render_human actions)

(* JSON keeps the exact command, escaped as JSON. *)
let json () =
  let json = Yojson.Basic.from_string (Actions.render_json actions) in
  assert (
    json
    = `List
        (List.map
           (fun (name, command) ->
             `Assoc [ ("name", `String name); ("command", `String command) ])
           actions));
  assert (not (String.contains (Actions.render_json actions) '\027'))

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "actions"
    [
      ( "actions",
        [ case "no actions" empty; case "table" table; case "JSON" json ] );
    ]
