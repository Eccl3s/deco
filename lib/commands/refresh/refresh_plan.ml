type t = {
  container_name : string;
  image_reference : string;
  keep_image : bool;
  stop : Command_plan.argument list;
  remove_container : Command_plan.argument list;
  build : Command_plan.argument list option;
  stale_build : Command_plan.argument list option;
  create : Command_plan.argument list;
  start : Command_plan.argument list;
  secrets : string list;
  image_sources : string list;
  volumes : string list;
  resources : (string * string) list;
  recreate_volumes : bool;
  remove_volumes : Command_plan.argument list list;
  create_volumes : Command_plan.argument list list;
  pre_stop : string option;
  post_create : Command_plan.argument list option;
  post_start : Command_plan.argument list option;
}

let make ?(volumes = false) (loaded : Config_loader.t) ~keep_image =
  match Assemble_plan.make loaded with
  | Error e -> Error e
  | Ok assemble -> (
      match Remove_plan.make loaded ~keep_image:true with
      | Error e -> Error e
      | Ok remove ->
          let start =
            (List.find
               (fun (step : Assemble_plan.step) ->
                 step.operation = Assemble_plan.Start)
               assemble.steps)
              .command
          in
          Ok
            {
              container_name = assemble.container_name;
              image_reference = assemble.image_name;
              keep_image;
              stop = remove.stop;
              remove_container = remove.remove_container;
              build = (if keep_image then None else Some assemble.build);
              stale_build =
                (if
                   keep_image
                   || loaded.effective.image.max_age = None
                   || assemble.uncached_build = assemble.build
                 then None
                 else Some assemble.uncached_build);
              create = assemble.create;
              start;
              secrets = assemble.secrets;
              image_sources = assemble.image_sources;
              volumes = List.map fst assemble.volumes;
              recreate_volumes = volumes;
              remove_volumes =
                (if volumes then
                   List.map
                     (fun (name, _) ->
                       List.map
                         (fun s -> Command_plan.Literal s)
                         (Podman_command.remove_volume name))
                     assemble.volumes
                 else []);
              create_volumes =
                List.map
                  (fun (_, command) ->
                    List.map (fun s -> Command_plan.Literal s) command)
                  assemble.volumes;
              resources = assemble.resources;
              pre_stop = remove.pre_stop;
              post_create = assemble.post_create;
              post_start = assemble.post_start;
            })

let render plan =
  let quote = Command_plan.quote in
  let block command = Command_plan.render_multiline command in
  let hook name condition = Option.map (Hook.render_step ~condition name) in
  let inspect =
    "Check Podman availability and inspect container "
    ^ quote plan.container_name ^ " and image " ^ quote plan.image_reference
    ^ ".\n\
      \   Verify project ownership of existing resources before changing \
       anything.\n\
      \   A container or image this project left at another root is accepted \
       only if that root no longer exists, and replaced like an owned one."
    ^ (if plan.keep_image then
         "\n   The image must already exist; a missing image is a conflict."
       else "")
    ^ (match plan.resources with
      | [] -> ""
      | limits ->
          "\n   Check that Podman can apply each configured resource limit ("
          ^ Assemble_plan.describe_resources limits
          ^ "); one it cannot apply stops refresh:\n    "
          ^ Command_plan.render_command
              (List.map (fun s -> Command_plan.Literal s) Podman_command.info))
    ^
    let check kind what = function
      | [] -> ""
      | names ->
          "\n   Check that each " ^ what ^ "; a missing one is a conflict:\n"
          ^ String.concat "\n"
              (List.map
                 (fun name ->
                   "    "
                   ^ Command_plan.render_command
                       (List.map
                          (fun s -> Command_plan.Literal s)
                          (Podman_command.exists kind name)))
                 names)
    in
    check "secret" "configured Podman secret exists" plan.secrets
    ^ check "image" "image used by an image mount exists locally"
        plan.image_sources
    ^
    match plan.volumes with
    | [] -> ""
    | names ->
        "\n\
        \   Check that each configured named volume is missing or was created \
         by Deco; any other is a conflict:\n"
        ^ String.concat "\n"
            (List.map
               (fun name ->
                 "    "
                 ^ Command_plan.render_command
                     (List.map
                        (fun s -> Command_plan.Literal s)
                        (Podman_command.inspect "volume" name)))
               names)
        ^
        if plan.recreate_volumes then
          "\n\
          \   With --volumes, check that no other container uses an existing \
           volume; one in use is a conflict:\n"
          ^ String.concat "\n"
              (List.map
                 (fun name ->
                   "    "
                   ^ Command_plan.render_command
                       (List.map
                          (fun s -> Command_plan.Literal s)
                          (Podman_command.list_volume_users name)))
                 names)
        else ""
  in
  let image =
    match plan.build with
    | Some build ->
        "Rebuild image " ^ quote plan.image_reference
        ^ " while the existing container keeps running:\n" ^ block build
        ^
        if Option.is_some plan.stale_build then
          "\n\
          \   If the image is older than image.max_age, build with --no-cache \
           and --pull=newer, so that its packages are updated."
        else ""
    | None ->
        "Keep the existing image " ^ quote plan.image_reference
        ^ "; it is not rebuilt."
  in
  let image =
    if
      List.exists
        (function
          | Command_plan.Literal arg ->
              String.starts_with ~prefix:"--cap-add=" arg
          | Redacted _ | Image_id | Container_id | Built_at -> false)
        plan.create
    then
      image ^ "\n   If the image's " ^ Container_runtime.capabilities_label
      ^ " label excludes a --cap-add entry, stop before changing the container."
    else image
  in
  let before_removal =
    [ inspect; image ]
    @ Option.to_list plan.pre_stop
    @ [
        "If the container is running, stop it and verify shutdown (destructive):\n"
        ^ block plan.stop;
      ]
  in
  let removal = List.length before_removal + 1 in
  let steps =
    before_removal
    @ [
        "If the container exists, remove it and verify absence (destructive):\n"
        ^ block plan.remove_container;
      ]
    @ (match plan.remove_volumes with
      | [] -> []
      | commands ->
          [
            "With --volumes, remove each existing named volume and verify \
             absence (destructive; their data is lost):\n"
            ^ String.concat "\n" (List.map block commands);
          ])
    @ (match plan.create_volumes with
      | [] -> []
      | commands ->
          [
            "Create each missing named volume with this project's ownership \
             labels:\n"
            ^ String.concat "\n" (List.map block commands);
          ])
    @ [
        "Create the replacement container " ^ quote plan.container_name ^ ":\n"
        ^ block plan.create;
        "Start the container and verify it is running:\n" ^ block plan.start;
      ]
    @ Option.to_list
        (hook Hook.Post_create "After creating the replacement" plan.post_create)
    @ Option.to_list
        (hook Hook.Post_start "After starting the replacement" plan.post_start)
  in
  let first_stop = 3 in
  "Refresh preview\nNo commands will be run.\n\n"
  ^ Command_plan.render_steps steps
  ^ Printf.sprintf
      "\nIf the container is missing, steps %d %s %d are skipped.\n" first_stop
      (if removal = first_stop + 1 then "and" else "to")
      removal
  ^ "A failed build leaves the existing container unchanged.\n"
  ^ (if Option.is_some plan.pre_stop then
       "A failed pre_stop hook leaves the existing container running and \
        unchanged.\n"
     else "")
  ^ Printf.sprintf
      "A failure after step %d is a partial refresh: the old container is not \
       restored.\n"
      removal
  ^ Printf.sprintf
      "If a container with the configured name appears after step %d, refresh \
       fails instead of reusing it.\n"
      removal
  ^ (match plan.volumes with
    | [] ->
        if plan.recreate_volumes then
          "No named volumes are configured, so --volumes changes nothing.\n\n"
        else "\n"
    | _ ->
        if plan.recreate_volumes then "\n"
        else
          "Existing named volumes are kept; use --volumes to recreate them.\n\n")
  ^ "<container-id> and <image-id> are resolved by inspection during execution.\n"
  ^
  if Option.is_some plan.build then
    "<build-time> is the time the build starts.\n"
  else ""
