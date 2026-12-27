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
    "name after --"
    [ "podman"; "--remote=false"; "stop"; "--"; "-container name" ]
    (Podman_command.stop "-container name");
  let plan = get (Stop_plan.make loaded) in
  Alcotest.(check string)
    "plan.container_name" "example-dev-container" plan.container_name;
  assert (
    plan.stop
    = [
        Command_plan.Literal "podman";
        Literal "--remote=false";
        Literal "stop";
        Literal "--";
        Container_id;
      ]);
  Alcotest.(check (list string))
    "stop command"
    [ "podman"; "--remote=false"; "stop"; "--"; "verified-id" ]
    (Command_plan.resolve ~image_id:"unused" ~container_id:"verified-id"
       plan.stop);
  let expected =
    "Stop preview\nNo commands will be run.\n\n"
    ^ "1. Check Podman availability.\n"
    ^ "2. Inspect container example-dev-container and verify project ownership \
       and supported state.\n"
    ^ "   A container left by this project at another root is accepted only if \
       that root no longer exists.\n"
    ^ "3. If the container is running, stop it:\n"
    ^ "    podman --remote=false stop \\\n      -- '<container-id>'"
    ^ "\n   Already-stopped containers require no mutation.\n"
    ^ "4. After stopping, reinspect the same container and verify its ID, \
       ownership, and stopped state.\n\n"
    ^ "<container-id> is resolved by inspection during execution.\n"
  in
  Alcotest.(check string) "preview" expected (Stop_plan.render plan);
  let rename name =
    {
      loaded with
      effective =
        {
          loaded.effective with
          container = { loaded.effective.container with name };
        };
    }
  in
  let custom = get (Stop_plan.make (rename "custom-container")) in
  Alcotest.(check string)
    "custom.container_name" "custom-container" custom.container_name;
  let quoted = get (Stop_plan.make (rename "a 'quoted'; name")) in
  let contains text fragment =
    let rec loop i =
      i + String.length fragment <= String.length text
      && (String.sub text i (String.length fragment) = fragment || loop (i + 1))
    in
    loop 0
  in
  assert (
    contains (Stop_plan.render quoted)
      (Command_plan.quote quoted.container_name));
  List.iter
    (fun word -> assert (not (contains (Stop_plan.render plan) word)))
    [ "image"; "compatibility"; "SELinux"; "hook" ];
  assert (
    Stop_plan.make (rename "bad\000name")
    = Error "Command arguments cannot contain NUL bytes")

let pre_stop_hook () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "project.name='example'\nhooks.pre_stop='echo bye'\n")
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
  let contains text fragment =
    let rec loop i =
      i + String.length fragment <= String.length text
      && (String.sub text i (String.length fragment) = fragment || loop (i + 1))
    in
    loop 0
  in
  (* pre_stop is listed before the stop, and omitted with --no-hooks. *)
  let hooked = Stop_plan.render (get (Stop_plan.make loaded)) in
  assert (
    contains hooked "3. If the container is running, run the pre_stop hook:\n");
  assert (contains hooked "'echo bye'");
  assert (contains hooked "4. If the container is running, stop it:\n");
  assert (contains hooked "A failed hook leaves the container running");
  let skipped = Stop_plan.render (get (Stop_plan.make ~hooks:false loaded)) in
  assert (not (contains skipped "pre_stop"));
  assert (contains skipped "3. If the container is running, stop it:\n");
  let removal keep_image hooks =
    Remove_plan.render (get (Remove_plan.make ~hooks loaded ~keep_image))
  in
  List.iter
    (fun keep_image ->
      let hooked = removal keep_image true in
      assert (
        contains hooked
          "2. If the container is running, run the pre_stop hook:\n");
      assert (
        contains hooked
          "3. If the container is running, stop it and verify shutdown:\n");
      let skipped = removal keep_image false in
      assert (not (contains skipped "pre_stop"));
      assert (
        contains skipped
          "2. If the container is running, stop it and verify shutdown:\n"))
    [ false; true ]

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "stop_plan"
    [ ("stop", [ case "preview" preview; case "pre_stop hook" pre_stop_hook ]) ]
