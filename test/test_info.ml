open Deco

let contains s fragment =
  let rec loop i =
    i + String.length fragment <= String.length s
    && (String.sub s i (String.length fragment) = fragment || loop (i + 1))
  in
  loop 0

(* Fixture: a loaded project, Podman inspection output, and a fake Podman. *)
let load text =
  let source = Result.get_ok (Config.Decode.from_string text) in
  let effective = Result.get_ok (Config.Resolve.apply source) in
  ({
     ignored_paths = [];
     contents = "";
     project = { root = "/project"; config_path = "/project/.deco/config.toml" };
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
    : Config_loader.t)

let loaded = load "[project]\nname = 'example'\ndescription = 'Demo'\n"

let labels ?(extra = []) project =
  `Assoc
    ([
       ("dev.deco.managed", `String "true");
       ("dev.deco.project", `String project);
       ("dev.deco.project-root", `String "/project");
     ]
    @ List.map (fun (k, v) -> (k, `String v)) extra)

let container ?(project = "example") ?(init = true) ?(image = "iid")
    ?(workdir = "/") ?(created = `String "2026-11-12T09:30:45+01:00")
    ?(mounts = []) ?(extra_labels = []) state =
  Yojson.Basic.to_string
    (`List
       [
         `Assoc
           [
             ("Id", `String "cid");
             ("Image", `String image);
             ("Created", created);
             ("State", `Assoc [ ("Status", `String state) ]);
             ( "Config",
               `Assoc
                 [
                   ("Labels", labels ~extra:extra_labels project);
                   ("WorkingDir", `String workdir);
                 ] );
             ( "HostConfig",
               `Assoc [ ("UsernsMode", `String ""); ("Init", `Bool init) ] );
             ("Mounts", `List mounts);
           ];
       ])

let image ?(project = "example") ?(workdir = "/")
    ?(created = `String "2026-11-11T09:14:02.440792071Z") ?(extra_labels = [])
    () =
  Yojson.Basic.to_string
    (`List
       [
         `Assoc
           [
             ("Id", `String "iid");
             ("Created", created);
             ("Labels", labels ~extra:extra_labels project);
             ("Config", `Assoc [ ("WorkingDir", `String workdir) ]);
           ];
       ])

let ok ?(status = Unix.WEXITED 0) stdout =
  Ok { Process.status; stdout; stderr = "" }

let missing = ok ~status:(Unix.WEXITED 125) ""
let version_json = Podman_command.version_json
let image_inspect = Podman_command.inspect "image" "example-dev-image:latest"

let container_inspect =
  Podman_command.inspect "container" "example-dev-container"

(* A fake Podman: inspections answer [image_result], [container_result] and
   [volumes] (each other volume is missing); a failed inspection reports
   absence through [exists]. *)
let fake ?(version = ok {|{"Client":{"Version":"5.7.0"}}|})
    ?(image_result = ok (image ())) ?(info = ok "{}") ?(probe_version = ok "")
    ?(volumes = []) container_result =
  let calls = ref [] in
  let run argv =
    calls := argv :: !calls;
    let volume name = argv = Podman_command.inspect "volume" name in
    let volume_exists name = argv = Podman_command.exists "volume" name in
    if argv = version_json then version
    else if List.exists (fun (name, _) -> volume name) volumes then
      snd (List.find (fun (name, _) -> volume name) volumes)
    else if List.exists volume [ "cache"; "data"; "foreign" ] then missing
    else if List.exists volume_exists [ "cache"; "data"; "foreign" ] then
      ok ~status:(Unix.WEXITED 1) ""
    else if argv = image_inspect then image_result
    else if argv = container_inspect then container_result
    else if argv = Podman_command.exists "image" "example-dev-image:latest" then
      ok ~status:(Unix.WEXITED 1) ""
    else if argv = Podman_command.exists "container" "example-dev-container"
    then ok ~status:(Unix.WEXITED 1) ""
    else if argv = Podman_command.version then probe_version
    else if argv = Podman_command.info then info
    else failwith ("Unexpected command: " ^ String.concat " " argv)
  in
  (run, calls)

let no_probe () = Some true

let changed : Trust.status =
  {
    state = Trust.Changed;
    root = "/project";
    deco_dir = "/project/.deco";
    digest = { digest = "blake2b-256:abc"; entries = [] };
    trusted_at = Some 1794388442.;
    changes =
      [ ("config.toml", Trust_digest.Modified); ("notes", Trust_digest.Added) ];
    earlier = None;
    warnings = [];
  }

let collect ?(loaded = loaded) ?(probe = no_probe) ?(trust = Some changed) run =
  match Info.collect ~run ~probe ~trust loaded with
  | Ok (report, None) -> report
  | Ok (_, Some reason) -> failwith ("unexpectedly unavailable: " ^ reason)
  | Error _ -> failwith "unexpected error"

(* The report for the fixture with everything present, owned, compatible and
   running. *)
let default_report () =
  let run, _ = fake (ok (container "running")) in
  collect run

(* A project with four named volume mounts, two sharing a volume. *)
let with_volumes =
  load
    "[project]\n\
     name = 'example'\n\
     [[mounts.volumes]]\n\
     source = 'foreign'\n\
     target = '/foreign'\n\
     type = 'volume'\n\
     [[mounts.volumes]]\n\
     source = 'cache'\n\
     target = '/cache'\n\
     type = 'volume'\n\
     [[mounts.volumes]]\n\
     source = 'data'\n\
     target = '/data'\n\
     type = 'volume'\n\
     [[mounts.volumes]]\n\
     source = 'cache'\n\
     target = '/cache2'\n\
     type = 'volume'\n"

let with_volumes =
  {
    with_volumes with
    host_paths =
      {
        with_volumes.host_paths with
        volume_sources = [ None; None; None; None ];
      };
  }

(* Everything present, owned, compatible and running. *)
let complete_report () =
  let run, _ = fake (ok (container "running")) in
  let r = collect run in
  Alcotest.(check string) "r.project.name" "example" r.project.name;
  Alcotest.(check (option string))
    "r.project.description" (Some "Demo") r.project.description;
  Alcotest.(check string) "r.project.root" "/project" r.project.root;
  Alcotest.(check string)
    "r.project.config" "/project/.deco/config.toml" r.project.config;
  assert (r.podman = { available = true; version = Some "5.7.0" });
  Alcotest.(check (option string)) "r.image.id" (Some "iid") r.image.id;
  assert (r.image.exists = Some true);
  assert (r.image.owned = Some true);
  Alcotest.(check (option string))
    "image created" (Some "2026-11-11T09:14:02Z")
    (Option.map Timestamp.to_rfc3339 r.image.created);
  Alcotest.(check (option string)) "r.container.id" (Some "cid") r.container.id;
  assert (r.container.exists = Some true);
  Alcotest.(check (option string))
    "r.container.state" (Some "running") r.container.state;
  Alcotest.(check (option string))
    "r.container.podman_state" (Some "running") r.container.podman_state;
  Alcotest.(check (option string))
    "container created" (Some "2026-11-12T08:30:45Z")
    (Option.map Timestamp.to_rfc3339 r.container.created);
  assert (r.container.owned = Some true);
  assert (r.container.compatible = Some true);
  assert (r.container.incompatibilities = []);
  assert (r.runtime = { user_mode = "image"; workdir = Some "/"; shell = "sh" });
  assert (r.mounts = [] && r.ports = []);
  assert (r.network = { mode = None; dns = [] });
  assert (r.hooks = [] && r.actions = [])

(* Trust reports the state, digest, approval time and changes. *)
let trust () =
  let r = default_report () in
  assert (
    r.trust
    = Some
        {
          state = "changed";
          digest = "blake2b-256:abc";
          trusted_at = Some 1794388442.;
          changed = [ ("config.toml", "modified"); ("notes", "added") ];
          earlier = None;
        })

(* Configured hooks are listed by name in execution order. *)
let hooks () =
  let hooked =
    load
      "[project]\n\
       name = 'example'\n\
       [hooks]\n\
       pre_stop = 'b'\n\
       post_create = 'a'\n\
       pre_enter = 'c'\n"
  in
  let run, _ = fake (ok (container "running")) in
  Alcotest.(check (list string))
    "hooks in execution order"
    [ "post_create"; "pre_enter"; "pre_stop" ]
    (collect ~loaded:hooked run).hooks

(* Configured actions are listed by name, sorted. *)
let actions () =
  let with_actions =
    load "[project]\nname = 'example'\n[actions]\ntest = 't'\nbuild = 'b'\n"
  in
  let run, _ = fake (ok (container "running")) in
  Alcotest.(check (list string))
    "actions sorted" [ "build"; "test" ]
    (collect ~loaded:with_actions run).actions

(* Security options are reported as configured, in order. *)
let security_options () =
  let r = default_report () in
  assert (
    r.security
    = {
        privileged = false;
        devices = [];
        cap_add = [];
        cap_drop = [];
        security_options = [];
      });
  let secured =
    load
      "[project]\n\
       name = 'example'\n\
       [container]\n\
       privileged = true\n\
       devices = ['/dev/fuse', '/dev/a:/dev/b:rw']\n\
       cap_add = ['SYS_ADMIN', 'MKNOD']\n\
       cap_drop = ['ALL']\n\
       security_options = ['label=disable']\n"
  in
  let run, _ = fake (ok (container "running")) in
  assert (
    (collect ~loaded:secured run).security
    = {
        privileged = true;
        devices = [ "/dev/fuse"; "/dev/a:/dev/b:rw" ];
        cap_add = [ "SYS_ADMIN"; "MKNOD" ];
        cap_drop = [ "ALL" ];
        security_options = [ "label=disable" ];
      })

(* The environment lists sorted names and resolved env files, never values. *)
let environment () =
  let r = default_report () in
  assert (r.environment = { variables = []; env_files = [] });
  let with_environment =
    let loaded =
      load
        "[project]\n\
         name = 'example'\n\
         [container]\n\
         env_files = ['b.env', 'a.env']\n\
         [container.environment]\n\
         ZED = 'SECRET_VALUE'\n\
         ALPHA = 'OTHER_SECRET'\n"
    in
    {
      loaded with
      host_paths =
        {
          loaded.host_paths with
          env_files = [ "/project/b.env"; "/project/a.env" ];
        };
    }
  in
  let run, _ = fake (ok (container "running")) in
  let reported = collect ~loaded:with_environment run in
  assert (
    reported.environment
    = {
        variables = [ "ALPHA"; "ZED" ];
        env_files = [ "/project/b.env"; "/project/a.env" ];
      });
  List.iter
    (fun rendered -> assert (not (contains rendered "SECRET")))
    [
      Info.render_json reported; Info.render_human ~now:0. ~ignored:[] reported;
    ]

(* The network comes from the configuration; DNS keeps configured order. *)
let network () =
  let networked =
    let run, _ = fake (ok (container "running")) in
    collect
      ~loaded:
        (load
           "[project]\n\
            name = 'example'\n\
            [network]\n\
            mode = 'pasta'\n\
            dns = ['9.9.9.9', '2606:4700:4700::1111']\n")
      run
  in
  assert (
    networked.network
    = { mode = Some "pasta"; dns = [ "9.9.9.9"; "2606:4700:4700::1111" ] });
  let json = Info.render_json networked in
  assert (
    contains json
      {|"network": {
    "mode": "pasta",
    "dns": [ "9.9.9.9", "2606:4700:4700::1111" ]
  },
  "dns": [ "9.9.9.9", "2606:4700:4700::1111" ],|});
  let human = Info.render_human ~now:0. ~ignored:[] networked in
  assert (contains human "\nNetwork\n  Mode:        pasta\n");
  assert (contains human "  DNS:         9.9.9.9, 2606:4700:4700::1111\n")

(* Namespaces come from the configuration as written, null when unset. *)
let namespaces () =
  let run, _ = fake (ok (container "running")) in
  let namespaced =
    collect
      ~loaded:
        (load
           "[project]\n\
            name = 'example'\n\
            [container.namespaces]\n\
            pid = 'host'\n\
            user = 'nomap'\n")
      run
  in
  assert (
    namespaced.namespaces
    = {
        pid = Some "host";
        ipc = None;
        uts = None;
        cgroup = None;
        user = Some "nomap";
      });
  let ns_json = Info.render_json namespaced in
  if
    not
      (contains ns_json
         {|"namespaces": {
    "pid": "host",
    "ipc": null,
    "uts": null,
    "cgroup": null,
    "user": "nomap"
  },|})
  then failwith ns_json;
  let ns_human = Info.render_human ~now:0. ~ignored:[] namespaced in
  assert (contains ns_human "\nNamespaces\n  PID:         host\n");
  assert (contains ns_human "  User:        nomap\n\nEnvironment\n")

(* Secrets report name, type and target only, in configured order. *)
let secrets () =
  let run, _ = fake (ok (container "running")) in
  let with_secrets =
    collect
      ~loaded:
        (load
           "[project]\n\
            name = 'example'\n\
            [[container.secrets]]\n\
            name = 'npmrc'\n\
            target = '/home/dev/.npmrc'\n\
            uid = 1000\n\
            mode = '0400'\n\
            [[container.secrets]]\n\
            name = 'TOKEN'\n\
            type = 'env'\n")
      run
  in
  assert (
    with_secrets.secrets
    = [
        { name = "npmrc"; kind = "mount"; target = Some "/home/dev/.npmrc" };
        { name = "TOKEN"; kind = "env"; target = None };
      ]);
  let secrets_json = Info.render_json with_secrets in
  if
    not
      (contains secrets_json
         {|"secrets": [
    { "name": "npmrc", "type": "mount", "target": "/home/dev/.npmrc" },
    { "name": "TOKEN", "type": "env", "target": null }
  ],|})
  then failwith secrets_json;
  assert (not (contains secrets_json "0400"));
  let secrets_human = Info.render_human ~now:0. ~ignored:[] with_secrets in
  assert (
    contains secrets_human
      "\nSecrets\n  npmrc (mount, /home/dev/.npmrc)\n  TOKEN (env)\n\n")

(* Resource limits come from the configuration: cpus as a number, an integer
   when whole, sizes as written, and null when unset. *)
let resources () =
  let run, _ = fake (ok (container "running")) in
  let limited =
    collect
      ~loaded:
        (load
           "[project]\n\
            name = 'example'\n\
            [container.resources]\n\
            cpus = 2.5\n\
            memory = '4g'\n\
            pids = 1024\n")
      run
  in
  assert (
    limited.resources
    = {
        cpus = Some 2.5;
        memory = Some "4g";
        memory_swap = None;
        pids = Some 1024;
      });
  let limited_json = Info.render_json limited in
  assert (
    contains limited_json
      {|  "resources": {
    "cpus": 2.5,
    "memory": "4g",
    "memory_swap": null,
    "pids": 1024
  },
  "protection"|});
  let run, _ = fake (ok (container "running")) in
  let whole =
    collect
      ~loaded:
        (load "project.name = 'example'\ncontainer.resources.cpus = 2.0\n")
      run
  in
  assert (contains (Info.render_json whole) {|"cpus": 2,|});
  assert (
    contains
      (Info.render_human ~now:0. ~ignored:[] limited)
      "\n\
       Resources\n\
      \  CPUs:        2.5\n\
      \  Memory:      4g\n\
      \  Memory+swap: -\n\
      \  PIDs:        1024\n\n\
       Mounts\n")

(* Applied mounts follow the workspace mounts in configured order: a bind
   reports its canonical source, an image its reference, a named volume its
   name, the others "-". *)
let mounts () =
  let run, _ = fake (ok (container "running")) in
  let with_mounts =
    let loaded =
      load
        "[project]\n\
         name = 'example'\n\
         [[mounts.volumes]]\n\
         source = '~/.ssh'\n\
         target = '/home/dev/.ssh'\n\
         readonly = true\n\
         relabel = 'private'\n\
         [[mounts.volumes]]\n\
         source = 'cache'\n\
         target = '/cache'\n\
         type = 'volume'\n\
         [[mounts.volumes]]\n\
         source = 'alpine'\n\
         target = '/opt/alpine'\n\
         type = 'image'\n\
         [[mounts.volumes]]\n\
         target = '/tmp/build'\n\
         type = 'tmpfs'\n"
    in
    {
      loaded with
      host_paths =
        {
          loaded.host_paths with
          volume_sources = [ Some "/home/user/.ssh"; None; None; None ];
        };
    }
  in
  let reported = collect ~loaded:with_mounts run in
  assert (
    reported.mounts
    = [
        {
          source = "/home/user/.ssh";
          target = "/home/dev/.ssh";
          kind = "bind";
          readonly = true;
          relabel = "private";
          protected = false;
        };
        {
          source = "cache";
          target = "/cache";
          kind = "volume";
          readonly = false;
          relabel = "none";
          protected = false;
        };
        {
          source = "alpine";
          target = "/opt/alpine";
          kind = "image";
          readonly = true;
          relabel = "none";
          protected = false;
        };
        {
          source = "-";
          target = "/tmp/build";
          kind = "tmpfs";
          readonly = false;
          relabel = "none";
          protected = false;
        };
      ]);
  let mounts_human = Info.render_human ~now:0. ~ignored:[] reported in
  assert (
    contains mounts_human
      "  /home/user/.ssh -> /home/dev/.ssh (bind, read-only, relabel private)\n\
      \  cache -> /cache (volume, read-write, relabel none)\n\
      \  alpine -> /opt/alpine (image, read-only, relabel none)\n\
      \  - -> /tmp/build (tmpfs, read-write, relabel none)\n");
  let mounts_json = Info.render_json reported in
  assert (contains mounts_json {|"source": "-",|});
  assert (contains mounts_json {|"source": "cache",|})

(* Each distinct named volume is inspected, sorted by name: absent, owned
   or foreign. A volume another project created is owned: volumes belong to
   no project. *)
let named_volumes () =
  let volume_json project =
    Yojson.Basic.to_string
      (`List [ `Assoc [ ("Name", `String "v"); ("Labels", labels project) ] ])
  in
  let run, _ =
    fake
      ~volumes:
        [
          ("cache", ok (volume_json "other"));
          ( "foreign",
            ok
              (Yojson.Basic.to_string
                 (`List
                    [ `Assoc [ ("Name", `String "v"); ("Labels", `Assoc []) ] ]))
          );
        ]
      (ok (container "running"))
  in
  let batches = ref [] in
  let read_many commands =
    batches := commands :: !batches;
    List.map run commands
  in
  let reported =
    match
      Info.collect ~run ~read_many ~probe:no_probe ~trust:None with_volumes
    with
    | Ok (report, None) -> report
    | _ -> assert false
  in
  assert (
    !batches
    = [
        [
          version_json;
          image_inspect;
          container_inspect;
          Podman_command.inspect "volume" "cache";
          Podman_command.inspect "volume" "data";
          Podman_command.inspect "volume" "foreign";
        ];
      ]);
  assert (
    reported.volumes
    = [
        { name = "cache"; exists = Some true; owned = Some true };
        { name = "data"; exists = Some false; owned = None };
        { name = "foreign"; exists = Some true; owned = Some false };
      ]);
  let volumes_json = Info.render_json reported in
  assert (
    contains volumes_json
      {|  "volumes": [
    { "name": "cache", "exists": true, "owned": true },
    { "name": "data", "exists": false, "owned": null },
    { "name": "foreign", "exists": true, "owned": false }
  ],
  "network": |});
  let volumes_human = Info.render_human ~now:0. ~ignored:[] reported in
  assert (
    contains volumes_human
      "\n\
       Volumes\n\
      \  cache (exists, owned)\n\
      \  data (missing)\n\
      \  foreign (exists, not owned)\n\n\
       Network\n")

(* Resources left by a moved copy of the project report their old root and
   whether it is gone, checked with root_gone; owned ones report none. *)
let moved_copy () =
  let moved json =
    let target = {|"dev.deco.project-root":"/project"|} in
    let i =
      let rec find i =
        if String.sub json i (String.length target) = target then i
        else find (i + 1)
      in
      find 0
    in
    String.sub json 0 i ^ {|"dev.deco.project-root":"/old"|}
    ^ String.sub json
        (i + String.length target)
        (String.length json - i - String.length target)
  in
  let run, _ =
    fake
      ~image_result:(ok (moved (image ())))
      (ok (moved (container "running")))
  in
  (match
     Info.collect ~run ~probe:no_probe
       ~root_gone:(fun root ->
         Alcotest.(check string) "root" "/old" root;
         true)
       ~trust:None loaded
   with
  | Ok (r, None) ->
      assert (r.image.owned = Some false && r.container.owned = Some false);
      assert (r.image.moved_from = Some { root = "/old"; gone = true });
      assert (r.container.moved_from = Some { root = "/old"; gone = true });
      assert (r.container.compatible = None)
  | _ -> assert false);
  let run, _ = fake (ok (container "running")) in
  match
    Info.collect ~run ~probe:no_probe
      ~root_gone:(fun _ -> failwith "owned resources are not checked")
      ~trust:None loaded
  with
  | Ok (r, None) ->
      assert (r.image.moved_from = None && r.container.moved_from = None)
  | _ -> assert false

(* Published ports keep configured order with defaults applied; JSON
   reports the bind address without brackets. *)
let ports () =
  let run, _ = fake (ok (container "running")) in
  let published =
    collect
      ~loaded:
        (load
           "[project]\n\
            name = 'example'\n\
            [[network.ports]]\n\
            host = 3000\n\
            container = 80\n\
            [[network.ports]]\n\
            host = 5353\n\
            container = 53\n\
            protocol = 'udp'\n\
            bind = '::1'\n")
      run
  in
  assert (
    published.ports
    = [
        { host = 3000; container = 80; protocol = "tcp"; bind = "127.0.0.1" };
        { host = 5353; container = 53; protocol = "udp"; bind = "::1" };
      ]);
  let ports_json = Info.render_json published in
  if
    not
      (contains ports_json
         {|"ports": [
    { "host": 3000, "container": 80, "protocol": "tcp", "bind": "127.0.0.1" },
    { "host": 5353, "container": 53, "protocol": "udp", "bind": "::1" }
  ],|})
  then failwith ports_json;
  let ports_human = Info.render_human ~now:0. ~ignored:[] published in
  assert (
    contains ports_human
      "\nPorts\n  127.0.0.1:3000 -> 80/tcp\n  [::1]:5353 -> 53/udp\n")

(* Exact JSON for the complete report. *)
let exact_json () =
  let r = default_report () in
  let expected =
    {|{
  "project": {
    "name": "example",
    "description": "Demo",
    "root": "/project",
    "config": "/project/.deco/config.toml"
  },
  "trust": {
    "state": "changed",
    "digest": "blake2b-256:abc",
    "trusted_at": "2026-11-11T09:14:02Z",
    "changed": [
      { "path": "config.toml", "change": "modified" },
      { "path": "notes", "change": "added" }
    ],
    "earlier_approval": null
  },
  "podman": { "available": true, "version": "5.7.0" },
  "image": {
    "name": "example-dev-image",
    "tag": "latest",
    "id": "iid",
    "exists": true,
    "created": "2026-11-11T09:14:02Z",
    "built_at": null,
    "stale": null,
    "owned": true,
    "moved_from": null
  },
  "container": {
    "name": "example-dev-container",
    "id": "cid",
    "exists": true,
    "state": "running",
    "podman_state": "running",
    "created": "2026-11-12T08:30:45Z",
    "owned": true,
    "moved_from": null,
    "compatible": true,
    "incompatibilities": []
  },
  "runtime": { "user_mode": "image", "workdir": "/", "shell": "sh" },
  "security": {
    "privileged": false,
    "devices": [],
    "cap_add": [],
    "cap_drop": [],
    "security_options": []
  },
  "namespaces": {
    "pid": null,
    "ipc": null,
    "uts": null,
    "cgroup": null,
    "user": null
  },
  "environment": { "variables": [], "env_files": [] },
  "secrets": [],
  "resources": {
    "cpus": null,
    "memory": null,
    "memory_swap": null,
    "pids": null
  },
  "protection": { "deco": "not-applicable", "git": "not-applicable" },
  "mounts": [],
  "volumes": [],
  "network": { "mode": null, "dns": [] },
  "dns": [],
  "ports": [],
  "hooks": [],
  "actions": []
}
|}
  in
  let json = Info.render_json r in
  Alcotest.(check string) "JSON" expected json

(* Untrusted: no approval time and no changes. *)
let untrusted () =
  let run, _ = fake (ok (container "running")) in
  let untrusted =
    collect
      ~trust:
        (Some
           {
             changed with
             state = Trust.Untrusted;
             trusted_at = None;
             changes = [];
           })
      run
  in
  let json = Info.render_json untrusted in
  assert (
    contains json
      {|"trust": {
    "state": "untrusted",
    "digest": "blake2b-256:abc",
    "trusted_at": null,
    "changed": [],
    "earlier_approval": null
  },|})

(* Reads are batched when read_many is supplied. *)
let batched_reads () =
  let run, _ = fake (ok (container "running")) in
  let batches = ref [] in
  let read_many commands =
    batches := commands :: !batches;
    List.map run commands
  in
  (match Info.collect ~run ~read_many ~probe:no_probe ~trust:None loaded with
  | Ok (_, None) -> ()
  | _ -> assert false);
  assert (!batches = [ [ version_json; image_inspect; container_inspect ] ])

(* Missing resources are reported, not fatal. *)
let missing_resources () =
  let run, _ = fake ~image_result:missing (ok (container "exited")) in
  let r = collect run in
  assert (r.image.exists = Some false && r.image.id = None);
  assert (r.image.created = None && r.image.owned = None);
  assert (r.container.exists = Some true && r.container.owned = Some true);
  assert (r.container.compatible = None && r.container.incompatibilities = []);
  assert (r.runtime.workdir = None);
  let run, _ = fake missing in
  let r = collect run in
  assert (r.image.exists = Some true && r.container.exists = Some false);
  assert (r.container.id = None && r.container.state = None);
  assert (r.container.podman_state = None && r.container.created = None);
  assert (r.container.owned = None && r.container.compatible = None);
  let run, _ = fake ~image_result:missing missing in
  let r = collect run in
  assert (r.image.exists = Some false && r.container.exists = Some false)

(* Foreign labels: not owned, so compatibility is not evaluated. *)
let foreign_labels () =
  let run, _ = fake (ok (container ~project:"other" ~init:false "running")) in
  let r = collect run in
  assert (r.container.owned = Some false && r.image.owned = Some true);
  assert (r.container.compatible = None && r.container.incompatibilities = []);
  let run, _ =
    fake
      ~image_result:(ok (image ~project:"other" ()))
      (ok (container "running"))
  in
  let r = collect run in
  assert (r.image.owned = Some false && r.container.owned = Some true);
  assert (r.container.compatible = None)

(* Every mismatch is listed. *)
let every_mismatch () =
  let run, _ =
    fake (ok (container ~init:false ~image:"other" ~workdir:"/tmp" "exited"))
  in
  let r = collect run in
  assert (r.container.compatible = Some false);
  Alcotest.(check (list string))
    "r.container.incompatibilities"
    [
      "Container image differs";
      "Container init is disabled";
      "Working directory differs";
    ]
    r.container.incompatibilities

(* A create-settings digest that differs is reported. *)
let create_digest () =
  let run, _ =
    fake
      (ok
         (container
            ~extra_labels:[ (Create_settings.label, "blake2b-256:other") ]
            "running"))
  in
  let r = collect run in
  assert (r.container.compatible = Some false);
  Alcotest.(check (list string))
    "r.container.incompatibilities"
    [ "Container settings differ from the configuration; run deco refresh" ]
    r.container.incompatibilities

(* State mapping. *)
let state_mapping () =
  List.iter
    (fun (podman, simple) ->
      assert (Info.state_of_podman podman = simple);
      let run, _ = fake (ok (container podman)) in
      let r = collect run in
      assert (r.container.state = Some simple);
      assert (r.container.podman_state = Some podman))
    [
      ("running", "running");
      ("created", "stopped");
      ("configured", "stopped");
      ("exited", "stopped");
      ("stopped", "stopped");
      ("paused", "paused");
      ("removing", "unknown");
      ("dead", "unknown");
    ]

(* Missing or unparseable creation times are null. *)
let creation_times () =
  List.iter
    (fun created ->
      let run, _ =
        fake
          ~image_result:(ok (image ~created ()))
          (ok (container ~created "running"))
      in
      let r = collect run in
      assert (r.image.created = None && r.container.created = None))
    [ `Null; `String "yesterday" ]

(* The age comes from the build time label, not Podman's creation time, and
   staleness from image.max_age. *)
let image_age () =
  let built = "2026-11-12T00:00:00Z" in
  let at = Option.get (Timestamp.parse built) in
  let check name ?(built = built) ?(max_age = "30d") ~days expected =
    let run, _ =
      fake
        ~image_result:
          (ok (image ~extra_labels:[ ("dev.deco.built-at", built) ] ()))
        missing
    in
    let loaded =
      load
        ("[project]\nname = 'example'\n[image]\nmax_age = '" ^ max_age ^ "'\n")
    in
    let now () = at +. (days *. 86400.) in
    match Info.collect ~now ~run ~probe:no_probe ~trust:None loaded with
    | Ok (report, None) ->
        let image =
          Yojson.Basic.(
            from_string (Info.render_json report) |> Util.member "image")
        in
        let field name = Yojson.Basic.Util.member name image in
        Alcotest.(check (pair string string))
          name expected
          ( Yojson.Basic.to_string (field "built_at"),
            Yojson.Basic.to_string (field "stale") )
    | _ -> Alcotest.fail "Expected a report"
  in
  let known = "\"" ^ built ^ "\"" in
  check "at the limit" ~days:30. (known, "false");
  check "past the limit" ~days:30.1 (known, "true");
  check "off" ~max_age:"off" ~days:1000. (known, "false");
  check "malformed" ~built:"yesterday" ~days:1000. ("null", "null");
  check "in the future" ~days:(-1.) ("null", "null")

(* Configured workdir wins over the image's; an empty image workdir is
   unknown. *)
let workdir () =
  let run, _ = fake ~image_result:missing missing in
  let r =
    collect
      ~loaded:
        (load "[project]\nname = 'example'\n[container]\nworkdir = '/srv'\n")
      run
  in
  Alcotest.(check (option string))
    "r.runtime.workdir" (Some "/srv") r.runtime.workdir;
  assert (r.project.description = None);
  let run, _ =
    fake
      ~image_result:(ok (image ~workdir:"" ()))
      (ok (container ~workdir:"" "running"))
  in
  assert ((collect run).runtime.workdir = None)

(* Keep-id user mode. *)
let keep_id () =
  let keep =
    {
      loaded with
      identity =
        User_identity.Keep_id
          {
            name = "dev";
            host = { uid = 1000; gid = 1000 };
            container = { uid = 1000; gid = 1000 };
          };
    }
  in
  let run, _ = fake ~image_result:missing missing in
  Alcotest.(check string)
    "keep-id user mode" "keep-id" (collect ~loaded:keep run).runtime.user_mode;
  let run, _ = fake ~image_result:missing missing in
  Alcotest.(check string)
    "root user mode" "root"
    (collect ~loaded:{ loaded with identity = User_identity.Root } run).runtime
      .user_mode

(* The workspace mount with each relabel policy. *)
let workspace_relabel () =
  List.iter
    (fun (toml, relabel) ->
      let base =
        load
          ("[project]\nname = 'example'\n[mounts.workspace]\nsource = '.'\n"
         ^ "target = '/workspace'\nrelabel = '" ^ toml ^ "'\n")
      in
      let with_source =
        {
          base with
          host_paths =
            { base.host_paths with workspace_source = Some "/project" };
        }
      in
      let run, _ = fake ~image_result:missing missing in
      let r = collect ~loaded:with_source run in
      assert (
        r.mounts
        = [
            {
              source = "/project";
              target = "/workspace";
              kind = "bind";
              readonly = false;
              relabel;
              protected = false;
            };
          ]);
      let json = Info.render_json r in
      assert (contains json {|"type": "bind"|});
      assert (contains json {|"readonly": false|});
      assert (contains json ({|"relabel": "|} ^ relabel ^ {|"|})))
    [ ("shared", "shared"); ("private", "private"); ("none", "none") ]

(* Protection mounts follow the workspace mount, and the protection states
   are reported as Host_paths determined them. *)
let protection () =
  let protected =
    let base =
      load
        "[project]\n\
         name = 'example'\n\
         [mounts.workspace]\n\
         target = '/workspace'\n"
    in
    {
      base with
      host_paths =
        {
          base.host_paths with
          workspace_source = Some "/project";
          protected =
            [
              { source = "/project/.deco"; target = "/workspace/.deco" };
              { source = "/project/.git"; target = "/workspace/.git" };
            ];
          deco_protection = Protected;
          git_protection = Protected;
          volume_sources = [];
        };
    }
  in
  let run, _ = fake (ok (container "running")) in
  let r = collect ~loaded:protected run in
  assert (r.protection = { deco = "protected"; git = "protected" });
  assert (
    List.map
      (fun (m : Info.mount) -> (m.target, m.readonly, m.protected))
      r.mounts
    = [
        ("/workspace", false, false);
        ("/workspace/.deco", true, true);
        ("/workspace/.git", true, true);
      ]);
  let json = Info.render_json r in
  assert (
    contains json
      {|  "protection": { "deco": "protected", "git": "protected" },
  "mounts": [|});
  assert (
    contains json
      {|      "source": "/project/.git",
      "target": "/workspace/.git",
      "type": "bind",
      "readonly": true,
      "relabel": "none",
      "protected": true|});
  List.iter
    (fun (state, expected) ->
      let loaded =
        {
          protected with
          host_paths = { protected.host_paths with git_protection = state };
        }
      in
      let run, _ = fake (ok (container "running")) in
      assert ((collect ~loaded run).protection.git = expected))
    [
      (Host_paths.Unprotected, "unprotected");
      (Disabled, "disabled");
      (Not_applicable, "not-applicable");
    ]

(* SELinux is detected only when it decides a relabel mismatch. *)
let selinux () =
  let mounted =
    let base =
      load
        "[project]\n\
         name = 'example'\n\
         [mounts.workspace]\n\
         source = '.'\n\
         target = '/workspace'\n\
         relabel = 'private'\n"
    in
    {
      base with
      host_paths = { base.host_paths with workspace_source = Some "/project" };
    }
  in
  let bind =
    `Assoc
      [
        ("Type", `String "bind");
        ("Source", `String "/project");
        ("Destination", `String "/workspace");
        ("Options", `List [ `String "rbind" ]);
      ]
  in
  List.iter
    (fun (enabled, compatible) ->
      let probed = ref 0 in
      let probe () =
        incr probed;
        Some enabled
      in
      let run, _ =
        fake (ok (container ~workdir:"/workspace" ~mounts:[ bind ] "running"))
      in
      let r = collect ~loaded:mounted ~probe run in
      Alcotest.(check int) "one SELinux probe" 1 !probed;
      assert (r.container.compatible = Some compatible))
    [ (true, false); (false, true) ];
  let probed = ref false in
  let run, _ = fake (ok (container "running")) in
  ignore
    (collect
       ~probe:(fun () ->
         probed := true;
         None)
       run);
  assert (not !probed)

(* Podman unavailable: a full report with unknown Podman fields. *)
let podman_unavailable () =
  List.iter
    (fun version ->
      let run, calls = fake ~version (ok (container "running")) in
      match Info.collect ~run ~probe:no_probe ~trust:None loaded with
      | Ok (r, Some reason) ->
          assert (reason <> "");
          assert (!calls = [ version_json ]);
          assert (r.podman = { available = false; version = None });
          Alcotest.(check string) "r.project.name" "example" r.project.name;
          Alcotest.(check string)
            "r.image.name" "example-dev-image" r.image.name;
          assert (r.image.id = None && r.image.exists = None);
          assert (r.image.owned = None && r.image.created = None);
          assert (r.container.exists = None && r.container.state = None);
          assert (r.container.compatible = None);
          assert (r.runtime.workdir = None);
          let json = Info.render_json r in
          assert (contains json {|"trust": null,|});
          assert (contains json {|"available": false, "version": null|});
          assert (contains json {|"exists": null|})
      | _ -> assert false)
    [
      Error { Process.operation = "launch"; message = "not found" };
      ok ~status:(Unix.WEXITED 125) "";
    ]

(* Without Podman, configured volumes are listed with unknown state. *)
let volumes_without_podman () =
  let run, _ =
    fake ~version:(ok ~status:(Unix.WEXITED 125) "") (ok (container "running"))
  in
  match Info.collect ~run ~probe:no_probe ~trust:None with_volumes with
  | Ok (r, Some _) ->
      assert (
        r.volumes
        = List.map
            (fun name -> { Info.name; exists = None; owned = None })
            [ "cache"; "data"; "foreign" ]);
      assert (
        contains (Info.render_json r)
          {|{ "name": "cache", "exists": null, "owned": null }|})
  | _ -> assert false

(* A failed query that leaves Podman usable is an error. *)
let failed_query () =
  let failing =
    Ok { Process.status = Unix.WSIGNALED 9; stdout = ""; stderr = "" }
  in
  let run, _ = fake failing in
  (match Info.collect ~run ~probe:no_probe ~trust:None loaded with
  | Error (Podman.Runtime _) -> ()
  | _ -> assert false);
  (* ... unless Podman has become unavailable in the meantime. *)
  let run, _ = fake ~probe_version:(ok ~status:(Unix.WEXITED 125) "") failing in
  match Info.collect ~run ~probe:no_probe ~trust:None loaded with
  | Ok (r, Some _) -> assert (not r.podman.available)
  | _ -> assert false

(* Malformed responses are errors. *)
let malformed_responses () =
  let run, _ = fake (ok "not json") in
  (match Info.collect ~run ~probe:no_probe ~trust:None loaded with
  | Error (Podman.Invalid_response _) -> ()
  | _ -> assert false);
  let run, _ = fake ~version:(ok "{}") (ok (container "running")) in
  match Info.collect ~run ~probe:no_probe ~trust:None loaded with
  | Error (Podman.Invalid_response _) -> ()
  | _ -> assert false

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "info"
    [
      ( "report",
        [
          case "complete report" complete_report;
          case "trust" trust;
          case "exact JSON" exact_json;
          case "untrusted" untrusted;
          case "batched reads" batched_reads;
          case "missing resources" missing_resources;
          case "state mapping" state_mapping;
          case "creation times" creation_times;
          case "image age" image_age;
        ] );
      ( "configuration",
        [
          case "hooks" hooks;
          case "actions" actions;
          case "security options" security_options;
          case "environment" environment;
          case "namespaces" namespaces;
          case "secrets" secrets;
          case "resource limits" resources;
          case "workdir" workdir;
          case "keep-id" keep_id;
        ] );
      ("network", [ case "mode and DNS" network; case "ports" ports ]);
      ( "mounts",
        [
          case "applied mounts" mounts;
          case "named volumes" named_volumes;
          case "workspace relabel" workspace_relabel;
          case "protection" protection;
          case "SELinux" selinux;
        ] );
      ( "compatibility",
        [
          case "foreign labels" foreign_labels;
          case "every mismatch" every_mismatch;
          case "create-settings digest" create_digest;
          case "moved copy" moved_copy;
        ] );
      ( "podman",
        [
          case "unavailable" podman_unavailable;
          case "volumes without Podman" volumes_without_podman;
          case "failed query" failed_query;
          case "malformed responses" malformed_responses;
        ] );
    ]
