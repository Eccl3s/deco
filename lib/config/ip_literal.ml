let digit c = c >= '0' && c <= '9'
let hex c = digit c || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')

let octet s =
  let n = String.length s in
  n >= 1 && n <= 3 && String.for_all digit s
  && (n = 1 || s.[0] <> '0')
  && int_of_string s <= 255

let is_ipv4 s =
  match String.split_on_char '.' s with
  | [ _; _; _; _ ] as parts -> List.for_all octet parts
  | _ -> false

let group s =
  let n = String.length s in
  n >= 1 && n <= 4 && String.for_all hex s

(* The number of 16-bit units in a run of colon-separated groups, or [None]
   when a group is malformed. An empty run has none. Only the last group of a
   run may be an embedded IPv4 literal, and only when [ipv4] allows it. *)
let units ~ipv4 run =
  if run = "" then Some 0
  else
    let rec go count = function
      | [] -> Some count
      | [ last ] when ipv4 && String.contains last '.' ->
          if is_ipv4 last then Some (count + 2) else None
      | g :: rest -> if group g then go (count + 1) rest else None
    in
    go 0 (String.split_on_char ':' run)

let find_double_colon s from =
  let rec go i =
    if i + 1 >= String.length s then None
    else if s.[i] = ':' && s.[i + 1] = ':' then Some i
    else go (i + 1)
  in
  go from

let is_ipv6 s =
  match find_double_colon s 0 with
  | None -> units ~ipv4:true s = Some 8
  | Some i -> (
      let head = String.sub s 0 i in
      let tail = String.sub s (i + 2) (String.length s - i - 2) in
      if Option.is_some (find_double_colon tail 0) then false
      else
        match (units ~ipv4:false head, units ~ipv4:true tail) with
        | Some h, Some t -> h + t <= 7
        | _ -> false)

let is_ip s = is_ipv4 s || is_ipv6 s

(* The eight 16-bit groups of a valid IPv6 literal without an embedded IPv4
   part, with "::" expanded. *)
let ipv6_groups s =
  let split run = if run = "" then [] else String.split_on_char ':' run in
  let groups =
    match find_double_colon s 0 with
    | None -> split s
    | Some i ->
        let head = split (String.sub s 0 i)
        and tail = split (String.sub s (i + 2) (String.length s - i - 2)) in
        head
        @ List.init (8 - List.length head - List.length tail) (fun _ -> "0")
        @ tail
  in
  List.map (fun g -> int_of_string ("0x" ^ g)) groups

let is_loopback s =
  (is_ipv4 s && String.starts_with ~prefix:"127." s)
  || is_ipv6 s
     && (not (String.contains s '.'))
     && ipv6_groups s = [ 0; 0; 0; 0; 0; 0; 0; 1 ]
