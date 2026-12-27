type argument =
  | Literal of string
  | Redacted of { shown : string; actual : string }
  | Image_id
  | Container_id
  | Built_at

let resolve ?(now = Unix.gettimeofday) ~image_id ~container_id command =
  List.map
    (function
      | Literal s -> s
      | Redacted { actual; _ } -> actual
      | Image_id -> image_id
      | Container_id -> container_id
      | Built_at -> Image_age.label ^ "=" ^ Image_age.label_value (now ()))
    command

let value = function
  | Literal s | Redacted { actual = s; _ } -> Some s
  | Image_id | Container_id | Built_at -> None

let contains_nul command =
  List.exists
    (fun argument ->
      match value argument with
      | Some s -> String.contains s '\000'
      | None -> false)
    command

let quote s =
  if
    s <> ""
    && String.for_all
         (function
           | 'a' .. 'z'
           | 'A' .. 'Z'
           | '0' .. '9'
           | '_' | '-' | '.' | '/' | ':' | '=' | ',' | '@' | '+' ->
               true
           | _ -> false)
         s
  then s
  else "'" ^ String.concat "'\\''" (String.split_on_char '\'' s) ^ "'"

let escape_literals command =
  List.map
    (function
      | Literal s -> Literal (Terminal_text.escape s)
      | Redacted { shown; actual } ->
          Redacted { shown = Terminal_text.escape shown; actual }
      | (Image_id | Container_id | Built_at) as placeholder -> placeholder)
    command

let render_command command =
  String.concat " "
    (List.map
       (function
         | Literal s | Redacted { shown = s; _ } -> quote s
         | Image_id -> "'<image-id>'"
         | Container_id -> "'<container-id>'"
         | Built_at -> quote (Image_age.label ^ "=<build-time>"))
       command)

let render_multiline command =
  let paired =
    [
      "--file";
      "--tag";
      "--target";
      "--label";
      "--build-arg";
      "--env";
      "--env-file";
      "--name";
      "--user";
      "--workdir";
      "--volume";
      "--mount";
      "--";
    ]
  in
  let rec groups = function
    | [] -> []
    | (Literal flag as arg) :: value :: rest when List.mem flag paired ->
        render_command [ arg; value ] :: groups rest
    | arg :: rest -> render_command [ arg ] :: groups rest
  in
  let prefix, rest =
    match command with
    (* A resource group stays with its verb, as in [volume create]. *)
    | executable
      :: Literal "--remote=false"
      :: (Literal ("container" | "image" | "volume") as group)
      :: verb :: rest ->
        ([ executable; Literal "--remote=false"; group; verb ], rest)
    | executable :: Literal "--remote=false" :: subcommand :: rest ->
        ([ executable; Literal "--remote=false"; subcommand ], rest)
    | executable :: subcommand :: rest -> ([ executable; subcommand ], rest)
    | rest -> ([], rest)
  in
  match prefix with
  | _ :: _ -> (
      "    " ^ render_command prefix
      ^
      match groups rest with
      | [] -> ""
      | xs -> " \\\n      " ^ String.concat " \\\n      " xs)
  | [] -> "    " ^ render_command rest

let render_steps steps =
  String.concat ""
    (List.mapi (fun i step -> Printf.sprintf "%d. %s\n" (i + 1) step) steps)
