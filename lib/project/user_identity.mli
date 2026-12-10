type ids = { uid : int; gid : int }
(** Resolved identities, without account lookup, Podman checks or command
    generation. *)

type t =
  | Image
  | Root
  | Keep_id of { name : string; host : ids; container : ids }

val root_user : string
(** ["0:0"]: the [--user] value for root mode, both at creation and for commands
    Deco runs in the container. *)

val exec_user : t -> string option
(** The [--user] value for commands Deco runs in the container: the account name
    for keep-id, {!root_user} for root mode, [None] (the container's user) for
    image mode. *)

val labelled_ids : t -> ids option
(** The container identity recorded in the [dev.deco.user-identity] label: the
    resolved container IDs for keep-id, [None] (no label) for image and root
    modes. *)

val resolve :
  ?host_ids:(unit -> (ids, string) result) ->
  Config.Effective.user ->
  (t, Config.Diagnostic.t list) result
(** Call the provider once for keep-id, never for image or root mode. The
    default uses Unix.getuid/getgid. IDs must be in 0–4294967294 and
    representable by int. Host and container IDs need not match. Return sorted
    diagnostics for malformed effective records or provider failures. Account
    existence and namespace feasibility remain unchecked. *)
