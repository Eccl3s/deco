open Deco

(* Fixture: a full report with every section set, some values carrying
   terminal escapes, and a check that compares rendered output. *)
let created = 1794388442.
(* 2026-11-11T09:14:02Z *)

let now = created +. (9. *. 86400.)

let full : Info.report =
  {
    project =
      {
        name = "example";
        description = Some "Demo";
        root = "/project";
        config = "/project/.deco/config.toml";
      };
    trust =
      Some
        {
          state = "changed";
          digest = "blake2b-256:abc";
          trusted_at = Some created;
          changed =
            [ ("config.toml", "modified"); ("build/Containerfile", "removed") ];
          earlier = None;
        };
    podman = { available = true; version = Some "5.7.0" };
    image =
      {
        name = "example-dev-image";
        tag = "latest";
        id = Some "iid";
        exists = Some true;
        created = Some created;
        age =
          Built { at = created +. 86400.; age = 8. *. 86400.; stale = false };
        owned = Some true;
        moved_from = None;
      };
    container =
      {
        name = "example-dev-container";
        id = Some "cid";
        exists = Some true;
        state = Some "stopped";
        podman_state = Some "exited";
        created = Some (created +. 3600.);
        owned = Some true;
        moved_from = None;
        compatible = Some false;
        incompatibilities =
          [ "Container init is disabled"; "Working directory differs" ];
      };
    runtime =
      { user_mode = "keep-id"; workdir = Some "/workspace"; shell = "bash" };
    security =
      {
        privileged = true;
        devices = [ "/dev/fuse"; "/dev/a:/dev/b:rw" ];
        cap_add = [ "SYS_ADMIN" ];
        cap_drop = [ "ALL" ];
        security_options = [ "label=disable\x1b[2J" ];
      };
    namespaces =
      {
        pid = Some "host";
        ipc = None;
        uts = Some "container:other\x1b[2J";
        cgroup = None;
        user = Some "nomap";
      };
    secrets =
      [
        { name = "npmrc"; kind = "mount"; target = Some "/home/dev/.npmrc" };
        { name = "TOKEN\x1b[2J"; kind = "env"; target = None };
      ];
    environment =
      {
        variables = [ "NODE_ENV"; "TOKEN\x1b[2J" ];
        env_files = [ "/project/.env"; "/host/shared.env" ];
      };
    resources =
      {
        cpus = Some 2.5;
        memory = Some "4g\x1b[2J";
        memory_swap = None;
        pids = Some 1024;
      };
    mounts =
      [
        {
          source = "/project";
          target = "/workspace";
          kind = "bind";
          readonly = false;
          relabel = "private";
          protected = false;
        };
        {
          source = "/project/.deco";
          target = "/workspace/.deco";
          kind = "bind";
          readonly = true;
          relabel = "none";
          protected = true;
        };
        {
          source = "-";
          target = "/tmp/build";
          kind = "tmpfs";
          readonly = false;
          relabel = "none";
          protected = false;
        };
      ];
    protection = { deco = "protected"; git = "unprotected" };
    volumes =
      [
        { name = "cache"; exists = Some true; owned = Some true };
        { name = "data"; exists = Some false; owned = None };
        { name = "foreign\x1b[2J"; exists = Some true; owned = Some false };
        { name = "later"; exists = None; owned = None };
      ];
    network = { mode = Some "pasta"; dns = [ "1.1.1.1"; "fe80::1\x1b[2J" ] };
    ports =
      [
        { host = 8080; container = 80; protocol = "tcp"; bind = "127.0.0.1" };
        { host = 5353; container = 53; protocol = "udp"; bind = "::1" };
      ];
    hooks = [ "post_start" ];
    actions = [ "test" ];
  }

let check name actual expected = Alcotest.(check string) name expected actual

(* Every section of a full report. *)
let full_report () =
  check "full"
    (Info.render_human ~now ~ignored:[] full)
    {|Project
  Name:        example
  Description: Demo
  Root:        /project
  Config:      /project/.deco/config.toml

Trust
  State:       changed
  Digest:      blake2b-256:abc
  Approved:    2026-11-11 09:14 UTC (9 days ago)
    - modified config.toml
    - removed build/Containerfile

Podman
  Available:   yes
  Version:     5.7.0

Image
  Name:        example-dev-image
  Tag:         latest
  ID:          iid
  Exists:      yes
  Created:     2026-11-11 09:14 UTC (9 days ago)
  Built:       2026-11-12 09:14 UTC (8 days ago)
  Owned:       yes

Container
  Name:        example-dev-container
  ID:          cid
  Exists:      yes
  State:       stopped (exited)
  Created:     2026-11-11 10:14 UTC (8 days ago)
  Owned:       yes
  Compatible:  no
    - Container init is disabled
    - Working directory differs

Runtime
  User mode:   keep-id
  Workdir:     /workspace
  Shell:       bash

Security
  Privileged:  yes
  Devices:     /dev/fuse, /dev/a:/dev/b:rw
  Cap add:     SYS_ADMIN
  Cap drop:    ALL
  Options:     label=disable\x1b[2J

Namespaces
  PID:         host
  IPC:         -
  UTS:         container:other\x1b[2J
  Cgroup:      -
  User:        nomap

Environment
  Variables:   NODE_ENV, TOKEN\x1b[2J
  Env files:   /project/.env, /host/shared.env

Secrets
  npmrc (mount, /home/dev/.npmrc)
  TOKEN\x1b[2J (env)

Resources
  CPUs:        2.5
  Memory:      4g\x1b[2J
  Memory+swap: -
  PIDs:        1024

Mounts
  .deco:       protected
  .git:        unprotected
  /project -> /workspace (bind, read-write, relabel private)
  /project/.deco -> /workspace/.deco (bind, read-only, relabel none, protected)
  - -> /tmp/build (tmpfs, read-write, relabel none)

Volumes
  cache (exists, owned)
  data (missing)
  foreign\x1b[2J (exists, not owned)
  later (-)

Network
  Mode:        pasta
  DNS:         1.1.1.1, fe80::1\x1b[2J

Ports
  127.0.0.1:8080 -> 80/tcp
  [::1]:5353 -> 53/udp

Hooks
  post_start

Actions
  test
|}

(* A stale image says so, and how to rebuild it only when the project owns it:
   refresh may refuse any other. *)
let stale_image () =
  let at = now -. (45. *. 86400.) in
  let check name ?moved_from ~owned expected =
    let image =
      {
        full.image with
        age = Built { at; age = 45. *. 86400.; stale = true };
        owned = Some owned;
        moved_from;
      }
    in
    let output = Info.render_human ~now ~ignored:[] { full with image } in
    let line =
      List.find
        (String.starts_with ~prefix:"  Built:")
        (String.split_on_char '\n' output)
    in
    Alcotest.(check string)
      name
      ("  Built:       2026-10-06 09:14 UTC (45 days ago)" ^ expected)
      line
  in
  check "owned" ~owned:true ", stale; run deco refresh";
  check "another project's" ~owned:false ", stale";
  check "moved, old root gone" ~owned:false
    ~moved_from:{ root = "/old"; gone = true }
    ", stale";
  check "moved, old root present" ~owned:false
    ~moved_from:{ root = "/old"; gone = false }
    ", stale"

(* Podman unavailable: unknown values are "-", empty collections "none",
   and ignored settings close the report. *)
let podman_unavailable () =
  let sparse : Info.report =
    {
      project = { full.project with description = None };
      trust = None;
      podman = { available = false; version = None };
      image =
        {
          full.image with
          id = None;
          exists = None;
          created = None;
          age = Unknown;
          owned = None;
        };
      container =
        {
          full.container with
          id = None;
          exists = None;
          state = None;
          podman_state = None;
          created = None;
          owned = None;
          compatible = None;
          incompatibilities = [];
        };
      runtime = { user_mode = "image"; workdir = None; shell = "sh" };
      security =
        {
          privileged = false;
          devices = [];
          cap_add = [];
          cap_drop = [];
          security_options = [];
        };
      namespaces =
        { pid = None; ipc = None; uts = None; cgroup = None; user = None };
      secrets = [];
      environment = { variables = []; env_files = [] };
      resources =
        { cpus = None; memory = None; memory_swap = None; pids = None };
      protection = { deco = "not-applicable"; git = "disabled" };
      mounts = [];
      volumes = [];
      network = { mode = None; dns = [] };
      ports = [];
      hooks = [];
      actions = [];
    }
  in
  check "sparse"
    (Info.render_human ~now
       ~ignored:[ [ "hooks"; "post_start" ]; [ "actions" ] ]
       sparse)
    {|Project
  Name:        example
  Description: -
  Root:        /project
  Config:      /project/.deco/config.toml

Trust
  State:       -
  Digest:      -
  Approved:    -

Podman
  Available:   no
  Version:     -

Image
  Name:        example-dev-image
  Tag:         latest
  ID:          -
  Exists:      -
  Created:     -
  Built:       -
  Owned:       -

Container
  Name:        example-dev-container
  ID:          -
  Exists:      -
  State:       -
  Created:     -
  Owned:       -
  Compatible:  -

Runtime
  User mode:   image
  Workdir:     -
  Shell:       sh

Security
  Privileged:  no
  Devices:     none
  Cap add:     none
  Cap drop:    none
  Options:     none

Namespaces
  PID:         -
  IPC:         -
  UTS:         -
  Cgroup:      -
  User:        -

Environment
  Variables:   none
  Env files:   none

Secrets
  none

Resources
  CPUs:        -
  Memory:      -
  Memory+swap: -
  PIDs:        -

Mounts
  .deco:       not-applicable
  .git:        disabled
  none

Volumes
  none

Network
  Mode:        Podman default
  DNS:         none

Ports
  none

Hooks
  none

Actions
  none

Ignored planned settings (not applied yet):
  hooks.post_start
  actions
|}

(* A state Podman reports identically is shown once. *)
let same_state () =
  let running =
    {
      full with
      container =
        {
          full.container with
          state = Some "running";
          podman_state = Some "running";
        };
    }
  in
  let out = Info.render_human ~now ~ignored:[] running in
  assert (List.mem "  State:       running" (String.split_on_char '\n' out))

(* Reported values cannot inject terminal sequences. *)
let escaped_values () =
  let hostile : Info.report =
    {
      full with
      project =
        { full.project with description = Some "a\027[31mb"; root = "/p\nq" };
      container =
        { full.container with incompatibilities = [ "bad\xe2\x80\xaeone" ] };
      mounts = [ { (List.hd full.mounts) with source = "/s\tt" } ];
      trust =
        Option.map
          (fun (t : Info.trust) ->
            { t with changed = [ ("evil\027[2J", "added") ] })
          full.trust;
    }
  in
  let out = Info.render_human ~now ~ignored:[ [ "x\027y" ] ] hostile in
  assert (not (String.contains out '\027'));
  let lines = String.split_on_char '\n' out in
  List.iter
    (fun expected ->
      if not (List.mem expected lines) then failwith (expected ^ "\n" ^ out))
    [
      "  Description: a\\x1b[31mb";
      "  Root:        /p\\x0aq";
      "    - bad\\u{202e}one";
      "  /s\\x09t -> /workspace (bind, read-write, relabel private)";
      "  x\\x1by";
      "    - added evil\\x1b[2J";
    ]

(* A resource left by a moved copy of the project says where, and whether
   that copy is gone; JSON reports the same as moved_from. *)
let moved_copy () =
  let moved gone : Info.report =
    {
      full with
      image =
        {
          full.image with
          owned = Some false;
          moved_from = Some { root = "/old\027p"; gone };
        };
      container =
        {
          full.container with
          owned = Some false;
          moved_from = Some { root = "/old\027p"; gone = true };
        };
    }
  in
  let lines report =
    String.split_on_char '\n' (Info.render_human ~now ~ignored:[] report)
  in
  let gone = lines (moved true) and present = lines (moved false) in
  assert (
    List.mem
      "  Owned:       no (left by this project at /old\\x1bp, which no longer \
       exists; run deco assemble)"
      gone);
  assert (
    List.mem
      "  Owned:       no (left by this project at /old\\x1bp, which still \
       exists or cannot be checked)"
      present);
  let json = Info.render_json (moved false) in
  let contains fragment =
    let rec loop i =
      i + String.length fragment <= String.length json
      && (String.sub json i (String.length fragment) = fragment || loop (i + 1))
    in
    loop 0
  in
  assert (contains {|"moved_from": { "root": "/old\u001bp", "gone": false }|});
  assert (contains {|"moved_from": { "root": "/old\u001bp", "gone": true }|});
  let plain = Info.render_json full in
  assert (
    List.length
      (List.filter
         (fun line ->
           String.trim line = {|"moved_from": null,|}
           || String.trim line = {|"moved_from": null|})
         (String.split_on_char '\n' plain))
    = 2)

(* An earlier approval at a missing root is shown in the trust section, and
   in JSON as earlier_approval. *)
let earlier_approval () =
  let earlier : Info.report =
    {
      full with
      trust =
        Option.map
          (fun (t : Info.trust) ->
            {
              t with
              state = "untrusted";
              trusted_at = None;
              changed = [];
              earlier = Some { root = "/old\027"; trusted_at = created };
            })
          full.trust;
    }
  in
  let human = Info.render_human ~now ~ignored:[] earlier in
  if
    not
      (List.mem
         "  Prior approval: /old\\x1b, 2026-11-11 09:14 UTC (9 days ago); that \
          location no longer exists"
         (String.split_on_char '\n' human))
  then failwith human;
  let json = Yojson.Basic.from_string (Info.render_json earlier) in
  let open Yojson.Basic.Util in
  assert (
    json |> member "trust" |> member "earlier_approval"
    = `Assoc
        [
          ("root", `String "/old\027");
          ("trusted_at", `String "2026-11-11T09:14:02Z");
        ])

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "info_human"
    [
      ( "render",
        [
          case "stale image" stale_image;
          case "every section" full_report;
          case "Podman unavailable" podman_unavailable;
          case "state shown once" same_state;
          case "escaped values" escaped_values;
        ] );
      ( "resources",
        [
          case "moved copy" moved_copy;
          case "earlier approval at a missing root" earlier_approval;
        ] );
    ]
