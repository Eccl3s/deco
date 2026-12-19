type conflict = { label : string; expected : string; actual : string list }

let labels ~project ~project_root =
  [
    ("dev.deco.managed", "true");
    ("dev.deco.project", project);
    ("dev.deco.project-root", project_root);
  ]

let volume_labels = [ ("dev.deco.managed", "true") ]

let check required found =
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

let verify ~project ~project_root found =
  check (labels ~project ~project_root) found

let verify_volume found = check volume_labels found

(* The one definition of a moved resource, shared by [moved] and the hint in
   [describe]. A NUL byte cannot occur in a real path, and [lstat] would report
   such a path missing, so it never names an old root. *)
let moved_root = function
  | [ { label = "dev.deco.project-root"; actual = [ root ]; _ } ]
    when (not (Filename.is_relative root)) && not (String.contains root '\000')
    ->
      Some root
  | _ -> None

let moved ~project ~project_root found =
  match verify ~project ~project_root found with
  | Ok () -> None
  | Error conflicts -> moved_root conflicts

let root_gone path =
  match Unix.lstat path with
  | _ -> false
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> true
  | exception Unix.Unix_error _ -> false

let not_gone old_root =
  Terminal_text.escape old_root
  ^ " still exists or cannot be checked, so Deco does not change what was left \
     there."

let describe ?old_root:(state = `Unchecked) ~kind ~reference conflicts =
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
  let labelled hints =
    String.concat "\n"
      (((noun ^ " " ^ text reference ^ " " ^ summary) :: details) @ hints)
  in
  match (moved_root conflicts, state) with
  | Some old_root, `Gone ->
      (* The old copy is confirmed gone: say what happened and what to run,
         without the label details. Volumes are never moved resources, so
         only a container or an image reaches this. *)
      String.concat "\n"
        [
          noun ^ " " ^ text reference ^ " was left by this project at "
          ^ text old_root ^ ", which no longer exists.";
          (match kind with
          | `Container ->
              "  Run deco assemble to replace it, or deco stop --no-hooks to \
               stop it."
          | `Image | `Volume -> "  Run deco assemble to replace it.");
        ]
  | Some old_root, `Gone_untrusted ->
      (* The same, for a command that accepts it only with trust. *)
      String.concat "\n"
        [
          noun ^ " " ^ text reference ^ " was left by this project at "
          ^ text old_root ^ ", which no longer exists.";
          "  Run deco trust, then deco assemble or deco remove.";
        ]
  | Some old_root, `Present ->
      labelled
        [
          "  " ^ not_gone old_root; "  If that copy is still in use, " ^ rename;
        ]
  | Some old_root, `Unchecked ->
      labelled
        [
          "  If the project was moved from " ^ text old_root
          ^ " and that copy no longer exists, run deco assemble to replace \
             this project's old container and image.";
          "  Otherwise, " ^ rename;
        ]
  | None, _ -> labelled [ "  To keep it, " ^ rename ]

let describe_copy ~copies ~keys ~derived ~volumes =
  let text = Terminal_text.escape in
  let noun = function `Container -> "container" | `Image -> "image" in
  let rec join = function
    | [] -> ""
    | [ x ] -> x
    | [ x; y ] -> x ^ " and " ^ y
    | x :: rest -> x ^ ", " ^ join rest
  in
  let roots =
    List.sort_uniq String.compare (List.map (fun (_, _, r) -> r) copies)
  in
  let verb = match copies with [ _ ] -> "belongs" | _ -> "belong" in
  let first, that =
    match roots with
    | [ root ] ->
        ( join (List.map (fun (k, r, _) -> noun k ^ " " ^ text r) copies)
          ^ " " ^ verb ^ " to the copy of this project at " ^ text root
          ^ ", which still exists or cannot be checked.",
          ("that copy is no longer needed", "in it") )
    | _ ->
        ( join
            (List.map
               (fun (k, r, root) ->
                 noun k ^ " " ^ text r ^ " (at " ^ text root ^ ")")
               copies)
          ^ " " ^ verb
          ^ " to copies of this project that still exist or cannot be checked.",
          ("those copies are no longer needed", "in them") )
  in
  let follows =
    match derived with
    | [] -> ""
    | kinds ->
        " (the default "
        ^ join (List.map noun kinds)
        ^ (match kinds with [ _ ] -> " name follows" | _ -> " names follow")
        ^ " [project].name)"
  in
  let needed, where = that in
  (* The copies use the same volume sources, and any project may use a Deco
     volume: renaming does not separate them, and removing the old copy's
     volumes would remove this one's. *)
  let shared, remove =
    match volumes with
    | [] -> ([], "deco remove")
    | names ->
        ( [
            "  Both copies would still share the named "
            ^ (match names with [ _ ] -> "volume " | _ -> "volumes ")
            ^ join (List.map text names)
            ^ "; change their [[mounts.volumes]] sources to separate them.";
          ],
          "deco remove --keep-volumes" )
  in
  String.concat "\n"
    ([
       first;
       "  To use both, set " ^ join keys ^ " in .deco/config.toml" ^ follows
       ^ ".";
     ]
    @ shared
    @ [
        "  Or, if " ^ needed ^ ", run " ^ remove ^ " " ^ where
        ^ ", then run this command again.";
      ])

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
