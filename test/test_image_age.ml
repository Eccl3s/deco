open Deco

let at = 1_800_000_000.
let day = 86400
let label at = (Image_age.label, Image_age.label_value at)

let status ?(now = at) ?(max_age = Some day) labels =
  match Image_age.of_labels ~now ~max_age labels with
  | Image_age.Unknown -> "unknown"
  | Built { stale; _ } -> if stale then "stale" else "fresh"

let check name expected actual = Alcotest.(check string) name expected actual

let label_format () =
  check "name" "dev.deco.built-at" Image_age.label;
  check "UTC, whole seconds" "2027-01-15T08:00:00Z"
    (Image_age.label_value (at +. 0.9))

let limit () =
  let check name ?max_age expected seconds =
    let now = at +. float_of_int seconds in
    check name expected (status ~now ?max_age [ ("other", "x"); label at ])
  in
  check "just built" "fresh" 0;
  check "exactly at the limit" "fresh" day;
  check "past the limit" "stale" (day + 1);
  check "no limit" ~max_age:None "fresh" (1000 * day);
  match Image_age.of_labels ~now:(at +. 90.) ~max_age:None [ label at ] with
  | Built { at = built; age; _ } ->
      Alcotest.(check (float 0.)) "built at" at built;
      Alcotest.(check (float 0.)) "age" 90. age
  | Unknown -> Alcotest.fail "Expected a known age"

let unknown () =
  let now = at +. float_of_int (10 * day) in
  check "missing" "unknown" (status ~now []);
  check "duplicated" "unknown" (status ~now [ label at; label at ]);
  check "in the future" "unknown" (status [ label (at +. 1.) ]);
  List.iter
    (fun value ->
      check value "unknown" (status ~now [ (Image_age.label, value) ]))
    [ ""; "yesterday"; "1800000000"; "2027-01-15"; "2027-01-15T08:00:00" ]

let warning () =
  let warning ?(max_age = Some day) days =
    Image_age.warning
      (Image_age.of_labels
         ~now:(at +. float_of_int (days * day))
         ~max_age
         [ label at ])
  in
  let check = Alcotest.(check (option string)) in
  check "stale"
    (Some "warning: image built 12 days ago; run 'deco refresh' to rebuild it")
    (warning 12);
  check "fresh" None (warning 1);
  check "no limit" None (warning ~max_age:None 12);
  check "unknown" None (Image_age.warning Unknown)

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "image_age"
    [
      ( "image_age",
        [
          case "label" label_format;
          case "age limit" limit;
          case "unknown age" unknown;
          case "warning" warning;
        ] );
    ]
