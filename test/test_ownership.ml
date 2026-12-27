open Deco

let project = "example"
let root = "/home/user/example"

let owned =
  [
    ("dev.deco.managed", "true");
    ("dev.deco.project", project);
    ("dev.deco.project-root", root);
  ]

let verify labels = Ownership.verify ~project ~project_root:root labels

let conflicts labels =
  match verify labels with
  | Ok () -> failwith "expected an ownership conflict"
  | Error cs -> List.map (fun c -> (c.Ownership.label, c.expected, c.actual)) cs

let replace label value labels =
  List.map (fun (k, v) -> if k = label then (k, value) else (k, v)) labels

let ownership_conflicts () =
  (* This project's labels are accepted; unrelated labels are ignored. *)
  assert (verify owned = Ok ());
  assert (verify (("io.example.other", "x") :: owned) = Ok ());

  (* A moved project, or another project with the same name elsewhere: only
     the root differs. Both cases look the same to Deco. *)
  assert (
    conflicts (replace "dev.deco.project-root" "/old/example" owned)
    = [ ("dev.deco.project-root", root, [ "/old/example" ]) ]);

  (* A different Deco project that happens to use the same resource name. *)
  assert (
    conflicts
      (owned
      |> replace "dev.deco.project" "other"
      |> replace "dev.deco.project-root" "/home/user/other")
    = [
        ("dev.deco.project", project, [ "other" ]);
        ("dev.deco.project-root", root, [ "/home/user/other" ]);
      ]);

  (* A resource Deco did not create. *)
  assert (
    conflicts []
    = [
        ("dev.deco.managed", "true", []);
        ("dev.deco.project", project, []);
        ("dev.deco.project-root", root, []);
      ]);
  assert (
    conflicts (replace "dev.deco.managed" "false" owned)
    = [ ("dev.deco.managed", "true", [ "false" ]) ]);

  (* Duplicated labels are a conflict even when one value matches. *)
  assert (
    conflicts (("dev.deco.project", "other") :: owned)
    = [ ("dev.deco.project", project, [ "other"; project ]) ]);

  (* Matching is exact: no trailing slash or case folding. *)
  assert (
    conflicts (replace "dev.deco.project-root" (root ^ "/") owned)
    = [ ("dev.deco.project-root", root, [ root ^ "/" ]) ]);
  assert (
    conflicts (replace "dev.deco.project" "Example" owned)
    = [ ("dev.deco.project", project, [ "Example" ]) ])

let describe ?(kind = `Container) ?(reference = "example-dev-container") labels
    =
  match verify labels with
  | Ok () -> failwith "expected an ownership conflict"
  | Error cs -> Ownership.describe ~kind ~reference cs

let check name actual expected =
  if actual <> expected then
    failwith
      (Printf.sprintf "%s:\n--- got\n%s\n--- expected\n%s" name actual expected)

let conflict_messages () =
  (* Moved project: the only case where removal is suggested, conditionally. *)
  check "moved container"
    (describe (replace "dev.deco.project-root" "/old/example" owned))
    "container example-dev-container belongs to a Deco project with the same \
     name at another location\n\
    \  dev.deco.project-root: expected \"/home/user/example\", found \
     \"/old/example\"\n\
    \  If the project was moved from /old/example and that copy no longer \
     exists, run deco assemble to replace this project's old container and \
     image.\n\
    \  Otherwise, set [container].name in .deco/config.toml to use a different \
     name.";
  check "moved image"
    (describe ~kind:`Image ~reference:"example-dev-image:latest"
       (replace "dev.deco.project-root" "/old/example" owned))
    "image example-dev-image:latest belongs to a Deco project with the same \
     name at another location\n\
    \  dev.deco.project-root: expected \"/home/user/example\", found \
     \"/old/example\"\n\
    \  If the project was moved from /old/example and that copy no longer \
     exists, run deco assemble to replace this project's old container and \
     image.\n\
    \  Otherwise, set [image].name in .deco/config.toml to use a different \
     name.";

  (* Refused by remove --force: the hint says why instead of suggesting it. *)
  (match verify (replace "dev.deco.project-root" "/old/example" owned) with
  | Ok () -> assert false
  | Error cs ->
      check "moved, old root present"
        (Ownership.describe ~old_root:`Present ~kind:`Container
           ~reference:"example-dev-container" cs)
        "container example-dev-container belongs to a Deco project with the \
         same name at another location\n\
        \  dev.deco.project-root: expected \"/home/user/example\", found \
         \"/old/example\"\n\
        \  /old/example still exists or cannot be checked, so Deco does not \
         change what was left there.\n\
        \  If that copy is still in use, set [container].name in \
         .deco/config.toml to use a different name.";
      (* Gone, but accepted only with trust: trust first. *)
      check "moved image, old root gone, untrusted"
        (Ownership.describe ~old_root:`Gone_untrusted ~kind:`Image
           ~reference:"example-dev-image:latest" cs)
        "image example-dev-image:latest was left by this project at \
         /old/example, which no longer exists.\n\
        \  Run deco trust, then deco assemble or deco remove.";
      (* The old root is confirmed gone: two lines, what to run. *)
      check "moved container, old root gone"
        (Ownership.describe ~old_root:`Gone ~kind:`Container
           ~reference:"example-dev-container" cs)
        "container example-dev-container was left by this project at \
         /old/example, which no longer exists.\n\
        \  Run deco assemble to replace it, or deco stop --no-hooks to stop it.";
      check "moved image, old root gone"
        (Ownership.describe ~old_root:`Gone ~kind:`Image
           ~reference:"example-dev-image:latest" cs)
        "image example-dev-image:latest was left by this project at \
         /old/example, which no longer exists.\n\
        \  Run deco assemble to replace it.";
      let hostile =
        match
          verify (replace "dev.deco.project-root" "/old\n\027[2J" owned)
        with
        | Ok () -> assert false
        | Error cs ->
            Ownership.describe ~old_root:`Gone ~kind:`Container
              ~reference:"example-dev-container" cs
      in
      assert (not (String.contains hostile '\027'));
      Alcotest.(check int)
        "embedded newline escaped" 2
        (List.length (String.split_on_char '\n' hostile)));
  (* Gone changes nothing for a resource that is not moved. *)
  check "other project, gone ignored"
    (match verify (replace "dev.deco.project" "other" owned) with
    | Ok () -> assert false
    | Error cs ->
        Ownership.describe ~old_root:`Gone ~kind:`Container
          ~reference:"example-dev-container" cs)
    (describe (replace "dev.deco.project" "other" owned));

  (* Another project: never suggest removing it. *)
  check "other project"
    (describe
       (owned
       |> replace "dev.deco.project" "other"
       |> replace "dev.deco.project-root" "/home/user/other"))
    "container example-dev-container belongs to Deco project \"other\"\n\
    \  dev.deco.project: expected \"example\", found \"other\"\n\
    \  dev.deco.project-root: expected \"/home/user/example\", found \
     \"/home/user/other\"\n\
    \  To keep it, set [container].name in .deco/config.toml to use a \
     different name.";

  (* Not created by Deco. *)
  check "unlabelled" (describe [])
    "container example-dev-container exists but was not created by Deco\n\
    \  dev.deco.managed: expected \"true\", missing\n\
    \  dev.deco.project: expected \"example\", missing\n\
    \  dev.deco.project-root: expected \"/home/user/example\", missing\n\
    \  To keep it, set [container].name in .deco/config.toml to use a \
     different name.";

  (* Duplicated labels list every value; there is no single owner to name. *)
  check "duplicated"
    (describe (("dev.deco.project", "other") :: owned))
    "container example-dev-container has conflicting Deco project labels\n\
    \  dev.deco.project: expected \"example\", found \"other\", \"example\" \
     (duplicated)\n\
    \  To keep it, set [container].name in .deco/config.toml to use a \
     different name.";

  (* A duplicated root has no single old location, so removal is not
     suggested. *)
  check "duplicated root is not a move"
    (describe (("dev.deco.project-root", "/a") :: owned))
    "container example-dev-container belongs to a Deco project with the same \
     name at another location\n\
    \  dev.deco.project-root: expected \"/home/user/example\", found \"/a\", \
     \"/home/user/example\" (duplicated)\n\
    \  To keep it, set [container].name in .deco/config.toml to use a \
     different name.";

  (* Label values come from Podman and are untrusted. *)
  let hostile =
    describe
      (owned
      |> replace "dev.deco.project" "\027[31mevil"
      |> replace "dev.deco.project-root" "/x\n\027]0;title\007")
  in
  assert (not (String.contains hostile '\027'));
  assert (not (String.contains hostile '\007'));
  assert (
    String.starts_with
      ~prefix:
        "container example-dev-container belongs to Deco project \
         \"\\x1b[31mevil\"\n"
      hostile);
  Alcotest.(check int)
    "hostile message lines" 4
    (List.length (String.split_on_char '\n' hostile));
  let hostile_moved =
    describe (replace "dev.deco.project-root" "/old\n\027[2J" owned)
  in
  assert (not (String.contains hostile_moved '\027'));
  Alcotest.(check int)
    "hostile moved message lines" 4
    (List.length (String.split_on_char '\n' hostile_moved))

(* Images and containers carry the three ownership labels. Volumes carry only
   dev.deco.managed and accept any other labels, including the project labels
   of older versions. *)
let owned_labels () =
  assert (
    Ownership.labels ~project ~project_root:root
    = [
        ("dev.deco.managed", "true");
        ("dev.deco.project", project);
        ("dev.deco.project-root", root);
      ]);
  assert (verify (Ownership.labels ~project ~project_root:root) = Ok ());
  Alcotest.(check (list (pair string string)))
    "volume labels"
    [ ("dev.deco.managed", "true") ]
    Ownership.volume_labels;
  assert (Ownership.verify_volume Ownership.volume_labels = Ok ());
  assert (Ownership.verify_volume owned = Ok ());
  assert (
    Ownership.verify_volume (replace "dev.deco.project" "other" owned) = Ok ());
  let unmanaged = function
    | Error [ { Ownership.label = "dev.deco.managed"; _ } ] -> ()
    | _ -> assert false
  in
  unmanaged (Ownership.verify_volume []);
  unmanaged (Ownership.verify_volume [ ("dev.deco.managed", "false") ]);
  unmanaged
    (Ownership.verify_volume
       [ ("dev.deco.managed", "true"); ("dev.deco.managed", "true") ]);
  check "unmanaged volume"
    (match Ownership.verify_volume [] with
    | Ok () -> assert false
    | Error cs -> Ownership.describe ~kind:`Volume ~reference:"cache" cs)
    "volume cache exists but was not created by Deco\n\
    \  dev.deco.managed: expected \"true\", missing\n\
    \  To keep it, set the [[mounts.volumes]] source in .deco/config.toml to \
     use a different name."

(* The identity label round-trips through its parser. *)
let identity_label () =
  let ids = Ownership.{ uid = 1000; gid = 4294967294 } in
  assert (
    Ownership.identity_label ids
    = ("dev.deco.user-identity", "uid:1000,gid:4294967294"));
  assert (Ownership.identity [ Ownership.identity_label ids ] = Ok (Some ids))

(* A moved resource differs only in a single, absolute project root. *)
let moved_resource () =
  let moved labels = Ownership.moved ~project ~project_root:root labels in
  assert (moved owned = None);
  Alcotest.(check (option string))
    "recorded root" (Some "/old/example")
    (moved (replace "dev.deco.project-root" "/old/example" owned));
  assert (moved (replace "dev.deco.project-root" "old/example" owned) = None);
  assert (moved (replace "dev.deco.project-root" "" owned) = None);
  (* describe offers the moved-project hint exactly when [moved] accepts. *)
  let contains text fragment =
    let rec loop i =
      i + String.length fragment <= String.length text
      && (String.sub text i (String.length fragment) = fragment || loop (i + 1))
    in
    loop 0
  in
  List.iter
    (fun value ->
      let labels = replace "dev.deco.project-root" value owned in
      assert (
        contains (describe labels) "If the project was moved from"
        = Option.is_some (moved labels)))
    [ "/old/example"; "old/example"; ""; "/old\000example" ];
  assert (moved (replace "dev.deco.project-root" "/old\000example" owned) = None);
  assert (
    moved
      (("dev.deco.project-root", "/old/a")
      :: replace "dev.deco.project-root" "/old/b" owned)
    = None);
  assert (
    moved
      (owned
      |> replace "dev.deco.project" "other"
      |> replace "dev.deco.project-root" "/old/example")
    = None);
  assert (
    moved
      (owned
      |> replace "dev.deco.managed" "false"
      |> replace "dev.deco.project-root" "/old/example")
    = None);
  assert (
    moved (List.filter (fun (k, _) -> k <> "dev.deco.project-root") owned)
    = None)

(* Only a missing path, or one under a file, is confirmed gone. *)
let root_gone () =
  let dir = Filename.temp_dir "deco-ownership" "" in
  let file = Filename.concat dir "file" in
  Out_channel.with_open_bin file (fun _ -> ());
  assert (not (Ownership.root_gone dir));
  assert (not (Ownership.root_gone file));
  assert (Ownership.root_gone (Filename.concat dir "missing"));
  assert (Ownership.root_gone (Filename.concat file "below"));
  Unix.symlink "missing" (Filename.concat dir "dangling");
  assert (not (Ownership.root_gone (Filename.concat dir "dangling")));
  Sys.remove (Filename.concat dir "dangling");
  Sys.remove file;
  Sys.rmdir dir

(* Removal inspection accepts a moved resource only with [root_gone], and only
   when it confirms the old root is gone; owned resources are unaffected. *)
let removal_inspection () =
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
      project = { root; config_path = root ^ "/.deco/config.toml" };
      source;
      effective;
      host_paths =
        {
          build_context = root ^ "/.deco/build";
          containerfile = root ^ "/.deco/build/Containerfile";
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
  let run labels argv =
    let json = Yojson.Basic.to_string in
    let labels = `Assoc (List.map (fun (k, v) -> (k, `String v)) labels) in
    let ok stdout =
      Ok { Process.status = Unix.WEXITED 0; stdout; stderr = "" }
    in
    match argv with
    | [ "podman"; "--remote=false"; "container"; "inspect"; "--"; _ ] ->
        ok
          (json
             (`List
                [
                  `Assoc
                    [
                      ("Id", `String "cid");
                      ("Image", `String "iid");
                      ("State", `Assoc [ ("Status", `String "running") ]);
                      ("Config", `Assoc [ ("Labels", labels) ]);
                      ("HostConfig", `Assoc [ ("UsernsMode", `String "") ]);
                      ("Mounts", `List []);
                    ];
                ]))
    | [ "podman"; "--remote=false"; "image"; "inspect"; "--"; _ ] ->
        ok
          (json
             (`List
                [
                  `Assoc
                    [
                      ("Id", `String "iid");
                      ("Labels", labels);
                      ("Config", `Assoc []);
                    ];
                ]))
    | [ "podman"; "--remote=false"; "volume"; "inspect"; "--"; name ] ->
        ok
          (json
             (`List [ `Assoc [ ("Name", `String name); ("Labels", labels) ] ]))
    | _ -> failwith ("Unexpected command " ^ String.concat " " argv)
  in
  let old = replace "dev.deco.project-root" "/old/example" owned in
  let gone path =
    Alcotest.(check string) "path" "/old/example" path;
    true
  and exists path =
    Alcotest.(check string) "path" "/old/example" path;
    false
  in
  let conflict = function
    | Error (Container_runtime.Conflict message) -> message
    | _ -> failwith "expected a conflict"
  in
  let contains text fragment =
    let rec loop i =
      i + String.length fragment <= String.length text
      && (String.sub text i (String.length fragment) = fragment || loop (i + 1))
    in
    loop 0
  in
  let still = "still exists or cannot be checked" in
  (* With the old root present, the whole copy is reported: both configured
     resources carry it, and their names follow [project].name. The copies
     would still share the configured volume, so the old copy is removed
     keeping it. *)
  let copy =
    "container example-dev-container and image example-dev-image:latest belong \
     to the copy of this project at /old/example, which still exists or cannot \
     be checked.\n\
    \  To use both, set [project].name in .deco/config.toml (the default \
     container and image names follow [project].name).\n\
    \  Both copies would still share the named volume cache; change their \
     [[mounts.volumes]] sources to separate them.\n\
    \  Or, if that copy is no longer needed, run deco remove --keep-volumes in \
     it, then run this command again."
  in
  let check inspect =
    (match inspect ~run:(run owned) ?root_gone:(Some gone) () with
    | Ok (Podman.Present { Container_runtime.moved_from = None; _ }) -> ()
    | _ -> assert false);
    (match inspect ~run:(run old) ?root_gone:(Some gone) () with
    | Ok
        (Podman.Present
           { Container_runtime.moved_from = Some "/old/example"; _ }) ->
        ()
    | _ -> assert false);
    assert (conflict (inspect ~run:(run old) ?root_gone:(Some exists) ()) = copy);
    let plain = conflict (inspect ~run:(run old) ?root_gone:None ()) in
    assert (not (contains plain still));
    let other = replace "dev.deco.project" "other" old in
    assert (
      not
        (contains
           (conflict (inspect ~run:(run other) ?root_gone:(Some gone) ()))
           still))
  in
  check (fun ~run ?root_gone () ->
      Container_runtime.inspect_removable_container ~run ?root_gone loaded);
  check (fun ~run ?root_gone () ->
      Container_runtime.inspect_removable_image ~run ?root_gone loaded);
  (* The owned variants never accept a moved resource, and do not mention
     --force. *)
  let refused result = assert (not (contains (conflict result) still)) in
  refused (Container_runtime.inspect_owned_container ~run:(run old) loaded);
  refused (Container_runtime.inspect_owned_image ~run:(run old) loaded);
  (* verify_ownership reads the host only with root_gone: without it a moved
     resource keeps the unchecked hint; with it, the short or present form. *)
  let verified ?root_gone () =
    conflict
      (Container_runtime.verify_ownership ?root_gone loaded
         (Container_runtime.Container "example-dev-container") old)
  in
  assert (contains (verified ()) "If the project was moved from /old/example");
  Alcotest.(check string)
    "gone copy message"
    "container example-dev-container was left by this project at /old/example, \
     which no longer exists.\n\
    \  Run deco assemble to replace it, or deco stop --no-hooks to stop it."
    (verified ~root_gone:gone ());
  (* Without run, only this resource is described; with it, the copy. *)
  assert (
    contains
      (verified ~root_gone:exists ())
      "/old/example still exists or cannot be checked");
  assert (
    conflict
      (Container_runtime.verify_ownership ~run:(run old) ~root_gone:exists
         loaded (Container_runtime.Container "example-dev-container") old)
    = copy);
  (* If the extra inspections fail, the single description remains. *)
  assert (
    contains
      (conflict
         (Container_runtime.verify_ownership
            ~run:(fun _ ->
              Error { Process.operation = "launch"; message = "boom" })
            ~root_gone:exists loaded
            (Container_runtime.Container "example-dev-container") old))
      "/old/example still exists or cannot be checked");
  (* A volume belongs to no project: one left at another root, or by another
     project, is accepted; one Deco did not create is not. *)
  let accepted labels =
    match Container_runtime.inspect_owned_volumes ~run:(run labels) loaded with
    | Ok [ ("cache", Podman.Present _) ] -> ()
    | _ -> assert false
  in
  accepted owned;
  accepted old;
  accepted (replace "dev.deco.project" "other" old);
  accepted Ownership.volume_labels;
  ignore
    (conflict
       (Container_runtime.inspect_owned_volumes
          ~run:(run [ ("dev.deco.project", "example") ])
          loaded))

(* describe_copy: one root or several, explicit and derived names, escaping. *)
let describe_copy () =
  Alcotest.(check string)
    "existing copy message"
    "image img:latest belongs to the copy of this project at /a\\x1b, which \
     still exists or cannot be checked.\n\
    \  To use both, set [project].name and [image].name in .deco/config.toml.\n\
    \  Or, if that copy is no longer needed, run deco remove in it, then run \
     this command again."
    (Ownership.describe_copy
       ~copies:[ (`Image, "img:latest", "/a\027") ]
       ~keys:[ "[project].name"; "[image].name" ]
       ~derived:[] ~volumes:[]);
  Alcotest.(check string)
    "two copies message"
    "container c (at /a) and image i:latest (at /b) belong to copies of this \
     project that still exist or cannot be checked.\n\
    \  To use both, set [project].name and [container].name in \
     .deco/config.toml (the default image name follows [project].name).\n\
    \  Both copies would still share the named volumes db and c\\x1b; change \
     their [[mounts.volumes]] sources to separate them.\n\
    \  Or, if those copies are no longer needed, run deco remove \
     --keep-volumes in them, then run this command again."
    (Ownership.describe_copy
       ~copies:[ (`Container, "c", "/a"); (`Image, "i:latest", "/b") ]
       ~keys:[ "[project].name"; "[container].name" ]
       ~derived:[ `Image ] ~volumes:[ "db"; "c\027" ])

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "ownership"
    [
      ( "labels",
        [
          case "conflicts" ownership_conflicts;
          case "ownership labels" owned_labels;
          case "identity label" identity_label;
        ] );
      ( "messages",
        [
          case "conflict messages" conflict_messages;
          case "describe_copy" describe_copy;
        ] );
      ( "moved projects",
        [
          case "moved resource" moved_resource;
          case "root gone" root_gone;
          case "removal inspection" removal_inspection;
        ] );
    ]
