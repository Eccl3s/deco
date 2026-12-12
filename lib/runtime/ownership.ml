type conflict = { label : string; expected : string; actual : string list }

let labels ~project ~project_root =
  [
    ("dev.deco.managed", "true");
    ("dev.deco.project", project);
    ("dev.deco.project-root", project_root);
  ]

let verify ~project ~project_root found =
  let required = labels ~project ~project_root in
  let conflicts =
    List.filter_map
      (fun (label, expected) ->
        let values =
          List.filter_map
            (fun (k, v) -> if k = label then Some v else None)
            found
        in
        if values = [ expected ] then None
        else Some { label; expected; actual = values })
      required
  in
  match conflicts with [] -> Ok () | xs -> Error xs

(* The one definition of a moved resource, shared by [moved] and the hint in
   [describe]. A NUL byte cannot occur in a real path, and [lstat] would report
   such a path missing, so it never names an old root. *)
let old_root = function
  | [ { label = "dev.deco.project-root"; actual = [ root ]; _ } ]
    when (not (Filename.is_relative root)) && not (String.contains root '\000')
    ->
      Some root
  | _ -> None

let moved ~project ~project_root found =
  match verify ~project ~project_root found with
  | Ok () -> None
  | Error conflicts -> old_root conflicts

let root_gone path =
  match Unix.lstat path with
  | _ -> false
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> true
  | exception Unix.Unix_error _ -> false

let not_gone old_root =
  Terminal_text.escape old_root
  ^ " still exists or cannot be checked, so deco remove --force does not \
     remove it."

let describe ?(old_root_present = false) ~kind ~reference conflicts =
  let text = Terminal_text.escape in
  let quoted s = "\"" ^ text s ^ "\"" in
  let noun, key =
    match kind with
    | `Container -> ("container", "[container].name")
    | `Image -> ("image", "[image].name")
    | `Volume -> ("volume", "the [[mounts.volumes]] source")
  in
  let find label = List.find_opt (fun c -> c.label = label) conflicts in
  let summary =
    match
      ( find "dev.deco.managed",
        find "dev.deco.project",
        find "dev.deco.project-root" )
    with
    | Some _, _, _ -> "exists but was not created by Deco"
    | None, Some { actual = [ other ]; _ }, _ ->
        "belongs to Deco project " ^ quoted other
    | None, Some _, _ -> "has conflicting Deco project labels"
    | None, None, Some _ ->
        "belongs to a Deco project with the same name at another location"
    | None, None, None -> "has different ownership labels"
  in
  let found = function
    | [] -> "missing"
    | [ value ] -> "found " ^ quoted value
    | values ->
        "found " ^ String.concat ", " (List.map quoted values) ^ " (duplicated)"
  in
  let details =
    List.map
      (fun c ->
        Printf.sprintf "  %s: expected %s, %s" c.label (quoted c.expected)
          (found c.actual))
      conflicts
  in
  let rename =
    "set " ^ key ^ " in .deco/config.toml to use a different name."
  in
  let hints =
    match old_root conflicts with
    | Some old_root when old_root_present ->
        [
          "  " ^ not_gone old_root; "  If that copy is still in use, " ^ rename;
        ]
    | Some old_root ->
        [
          "  If the project was moved from " ^ text old_root
          ^ " and that copy no longer exists, remove this project's old \
             container, image and named volumes with:";
          "    deco remove --force";
          "  That deletes the data in its named volumes. To keep a copy of \
           one, first run:";
          ("    podman volume export --output FILE "
          ^
          match kind with
          | `Volume -> text reference
          | `Container | `Image -> "VOLUME");
          "  Otherwise, " ^ rename;
        ]
    | None -> [ "  To keep it, " ^ rename ]
  in
  String.concat "\n"
    (((noun ^ " " ^ text reference ^ " " ^ summary) :: details) @ hints)

type identity = User_identity.ids = { uid : int; gid : int }

let identity_key = "dev.deco.user-identity"

let identity_label { uid; gid } =
  (identity_key, Printf.sprintf "uid:%d,gid:%d" uid gid)

let identity labels =
  let parse prefix s =
    if not (String.starts_with ~prefix s) then None
    else
      let value =
        String.sub s (String.length prefix)
          (String.length s - String.length prefix)
      in
      if
        value = "" || not (String.for_all (fun c -> c >= '0' && c <= '9') value)
      then None
      else
        match int_of_string_opt value with
        | Some n when Int64.of_int n <= 4294967294L -> Some n
        | _ -> None
  in
  match
    List.filter_map
      (fun (k, v) -> if k = identity_key then Some v else None)
      labels
  with
  | [] -> Ok None
  | [ value ] -> (
      match String.split_on_char ',' value with
      | [ u; g ] -> (
          match (parse "uid:" u, parse "gid:" g) with
          | Some uid, Some gid -> Ok (Some { uid; gid })
          | _ -> Error "Malformed user identity label")
      | _ -> Error "Malformed user identity label")
  | _ -> Error "Duplicate user identity label"
