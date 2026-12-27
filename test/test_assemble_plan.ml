open Deco

let get = function Ok x -> x | Error e -> failwith e

let build (plan : Assemble_plan.t) =
  Assemble_plan.resolve
    ~now:(fun () -> 0.)
    ~image_id:"" ~container_id:"" plan.build

let default_plan () =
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
  let plan = get (Assemble_plan.make loaded) in
  Alcotest.(check int) "steps" 9 (List.length plan.steps);
  assert (
    (List.hd plan.steps).command
    = List.map (fun s -> Assemble_plan.Literal s) Podman_command.version);
  assert (List.mem "--pull=missing" (build plan));
  assert (List.mem "dev.deco.built-at=1970-01-01T00:00:00Z" (build plan));
  assert (not (List.mem Assemble_plan.Built_at plan.create));
  let create =
    Assemble_plan.resolve ~image_id:"sha256:abc" ~container_id:"cid" plan.create
  in
  assert (List.mem "--init" create && List.mem "--pull=never" create);
  Alcotest.(check string) "image last" "sha256:abc" (List.hd (List.rev create));
  assert (not (List.mem "--user" create));
  let input = "a 'quoted'; $(echo bad)\n" in
  let rendered = Assemble_plan.render_command [ Literal input ] in
  let r =
    get
      (Result.map_error
         (fun e -> e.Process.message)
         (Process.run [ "/bin/sh"; "-c"; "printf %s " ^ rendered ]))
  in
  assert (r.stdout = input);
  let loaded =
    {
      loaded with
      identity =
        Keep_id
          {
            name = "dev";
            host = { uid = 42; gid = 43 };
            container = { uid = 1000; gid = 1001 };
          };
    }
  in
  let root = get (Assemble_plan.make { loaded with identity = Root }) in
  assert (
    not
      (List.exists
         (fun arg -> String.starts_with ~prefix:"USER_" arg)
         (build root)));
  assert (
    List.mem (Assemble_plan.Literal "0:0") root.create
    && List.mem (Assemble_plan.Literal "--user") root.create);
  assert (
    not
      (List.exists
         (function
           | Assemble_plan.Literal arg ->
               String.starts_with ~prefix:"--userns" arg
           | _ -> false)
         root.create));
  let plan = get (Assemble_plan.make loaded) in
  assert (List.mem "USER_UID=1000" (build plan));
  assert (
    List.mem (Assemble_plan.Literal "--userns=keep-id:uid=1000,gid=1001")
      plan.create);
  List.iter
    (fun (relabel, suffix) ->
      let effective =
        {
          effective with
          mounts =
            {
              workspace =
                Some
                  {
                    source = ".";
                    target = "/workspace";
                    relabel;
                    protect_git = true;
                  };
              volumes = [];
            };
        }
      in
      let loaded =
        {
          loaded with
          effective;
          host_paths =
            {
              loaded.host_paths with
              workspace_source = Some "/project with spaces";
            };
        }
      in
      let p = get (Assemble_plan.make loaded) in
      assert (
        List.mem
          (Assemble_plan.Literal ("/project with spaces:/workspace" ^ suffix))
          p.create);
      assert (
        Result.is_error
          (Assemble_plan.make
             {
               loaded with
               host_paths =
                 { loaded.host_paths with workspace_source = Some "/bad:path" };
             })))
    [ (Config.Shared, ":z"); (Private, ":Z"); (No_relabel, "") ];
  assert (
    Result.is_error
      (Assemble_plan.make
         {
           loaded with
           effective =
             {
               effective with
               build =
                 { effective.build with args = [ ("VALUE", "bad\000value") ] };
             };
         }));
  let custom =
    {
      loaded with
      effective =
        {
          effective with
          build =
            {
              effective.build with
              pull = true;
              target = Some "development";
              no_cache = true;
              args = [ ("VALUE", "hello world") ];
            };
          container = { effective.container with workdir = Some "/work" };
        };
    }
  in
  let custom_plan = get (Assemble_plan.make custom) in
  let has_pair key value xs =
    let rec loop = function
      | a :: b :: _ when a = key && b = value -> true
      | _ :: rest -> loop rest
      | [] -> false
    in
    loop xs
  in
  assert (List.mem "--pull=newer" (build custom_plan));
  assert (List.mem "--no-cache" (build custom_plan));
  assert (has_pair "--target" "development" (build custom_plan));
  let create =
    Assemble_plan.resolve ~image_id:"iid" ~container_id:"cid" custom_plan.create
  in
  assert (has_pair "--workdir" "/work" create);
  List.iter
    (fun label ->
      assert (has_pair "--label" label (build custom_plan));
      assert (has_pair "--label" label create))
    [
      "dev.deco.managed=true";
      "dev.deco.project=example";
      "dev.deco.project-root=/project";
    ];
  assert (has_pair "--label" "dev.deco.user-identity=uid:1000,gid:1001" create);
  assert (
    not
      (has_pair "--label" "dev.deco.user-identity=uid:1000,gid:1001"
         (build custom_plan)));
  assert (
    Assemble_plan.make
      {
        loaded with
        host_paths =
          { loaded.host_paths with workspace_source = Some "/unexpected" };
      }
    = Error "Workspace configuration and resolved paths disagree");
  assert (
    Assemble_plan.make
      {
        loaded with
        effective =
          {
            effective with
            mounts =
              {
                workspace =
                  Some
                    {
                      source = ".";
                      target = "/workspace";
                      relabel = Config.No_relabel;
                      protect_git = true;
                    };
                volumes = [];
              };
          };
      }
    = Error "Workspace configuration and resolved paths disagree");
  assert (
    Assemble_plan.render_multiline
      [
        Literal "podman";
        Literal "--remote=false";
        Literal "build";
        Literal "--file";
        Literal "/some path/Containerfile";
        Literal "--no-cache";
        Literal "--label";
        Built_at;
        Literal "--";
        Literal "/context";
      ]
    = String.concat
        (" " ^ String.make 1 (Char.chr 92) ^ "\n      ")
        [
          "    podman --remote=false build";
          "--file '/some path/Containerfile'";
          "--no-cache";
          "--label 'dev.deco.built-at=<build-time>'";
          "-- /context";
        ]);
  let rendered = Assemble_plan.render custom_plan in
  let contains text =
    let rec loop i =
      i + String.length text <= String.length rendered
      && (String.sub rendered i (String.length text) = text || loop (i + 1))
    in
    loop 0
  in
  List.iter
    (fun text -> assert (contains text))
    [
      "Assemble preview\nNo commands will be run.\n\n";
      "1. Check for an existing Deco project environment.";
      "2. Build image example-dev-image:latest if missing.";
      "3. Create container example-dev-container if missing.";
      "4. Start example-dev-container if needed.";
      "'<image-id>'";
      "'VALUE=hello world'";
      "<image-id> and <build-time> are resolved when assembling the \
       environment.";
    ];
  List.iter
    (fun text -> assert (not (contains text)))
    [
      "podman --remote=false info";
      "podman --remote=false image exists";
      "podman --remote=false image inspect";
      "podman --remote=false container exists";
      "podman --remote=false container inspect";
      "podman --remote=false start";
      "<container-id>";
    ];
  List.iter
    (fun value ->
      let command =
        Assemble_plan.render_multiline
          [ Literal "printf"; Literal "%s"; Literal value ]
      in
      let r =
        get
          (Result.map_error
             (fun e -> e.Process.message)
             (Process.run [ "/bin/sh"; "-c"; command ]))
      in
      assert (r.status = Unix.WEXITED 0 && r.stdout = value))
    [ ""; "spaces and 'quotes'"; "$(echo bad); &"; "line one\nline two" ];
  Alcotest.(check string)
    "preview is deterministic"
    (Assemble_plan.render custom_plan)
    (Assemble_plan.render (get (Assemble_plan.make custom)))

(* Configured hooks follow the start in execution order; without hooks the
   preview ends at the start. *)
let hooks () =
  let load text =
    let source = Result.get_ok (Config.Decode.from_string text) in
    ({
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
      : Config_loader.t)
  in
  let render text =
    Assemble_plan.render (get (Assemble_plan.make (load text)))
  in
  let contains rendered text =
    let rec loop i =
      i + String.length text <= String.length rendered
      && (String.sub rendered i (String.length text) = text || loop (i + 1))
    in
    loop 0
  in
  let plain = render "project.name='example'\n" in
  assert (not (contains plain "hook"));
  assert (
    contains plain
      "4. Start example-dev-container if needed.\n\n\
       <image-id> and <build-time> are resolved");
  let both =
    render
      "project.name='example'\n\
       hooks={post_create='make setup',post_start='echo ready'}\n"
  in
  assert (
    contains both
      "4. Start example-dev-container if needed.\n\n\
       5. If the container is new or had never been started, run the \
       post_create hook:\n\
      \    podman --remote=false exec \\\n");
  assert (
    contains both
      "6. If the container was created or started, run the post_start hook:\n");
  assert (contains both "'make setup'" && contains both "'echo ready'");
  assert (contains both "An already running container runs no hook.");
  let only_start = render "project.name='example'\nhooks.post_start='x'\n" in
  assert (
    contains only_start
      "5. If the container was created or started, run the post_start hook:\n");
  assert (not (contains only_start "post_create"))

(* Containers record the configured shell so hooks are not run with a shell
   the container may not have. *)
let shell_label () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "project.name='example'\ncontainer.shell='/bin/zsh'\n")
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
  let plan = get (Assemble_plan.make loaded) in
  let rec pairs = function
    | Command_plan.Literal "--label" :: Command_plan.Literal value :: rest ->
        value :: pairs rest
    | _ :: rest -> pairs rest
    | [] -> []
  in
  assert (List.mem "dev.deco.shell=/bin/zsh" (pairs plan.create));
  (* The image is not labelled with the shell. *)
  assert (
    not (List.exists (String.starts_with ~prefix:"dev.deco.shell") (build plan)));
  (* The container records its create-settings digest; the image does not. *)
  assert (
    List.mem
      ("dev.deco.create-digest=" ^ Create_settings.of_loaded loaded)
      (pairs plan.create));
  assert (
    not
      (List.exists
         (String.starts_with ~prefix:"dev.deco.create-digest")
         (build plan)))

(* Container security options become create flags in configured order, after
   the user flags and before the workdir; defaults add nothing. *)
let security_options () =
  let loaded text : Config_loader.t =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("project.name='example'\n" ^ text))
    in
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
  let literals command =
    List.filter_map
      (function Command_plan.Literal s -> Some s | _ -> None)
      command
  in
  let security =
    [ "--privileged"; "--device"; "--cap-add"; "--cap-drop"; "--security-opt" ]
  in
  let flagged argv =
    List.filter
      (fun arg ->
        List.exists
          (fun flag ->
            arg = flag || String.starts_with ~prefix:(flag ^ "=") arg)
          security)
      argv
  in
  let plain = get (Assemble_plan.make (loaded "")) in
  assert (flagged (literals plain.create) = []);
  let secured =
    loaded
      "container.workdir='/work'\n\
       container.privileged=true\n\
       container.devices=['/dev/fuse','/dev/a:/dev/b:rw']\n\
       container.cap_add=['SYS_ADMIN','MKNOD']\n\
       container.cap_drop=['-weird','ALL']\n\
       container.security_options=['label=disable']"
  in
  let plan = get (Assemble_plan.make secured) in
  let create = literals plan.create in
  Alcotest.(check (list string))
    "security flags in order"
    [
      "--privileged";
      "--device=/dev/fuse";
      "--device=/dev/a:/dev/b:rw";
      "--cap-add=SYS_ADMIN";
      "--cap-add=MKNOD";
      "--cap-drop=-weird";
      "--cap-drop=ALL";
      "--security-opt=label=disable";
    ]
    (flagged create);
  let index x =
    let rec go i = function
      | [] -> raise Not_found
      | y :: rest -> if y = x then i else go (i + 1) rest
    in
    go 0 create
  in
  assert (index "--security-opt=label=disable" < index "--workdir");
  assert (flagged (build plan) = []);
  (* The digest label records the settings. *)
  assert (
    List.mem
      ("dev.deco.create-digest=" ^ Create_settings.of_loaded secured)
      create);
  assert (Create_settings.of_loaded secured <> Create_settings.digest []);
  (* With cap_add, the create step names the capabilities label check. *)
  let contains s sub =
    let n = String.length sub in
    let rec go i =
      i + n <= String.length s && (String.sub s i n = sub || go (i + 1))
    in
    go 0
  in
  assert (
    contains
      (Assemble_plan.render plan)
      "Create container example-dev-container if missing, after checking that \
       the image's io.containers.capabilities label, if it has one, allows \
       every --cap-add entry.\n");
  assert (
    not (contains (Assemble_plan.render plain) "io.containers.capabilities"));
  (* The dry-run preview shows the flags. *)
  let preview = Assemble_plan.render plan in
  List.iter
    (fun flag ->
      let contains s sub =
        let n = String.length sub in
        let rec go i =
          i + n <= String.length s && (String.sub s i n = sub || go (i + 1))
        in
        go 0
      in
      assert (contains preview flag))
    (flagged create)

(* Env files and variables become create flags after the security options and
   before the workdir, in configured order. Values reach Podman but never the
   preview. *)
let environment () =
  let loaded text env_files : Config_loader.t =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("project.name='example'\n" ^ text))
    in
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
          env_files;
          protected = [];
          deco_protection = Not_applicable;
          git_protection = Not_applicable;
          volume_sources = [];
        };
      identity = User_identity.Image;
    }
  in
  let resolve plan =
    Assemble_plan.resolve ~image_id:"iid" ~container_id:"cid"
      plan.Assemble_plan.create
  in
  let plain = get (Assemble_plan.make (loaded "" [])) in
  assert (
    not
      (List.exists
         (fun arg -> arg = "--env" || arg = "--env-file")
         (resolve plain)));
  let configured =
    loaded
      "container.workdir='/work'\n\
       container.cap_drop=['ALL']\n\
       container.env_files=['b.env','a.env']\n\
       [container.environment]\n\
       ZED='a secret; $(rm -rf /)'\n\
       ALPHA=''\n"
      [ "/project/b.env"; "/host/a.env" ]
  in
  let plan = get (Assemble_plan.make configured) in
  let rec after flag = function
    | x :: rest when x = flag -> rest
    | _ :: rest -> after flag rest
    | [] -> failwith flag
  in
  let rec take n = function
    | x :: rest when n > 0 -> x :: take (n - 1) rest
    | _ -> []
  in
  Alcotest.(check (list string))
    "env flags in order"
    [
      "--env-file";
      "/project/b.env";
      "--env-file";
      "/host/a.env";
      "--env";
      "ZED=a secret; $(rm -rf /)";
      "--env";
      "ALPHA=";
      "--workdir";
    ]
    (take 9 (after "--cap-drop=ALL" (resolve plan)));
  let preview = Assemble_plan.render plan in
  let contains text =
    let rec loop i =
      i + String.length text <= String.length preview
      && (String.sub preview i (String.length text) = text || loop (i + 1))
    in
    loop 0
  in
  assert (contains "--env-file /project/b.env \\\n");
  assert (contains "--env 'ZED=<hidden>' \\\n");
  assert (contains "--env 'ALPHA=<hidden>' \\\n");
  assert (not (contains "secret"));
  assert (not (contains "ALPHA= "));
  (* Escaping for previews keeps the actual value intact. *)
  assert (
    Command_plan.resolve ~image_id:"iid" ~container_id:"cid"
      (Command_plan.escape_literals plan.create)
    = resolve plan);
  (* A NUL in a hidden value is still rejected, even past validation. *)
  let base = loaded "" [] in
  assert (
    Result.is_error
      (Assemble_plan.make
         {
           base with
           effective =
             {
               base.effective with
               container =
                 {
                   base.effective.container with
                   environment = [ ("A", "x\000y") ];
                 };
             };
         }))

(* Protected paths are mounted read-only after the workspace, without
   relabelling; a .git that is not a directory produces a warning instead. *)
let protected_paths () =
  let source =
    Result.get_ok
      (Config.Decode.from_string
         "project.name='example'\n\
          mounts.workspace={target='/workspace',relabel='private'}\n")
  in
  let base : Config_loader.t =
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
          workspace_source = Some "/project";
          env_files = [];
          protected =
            [
              { source = "/project/.deco"; target = "/workspace/.deco" };
              { source = "/project/.git"; target = "/workspace/.git" };
            ];
          deco_protection = Protected;
          git_protection = Protected;
          volume_sources = [];
        };
      identity = User_identity.Image;
    }
  in
  let plan = get (Assemble_plan.make base) in
  let create =
    Assemble_plan.resolve ~image_id:"iid" ~container_id:"cid" plan.create
  in
  let rec after flag = function
    | x :: rest when x = flag -> rest
    | _ :: rest -> after flag rest
    | [] -> failwith flag
  in
  (match after "--volume" create with
  | "/project:/workspace:Z" :: "--mount"
    :: "type=bind,source=/project/.deco,destination=/workspace/.deco,ro=true"
    :: "--mount"
    :: "type=bind,source=/project/.git,destination=/workspace/.git,ro=true"
    :: "--" :: _ ->
      ()
  | _ -> failwith (String.concat " " create));
  let preview = Assemble_plan.render plan in
  let contains text =
    let rec loop i =
      i + String.length text <= String.length preview
      && (String.sub preview i (String.length text) = text || loop (i + 1))
    in
    loop 0
  in
  assert (
    contains
      "--mount \
       type=bind,source=/project/.deco,destination=/workspace/.deco,ro=true \\\n");
  assert (Assemble_plan.unprotected_git base = None);
  let with_paths f = { base with host_paths = f base.host_paths } in
  (* No protected paths: only the workspace volume. *)
  let plain = with_paths (fun h -> { h with protected = [] }) in
  assert (
    not
      (List.mem "--mount"
         (Assemble_plan.resolve ~image_id:"" ~container_id:""
            (get (Assemble_plan.make plain)).create)));
  assert (
    Result.is_error
      (Assemble_plan.make
         (with_paths (fun h ->
              {
                h with
                protected = [ { source = "/a,b/.deco"; target = "/w/.deco" } ];
              }))));
  let unprotected =
    with_paths (fun h ->
        {
          h with
          protected = [ List.hd h.protected ];
          git_protection = Unprotected;
          volume_sources = [];
        })
  in
  (match Assemble_plan.unprotected_git unprotected with
  | Some message ->
      assert (
        message
        = "/project/.git is not a directory, so the Git directory it names is \
           not mounted read-only and code in the container can change it if \
           the workspace contains it. If it does, protect it with a read-only \
           bind entry in [[mounts.volumes]] whose source is that directory, or \
           set mounts.workspace.protect_git = false to accept this.")
  | None -> assert false);
  List.iter
    (fun git_protection ->
      assert (
        Assemble_plan.unprotected_git
          (with_paths (fun h -> { h with git_protection }))
        = None))
    [ Host_paths.Disabled; Not_applicable ]

(* The network mode and DNS servers become create flags after the security
   options, in configured order; an unset mode passes no --network. *)
let network () =
  let loaded text : Config_loader.t =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("project.name='example'\n" ^ text))
    in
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
  let create text =
    let plan = get (Assemble_plan.make (loaded text)) in
    ( Assemble_plan.resolve ~image_id:"iid" ~container_id:"cid"
        plan.Assemble_plan.create,
      Assemble_plan.render plan )
  in
  let networked argv =
    List.filter
      (fun arg ->
        String.starts_with ~prefix:"--network" arg
        || String.starts_with ~prefix:"--dns" arg
        || String.starts_with ~prefix:"--publish" arg)
      argv
  in
  let plain, _ = create "" in
  assert (networked plain = []);
  assert (networked (fst (create "network={}")) = []);
  List.iter
    (fun mode ->
      assert (
        networked (fst (create ("network.mode='" ^ mode ^ "'")))
        = [ "--network=" ^ mode ]))
    [ "bridge"; "host"; "pasta" ];
  let argv, preview =
    create
      "container.cap_drop=['ALL']\n\
       container.workdir='/work'\n\
       network={mode='pasta',dns=['9.9.9.9','2606:4700:4700::1111']}"
  in
  Alcotest.(check (list string))
    "network flags"
    [ "--network=pasta"; "--dns=9.9.9.9"; "--dns=2606:4700:4700::1111" ]
    (networked argv);
  let index x =
    let rec go i = function
      | [] -> raise Not_found
      | y :: rest -> if y = x then i else go (i + 1) rest
    in
    go 0 argv
  in
  assert (index "--cap-drop=ALL" < index "--network=pasta");
  (* Host networking takes DNS servers too: Podman writes them into the
     container's resolv.conf. *)
  Alcotest.(check (list string))
    "host network flags"
    [ "--network=host"; "--dns=192.0.2.53" ]
    (networked (fst (create "network={mode='host',dns=['192.0.2.53']}")));
  assert (index "--dns=2606:4700:4700::1111" < index "--workdir");
  let contains text =
    let rec loop i =
      i + String.length text <= String.length preview
      && (String.sub preview i (String.length text) = text || loop (i + 1))
    in
    loop 0
  in
  assert (contains "--network=pasta \\\n");
  assert (contains "--dns=9.9.9.9 \\\n");
  (* Published ports follow the DNS servers, one --publish per entry in
     configured order, with defaults applied and IPv6 binds bracketed. *)
  let argv, preview =
    create
      "container.workdir='/work'\n\
       network.dns=['9.9.9.9']\n\
       [[network.ports]]\n\
       host=3000\n\
       container=3000\n\
       [[network.ports]]\n\
       host=5353\n\
       container=53\n\
       protocol='udp'\n\
       bind='::1'\n\
       [[network.ports]]\n\
       host=8080\n\
       container=3000\n\
       bind='0.0.0.0'\n"
  in
  Alcotest.(check (list string))
    "network then ports"
    [
      "--dns=9.9.9.9";
      "--publish=127.0.0.1:3000:3000/tcp";
      "--publish=[::1]:5353:53/udp";
      "--publish=0.0.0.0:8080:3000/tcp";
    ]
    (networked argv);
  let index x =
    let rec go i = function
      | [] -> raise Not_found
      | y :: rest -> if y = x then i else go (i + 1) rest
    in
    go 0 argv
  in
  assert (index "--publish=0.0.0.0:8080:3000/tcp" < index "--workdir");
  let contains text =
    let rec loop i =
      i + String.length text <= String.length preview
      && (String.sub preview i (String.length text) = text || loop (i + 1))
    in
    loop 0
  in
  assert (contains "--publish=127.0.0.1:3000:3000/tcp \\\n");
  (* Brackets are shell glob characters, so the preview quotes them. *)
  if not (contains "'--publish=[::1]:5353:53/udp' \\\n") then failwith preview

(* Namespace modes become create flags after the security options, in a fixed
   order, passed literally; unset modes add nothing. *)
let namespaces () =
  let loaded text : Config_loader.t =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("project.name='example'\n" ^ text))
    in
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
  let create text =
    let plan = get (Assemble_plan.make (loaded text)) in
    ( Assemble_plan.resolve ~image_id:"iid" ~container_id:"cid"
        plan.Assemble_plan.create,
      Assemble_plan.render plan )
  in
  let flags = [ "--pid"; "--ipc"; "--uts"; "--cgroupns"; "--userns" ] in
  let namespaced argv =
    List.filter
      (fun arg ->
        List.exists
          (fun flag -> String.starts_with ~prefix:(flag ^ "=") arg)
          flags)
      argv
  in
  assert (namespaced (fst (create "")) = []);
  assert (namespaced (fst (create "container.namespaces={}")) = []);
  let argv, preview =
    create
      "container.cap_drop=['ALL']\n\
       container.workdir='/work'\n\
       network.mode='pasta'\n\
       [container.namespaces]\n\
       user='nomap'\n\
       cgroup='host'\n\
       uts='host'\n\
       ipc='ns:/proc/1/ns/ipc'\n\
       pid='container:other'\n"
  in
  Alcotest.(check (list string))
    "namespace flags in order"
    [
      "--pid=container:other";
      "--ipc=ns:/proc/1/ns/ipc";
      "--uts=host";
      "--cgroupns=host";
      "--userns=nomap";
    ]
    (namespaced argv);
  let index x =
    let rec go i = function
      | [] -> raise Not_found
      | y :: rest -> if y = x then i else go (i + 1) rest
    in
    go 0 argv
  in
  assert (index "--cap-drop=ALL" < index "--pid=container:other");
  assert (index "--userns=nomap" < index "--network=pasta");
  let contains text =
    let rec loop i =
      i + String.length text <= String.length preview
      && (String.sub preview i (String.length text) = text || loop (i + 1))
    in
    loop 0
  in
  assert (contains "--pid=container:other \\\n");
  assert (contains "--userns=nomap \\\n");
  (* --init only with a private PID namespace, which Podman requires. *)
  assert (List.mem "--init" (fst (create "")));
  assert (List.mem "--init" (fst (create "container.namespaces.pid='private'")));
  assert (List.mem "--init" (fst (create "container.namespaces.uts='host'")));
  assert (not (List.mem "--init" argv));
  List.iter
    (fun pid ->
      assert (
        not
          (List.mem "--init"
             (fst (create ("container.namespaces.pid='" ^ pid ^ "'"))))))
    [ "host"; "ns:/proc/1/ns/pid" ]

(* Secrets become one --secret per entry, in configured order, after the
   namespaces and before the network; none adds nothing. *)
let secrets () =
  let loaded text : Config_loader.t =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("project.name='example'\n" ^ text))
    in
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
  let create text =
    let plan = get (Assemble_plan.make (loaded text)) in
    ( Assemble_plan.resolve ~image_id:"iid" ~container_id:"cid"
        plan.Assemble_plan.create,
      Assemble_plan.render plan )
  in
  let secrets argv = List.filter (String.starts_with ~prefix:"--secret") argv in
  assert (secrets (fst (create "")) = []);
  let argv, preview =
    create
      "network.mode='pasta'\n\
       container.namespaces.uts='host'\n\
       [[container.secrets]]\n\
       name='npmrc'\n\
       target='/home/dev/.npmrc'\n\
       uid=1000\n\
       gid=1000\n\
       mode='0400'\n\
       [[container.secrets]]\n\
       name='github-token'\n\
       type='env'\n\
       target='GITHUB_TOKEN'\n"
  in
  Alcotest.(check (list string))
    "secret flags in order"
    [
      "--secret=npmrc,type=mount,target=/home/dev/.npmrc,uid=1000,gid=1000,mode=0400";
      "--secret=github-token,type=env,target=GITHUB_TOKEN";
    ]
    (secrets argv);
  let index x =
    let rec go i = function
      | [] -> raise Not_found
      | y :: rest -> if y = x then i else go (i + 1) rest
    in
    go 0 argv
  in
  assert (
    index "--uts=host"
    < index "--secret=github-token,type=env,target=GITHUB_TOKEN");
  assert (
    index "--secret=github-token,type=env,target=GITHUB_TOKEN"
    < index "--network=pasta");
  let contains text =
    let rec loop i =
      i + String.length text <= String.length preview
      && (String.sub preview i (String.length text) = text || loop (i + 1))
    in
    loop 0
  in
  if
    not
      (contains
         "--secret=npmrc,type=mount,target=/home/dev/.npmrc,uid=1000,gid=1000,mode=0400 \
          \\\n")
  then failwith preview;
  assert (contains "--secret=github-token,type=env,target=GITHUB_TOKEN \\\n");
  (* The preview lists the existence check, each name once. *)
  if
    not
      (contains
         "If the container is missing, check that each configured Podman \
          secret exists before building; a missing one stops assemble.\n\n\
         \    podman --remote=false secret exists -- github-token\n\
         \    podman --remote=false secret exists -- npmrc\n")
  then failwith preview;
  let _, plain = create "" in
  assert (
    let text = "secret exists" in
    let rec loop i =
      i + String.length text <= String.length plain
      && (String.sub plain i (String.length text) = text || loop (i + 1))
    in
    not (loop 0))

(* Additional mounts follow the workspace and its protection mounts in
   configured order; bind mounts use their canonical sources. *)
let mounts () =
  let loaded ?(volume_sources = []) text : Config_loader.t =
    let source =
      Result.get_ok
        (Config.Decode.from_string
           ("project.name='example'\nmounts.workspace.target='/workspace'\n"
          ^ text))
    in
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
          workspace_source = Some "/project";
          env_files = [];
          volume_sources;
          protected =
            [ { source = "/project/.deco"; target = "/workspace/.deco" } ];
          deco_protection = Protected;
          git_protection = Not_applicable;
        };
      identity = User_identity.Image;
    }
  in
  let create l =
    Assemble_plan.resolve ~image_id:"iid" ~container_id:"cid"
      (get (Assemble_plan.make l)).Assemble_plan.create
  in
  let mounts argv =
    let rec go = function
      | ("--volume" | "--mount") :: value :: rest -> value :: go rest
      | _ :: rest -> go rest
      | [] -> []
    in
    go argv
  in
  let text =
    "mounts.volumes=[{source='~/.ssh',target='/home/dev/.ssh',readonly=true},\n\
    \  {source='cache',target='/cache',type='volume'},\n\
    \  {target='/tmp/build',type='tmpfs',mode='1777'},\n\
    \  {source='alpine',target='/opt/alpine',type='image'}]"
  in
  let configured =
    loaded ~volume_sources:[ Some "/home/user/.ssh"; None; None; None ] text
  in
  Alcotest.(check (list string))
    "mount values"
    [
      "/project:/workspace";
      "type=bind,source=/project/.deco,destination=/workspace/.deco,ro=true";
      "type=bind,source=/home/user/.ssh,destination=/home/dev/.ssh,ro=true";
      "type=volume,source=cache,destination=/cache";
      "type=tmpfs,destination=/tmp/build,tmpfs-mode=1777";
      "type=image,source=alpine,destination=/opt/alpine";
    ]
    (mounts (create configured));
  let preview = Assemble_plan.render (get (Assemble_plan.make configured)) in
  let contains text =
    let rec loop i =
      i + String.length text <= String.length preview
      && (String.sub preview i (String.length text) = text || loop (i + 1))
    in
    loop 0
  in
  assert (
    contains
      "--mount \
       type=bind,source=/home/user/.ssh,destination=/home/dev/.ssh,ro=true \\\n");
  assert (contains "--mount type=volume,source=cache,destination=/cache \\\n");
  (* The image mount's source is checked before building. *)
  assert (
    contains
      "check that each image used by an image mount exists locally before \
       building; a missing one stops assemble.\n\n\
      \    podman --remote=false image exists -- alpine\n");
  (* Named volumes are inspected first and created with the ownership labels
     after the build and before the container. *)
  let plan = get (Assemble_plan.make configured) in
  Alcotest.(check (list string))
    "named volumes" [ "cache" ]
    (List.map fst plan.Assemble_plan.volumes);
  assert (
    contains
      "Check that each configured named volume is missing or was created by \
       Deco; any other stops assemble.\n\n\
      \    podman --remote=false volume inspect -- cache\n");
  let index text =
    let rec loop i =
      if String.sub preview i (String.length text) = text then i
      else loop (i + 1)
    in
    loop 0
  in
  let volume_step =
    index " is missing, first create each missing named volume"
  in
  assert (index "Build image " < volume_step);
  assert (volume_step < index "Create container ");
  assert (
    contains
      "podman --remote=false volume create \\\n\
      \      --label dev.deco.managed=true \\\n");
  assert (contains "      -- cache\n");
  assert ((get (Assemble_plan.make (loaded ""))).Assemble_plan.volumes = []);
  let plain = Assemble_plan.render (get (Assemble_plan.make (loaded ""))) in
  assert (
    not
      (List.exists
         (fun i -> String.sub plain i 12 = "named volume")
         (List.init (String.length plain - 11) Fun.id)));
  (* No volumes adds nothing after the protection mounts. *)
  Alcotest.(check int)
    "workspace and .deco only" 2
    (List.length (mounts (create (loaded ""))));
  (* A canonical source may contain a comma the configured one did not. *)
  assert (
    Assemble_plan.make
      (loaded ~volume_sources:[ Some "/home/a,b" ]
         "mounts.volumes=[{source='~/link',target='/l'}]")
    = Error "Bind mount sources cannot contain commas");
  assert (
    Assemble_plan.make (loaded "mounts.volumes=[{source='/s',target='/l'}]")
    = Error "Mount configuration and resolved paths disagree")

(* Resource limits are checked first, naming each controller, and passed to
   podman create after the security options; without limits nothing is
   added. *)
let resources () =
  let loaded text : Config_loader.t =
    let source =
      Result.get_ok
        (Config.Decode.from_string ("project.name='example'\n" ^ text))
    in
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
  let literals command =
    List.filter_map
      (function Command_plan.Literal s -> Some s | _ -> None)
      command
  in
  let contains text fragment =
    let rec loop i =
      i + String.length fragment <= String.length text
      && (String.sub text i (String.length fragment) = fragment || loop (i + 1))
    in
    loop 0
  in
  let plan =
    get
      (Assemble_plan.make
         (loaded
            "container.cap_drop=['ALL']\n\
             container.resources={cpus=2,memory='4g',memory_swap='-1',pids=1024}"))
  in
  Alcotest.(check (list (pair string string)))
    "resources"
    [ ("cpus", "2"); ("memory", "4g"); ("memory_swap", "-1"); ("pids", "1024") ]
    plan.Assemble_plan.resources;
  let create = literals plan.create in
  let rec after_cap_drop = function
    | "--cap-drop=ALL" :: rest -> rest
    | _ :: rest -> after_cap_drop rest
    | [] -> assert false
  in
  Alcotest.(check (list string))
    "resource flags after the security options"
    [ "--cpus=2"; "--memory=4g"; "--memory-swap=-1"; "--pids-limit=1024" ]
    (List.filteri (fun i _ -> i < 4) (after_cap_drop create));
  let preview = Assemble_plan.render plan in
  assert (
    contains preview
      "1. Check that Podman can apply each configured resource limit (cpus = \
       2, needing the cpu cgroup controller, memory = 4g, needing the memory \
       cgroup controller, memory_swap = -1, needing the memory cgroup \
       controller, pids = 1024, needing the pids cgroup controller); one it \
       cannot apply stops assemble.\n\n\
      \    podman --remote=false info --format json\n");
  assert (contains preview "      --cpus=2 \\\n");
  let plain = get (Assemble_plan.make (loaded "")) in
  assert (plain.Assemble_plan.resources = []);
  assert (not (contains (Assemble_plan.render plain) "resource limit"));
  assert (
    not
      (List.exists
         (fun arg -> String.starts_with ~prefix:"--pids-limit" arg)
         (literals plain.create)))

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "assemble_plan"
    [
      ( "plan",
        [
          case "default plan" default_plan;
          case "hooks" hooks;
          case "shell label" shell_label;
        ] );
      ( "container",
        [
          case "security options" security_options;
          case "environment" environment;
          case "namespaces" namespaces;
          case "secrets" secrets;
          case "resource limits" resources;
        ] );
      ("network", [ case "mode and DNS" network ]);
      ( "mounts",
        [
          case "protected paths" protected_paths;
          case "additional mounts" mounts;
        ] );
    ]
