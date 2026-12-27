type t = Unknown | Built of { at : float; age : float; stale : bool }

let label = "dev.deco.built-at"
let label_value = Timestamp.to_rfc3339

let of_labels ~now ~max_age labels =
  match List.filter (fun (key, _) -> key = label) labels with
  | [ (_, value) ] -> (
      match Timestamp.parse value with
      | Some at when at <= now ->
          let age = now -. at in
          let stale =
            match max_age with
            | None -> false
            | Some limit -> age > float_of_int limit
          in
          Built { at; age; stale }
      | Some _ | None -> Unknown)
  | [] | _ :: _ :: _ -> Unknown

let warning = function
  | Built { at; age; stale = true } ->
      Some
        ("warning: image built "
        ^ Timestamp.age ~now:(at +. age) at
        ^ "; run 'deco refresh' to rebuild it")
  | Built { stale = false; _ } | Unknown -> None
