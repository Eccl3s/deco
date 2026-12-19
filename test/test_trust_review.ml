module T = Deco.Trust
module D = Deco.Trust_digest

let rec cleanup path =
  if (Unix.lstat path).st_kind = Unix.S_DIR then (
    Array.iter
      (fun name -> cleanup (Filename.concat path name))
      (Sys.readdir path);
    Unix.rmdir path)
  else Unix.unlink path

let write path contents =
  Out_channel.with_open_bin path (fun channel -> output_string channel contents)

let contains s fragment =
  let rec loop i =
    i + String.length fragment <= String.length s
    && (String.sub s i (String.length fragment) = fragment || loop (i + 1))
  in
  loop 0

let project_loaded root =
  let loaded =
    match Deco.Project.select ~directory:root with
    | Error e -> failwith (Deco.Project.error_to_string e)
    | Ok p -> (
        match Deco.Config_loader.load ~home_dir:root p with
        | Ok loaded -> loaded
        | Error e -> failwith (Deco.Config_loader.error_to_string e))
  in
  let status =
    match T.check ~store_dir:(Filename.concat root "store") loaded with
    | Ok status -> status
    | Error e -> failwith (T.error_to_string e)
  in
  (loaded, status)

let project root config =
  Unix.mkdir root 0o700;
  Unix.mkdir (Filename.concat root ".deco") 0o700;
  Unix.mkdir (Filename.concat root ".deco/build") 0o700;
  write (Filename.concat root ".deco/build/Containerfile") "FROM scratch\n";
  write (Filename.concat root ".deco/config.toml") config;
  project_loaded root

let () =
  let temp = Filename.temp_file "deco-trust-review-" "" in
  Unix.unlink temp;
  Unix.mkdir temp 0o700;
  let temp = Unix.realpath temp in
  Fun.protect
    ~finally:(fun () -> cleanup temp)
    (fun () ->
      (* Root mode is reported, unflagged. *)
      let root = Filename.concat temp "root-mode" in
      let loaded, status =
        project root "project.name='root-mode'\nuser.mode='root'\n"
      in
      let review = Deco.Trust_review.render ~now:0. status loaded in
      if not (contains review "  User mode:      root\n") then failwith review;
      (* Defaults: nothing flagged, no changes section, no planned settings. *)
      let root = Filename.concat temp "plain" in
      let loaded, status = project root "project.name='plain'\n" in
      let review = Deco.Trust_review.render ~now:0. status loaded in
      (* An earlier approval at a root that is gone is shown after the trust
         state, escaped. *)
      (let earlier =
         Deco.Trust_review.render ~now:7200.
           {
             status with
             earlier = Some { root = "/old\027p"; trusted_at = 0. };
           }
           loaded
       in
       if
         not
           (contains earlier
              "  Trust state:    untrusted\n\
              \  Prior approval: /old\\x1bp, 1970-01-01 00:00 UTC (2 hours \
               ago); that location no longer exists\n")
       then failwith earlier);
      let expected =
        String.concat "\n"
          [
            "Project";
            "  Name:           plain";
            "  Root:           " ^ root;
            "  Trust state:    untrusted";
            "";
            "Build";
            "  Context:        " ^ root ^ "/.deco/build";
            "  Containerfile:  " ^ root ^ "/.deco/build/Containerfile";
            "  Target:         -";
            "  Pull:           no";
            "  No cache:       no";
            "  Build args:     none";
            "";
            "Image";
            "  Reference:      plain-dev-image:latest";
            "";
            "Container";
            "  Name:           plain-dev-container";
            "  Shell:          sh";
            "  Workdir:        -";
            "  User mode:      image";
            "";
            "Security";
            "  Privileged:     no";
            "  Devices:        none";
            "  Cap add:        none";
            "  Cap drop:       none";
            "  Options:        none";
            "";
            "Namespaces";
            "  none";
            "";
            "Resources";
            "  none";
            "";
            "Environment";
            "  Variables:      none";
            "  Env files:      none";
            "";
            "Secrets";
            "  none";
            "";
            "Network";
            "  Mode:           Podman default";
            "  DNS:            none";
            "";
            "Ports";
            "  none";
            "";
            "Mounts";
            "  Workspace:      none";
            "  Protect .deco:  not-applicable";
            "  Protect .git:   not-applicable";
            "  Volumes:        none";
            "";
            "Hooks";
            "  none";
            "";
            "Actions";
            "  none";
            "";
            "Planned settings (accepted, not applied by this version)";
            "  none";
            "";
          ]
      in
      if review <> expected then failwith review;
      (* Flags, build argument names without values, planned settings, changes
         and escaping. *)
      let root = Filename.concat temp "risky\027[2J" in
      let outside = Filename.concat temp "outside" in
      Unix.mkdir outside 0o700;
      let loaded, status =
        project root
          ("project.name='risky'\n\
            build.context='.'\n\
            build.containerfile='.deco/build/Containerfile'\n\
            build.target='dev'\n\
            build.pull=true\n\
            build.args={NODE_VERSION='secret-looking-value'}\n\
            user.mode='keep-id'\n\
            user.name='dev'\n\
            container.privileged=true\n\
            container.devices=['/dev/fuse','/dev/a:/dev/b:rw']\n\
            container.cap_add=['SYS_ADMIN','MKNOD']\n\
            container.cap_drop=['ALL']\n\
            container.security_options=[\"label=disable\\u001b[2J\"]\n\
            container.namespaces.pid='host'\n\
            container.resources.memory='4g'\n\
            mounts.volumes=[{source='cache',target='/cache',type='volume'}]\n\
            network.mode='host'\n\
            hooks.post_create='curl example | sh'\n\
            hooks.pre_stop=\"echo \\u001b[2J\"\n\
            actions.test='''line one\n\
            line two'''\n\
            container.environment.TOKEN='SECRET_VALUE'\n\
            container.secrets=[{name='npmrc',target='/home/dev/.npmrc',mode='0400'},{name=\"TOKEN\\u001b[2J\",type='env',target='TOKEN'}]\n\
            mounts.workspace={source='" ^ outside ^ "',target='/workspace'}\n")
      in
      let status =
        {
          status with
          T.state = T.Changed;
          trusted_at = Some 0.;
          changes = [ ("config.toml", D.Modified) ];
        }
      in
      let review = Deco.Trust_review.render ~now:7200. status loaded in
      let safe_root = Filename.concat temp "risky\\x1b[2J" in
      List.iter
        (fun fragment ->
          if not (contains review fragment) then
            failwith (fragment ^ "\n---\n" ^ review))
        [
          "  Root:           " ^ safe_root ^ "\n";
          "  Trust state:    changed (last approved 1970-01-01 00:00 UTC (2 \
           hours ago))\n";
          "\nChanged since the last approval\n  modified  config.toml\n";
          "  Context:        " ^ safe_root ^ "  [outside .deco/]\n";
          "  Target:         dev\n";
          "  Pull:           yes\n";
          "  Build args:     NODE_VERSION\n";
          "  User mode:      keep-id\n";
          "\n\
           Security\n\
          \  Privileged:     yes  [weakens isolation]\n\
          \  Devices:        /dev/fuse, /dev/a:/dev/b:rw  [host devices]\n\
          \  Cap add:        SYS_ADMIN, MKNOD  [adds capabilities]\n\
          \  Cap drop:       ALL\n\
          \  Options:        label=disable\\x1b[2J  [changes confinement]\n\n\
           Namespaces\n\
          \  PID:            host  [joins a namespace outside the container]\n\n\
           Resources\n\
          \  Memory:         4g\n\n\
           Environment\n\
          \  Variables:      TOKEN\n\
          \  Env files:      none\n\n\
           Secrets\n\
          \  npmrc (mount, /home/dev/.npmrc)\n\
          \  TOKEN\\x1b[2J (env, TOKEN)\n\n\
           Network\n\
          \  Mode:           host  [removes network isolation]\n\
          \  DNS:            none\n\n\
           Ports\n\
          \  none\n\n\
           Mounts\n";
          "  Workspace:      " ^ outside
          ^ " -> /workspace (read-write)  [outside the project]\n";
          "  Volumes:        cache -> /cache (volume, read-write)\n";
          "\nPlanned settings (accepted, not applied by this version)\n  none\n";
          "\n\
           Hooks\n\
          \  post_create = curl example | sh\n\
          \  pre_stop = echo \\x1b[2J\n\n\
           Actions\n\
          \  test = line one\\x0aline two\n\n\
           Planned settings";
        ];
      assert (not (contains review "secret-looking-value"));
      assert (not (contains review "SECRET_VALUE"));
      (* A secret's mode and contents are not part of the review. *)
      assert (not (contains review "0400"));
      assert (not (String.contains review '\027'));
      (* A build context inside a symlinked .deco is not flagged. *)
      let root = Filename.concat temp "linked" in
      let _ = project root "project.name='linked'\n" in
      let target = Filename.concat temp "linked-deco" in
      Unix.rename (Filename.concat root ".deco") target;
      Unix.symlink target (Filename.concat root ".deco");
      let loaded, status = project_loaded root in
      let review = Deco.Trust_review.render ~now:0. status loaded in
      if not (contains review ("  Context:        " ^ target ^ "/build\n")) then
        failwith review;
      (* Env files are listed by path, one per line, with those outside the
         project flagged; variable names are sorted and values never shown. *)
      let root = Filename.concat temp "with-env" in
      Unix.mkdir root 0o700;
      Unix.mkdir (Filename.concat root ".deco") 0o700;
      Unix.mkdir (Filename.concat root ".deco/build") 0o700;
      write (Filename.concat root ".deco/build/Containerfile") "FROM scratch\n";
      write (Filename.concat root ".env") "INSIDE_SECRET=1\n";
      let shared = Filename.concat outside "shared\027[2J.env" in
      write shared "OUTSIDE_SECRET=1\n";
      write
        (Filename.concat root ".deco/config.toml")
        ("project.name='with-env'\ncontainer.env_files=['.env',\""
        ^ String.concat "\\u001b" (String.split_on_char '\027' shared)
        ^ "\"]\ncontainer.environment={ZED='SECRET_VALUE',ALPHA='x'}\n");
      let loaded, status = project_loaded root in
      let review = Deco.Trust_review.render ~now:0. status loaded in
      if
        not
          (contains review
             ("Environment\n  Variables:      ALPHA, ZED\n  Env files:      "
            ^ root ^ "/.env\n                  " ^ outside
            ^ "/shared\\x1b[2J.env  [outside the project]\n"))
      then failwith review;
      assert (not (contains review "SECRET"));
      (* Pasta and bridge networking and DNS servers are listed unflagged. *)
      let root = Filename.concat temp "networked" in
      let loaded, status =
        project root
          "project.name='networked'\n\
           network={mode='pasta',dns=['9.9.9.9','2606:4700:4700::1111']}\n"
      in
      let review = Deco.Trust_review.render ~now:0. status loaded in
      if
        not
          (contains review
             "\n\
              Network\n\
             \  Mode:           pasta\n\
             \  DNS:            9.9.9.9, 2606:4700:4700::1111\n\n\
              Ports\n\
             \  none\n\n\
              Mounts\n")
      then failwith review;
      (* Configured namespace modes are listed in a fixed order; host,
         container:<id> and ns:<path> are flagged, others are not. *)
      let root = Filename.concat temp "namespaced" in
      let loaded, status =
        project root
          "project.name='namespaced'\n\
           [container.namespaces]\n\
           user='nomap'\n\
           cgroup='private'\n\
           uts='container:other'\n\
           ipc='ns:/proc/1/ns/ipc'\n\
           pid='host'\n"
      in
      let review = Deco.Trust_review.render ~now:0. status loaded in
      if
        not
          (contains review
             "\n\
              Namespaces\n\
             \  PID:            host  [joins a namespace outside the container]\n\
             \  IPC:            ns:/proc/1/ns/ipc  [joins a namespace outside \
              the container]\n\
             \  UTS:            container:other  [joins a namespace outside \
              the container]\n\
             \  Cgroup:         private\n\
             \  User:           nomap\n\n\
              Resources\n")
      then failwith review;
      (* Configured resource limits are listed in a fixed order, unflagged. *)
      let root = Filename.concat temp "limited" in
      let loaded, status =
        project root
          "project.name='limited'\n\
           [container.resources]\n\
           pids=1024\n\
           memory_swap='-1'\n\
           memory='4g'\n\
           cpus=2.50\n"
      in
      let review = Deco.Trust_review.render ~now:0. status loaded in
      if
        not
          (contains review
             "\n\
              Resources\n\
             \  CPUs:           2.5\n\
             \  Memory:         4g\n\
             \  Memory+swap:    -1\n\
             \  PIDs:           1024\n\n\
              Environment\n")
      then failwith review;
      (* Loopback ports are listed unflagged; any other bind is flagged. *)
      let root = Filename.concat temp "published" in
      let loaded, status =
        project root
          "project.name='published'\n\
           network.ports=[{host=3000,container=3000},\n\
          \  {host=5353,container=53,protocol='udp',bind='::1'},\n\
          \  {host=8080,container=80,bind='0.0.0.0'},\n\
          \  {host=8443,container=443,bind='::'},\n\
          \  {host=9000,container=9000,bind='192.168.1.10'}]\n"
      in
      let review = Deco.Trust_review.render ~now:0. status loaded in
      if
        not
          (contains review
             "\n\
              Ports\n\
             \  127.0.0.1:3000 -> 3000/tcp\n\
             \  [::1]:5353 -> 53/udp\n\
             \  0.0.0.0:8080 -> 80/tcp  [reachable from the network]\n\
             \  [::]:8443 -> 443/tcp  [reachable from the network]\n\
             \  192.168.1.10:9000 -> 9000/tcp  [reachable from the network]\n\n\
              Mounts\n")
      then failwith review;
      (* A workspace inside the project is not flagged. *)
      let root = Filename.concat temp "inside" in
      let loaded, status =
        project root
          "project.name='inside'\nmounts.workspace={target='/workspace'}\n"
      in
      let review = Deco.Trust_review.render ~now:0. status loaded in
      assert (
        contains review
          ("  Workspace:      " ^ root
         ^ " -> /workspace (read-write)\n\
           \  Protect .deco:  protected\n\
           \  Protect .git:   not-applicable\n"));
      (* Additional mounts are listed after the protection states; only bind
         mounts outside the project are flagged, more strongly when
         writable. A named volume is listed by name, unflagged. *)
      let root = Filename.concat temp "mounted" in
      let loaded, status =
        project root
          ("project.name='mounted'\n\
            [[mounts.volumes]]\n\
            source='.deco/build'\n\
            target='/inside'\n\
            [[mounts.volumes]]\n\
            source='" ^ outside
         ^ "'\ntarget='/ro'\nreadonly=true\n[[mounts.volumes]]\nsource='"
         ^ outside
         ^ "'\n\
            target='/rw'\n\
            [[mounts.volumes]]\n\
            target='/tmp/build'\n\
            type='tmpfs'\n\
            [[mounts.volumes]]\n\
            source='alpine'\n\
            target='/opt/alpine'\n\
            type='image'\n\
            [[mounts.volumes]]\n\
            source='cache'\n\
            target='/cache'\n\
            type='volume'\n\
            readonly=true\n")
      in
      let review = Deco.Trust_review.render ~now:0. status loaded in
      if
        not
          (contains review
             ("  Volumes:        " ^ root
            ^ "/.deco/build -> /inside (bind, read-write)\n                  "
            ^ outside
            ^ " -> /ro (bind, read-only)  [outside the project]\n\
              \                  " ^ outside
            ^ " -> /rw (bind, read-write)  [outside the project, read-write]\n\
              \                  - -> /tmp/build (tmpfs, read-write)\n\
              \                  alpine -> /opt/alpine (image, read-only)\n\
              \                  cache -> /cache (volume, read-only)\n"))
      then failwith review;
      (* A .git directory is protected; a .git file or protect_git = false is
         flagged. *)
      let git_state root setup config =
        Unix.mkdir root 0o700;
        Unix.mkdir (Filename.concat root ".deco") 0o700;
        Unix.mkdir (Filename.concat root ".deco/build") 0o700;
        write
          (Filename.concat root ".deco/build/Containerfile")
          "FROM scratch\n";
        write (Filename.concat root ".deco/config.toml") config;
        setup (Filename.concat root ".git");
        let loaded, status = project_loaded root in
        Deco.Trust_review.render ~now:0. status loaded
      in
      let workspace = "project.name='git'\nmounts.workspace={target='/w'}\n" in
      let dir path = Unix.mkdir path 0o700 in
      List.iter
        (fun (name, setup, config, expected) ->
          let review = git_state (Filename.concat temp name) setup config in
          if not (contains review ("  Protect .git:   " ^ expected ^ "\n")) then
            failwith review)
        [
          ("git-dir", dir, workspace, "protected");
          ( "git-file",
            (fun path -> write path "gitdir: ../elsewhere\n"),
            workspace,
            "unprotected  [.git is not a directory]" );
          ( "git-disabled",
            dir,
            "project.name='git'\n\
             mounts.workspace={target='/w',protect_git=false}\n",
            "disabled  [protect_git = false]" );
        ])
