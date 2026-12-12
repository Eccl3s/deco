type t = {
  container_name : string;
  image_reference : string option;
  stop : Command_plan.argument list;
  remove_container : Command_plan.argument list;
  remove_image : Command_plan.argument list option;
  volumes : string list;
  keep_volumes : bool;
  force : bool;
  remove_volumes : Command_plan.argument list list;
  pre_stop : string option;
}

let force_with_keep_image = "--force cannot be used with --keep-image"

let make ?(hooks = true) ?(keep_volumes = false) ?(force = false)
    (loaded : Config_loader.t) ~keep_image =
  let symbolic placeholder argv =
    List.mapi
      (fun i value ->
        if i = List.length argv - 1 then placeholder
        else Command_plan.Literal value)
      argv
  in
  let container_name = loaded.effective.container.name in
  let image_reference =
    if keep_image then None
    else Some (Config.Effective.image_reference loaded.effective.image)
  in
  let stop = symbolic Command_plan.Container_id (Podman_command.stop "") in
  let remove_container =
    symbolic Command_plan.Container_id (Podman_command.remove_container "")
  in
  let remove_image =
    if keep_image then None
    else Some (symbolic Command_plan.Image_id (Podman_command.remove_image ""))
  in
  let volumes = Config.Effective.named_volumes loaded.effective in
  let remove_volumes =
    if keep_volumes then []
    else
      List.map
        (fun name ->
          List.map
            (fun s -> Command_plan.Literal s)
            (Podman_command.remove_volume name))
        volumes
  in
  let names = container_name :: Option.to_list image_reference in
  let commands =
    (stop :: remove_container :: Option.to_list remove_image) @ remove_volumes
  in
  if force && keep_image then Error force_with_keep_image
  else if
    List.exists (fun s -> String.contains s '\000') names
    || List.exists Command_plan.contains_nul commands
  then Error "Command arguments cannot contain NUL bytes"
  else
    Ok
      {
        container_name;
        image_reference;
        stop;
        remove_container;
        remove_image;
        volumes;
        keep_volumes;
        force;
        remove_volumes;
        pre_stop = Stop_plan.pre_stop_step loaded ~hooks;
      }

let render plan =
  "Remove preview\nNo commands will be run.\n\n"
  ^ Command_plan.render_steps
      ([
         ("Check Podman availability and inspect container "
         ^ Command_plan.quote plan.container_name
         ^ (match plan.image_reference with
           | None -> "."
           | Some reference ->
               " and image " ^ Command_plan.quote reference ^ ".")
         ^ "\n\
           \   Verify project ownership and supported container state before \
            changing selected resources."
         ^ (if plan.force then
              "\n\
              \   With --force, accept a container, image or named volume left \
               by this project at another root only if that root no longer \
               exists;\n\
              \   it is removed like an owned one, a moved container is \
               stopped without running hooks, and a moved volume cannot be \
               kept with --keep-volumes."
            else "")
         ^
         match plan.volumes with
         | [] -> ""
         | names ->
             let lines argv =
               List.map
                 (fun name ->
                   "    "
                   ^ Command_plan.render_command
                       (List.map (fun s -> Command_plan.Literal s) (argv name)))
                 names
             in
             "\n\
             \   Check that each configured named volume is missing or owned; \
              an unowned one is a conflict:\n"
             ^ String.concat "\n" (lines (Podman_command.inspect "volume"))
             ^
             if plan.keep_volumes then ""
             else
               "\n\
               \   Check that no other container uses an existing volume; one \
                in use is a conflict:\n"
               ^ String.concat "\n" (lines Podman_command.list_volume_users));
       ]
      @ Option.to_list plan.pre_stop
      @ [
          "If the container is running, stop it and verify shutdown:\n"
          ^ Command_plan.render_multiline plan.stop;
          "If the container exists, remove it and verify absence:\n"
          ^ Command_plan.render_multiline plan.remove_container;
        ]
      @ (match plan.remove_volumes with
        | [] -> []
        | commands ->
            [
              "Remove each existing named volume and verify absence (their \
               data is lost):\n"
              ^ String.concat "\n"
                  (List.map Command_plan.render_multiline commands);
            ])
      @
      match plan.remove_image with
      | None -> []
      | Some command ->
          (if plan.force then
             let dependent argv =
               Command_plan.render_multiline
                 (List.map
                    (fun s -> Command_plan.Literal s)
                    (argv "<dependent-id>"))
             in
             [
               "If the image exists, check remaining dependent containers.\n\
               \   Stop and remove each one (--force), including containers \
                not created by Deco; each is named before it is changed.\n\
               \   Their hooks are not run. One that has already gone is \
                skipped:\n"
               ^ dependent Podman_command.stop
               ^ "\n"
               ^ dependent Podman_command.remove_container;
               "Check dependent containers again; if any remain, retain the \
                image and report a conflict.";
             ]
           else
             [
               "If the image exists, check remaining dependent containers.\n\
               \   If any remain, retain the image and report a conflict.";
             ])
          @ [
              "Otherwise, remove the owned image and verify absence:\n"
              ^ Command_plan.render_multiline command;
            ])
  ^ (match plan.remove_image with
    | None -> "The image is kept; no image operations are planned.\n"
    | Some _ -> "")
  ^ (if plan.keep_volumes && plan.volumes <> [] then
       "Named volumes are kept (--keep-volumes).\n"
     else "")
  ^ "Missing selected resources are successful no-ops.\n\n" ^ "<container-id>"
  ^ (if Option.is_some plan.remove_image then " and <image-id> are" else " is")
  ^ " resolved by inspection during execution.\n"
  ^
  if plan.force then "<dependent-id> is each container found using the image.\n"
  else ""
