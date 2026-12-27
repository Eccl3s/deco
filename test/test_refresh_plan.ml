open Deco

let get = function Ok x -> x | Error e -> failwith e

let contains text fragment =
  let rec loop i =
    i + String.length fragment <= String.length text
    && (String.sub text i (String.length fragment) = fragment || loop (i + 1))
  in
  loop 0

(* Index of the first occurrence of [fragment], for ordering checks. *)
let index text fragment =
  let rec loop i =
    if i + String.length fragment > String.length text then
      failwith ("Missing fragment: " ^ fragment)
    else if String.sub text i (String.length fragment) = fragment then i
    else loop (i + 1)
  in
  loop 0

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
  let assemble = get (Assemble_plan.make loaded) in
  let remove = get (Remove_plan.make loaded ~keep_image:true) in
  let start =
    (List.find
       (fun (step : Assemble_plan.step) -> step.operation = Assemble_plan.Start)
       assemble.steps)
      .command
  in
  List.iter
    (fun keep_image ->
      let plan = get (Refresh_plan.make loaded ~keep_image) in
      Alcotest.(check string)
        "plan.container_name" "example-dev-container" plan.container_name;
      Alcotest.(check string)
        "plan.image_reference" "example-dev-image:latest" plan.image_reference;
      assert (plan.keep_image = keep_image);
      (* Commands are shared with assemble and remove, not rebuilt. *)
      assert (plan.stop = remove.stop);
      assert (plan.remove_container = remove.remove_container);
      assert (plan.create = assemble.create);
      assert (plan.start = start);
      assert (plan.build = if keep_image then None else Some assemble.build);
      assert (
        plan.stale_build
        = if keep_image then None else Some assemble.uncached_build);
      assert (
        contains (Refresh_plan.render plan)
          "If the image is older than image.max_age, build with --no-cache and \
           --pull=newer"
        = not keep_image);
      let resolve = Command_plan.resolve ~image_id:"iid" ~container_id:"cid" in
      assert (resolve plan.stop = Podman_command.stop "cid");
      assert (
        resolve plan.remove_container = Podman_command.remove_container "cid");
      assert (resolve plan.start = Podman_command.start "cid");
      Alcotest.(check string)
        "built image last" "iid"
        (List.nth (List.rev (resolve plan.create)) 0);
      let preview = Refresh_plan.render plan in
      List.iter
        (fun text ->
          if not (contains preview text) then
            failwith ("Missing from preview: " ^ text ^ "\n" ^ preview))
        [
          "Refresh preview";
          "No commands will be run";
          "container example-dev-container";
          "image example-dev-image:latest";
          "Verify project ownership";
          "(destructive)";
          "steps 3 and 4 are skipped";
          "failed build leaves the existing container unchanged";
          "fails instead of reusing it";
          "old container is not restored";
          "<container-id>";
          "<image-id>";
        ];
      (* Steps appear in execution order. *)
      let order =
        [
          "1. Check Podman availability";
          "2. ";
          "3. If the container is running";
          "4. If the container exists";
          "5. Create the replacement container";
          "6. Start the container";
        ]
      in
      let positions = List.map (index preview) order in
      assert (positions = List.sort compare positions);
      assert (contains preview "podman --remote=false build" = not keep_image);
      assert (contains preview "2. Rebuild image" = not keep_image);
      (* The rebuild happens while the old container still exists. *)
      if not keep_image then
        assert (
          index preview "podman --remote=false build"
          < index preview "podman --remote=false stop");
      assert (contains preview "Keep the existing image" = keep_image);
      assert (contains preview "missing image is a conflict" = keep_image);
      List.iter
        (fun text -> assert (not (contains preview text)))
        [ "--volumes"; "--force"; "--no-prune" ];
      assert (
        preview
        = Refresh_plan.render (get (Refresh_plan.make loaded ~keep_image))))
    [ false; true ];
  (* No other build for a stale image when nothing would differ, or when no
     image is ever stale. *)
  List.iter
    (fun effective ->
      let plan =
        get (Refresh_plan.make { loaded with effective } ~keep_image:false)
      in
      assert (plan.build <> None && plan.stale_build = None);
      assert (not (contains (Refresh_plan.render plan) "image.max_age")))
    [
      {
        effective with
        build = { effective.build with pull = true; no_cache = true };
      };
      { effective with image = { effective.image with max_age = None } };
    ];
  (* Planner errors pass through unchanged. *)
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
        Refresh_plan.make bad_container ~keep_image
        = Error "Command arguments cannot contain NUL bytes"))
    [ false; true ]

(* Hooks appear in execution order: pre_stop before the stop, post_create and
   post_start after the start. *)
let hooks () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "project.name='example'\n\
          hooks={pre_stop='a',post_create='b',post_start='c'}\n")
  in
  let loaded : Config_loader.t =
    {
      ignored_paths = [];
      contents = "";
      project =
        { root = "/project"; config_path = "/project/.deco/config.toml" };
      source;
      effective = Result.get_ok (Config.Resolve.apply source);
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
  List.iter
    (fun keep_image ->
      let preview =
        Refresh_plan.render
          (Result.get_ok (Refresh_plan.make loaded ~keep_image))
      in
      let index text =
        let rec loop i =
          if i + String.length text > String.length preview then
            failwith ("Missing from preview: " ^ text ^ "\n" ^ preview)
          else if String.sub preview i (String.length text) = text then i
          else loop (i + 1)
        in
        loop 0
      in
      let order =
        [
          "2. ";
          "3. If the container is running, run the pre_stop hook:";
          "4. If the container is running, stop it";
          "5. If the container exists, remove it";
          "6. Create the replacement container";
          "7. Start the container";
          "8. After creating the replacement, run the post_create hook:";
          "9. After starting the replacement, run the post_start hook:";
          "steps 3 to 5 are skipped";
          "A failure after step 5";
        ]
      in
      let positions = List.map index order in
      assert (positions = List.sort compare positions))
    [ false; true ]

(* With cap_add, the preview says the capabilities label is checked before the
   container is changed; without it, the label is not mentioned. *)
let capabilities_label () =
  let plan text keep_image =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("[project]\nname = 'example'\n" ^ text))
    in
    let loaded : Config_loader.t =
      {
        ignored_paths = [];
        contents = "";
        project =
          { root = "/project"; config_path = "/project/.deco/config.toml" };
        source;
        effective = Result.get_ok (Config.Resolve.apply source);
        host_paths =
          {
            build_context = "/project/.deco/build";
            containerfile = "/project/.deco/build/Containerfile";
            workspace_source = None;
            env_files = [];
            protected = [];
            deco_protection = Not_applicable;
            git_protection = Not_applicable;
            volume_sources =
              List.map
                (fun _ -> None)
                (Result.get_ok (Config.Resolve.apply source)).mounts.volumes;
          };
        identity = User_identity.Image;
      }
    in
    Refresh_plan.render (get (Refresh_plan.make loaded ~keep_image))
  in
  let note =
    "If the image's io.containers.capabilities label excludes a --cap-add \
     entry, stop before changing the container."
  in
  List.iter
    (fun keep_image ->
      let text = plan "[container]\ncap_add = ['SYS_ADMIN']\n" keep_image in
      assert (contains text note);
      assert (index text note < index text "If the container is running");
      assert (not (contains (plan "" keep_image) "io.containers.capabilities"));
      (* The replacement container gets the configured network. *)
      let text =
        plan "[network]\nmode = 'pasta'\ndns = ['192.0.2.53']\n" keep_image
      in
      assert (contains text "--network=pasta \\\n");
      assert (contains text "--dns=192.0.2.53 \\\n");
      assert (not (contains (plan "" keep_image) "--network"));
      let text =
        plan "[[network.ports]]\nhost = 3000\ncontainer = 80\n" keep_image
      in
      assert (contains text "--publish=127.0.0.1:3000:80/tcp \\\n");
      assert (not (contains (plan "" keep_image) "--publish"));
      let text = plan "[container.namespaces]\npid = 'host'\n" keep_image in
      assert (contains text "--pid=host \\\n");
      assert (not (contains (plan "" keep_image) "--pid"));
      let text = plan "[[container.secrets]]\nname = 'npmrc'\n" keep_image in
      assert (contains text "--secret=npmrc,type=mount \\\n");
      assert (
        contains text
          "   Check that each configured Podman secret exists; a missing one \
           is a conflict:\n\
          \    podman --remote=false secret exists -- npmrc\n");
      assert (not (contains (plan "" keep_image) "secret exists"));
      assert (not (contains (plan "" keep_image) "--secret"));
      let text =
        plan "[[mounts.volumes]]\ntarget = '/tmp/t'\ntype = 'tmpfs'\n"
          keep_image
      in
      assert (contains text "--mount type=tmpfs,destination=/tmp/t \\\n");
      let text =
        plan
          "[[mounts.volumes]]\n\
           source = 'alpine'\n\
           target = '/a'\n\
           type = 'image'\n"
          keep_image
      in
      assert (
        contains text
          "   Check that each image used by an image mount exists locally; a \
           missing one is a conflict:\n\
          \    podman --remote=false image exists -- alpine\n"))
    [ false; true ]

(* Named volumes: always checked; with --volumes, their users are checked and
   they are removed after the container and before being created again. *)
let named_volumes () =
  let plan ?volumes text =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("[project]\nname = 'example'\n" ^ text))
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
            volume_sources = List.map (fun _ -> None) effective.mounts.volumes;
          };
        identity = User_identity.Image;
      }
    in
    get (Refresh_plan.make ?volumes loaded ~keep_image:false)
  in
  let cache =
    "[[mounts.volumes]]\nsource = 'cache'\ntarget = '/c'\ntype = 'volume'\n"
  in
  let kept = plan cache in
  assert (kept.volumes = [ "cache" ] && not kept.recreate_volumes);
  assert (kept.remove_volumes = []);
  let text = Refresh_plan.render kept in
  assert (contains text "    podman --remote=false volume inspect -- cache\n");
  assert (not (contains text "volume rm"));
  assert (not (contains text "--filter volume=cache"));
  assert (
    contains text
      "Existing named volumes are kept; use --volumes to recreate them.\n");
  assert (
    index text "Create each missing named volume"
    < index text "Create the replacement container");
  let text = Refresh_plan.render (plan ~volumes:true cache) in
  assert (contains text "--filter volume=cache");
  let removal =
    index text "With --volumes, remove each existing named volume"
  in
  assert (index text "If the container exists, remove it" < removal);
  assert (removal < index text "Create each missing named volume");
  assert (
    contains text "    podman --remote=false volume rm \\\n      -- cache\n");
  assert (not (contains text "Existing named volumes are kept"));
  let none = Refresh_plan.render (plan ~volumes:true "") in
  assert (
    contains none
      "No named volumes are configured, so --volumes changes nothing.\n");
  assert (not (contains (Refresh_plan.render (plan "")) "named volume"))

(* Resource limits are checked in step 1, before anything is built or
   removed, and passed to the replacement's podman create. *)
let resources () =
  let plan text =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("[project]\nname = 'example'\n" ^ text))
    in
    let loaded : Config_loader.t =
      {
        ignored_paths = [];
        contents = "";
        project =
          { root = "/project"; config_path = "/project/.deco/config.toml" };
        source;
        effective = Result.get_ok (Config.Resolve.apply source);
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
    get (Refresh_plan.make loaded ~keep_image:false)
  in
  let limited = plan "[container.resources]\nmemory = '1g'\npids = 32\n" in
  Alcotest.(check (list (pair string string)))
    "limited.resources"
    [ ("memory", "1g"); ("pids", "32") ]
    limited.resources;
  let text = Refresh_plan.render limited in
  assert (
    contains text
      "\n\
      \   Check that Podman can apply each configured resource limit (memory = \
       1g, needing the memory cgroup controller, pids = 32, needing the pids \
       cgroup controller); one it cannot apply stops refresh:\n\
      \    podman --remote=false info --format json\n");
  assert (index text "info --format json" < index text "\n2. ");
  assert (contains text "      --memory=1g \\\n");
  assert (contains text "      --pids-limit=32 \\\n");
  let plain = plan "" in
  assert (plain.resources = []);
  assert (not (contains (Refresh_plan.render plain) "resource limit"))

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "refresh_plan"
    [
      ( "refresh",
        [
          case "preview" preview;
          case "hooks" hooks;
          case "capabilities label" capabilities_label;
          case "named volumes" named_volumes;
          case "resource limits" resources;
        ] );
    ]
