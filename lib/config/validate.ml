open Config_types

type error = Diagnostic.t = { path : string list; message : string }

let ascii_letter = function 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false
let digit = function '0' .. '9' -> true | _ -> false
let name_char c = ascii_letter c || digit c || List.mem c [ '.'; '_'; '-' ]

(* [A-Za-z0-9][A-Za-z0-9_.-]*, Podman's form of volume names. *)
let volume_name s =
  s <> "" && (ascii_letter s.[0] || digit s.[0]) && String.for_all name_char s

let valid_name value = volume_name value && String.length value <= 128
let error_to_string = Diagnostic.to_string
let valid_id n = n >= 0 && Int64.of_int n <= 4294967294L

(* [A-Za-z_][A-Za-z0-9_]*, the form of build argument and environment variable
   names. *)
let variable_name key =
  key <> ""
  && (ascii_letter key.[0] || key.[0] = '_')
  && String.for_all (fun c -> ascii_letter c || digit c || c = '_') key

(* A positive decimal integer without leading zeros and an optional b, k, m or
   g suffix in either case, converted to bytes. *)
let size_bytes value =
  let expected =
    Error
      "Expected a size: a positive integer without leading zeros and an \
       optional b, k, m or g suffix"
  in
  let n = String.length value in
  let digits, multiplier =
    if n = 0 then ("", 1)
    else
      match Char.lowercase_ascii value.[n - 1] with
      | 'b' -> (String.sub value 0 (n - 1), 1)
      | 'k' -> (String.sub value 0 (n - 1), 1024)
      | 'm' -> (String.sub value 0 (n - 1), 1024 * 1024)
      | 'g' -> (String.sub value 0 (n - 1), 1024 * 1024 * 1024)
      | _ -> (value, 1)
  in
  if digits = "" || digits.[0] = '0' || not (String.for_all digit digits) then
    expected
  else
    match int_of_string_opt digits with
    | Some count when count <= max_int / multiplier -> Ok (count * multiplier)
    | _ -> Error "Size is too large"

(* "off", or a positive decimal integer without leading zeros and an h, d or w
   suffix, converted to seconds. *)
let max_age_seconds value =
  let expected =
    Error
      "Expected \"off\" or an age: a positive integer without leading zeros \
       and an h, d or w suffix, such as \"30d\""
  in
  let n = String.length value in
  if value = "off" then Ok None
  else if n < 2 then expected
  else
    let digits = String.sub value 0 (n - 1) in
    if digits.[0] = '0' || not (String.for_all digit digits) then expected
    else
      let convert unit =
        match int_of_string_opt digits with
        | Some count when count <= max_int / unit -> Ok (Some (count * unit))
        | _ -> Error "Age is too large"
      in
      match value.[n - 1] with
      | 'h' -> convert 3600
      | 'd' -> convert 86400
      | 'w' -> convert (7 * 86400)
      | _ -> expected

let check (config : Config_types.t) =
  let errors = ref [] in
  let error path message = errors := { path; message } :: !errors in
  let optional path check = Option.iter (check path) in
  let nonblank path value =
    if String.trim value = "" then (
      error path "Must not be blank";
      false)
    else true
  in
  let name path value =
    if not (valid_name value) then
      error path
        "Expected 1-128 ASCII name characters, starting with a letter or digit"
  in
  let container_path path value =
    if nonblank path value then
      if value.[0] <> '/' then error path "Expected an absolute container path"
      else if
        List.exists
          (fun part -> part = "." || part = "..")
          (String.split_on_char '/' value)
      then error path "Container paths must not contain . or .. components"
  in
  name [ "project"; "name" ] config.project.name;
  let explicit_image_name =
    Option.bind config.image (fun image -> image.name)
  in
  let check_image path check value =
    match check value with Ok () -> () | Error message -> error path message
  in
  (match explicit_image_name with
  | Some value ->
      check_image [ "image"; "name" ] Image_reference.check_name value
  | None when valid_name config.project.name -> (
      let derived = config.project.name ^ "-dev-image" in
      match Image_reference.check_name derived with
      | Ok () -> ()
      | Error message ->
          error [ "image"; "name" ]
            (Printf.sprintf
               "Derived image name %S is invalid: %s; set an explicit valid \
                image.name"
               derived message))
  | None -> ());
  Option.iter
    (fun image ->
      optional [ "image"; "tag" ]
        (fun path value -> check_image path Image_reference.check_tag value)
        image.tag;
      optional [ "image"; "max_age" ]
        (fun path value ->
          Result.iter_error (error path) (max_age_seconds value))
        image.max_age)
    config.image;
  let explicit_container_name =
    Option.bind config.container (fun container -> container.name)
  in
  if
    explicit_container_name = None
    && valid_name config.project.name
    && not (valid_name (config.project.name ^ "-dev-container"))
  then
    error [ "container"; "name" ]
      "Derived container name exceeds 128 characters; set an explicit shorter \
       container.name";

  Option.iter
    (fun (container : container) ->
      optional [ "container"; "name" ] name container.name;
      optional [ "container"; "workdir" ] container_path container.workdir;
      optional [ "container"; "shell" ]
        (fun path value ->
          if nonblank path value && String.contains value '/' then
            container_path path value)
        container.shell;
      let each key values check =
        List.iteri
          (fun index value ->
            check [ "container"; Printf.sprintf "%s[%d]" key index ] value)
          (Option.value ~default:[] values)
      in
      let absolute s = s <> "" && s.[0] = '/' in
      let no_nul path value =
        if String.contains value '\000' then (
          error path "Must not contain NUL bytes";
          false)
        else true
      in
      each "devices" container.devices (fun path value ->
          if no_nul path value then
            let permissions s =
              s <> ""
              && String.for_all (fun c -> List.mem c [ 'r'; 'w'; 'm' ]) s
              && List.length
                   (List.sort_uniq Char.compare (List.of_seq (String.to_seq s)))
                 = String.length s
            in
            match String.split_on_char ':' value with
            | host :: _ when not (absolute host) ->
                error path "Expected an absolute host device path"
            | [ _ ] -> ()
            | _ :: target :: _ when not (absolute target) ->
                error path "Expected an absolute container device path"
            | [ _; _ ] -> ()
            | [ _; _; perms ] ->
                if not (permissions perms) then
                  error path
                    "Device permissions may contain only r, w and m, each at \
                     most once"
            | _ ->
                error path
                  "Expected HOST_PATH, HOST_PATH:CONTAINER_PATH or \
                   HOST_PATH:CONTAINER_PATH:PERMISSIONS");
      let capability path value =
        if
          value = ""
          || not
               (String.for_all
                  (fun c -> ascii_letter c || digit c || c = '_' || c = '-')
                  value)
        then
          error path
            "Expected a capability name of ASCII letters, digits, _ or -"
      in
      each "cap_add" container.cap_add capability;
      each "cap_drop" container.cap_drop capability;
      each "security_options" container.security_options (fun path value ->
          if value = "" then error path "Must not be empty"
          else ignore (no_nul path value));
      each "env_files" container.env_files (fun path value ->
          if nonblank path value then ignore (no_nul path value));
      List.iter
        (fun (key, value) ->
          let path = [ "container"; "environment"; key ] in
          if not (variable_name key) then
            error path
              "Expected an environment variable name matching \
               [A-Za-z_][A-Za-z0-9_]*"
          else ignore (no_nul path value))
        (Option.value ~default:[] container.environment);
      Option.iter
        (fun (namespaces : namespaces) ->
          List.iter
            (fun (key, value) ->
              let path = [ "container"; "namespaces"; key ] in
              if nonblank path value then ignore (no_nul path value))
            (Effective.configured_namespaces namespaces);
          let keep_id =
            Option.bind config.user (fun (user : user) -> user.mode)
            = Some Keep_id
          in
          if keep_id && Option.is_some namespaces.user then
            error
              [ "container"; "namespaces"; "user" ]
              "Must be omitted in keep-id mode, which sets the user namespace")
        container.namespaces;
      Option.iter
        (fun (resources : resources) ->
          let path key = [ "container"; "resources"; key ] in
          Option.iter
            (fun cpus ->
              if not (Float.is_finite cpus) then
                error (path "cpus") "Expected a finite number"
              else if cpus <= 0. then
                error (path "cpus") "Must be greater than 0")
            resources.cpus;
          let size key value =
            match size_bytes value with
            | Ok bytes -> Some bytes
            | Error message ->
                error (path key) message;
                None
          in
          let memory = Option.bind resources.memory (size "memory") in
          (match resources.memory_swap with
          | None -> ()
          | Some swap -> (
              let limit =
                if swap = "-1" then None else size "memory_swap" swap
              in
              match (resources.memory, limit) with
              | None, _ ->
                  error (path "memory_swap")
                    "Requires container.resources.memory"
              | Some _, Some swap_bytes -> (
                  match memory with
                  | Some memory_bytes when swap_bytes < memory_bytes ->
                      error (path "memory_swap")
                        "Must not be smaller than container.resources.memory"
                  | _ -> ())
              | Some _, None -> ()));
          Option.iter
            (fun pids ->
              if pids < 1 then error (path "pids") "Must be a positive integer")
            resources.pids)
        container.resources;
      (* Secret names and relative targets are joined into one
         comma-separated --secret value, so they must not contain the
         separators. *)
      let plain value =
        value <> ""
        && not
             (String.exists
                (fun c ->
                  c = ',' || c = '=' || c = '\000' || c = ' ' || c = '\t'
                  || c = '\n' || c = '\r')
                value)
      in
      List.iteri
        (fun index (secret : secret) ->
          let path key =
            [ "container"; Printf.sprintf "secrets[%d]" index; key ]
          in
          let name_ok = plain secret.name in
          if not name_ok then
            error (path "name")
              "Expected a non-empty secret name without whitespace, ',' or '='";
          match Option.value ~default:Secret_mount secret.kind with
          | Secret_env -> (
              List.iter
                (fun (key, set) ->
                  if set then error (path key) "Only allowed for mount secrets")
                [
                  ("uid", Option.is_some secret.uid);
                  ("gid", Option.is_some secret.gid);
                  ("mode", Option.is_some secret.mode);
                ];
              match secret.target with
              | Some target ->
                  if not (variable_name target) then
                    error (path "target")
                      "Expected an environment variable name matching \
                       [A-Za-z_][A-Za-z0-9_]*"
              | None ->
                  (* Podman names the variable after the secret, and sets
                     nothing when that is not a valid variable name. *)
                  if name_ok && not (variable_name secret.name) then
                    error (path "name")
                      "Expected a variable name matching \
                       [A-Za-z_][A-Za-z0-9_]*, or set target, since an env \
                       secret without a target is exposed under its name")
          | Secret_mount ->
              Option.iter
                (fun target ->
                  if target <> "" && target.[0] = '/' then
                    if String.contains target ',' then
                      error (path "target")
                        "Must not contain ',', which separates --secret options"
                    else container_path (path "target") target
                  else if not (plain target) then
                    error (path "target")
                      "Expected an absolute container path, or a target name \
                       without whitespace, ',' or '='")
                secret.target;
              List.iter
                (fun (key, value) ->
                  Option.iter
                    (fun n ->
                      if not (valid_id n) then
                        error (path key) "Expected an ID in 0-4294967294")
                    value)
                [ ("uid", secret.uid); ("gid", secret.gid) ];
              Option.iter
                (fun mode ->
                  let n = String.length mode in
                  if
                    n < 3 || n > 4
                    || not (String.for_all (fun c -> c >= '0' && c <= '7') mode)
                  then error (path "mode") "Expected 3 or 4 octal digits")
                secret.mode)
        (Option.value ~default:[] container.secrets))
    config.container;
  Option.iter
    (fun (network : network) ->
      let dns = Option.value ~default:[] network.dns in
      List.iteri
        (fun index value ->
          if not (Ip_literal.is_ip value) then
            error
              [ "network"; Printf.sprintf "dns[%d]" index ]
              "Expected a literal IPv4 or IPv6 address")
        dns;
      let ports = Option.value ~default:[] network.ports in
      let entry index = [ "network"; Printf.sprintf "ports[%d]" index ] in
      List.iteri
        (fun index (port : port) ->
          List.iter
            (fun (key, value) ->
              if value < 1 || value > 65535 then
                error (entry index @ [ key ]) "Expected a port in 1-65535")
            [ ("host", port.host); ("container", port.container) ];
          Option.iter
            (fun bind ->
              if not (Ip_literal.is_ip bind) then
                error
                  (entry index @ [ "bind" ])
                  "Expected a literal IPv4 or IPv6 address")
            port.bind;
          (* Binds are compared as written: "::1" and "0:0::1" differ. *)
          let key (p : port) =
            ( Option.value ~default:"127.0.0.1" p.bind,
              p.host,
              Option.value ~default:Tcp p.protocol )
          in
          match
            List.find_index
              (fun (earlier : port) -> key earlier = key port)
              (List.filteri (fun i _ -> i < index) ports)
          with
          | Some first ->
              error (entry index)
                (Printf.sprintf
                   "Duplicates network.ports[%d]: same bind, host and protocol"
                   first)
          | None -> ())
        ports;
      if network.mode = Some Host_network && ports <> [] then
        error [ "network"; "ports" ]
          "Must be absent or empty when network.mode is \"host\"")
    config.network;
  Option.iter
    (fun (mounts : mounts) ->
      Option.iter
        (fun (workspace : workspace) ->
          container_path [ "mounts"; "workspace"; "target" ] workspace.target)
        mounts.workspace;
      let volumes = Option.value ~default:[] mounts.volumes in
      (* Targets compare without trailing slashes, as Podman resolves them. *)
      let rec trim s =
        let n = String.length s in
        if n > 1 && s.[n - 1] = '/' then trim (String.sub s 0 (n - 1)) else s
      in
      let targets =
        Option.to_list
          (Option.map
             (fun (w : workspace) -> ("mounts.workspace.target", trim w.target))
             mounts.workspace)
      in
      ignore
        (List.fold_left
           (fun (index, seen) (v : volume) ->
             let entry = Printf.sprintf "volumes[%d]" index in
             let path key = [ "mounts"; entry; key ] in
             let kind = Option.value ~default:Bind_mount v.kind in
             let type_name =
               match kind with
               | Bind_mount -> "bind"
               | Volume_mount -> "volume"
               | Image_mount -> "image"
               | Tmpfs_mount -> "tmpfs"
               | Devpts_mount -> "devpts"
             in
             (* Keys each type takes; every other key is rejected. *)
             let allowed =
               match kind with
               | Bind_mount -> [ "source"; "readonly"; "relabel" ]
               | Volume_mount -> [ "source"; "readonly" ]
               | Image_mount -> [ "source"; "readonly"; "subpath" ]
               | Tmpfs_mount -> [ "readonly"; "size"; "mode"; "chown" ]
               | Devpts_mount -> [ "uid"; "gid"; "mode"; "max" ]
             in
             List.iter
               (fun (key, set) ->
                 if set && not (List.mem key allowed) then
                   error (path key)
                     (Printf.sprintf "Not allowed for %s mounts" type_name))
               [
                 ("source", Option.is_some v.source);
                 ("readonly", Option.is_some v.readonly);
                 ("relabel", Option.is_some v.relabel);
                 ("subpath", Option.is_some v.subpath);
                 ("size", Option.is_some v.size);
                 ("mode", Option.is_some v.mode);
                 ("uid", Option.is_some v.uid);
                 ("gid", Option.is_some v.gid);
                 ("max", Option.is_some v.max);
                 ("chown", Option.is_some v.chown);
               ];
             (* Every value is joined into one comma-separated --mount value. *)
             let no_comma key value =
               if String.contains value ',' then (
                 error (path key) "Must not contain ','";
                 false)
               else true
             in
             (match (List.mem "source" allowed, v.source) with
             | true, None ->
                 error (path "source")
                   (Printf.sprintf "Required for %s mounts" type_name)
             | true, Some source ->
                 if nonblank (path "source") source && no_comma "source" source
                 then
                   if String.contains source '\000' then
                     error (path "source") "Must not contain NUL bytes"
                   else if
                     kind = Image_mount
                     && String.exists
                          (fun c -> c = ' ' || c = '\t' || c = '\n' || c = '\r')
                          source
                   then
                     error (path "source")
                       "Expected an image reference without whitespace"
                   else if kind = Volume_mount && not (volume_name source) then
                     error (path "source")
                       "Expected a volume name of letters, digits, '_', '.' \
                        and '-', starting with a letter or digit"
             | false, _ -> ());
             if no_comma "target" v.target then
               container_path (path "target") v.target;
             Option.iter
               (fun subpath ->
                 if no_comma "subpath" subpath then
                   container_path (path "subpath") subpath)
               (if kind = Image_mount then v.subpath else None);
             Option.iter
               (fun mode ->
                 let n = String.length mode in
                 if
                   n < 1 || n > 4
                   || not (String.for_all (fun c -> c >= '0' && c <= '7') mode)
                 then error (path "mode") "Expected 1-4 octal digits")
               (if List.mem "mode" allowed then v.mode else None);
             List.iter
               (fun (key, value) ->
                 Option.iter
                   (fun n ->
                     if not (valid_id n) then
                       error (path key) "Expected an ID in 0-4294967294")
                   value)
               (if kind = Devpts_mount then [ ("uid", v.uid); ("gid", v.gid) ]
                else []);
             List.iter
               (fun (key, value) ->
                 Option.iter
                   (fun n -> if n < 1 then error (path key) "Must be positive")
                   value)
               [
                 ("size", if kind = Tmpfs_mount then v.size else None);
                 ("max", if kind = Devpts_mount then v.max else None);
               ];
             let target = trim v.target in
             (match List.find_opt (fun (_, t) -> t = target) seen with
             | Some (other, _) -> error (path "target") ("Duplicates " ^ other)
             | None -> ());
             (index + 1, seen @ [ ("mounts." ^ entry ^ ".target", target) ]))
           (0, targets) volumes))
    config.mounts;
  Option.iter
    (fun (build : build) ->
      List.iter
        (fun (key, _) ->
          let path = [ "build"; "args"; key ] in
          if not (variable_name key) then
            error path
              "Expected a build argument name matching [A-Za-z_][A-Za-z0-9_]*"
          else if List.mem key [ "USER_NAME"; "USER_UID"; "USER_GID" ] then
            error path "Build argument is reserved for Deco user configuration")
        build.args)
    config.build;
  Option.iter
    (fun (user : user) ->
      let mode = Option.value ~default:Image user.mode in
      List.iter
        (fun (key, value) ->
          match value with
          | None -> ()
          | Some _ when mode = Image ->
              error [ "user"; key ]
                "Must be omitted in image mode (a restriction beyond the v1 \
                 specification)"
          | Some _ when mode = Root ->
              error [ "user"; key ] "Must be omitted in root mode"
          | Some (Id n) when not (valid_id n) ->
              error [ "user"; key ] "Expected an ID in 0-4294967294"
          | Some _ -> ())
        [ ("uid", user.uid); ("gid", user.gid) ];
      match (Option.value ~default:Image user.mode, user.name) with
      | Keep_id, None -> error [ "user"; "name" ] "Required for keep-id mode"
      | Keep_id, Some value -> ignore (nonblank [ "user"; "name" ] value)
      | Image, Some _ ->
          error [ "user"; "name" ] "Must be omitted in image mode"
      | Root, Some _ -> error [ "user"; "name" ] "Must be omitted in root mode"
      | (Image | Root), None -> ())
    config.user;
  Option.iter
    (fun hooks ->
      List.iter
        (fun (key, value) ->
          if String.contains value '\000' then
            error [ "hooks"; key ] "Must not contain NUL bytes")
        (Effective.configured_hooks hooks))
    config.hooks;
  List.iter
    (fun (name, command) ->
      let path = [ "actions"; name ] in
      if
        name = ""
        || (not (ascii_letter name.[0]))
        || not
             (String.for_all
                (fun c -> ascii_letter c || digit c || c = '_' || c = '-')
                name)
      then error path "Expected an action name matching [A-Za-z][A-Za-z0-9_-]*"
      else if nonblank path command && String.contains command '\000' then
        error path "Must not contain NUL bytes")
    (Option.value config.actions ~default:[]);
  match !errors with
  | [] -> Ok ()
  | errors -> Error (List.sort Diagnostic.compare errors)
