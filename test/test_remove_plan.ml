open Deco

let get = function Ok x -> x | Error e -> failwith e

let preview () =
  let source =
    Result.get_ok (Config.Decode.from_string "[project]\nname = 'example'\n")
  in
  let effective = Result.get_ok (Config.Resolve.apply source) in
  let loaded : Config_loader.t =
    {
      ignored_paths = [];
      contents = "";
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
      source;
      effective;
      host_paths =
        {
          build_context = "/project/.deco/build";
          containerfile = "/project/.deco/build/Containerfile";
          workspace_source = None;
          env_files = [];
          protected = [];
          deco_protection = Not_applicable;
          git_protection = Not_applicable;
          volume_sources = [];
        };
      identity = User_identity.Image;
    }
  in
  Alcotest.(check (list string))
    "container rm after --"
    [ "podman"; "--remote=false"; "container"; "rm"; "--"; "-id" ]
    (Podman_command.remove_container "-id");
  Alcotest.(check (list string))
    "image rm after --"
    [ "podman"; "--remote=false"; "image"; "rm"; "--no-prune"; "--"; "-id" ]
    (Podman_command.remove_image "-id");
  let contains text fragment =
    let rec loop i =
      i + String.length fragment <= String.length text
      && (String.sub text i (String.length fragment) = fragment || loop (i + 1))
    in
    loop 0
  in
  List.iter
    (fun keep_image ->
      let plan = get (Remove_plan.make loaded ~keep_image) in
      Alcotest.(check string)
        "plan.container_name" "example-dev-container" plan.container_name;
      assert (
        plan.image_reference
        = if keep_image then None else Some "example-dev-image:latest");
      assert (
        plan.remove_image
        =
        if keep_image then None
        else
          Some
            [
              Command_plan.Literal "podman";
              Literal "--remote=false";
              Literal "image";
              Literal "rm";
              Literal "--no-prune";
              Literal "--";
              Image_id;
            ]);
      let resolve = Command_plan.resolve ~image_id:"iid" ~container_id:"cid" in
      assert (resolve plan.stop = Podman_command.stop "cid");
      assert (
        resolve plan.remove_container = Podman_command.remove_container "cid");
      Option.iter
        (fun command ->
          assert (resolve command = Podman_command.remove_image "iid"))
        plan.remove_image;
      let preview = Remove_plan.render plan in
      List.iter
        (fun text -> assert (contains preview text))
        [
          "Remove preview";
          "No commands will be run";
          "If the container is running";
          "verify shutdown";
          "verify absence";
          "successful no-ops";
          "<container-id>";
        ];
      List.iter
        (fun text -> assert (not (contains preview text)))
        [ "--force"; "--volumes"; "hook" ];
      assert (contains preview "remaining dependent containers" = not keep_image);
      assert (contains preview "<image-id>" = not keep_image);
      assert (contains preview "--no-prune" = not keep_image);
      assert (contains preview "example-dev-image:latest" = not keep_image);
      assert (
        preview = Remove_plan.render (get (Remove_plan.make loaded ~keep_image))))
    [ false; true ];
  (* --force previews the dependent stop and removal symbolically, without
     hooks, and cannot be combined with keeping the image. *)
  let forced =
    Remove_plan.render
      (get (Remove_plan.make ~force:true loaded ~keep_image:false))
  in
  List.iter
    (fun text -> assert (contains forced text))
    [
      "(--force)";
      "not created by Deco; each is named before it is changed";
      "already gone is skipped";
      "Their hooks are not run";
      "podman --remote=false stop \\\n      -- '<dependent-id>'";
      "podman --remote=false container rm \\\n      -- '<dependent-id>'";
      "<dependent-id> is each container found using the image.";
      "Check dependent containers again";
      "--no-prune";
    ];
  assert (not (contains forced "If any remain, retain the image"));
  assert (
    contains forced
      "accept a container or image left by this project at another root only \
       if that root no longer exists");
  assert (
    contains
      (Remove_plan.render (get (Remove_plan.make loaded ~keep_image:false)))
      "If the configuration is trusted, accept a container or image left by \
       this project at another root only if that root no longer exists");
  assert (
    Remove_plan.make ~force:true loaded ~keep_image:true
    = Error "--force cannot be used with --keep-image");
  let custom =
    {
      loaded with
      effective =
        {
          loaded.effective with
          container = { loaded.effective.container with name = "custom 'name" };
          image = { name = "custom-image"; tag = "custom-tag"; max_age = None };
        };
    }
  in
  let plan = get (Remove_plan.make custom ~keep_image:false) in
  Alcotest.(check string)
    "custom container name" "custom 'name" plan.container_name;
  Alcotest.(check (option string))
    "plan.image_reference" (Some "custom-image:custom-tag") plan.image_reference;
  assert (
    contains (Remove_plan.render plan) (Command_plan.quote plan.container_name));
  let bad_container =
    {
      loaded with
      effective =
        {
          loaded.effective with
          container = { loaded.effective.container with name = "bad\000name" };
        };
    }
  in
  List.iter
    (fun keep_image ->
      assert (
        Remove_plan.make bad_container ~keep_image
        = Error "Command arguments cannot contain NUL bytes"))
    [ false; true ];
  List.iter
    (fun image ->
      let invalid =
        { loaded with effective = { loaded.effective with image } }
      in
      assert (
        Remove_plan.make invalid ~keep_image:false
        = Error "Command arguments cannot contain NUL bytes");
      assert (Result.is_ok (Remove_plan.make invalid ~keep_image:true)))
    [
      { Config.Effective.name = "bad\000image"; tag = "latest"; max_age = None };
      { name = "image"; tag = "bad\000tag"; max_age = None };
    ]

(* Named volumes are inspected first and removed between the container and
   the image, unless kept. *)
let named_volumes () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "[project]\n\
          name = 'example'\n\
          [[mounts.volumes]]\n\
          source = 'cache'\n\
          target = '/cache'\n\
          type = 'volume'\n")
  in
  let effective = Result.get_ok (Config.Resolve.apply source) in
  let loaded : Config_loader.t =
    {
      ignored_paths = [];
      contents = "";
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
      source;
      effective;
      host_paths =
        {
          build_context = "/project/.deco/build";
          containerfile = "/project/.deco/build/Containerfile";
          workspace_source = None;
          env_files = [];
          protected = [];
          deco_protection = Not_applicable;
          git_protection = Not_applicable;
          volume_sources = [ None ];
        };
      identity = User_identity.Image;
    }
  in
  let render ?keep_volumes () =
    match Remove_plan.make ?keep_volumes loaded ~keep_image:false with
    | Ok plan -> Remove_plan.render plan
    | Error e -> failwith e
  in
  let find text fragment =
    let n = String.length fragment in
    let rec loop i =
      if i + n > String.length text then None
      else if String.sub text i n = fragment then Some i
      else loop (i + 1)
    in
    loop 0
  in
  let text = render () in
  let at fragment = Option.get (find text fragment) in
  assert (at "    podman --remote=false volume inspect -- cache\n" > 0);
  assert (at "--filter volume=cache" > 0);
  assert (
    at "If the container exists, remove it"
    < at "Remove each existing named volume");
  assert (at "Remove each existing named volume" < at "If the image exists");
  assert (at "    podman --remote=false volume rm \\\n      -- cache\n" > 0);
  let kept = render ~keep_volumes:true () in
  assert (find kept "volume inspect -- cache" <> None);
  assert (find kept "volume rm" = None);
  assert (find kept "--filter volume=" = None);
  assert (find kept "Named volumes are kept (--keep-volumes).\n" <> None)

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "remove_plan"
    [
      ("remove", [ case "preview" preview; case "named volumes" named_volumes ]);
    ]
