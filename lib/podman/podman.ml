type runner = string list -> (Process.result, Process.error) result

type error =
  | Unavailable of string
  | Runtime of { operation : string; message : string }
  | Invalid_response of { operation : string; message : string }

type 'a presence = Absent | Present of 'a
type labels = (string * string) list

type image = {
  id : string;
  labels : labels;
  user : string;
  workdir : string;
  created : string option;
}

type mount = {
  kind : string;
  source : string;
  destination : string;
  options : string list;
}

type container = {
  id : string;
  labels : labels;
  state : string;
  image_id : string;
  user : string;
  userns : string;
  workdir : string;
  init : bool;
  mounts : mount list;
  created : string option;
}

type volume = { name : string; labels : labels }

let default_run argv = Process.run argv

let message (r : Process.result) =
  let status =
    match r.status with
    | Unix.WEXITED n -> Printf.sprintf "exit %d" n
    | Unix.WSIGNALED n -> Printf.sprintf "signal %d" n
    | Unix.WSTOPPED n -> Printf.sprintf "stopped %d" n
  in
  status ^ if r.stderr = "" then "" else ": " ^ String.trim r.stderr

let unavailable (e : Process.error) =
  Unavailable
    (if Process.not_found e then "Podman was not found on PATH."
     else if e.operation = "launch" then
       (* The message names the program; the sentence already does. *)
       let prefix = "podman: " in
       let reason =
         if String.starts_with ~prefix e.message then
           String.sub e.message (String.length prefix)
             (String.length e.message - String.length prefix)
         else e.message
       in
       "Podman could not be started: " ^ reason
     else e.operation ^ ": " ^ e.message)

let failure ~operation (e : Process.error) =
  if e.operation = "launch" then unavailable e
  else Runtime { operation; message = e.operation ^ ": " ^ e.message }

let info ?(run = default_run) () =
  match run Podman_command.info with
  | Ok ({ status = Unix.WEXITED 0; _ } as r) -> Ok r.stdout
  | Ok r -> Error (Unavailable (message r))
  | Error e -> Error (unavailable e)

let available ?(run = default_run) () =
  match run Podman_command.version with
  | Ok r when r.Process.status = Unix.WEXITED 0 -> Ok ()
  | Ok r -> Error (Unavailable (message r))
  | Error e -> Error (unavailable e)

type host_resources = {
  cgroup_version : string option;
  controllers : string list option;
  cpus : int option;
  rootless : bool option;
}

let host_resources text =
  (* Each lookup is independent, so one missing object leaves the other fields
     known. *)
  let member key = function
    | `Assoc fields -> Option.value ~default:`Null (List.assoc_opt key fields)
    | _ -> `Null
  in
  let host =
    match Yojson.Basic.from_string text with
    | exception Yojson.Json_error _ -> `Null
    | json -> member "host" json
  in
  {
    cgroup_version =
      (match member "cgroupVersion" host with `String v -> Some v | _ -> None);
    controllers =
      (match member "cgroupControllers" host with
      | `List xs ->
          List.fold_right
            (fun x acc ->
              match (x, acc) with
              | `String c, Some cs -> Some (c :: cs)
              | _ -> None)
            xs (Some [])
      | _ -> None);
    cpus = (match member "cpus" host with `Int n -> Some n | _ -> None);
    rootless =
      (match member "rootless" (member "security" host) with
      | `Bool b -> Some b
      | _ -> None);
  }

let field name = function
  | `Assoc xs -> (
      match List.assoc_opt name xs with
      | Some x -> x
      | None -> failwith ("Missing " ^ name))
  | _ -> failwith "Expected object"

let string = function `String s -> s | _ -> failwith "Expected string"
let boolean = function `Bool b -> b | _ -> failwith "Expected boolean"
let list = function `List xs -> xs | _ -> failwith "Expected array"

let labels value =
  match value with
  | `Null -> []
  | `Assoc xs -> List.map (fun (k, v) -> (k, string v)) xs
  | _ -> failwith "Expected labels object"

let optional name default decode = function
  | `Assoc xs -> (
      match List.assoc_opt name xs with
      | None | Some `Null -> default
      | Some value -> decode value)
  | _ -> failwith "Expected object"

let image json : image =
  let config = field "Config" json in
  {
    id = string (field "Id" json);
    labels = optional "Labels" [] labels json;
    user = optional "User" "" string config;
    workdir = optional "WorkingDir" "" string config;
    created = optional "Created" None (fun v -> Some (string v)) json;
  }

let mount json =
  {
    kind = string (field "Type" json);
    source = string (field "Source" json);
    destination = string (field "Destination" json);
    (* Podman reports image mounts with "Options": null. *)
    options =
      optional "Options" [] (fun value -> List.map string (list value)) json;
  }

let relabels = List.filter (fun x -> x = "z" || x = "Z")

(* The options of the one entry in [entries], each [source:target] or
   [source:target:options], that describes mount [m]; [[]] when none does. *)
let entry_options ~ambiguous (m : mount) entries =
  match
    List.filter_map
      (fun entry ->
        match String.split_on_char ':' entry with
        | [ source; target ] when source = m.source && target = m.destination ->
            Some []
        | [ source; target; options ]
          when source = m.source && target = m.destination ->
            Some (String.split_on_char ',' options)
        | _ -> None)
      entries
  with
  | [ options ] -> options
  | [] -> []
  | _ -> failwith ambiguous

(* The [--volume] values of a recorded create command, up to the [--] that
   precedes the image. Only [--volume] is read: Deco creates the workspace,
   the one mount whose relabel option is compared through inspection, with
   [--volume]. Its other bind mounts use [--mount] and are compared through the
   create-settings digest instead. *)
let create_volumes argv =
  let rec loop acc = function
    | [] | "--" :: _ -> List.rev acc
    | ("--volume" | "-v") :: value :: rest -> loop (value :: acc) rest
    | arg :: rest -> (
        match String.index_opt arg '=' with
        | Some i
          when let flag = String.sub arg 0 i in
               flag = "--volume" || flag = "-v" ->
            loop
              (String.sub arg (i + 1) (String.length arg - i - 1) :: acc)
              rest
        | _ -> loop acc rest)
  in
  loop [] argv

let container json =
  let config = field "Config" json and host = field "HostConfig" json in
  let binds = optional "Binds" [] (fun v -> List.map string (list v)) host in
  (* Once a container has been started, Podman 6.2 reports relabel options in
     neither the mount nor the binds; the recorded create command is then the
     only place they remain. *)
  let volumes =
    create_volumes
      (optional "CreateCommand" [] (fun v -> List.map string (list v)) config)
  in
  {
    id = string (field "Id" json);
    created = optional "Created" None (fun v -> Some (string v)) json;
    labels = labels (field "Labels" config);
    state = string (field "Status" (field "State" json));
    image_id = string (field "Image" json);
    user = optional "User" "" string config;
    userns =
      (let mode = string (field "UsernsMode" host) in
       let annotations = optional "Annotations" [] labels host in
       match
         (mode, List.assoc_opt "io.podman.annotations.userns" annotations)
       with
       | "private", Some requested
         when String.starts_with ~prefix:"keep-id:" requested ->
           requested
       | _ -> mode);
    workdir = optional "WorkingDir" "" string config;
    init =
      (match host with
      | `Assoc xs -> (
          match List.assoc_opt "Init" xs with
          | None | Some `Null -> false
          | Some value -> boolean value)
      | _ -> failwith "Expected object");
    mounts =
      List.map
        (fun raw ->
          let recover ~ambiguous entries (m : mount) =
            {
              m with
              options =
                m.options @ relabels (entry_options ~ambiguous m entries);
            }
          in
          let m =
            recover ~ambiguous:"Ambiguous bind metadata" binds (mount raw)
          in
          if m.kind <> "bind" || relabels m.options <> [] then m
          else recover ~ambiguous:"Ambiguous create command metadata" volumes m)
        (list (field "Mounts" json));
  }

let inspect (run : runner) kind decode name =
  let operation = kind ^ " inspect" in
  let invoke args =
    match run args with Ok r -> Ok r | Error e -> Error (failure ~operation e)
  in
  match invoke (Podman_command.inspect kind name) with
  | Error e -> Error e
  | Ok ({ status = Unix.WEXITED 0; _ } as r) -> (
      try
        match Yojson.Basic.from_string r.stdout with
        | `List [ json ] -> Ok (Present (decode json))
        | _ ->
            Error
              (Invalid_response
                 { operation; message = "Expected one inspection object" })
      with Failure message | Yojson.Json_error message ->
        Error (Invalid_response { operation; message }))
  | Ok ({ status = Unix.WEXITED _; _ } as original) -> (
      match invoke (Podman_command.exists kind name) with
      | Ok { status = Unix.WEXITED 1; _ } -> Ok Absent
      | Ok { status = Unix.WEXITED 0; _ } ->
          Error (Runtime { operation; message = message original })
      | Ok diagnostic ->
          Error
            (Runtime
               {
                 operation;
                 message =
                   message original ^ "; existence check: " ^ message diagnostic;
               })
      | Error e ->
          Error
            (Runtime
               {
                 operation;
                 message =
                   (message original ^ "; existence check failed: "
                   ^
                   match e with
                   | Runtime { message; _ }
                   | Invalid_response { message; _ }
                   | Unavailable message ->
                       message);
               }))
  | Ok r -> Error (Runtime { operation; message = message r })

let inspect_image ?(run = default_run) name = inspect run "image" image name

let volume json : volume =
  {
    name = string (field "Name" json);
    labels = optional "Labels" [] labels json;
  }

let inspect_volume ?(run = default_run) name = inspect run "volume" volume name

let inspect_container ?(run = default_run) name =
  inspect run "container" container name

let resource_exists kind ?(run = default_run) name =
  let operation = kind ^ " exists" in
  match run (Podman_command.exists kind name) with
  | Error e -> Error (failure ~operation e)
  | Ok { status = Unix.WEXITED 0; _ } -> Ok true
  | Ok { status = Unix.WEXITED 1; _ } -> Ok false
  | Ok r -> Error (Runtime { operation; message = message r })

let secret_exists ?run name = resource_exists "secret" ?run name
let image_exists ?run name = resource_exists "image" ?run name
let container_exists ?run name = resource_exists "container" ?run name

let decode_image text =
  try
    match Yojson.Basic.from_string text with
    | `List [ json ] -> Ok (image json)
    | _ -> Error "Expected one image"
  with Failure e | Yojson.Json_error e -> Error e

let decode_volume text =
  try
    match Yojson.Basic.from_string text with
    | `List [ json ] -> Ok (volume json)
    | _ -> Error "Expected one volume"
  with Failure e | Yojson.Json_error e -> Error e

let decode_container text =
  try
    match Yojson.Basic.from_string text with
    | `List [ json ] -> Ok (container json)
    | _ -> Error "Expected one container"
  with Failure e | Yojson.Json_error e -> Error e

type container_summary = {
  id : string;
  image_id : string;
  names : string list;
  labels : labels;
}

let summaries (run : runner) argv =
  let operation = "container list" in
  match run argv with
  | Error e -> Error (failure ~operation e)
  | Ok r when r.Process.status <> Unix.WEXITED 0 ->
      Error (Runtime { operation; message = message r })
  | Ok r -> (
      try
        let decode json =
          let nonempty key =
            let value = string (field key json) in
            if value = "" then failwith ("Empty " ^ key) else value
          in
          {
            id = nonempty "Id";
            image_id = nonempty "ImageID";
            names = List.map string (list (field "Names" json));
            labels = optional "Labels" [] labels json;
          }
        in
        Ok (List.map decode (list (Yojson.Basic.from_string r.stdout)))
      with Failure message | Yojson.Json_error message ->
        Error (Invalid_response { operation; message }))

let list_containers ?(run = default_run) () =
  summaries run Podman_command.list_containers

let volume_users ?(run = default_run) name =
  summaries run (Podman_command.list_volume_users name)

type listed_container = {
  id : string;
  names : string list;
  state : string;
  image : string option;
  image_id : string option;
  labels : labels;
}

let list_managed_containers ?(run = default_run) () =
  let operation = "container list" in
  match run Podman_command.list_managed_containers with
  | Error e -> Error (failure ~operation e)
  | Ok r when r.Process.status <> Unix.WEXITED 0 ->
      Error (Runtime { operation; message = message r })
  | Ok r -> (
      try
        let decode json =
          let id = string (field "Id" json) in
          if id = "" then failwith "Empty Id";
          (* Rootfs-based containers report no image; show it as missing. *)
          let present value =
            match string value with "" -> None | text -> Some text
          in
          {
            id;
            names = optional "Names" [] (fun v -> List.map string (list v)) json;
            state = string (field "State" json);
            image = present (field "Image" json);
            image_id = present (field "ImageID" json);
            labels = optional "Labels" [] labels json;
          }
        in
        Ok (List.map decode (list (Yojson.Basic.from_string r.stdout)))
      with Failure message | Yojson.Json_error message ->
        Error (Invalid_response { operation; message }))

let version ?(run = default_run) () =
  let operation = "version" in
  match run Podman_command.version_json with
  | Ok r when r.Process.status = Unix.WEXITED 0 -> (
      try
        match
          field "Version" (field "Client" (Yojson.Basic.from_string r.stdout))
        with
        | `String version -> Ok version
        | _ -> failwith "Expected Client.Version string"
      with Failure message | Yojson.Json_error message ->
        Error (Invalid_response { operation; message }))
  | Ok r -> Error (Unavailable (message r))
  | Error e -> Error (unavailable e)
