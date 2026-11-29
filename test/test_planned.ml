let decode extra =
  Config.Decode.from_string_with_ignored ("project.name='example'\n" ^ extra)

let () =
  let config, paths =
    Result.get_ok
      (decode "container.secrets=[{name='token'}]\nnetwork.mode='pasta'")
  in
  assert ((Option.get config.Config.container).Config.name = None);
  assert (paths = [ [ "container"; "secrets[0]"; "name" ] ]);
  assert ((Option.get config.Config.network).Config.mode = Some Config.Pasta);
  assert (
    Config.Decode.planned_settings
      "project.name='example'\n\
       container.secrets=[{name='token'}]\n\
       mounts.volumes=[{target='/cache',size=64}]\n\
       hooks.post_create='supported-not-listed'\n\
       actions={supported='not listed'}\n\
       container.name='supported-not-listed'"
    = [
        ([ "container"; "secrets[0]"; "name" ], "\"token\"");
        ([ "mounts"; "volumes[0]"; "size" ], "64");
        ([ "mounts"; "volumes[0]"; "target" ], "\"/cache\"");
      ]);
  assert (Config.Decode.planned_settings "not = [toml" = []);
  List.iter
    (fun extra -> assert (Result.is_error (decode extra)))
    [
      "network.mdoe='pasta'";
      "container.env_filse=['.env']";
      "hooks.post_strat='x'";
      "container.env_files=42";
      "container.env_files=[1]";
      "container.environment.TOKEN=42";
      "network.ports=[{host=12,typo=true}]";
      "mounts.volumes=[{target='/x',typo=true}]";
      "container.secrets=[{name='x',typo=true}]";
      "container.namespaces.typo='host'";
      "container.name=42";
      "unknown={}";
      "network.mode='pasta'\nnetwork.mode='host'";
      "network.mode='future-mode'";
      "network.dns='1.1.1.1'";
    ];
  let _, paths =
    Result.get_ok
      (decode
         "mounts.volumes=[{source='/missing/path',target='/volume'}]\n\
          container.secrets=[{name='unavailable'}]\n\
          hooks.pre_stop='supported'")
  in
  assert (List.mem [ "mounts"; "volumes[0]"; "source" ] paths);
  assert (
    Result.is_ok
      (decode "container.secrets=[{name='future'}]\nmounts.volumes=[]"))

(* Security options and the environment are supported settings, so they are no
   longer listed. *)
let () =
  assert (
    Config.Decode.planned_settings
      "project.name='example'\n\
       container.env_files=['.env']\n\
       container.environment.TOKEN='SECRET_VALUE'\n\
       container.privileged=true\n\
       container.devices=['/dev/fuse']\n\
       container.cap_add=['NET_ADMIN']\n\
       container.cap_drop=['ALL']\n\
       container.security_options=['label=disable']\n\
       network.mode='pasta'\n\
       network.dns=['192.0.2.53']\n\
       network.ports=[{host=3000,container=3000}]\n\
       container.namespaces={pid='host',user='nomap'}"
    = [])

(* Planned rows are accepted in [[table]] array syntax as well as inline. *)
let () =
  let _, paths =
    Result.get_ok
      (decode
         "[[mounts.volumes]]\n\
          target='/v'\n\
          type='tmpfs'\n\
          [[container.secrets]]\n\
          name='token'")
  in
  List.iter
    (fun path -> assert (List.mem path paths))
    [
      [ "mounts"; "volumes[0]"; "type" ]; [ "container"; "secrets[0]"; "name" ];
    ];
  assert (Result.is_error (decode "[[mounts.volumes]]\ntarget='/v'\ntypo=true"))
