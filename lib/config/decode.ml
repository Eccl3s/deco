open Config_types

type error =
  | Syntax_error of { message : string; location : (int * int) option }
  | Schema_error of Diagnostic.t

let error_to_string = function
  | Syntax_error { message; location = None } -> message
  | Syntax_error { message; location = Some (line, column) } ->
      Printf.sprintf "Line %d, column %d: %s" line column message
  | Schema_error diagnostic -> Diagnostic.to_string diagnostic

let parse input =
  try Ok (Otoml.Parser.from_string input) with
  | Otoml.Parse_error (location, message) ->
      Error [ Syntax_error { message; location } ]
  | Otoml.Duplicate_key message ->
      Error [ Syntax_error { message; location = None } ]
  | Failure message when message = "int_of_string" ->
      Error
        [
          Syntax_error
            {
              message = "Integer exceeds the supported OCaml int range";
              location = None;
            };
        ]
  | Failure message ->
      Error
        [
          Syntax_error
            {
              message = "TOML parser could not decode a value: " ^ message;
              location = None;
            };
        ]

let from_string_with_ignored input =
  let ignored = ref [] in
  let errors = ref [] in
  let sorted_errors () =
    List.map
      (fun diagnostic -> Schema_error diagnostic)
      (List.sort Diagnostic.compare !errors)
  in
  let error path message = errors := Diagnostic.{ path; message } :: !errors in
  let string path = function
    | Otoml.TomlString s -> Some s
    | _ ->
        error path "Expected a string";
        None
  in
  let boolean path = function
    | Otoml.TomlBoolean b -> Some b
    | _ ->
        error path "Expected a boolean";
        None
  in
  let strings path = function
    | Otoml.TomlArray values ->
        let decoded =
          List.filter_map
            (function Otoml.TomlString s -> Some s | _ -> None)
            values
        in
        if List.length decoded = List.length values then Some decoded
        else (
          error path "Expected an array of strings";
          None)
    | _ ->
        error path "Expected an array of strings";
        None
  in
  let enum choices path value =
    match string path value with
    | None -> None
    | Some s -> (
        match List.assoc_opt s choices with
        | Some value -> Some value
        | None ->
            error path
              (Printf.sprintf "Unsupported value %S (expected one of: %s)" s
                 (String.concat ", "
                    (List.map (fun (key, _) -> Printf.sprintf "%S" key) choices)));
            None)
  in
  let integer path = function
    | Otoml.TomlInteger n -> Some n
    | _ ->
        error path "Expected an integer";
        None
  in
  let id path = function
    | Otoml.TomlInteger n -> Some (Id n)
    | Otoml.TomlString "host" -> Some Host
    | _ ->
        error path "Expected an integer or \"host\"";
        None
  in
  let table path allowed = function
    | Otoml.TomlTable fields | Otoml.TomlInlineTable fields ->
        List.iter
          (fun (key, _) ->
            if not (List.mem key allowed) then
              error (path @ [ key ]) "Unknown or unsupported key")
          fields;
        Some fields
    | _ ->
        error path "Expected a table";
        None
  in
  let field path fields key decode =
    Option.bind (List.assoc_opt key fields) (decode (path @ [ key ]))
  in
  let required path fields key decode =
    match List.assoc_opt key fields with
    | None ->
        error (path @ [ key ]) "Required value is missing";
        None
    | Some v -> decode (path @ [ key ]) v
  in
  let record allowed make path value =
    Option.map (make path) (table path allowed value)
  in
  (* An array of tables, written inline ([key = [{...}]]) or as [[key]]
     sections. Each row is decoded at [key[index]]; rows that fail to decode
     are dropped after recording their errors. *)
  let rows decode path value =
    let row index =
      match List.rev path with
      | key :: rest -> List.rev rest @ [ Printf.sprintf "%s[%d]" key index ]
      | [] -> invalid_arg "Config.Decode: rows at the top level"
    in
    match value with
    | Otoml.TomlArray values | Otoml.TomlTableArray values ->
        Some
          (List.filter_map Fun.id
             (List.mapi (fun i v -> decode (row i) v) values))
    | _ ->
        error path "Expected an array of tables";
        None
  in
  let required_record allowed make path value =
    Option.bind (table path allowed value) (make path)
  in
  let project =
    required_record [ "name"; "description" ] (fun p f ->
        let name = required p f "name" string in
        let description = field p f "description" string in
        Option.map (fun name -> { name; description }) name)
  in
  let image =
    record [ "name"; "tag" ] (fun p f ->
        { name = field p f "name" string; tag = field p f "tag" string })
  in
  let args path = function
    | Otoml.TomlTable f | Otoml.TomlInlineTable f ->
        Some
          (List.filter_map
             (fun (k, v) ->
               Option.map (fun v -> (k, v)) (string (path @ [ k ]) v))
             f)
    | _ ->
        error path "Expected a table";
        None
  in
  let build =
    record [ "context"; "containerfile"; "target"; "pull"; "no_cache"; "args" ]
      (fun p f ->
        {
          context = field p f "context" string;
          containerfile = field p f "containerfile" string;
          target = field p f "target" string;
          pull = field p f "pull" boolean;
          no_cache = field p f "no_cache" boolean;
          args = Option.value ~default:[] (field p f "args" args);
        })
  in
  let user =
    record [ "name"; "mode"; "uid"; "gid" ] (fun p f ->
        {
          name = field p f "name" string;
          mode =
            field p f "mode" (enum [ ("keep-id", Keep_id); ("image", Image) ]);
          uid = field p f "uid" id;
          gid = field p f "gid" id;
        })
  in
  let container =
    record
      [
        "name";
        "workdir";
        "shell";
        "privileged";
        "devices";
        "cap_add";
        "cap_drop";
        "security_options";
        "env_files";
        "environment";
        "namespaces";
        "secrets";
      ] (fun p f ->
        {
          name = field p f "name" string;
          workdir = field p f "workdir" string;
          shell = field p f "shell" string;
          privileged = field p f "privileged" boolean;
          devices = field p f "devices" strings;
          cap_add = field p f "cap_add" strings;
          cap_drop = field p f "cap_drop" strings;
          security_options = field p f "security_options" strings;
          env_files = field p f "env_files" strings;
          environment = field p f "environment" args;
          namespaces =
            field p f "namespaces"
              (record [ "pid"; "ipc"; "uts"; "cgroup"; "user" ] (fun p f ->
                   {
                     pid = field p f "pid" string;
                     ipc = field p f "ipc" string;
                     uts = field p f "uts" string;
                     cgroup = field p f "cgroup" string;
                     user = field p f "user" string;
                   }));
          secrets =
            field p f "secrets"
              (rows
                 (required_record
                    [ "name"; "type"; "target"; "uid"; "gid"; "mode" ]
                    (fun p f ->
                      let name = required p f "name" string in
                      let kind =
                        field p f "type"
                          (enum
                             [ ("mount", Secret_mount); ("env", Secret_env) ])
                      in
                      let target = field p f "target" string in
                      let uid = field p f "uid" integer in
                      let gid = field p f "gid" integer in
                      let mode = field p f "mode" string in
                      Option.map
                        (fun name -> { name; kind; target; uid; gid; mode })
                        name)));
        })
  in
  let workspace =
    required_record [ "source"; "target"; "relabel"; "protect_git" ] (fun p f ->
        let target = required p f "target" string in
        let source = field p f "source" string in
        let relabel =
          field p f "relabel"
            (enum
               [
                 ("shared", Shared); ("private", Private); ("none", No_relabel);
               ])
        in
        let protect_git = field p f "protect_git" boolean in
        Option.map
          (fun target -> { source; target; relabel; protect_git })
          target)
  in
  let network =
    let port =
      required_record [ "host"; "container"; "protocol"; "bind" ] (fun p f ->
          let host = required p f "host" integer in
          let container = required p f "container" integer in
          let protocol =
            field p f "protocol" (enum [ ("tcp", Tcp); ("udp", Udp) ])
          in
          let bind = field p f "bind" string in
          match (host, container) with
          | Some host, Some container ->
              Some { host; container; protocol; bind }
          | _ -> None)
    in
    record [ "mode"; "dns"; "ports" ] (fun p f ->
        {
          mode =
            field p f "mode"
              (enum
                 [
                   ("bridge", Bridge); ("host", Host_network); ("pasta", Pasta);
                 ]);
          dns = field p f "dns" strings;
          ports = field p f "ports" (rows port);
        })
  in
  let volume =
    required_record
      [
        "source";
        "target";
        "type";
        "readonly";
        "relabel";
        "subpath";
        "size";
        "mode";
        "uid";
        "gid";
        "max";
        "chown";
      ] (fun p f ->
        let target = required p f "target" string in
        let kind =
          field p f "type"
            (enum
               [
                 ("bind", Bind_mount);
                 ("volume", Volume_mount);
                 ("image", Image_mount);
                 ("tmpfs", Tmpfs_mount);
                 ("devpts", Devpts_mount);
               ])
        in
        let entry target =
          {
            source = field p f "source" string;
            target;
            kind;
            readonly = field p f "readonly" boolean;
            relabel =
              field p f "relabel"
                (enum
                   [
                     ("shared", Shared);
                     ("private", Private);
                     ("none", No_relabel);
                   ]);
            subpath = field p f "subpath" string;
            size = field p f "size" integer;
            mode = field p f "mode" string;
            uid = field p f "uid" integer;
            gid = field p f "gid" integer;
            max = field p f "max" integer;
            chown = field p f "chown" boolean;
          }
        in
        (* Named volumes are not applied yet, so report their keys as
           ignored planned settings. *)
        if kind = Some Volume_mount then
          ignored := !ignored @ List.map (fun (key, _) -> p @ [ key ]) f;
        Option.map entry target)
  in
  let mounts =
    record [ "workspace"; "volumes" ] (fun p f ->
        {
          workspace = field p f "workspace" workspace;
          volumes = field p f "volumes" (rows volume);
        })
  in
  let hooks =
    record [ "post_create"; "post_start"; "pre_enter"; "pre_stop" ] (fun p f ->
        {
          post_create = field p f "post_create" string;
          post_start = field p f "post_start" string;
          pre_enter = field p f "pre_enter" string;
          pre_stop = field p f "pre_stop" string;
        })
  in
  match parse input with
  | Error errors -> Error errors
  | Ok tree -> (
      let tree, planned, planned_errors = Planned.strip tree in
      ignored := List.map fst planned;
      errors := planned_errors @ !errors;
      match
        table []
          [
            "project";
            "image";
            "build";
            "user";
            "container";
            "network";
            "mounts";
            "hooks";
            "actions";
          ]
          tree
      with
      | None -> Error (sorted_errors ())
      | Some fields -> (
          let project = required [] fields "project" project in
          let image = field [] fields "image" image in
          let build = field [] fields "build" build in
          let user = field [] fields "user" user in
          let container = field [] fields "container" container in
          let network = field [] fields "network" network in
          let mounts = field [] fields "mounts" mounts in
          let hooks = field [] fields "hooks" hooks in
          let actions = field [] fields "actions" args in
          match (!errors, project) with
          | [], Some project ->
              Ok
                ( {
                    project;
                    image;
                    build;
                    user;
                    container;
                    network;
                    mounts;
                    hooks;
                    actions;
                  },
                  List.sort_uniq compare !ignored )
          | [], None ->
              invalid_arg "Config.Decode: missing project without schema error"
          | _ -> Error (sorted_errors ())))

let from_string input = Result.map fst (from_string_with_ignored input)

(* The keys of [type = "volume"] mount entries, which decode but are not
   applied yet, with their values. *)
let named_volume_settings tree =
  match Otoml.find_opt tree Fun.id [ "mounts"; "volumes" ] with
  | Some (Otoml.TomlArray rows | Otoml.TomlTableArray rows) ->
      List.concat
        (List.mapi
           (fun index row ->
             match row with
             | (Otoml.TomlTable fields | Otoml.TomlInlineTable fields)
               when List.assoc_opt "type" fields
                    = Some (Otoml.TomlString "volume") ->
                 List.map
                   (fun (key, value) ->
                     ( [ "mounts"; Printf.sprintf "volumes[%d]" index; key ],
                       Planned.render value ))
                   fields
             | _ -> [])
           rows)
  | _ -> []

let planned_settings input =
  match parse input with
  | Error _ -> []
  | Ok tree ->
      let _, planned, _ = Planned.strip tree in
      List.sort_uniq
        (fun (a, _) (b, _) -> compare a b)
        (planned @ named_volume_settings tree)

let project_name input =
  match parse input with
  | Error _ -> None
  | Ok toml -> (
      match Otoml.find_opt toml Fun.id [ "project"; "name" ] with
      | Some (Otoml.TomlString name) -> Some name
      | _ -> None)
