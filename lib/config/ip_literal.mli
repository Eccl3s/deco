(** Strict textual IP address literals, as accepted for [network.dns].

    Only canonical literal forms are accepted: no hostnames, surrounding
    brackets, IPv6 zone identifiers ([%eth0]), prefix lengths, or the short and
    octal IPv4 forms that [inet_aton] allows (["127.1"], ["010.0.0.1"]). *)

val is_ipv4 : string -> bool
(** Four dot-separated decimal octets in [0-255], without leading zeros. *)

val is_ipv6 : string -> bool
(** Eight colon-separated groups of one to four hexadecimal digits, where a
    single [::] may stand for one or more zero groups and the last two groups
    may be written as an IPv4 literal (["::ffff:192.0.2.1"]). *)

val is_ip : string -> bool
(** [is_ipv4 s || is_ipv6 s]. *)

val is_loopback : string -> bool
(** Whether a valid literal is a loopback address: IPv4 [127.0.0.0/8], or the
    IPv6 address [::1] in any spelling ([0:0:0:0:0:0:0:1], [::0:1]). Invalid
    literals and IPv4-mapped addresses such as [::ffff:127.0.0.1] are not. *)
