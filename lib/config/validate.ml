open Config_types

type error = Diagnostic.t = { path : string list; message : string }

let ascii_letter = function 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false
let digit = function '0' .. '9' -> true | _ -> false
let name_char c = ascii_letter c || digit c || List.mem c [ '.'; '_'; '-' ]
let error_to_string = Diagnostic.to_string
let valid_id n = n >= 0 && Int64.of_int n <= 4294967294L

(* [A-Za-z_][A-Za-z0-9_]*, the form of build argument and environment variable
   names. *)
let variable_name key =
  key <> ""
  && (ascii_letter key.[0] || key.[0] = '_')
  && String.for_all (fun c -> ascii_letter c || digit c || c = '_') key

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
  let valid_name value =
    let n = String.length value in
    n >= 1 && n <= 128
    && (ascii_letter value.[0] || digit value.[0])
    && String.for_all name_char value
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
        image.tag)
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
        mounts.workspace)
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
          | Some (Id n) when not (valid_id n) ->
              error [ "user"; key ] "Expected an ID in 0-4294967294"
          | Some _ -> ())
        [ ("uid", user.uid); ("gid", user.gid) ];
      match (Option.value ~default:Image user.mode, user.name) with
      | Keep_id, None -> error [ "user"; "name" ] "Required for keep-id mode"
      | Keep_id, Some value -> ignore (nonblank [ "user"; "name" ] value)
      | Image, Some _ ->
          error [ "user"; "name" ] "Must be omitted in image mode"
      | Image, None -> ())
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
