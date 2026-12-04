(* Named_project.load would also read each project's files. Completion makes a
   single Podman query and reads no project files, so that it stays fast. *)
let project_names ?run () =
  match Podman.list_managed_containers ?run () with
  | Error _ -> []
  | Ok containers ->
      List.filter_map
        (fun (c : Podman.listed_container) ->
          match
            ( List.assoc_opt "dev.deco.project" c.labels,
              List.assoc_opt "dev.deco.project-root" c.labels )
          with
          | Some name, Some root when not (Filename.is_relative root) ->
              Some name
          | _ -> None)
        containers
      |> List.filter Config.Validate.valid_name
      |> List.sort_uniq String.compare
