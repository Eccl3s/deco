let is_ip = Config.Ip_literal.is_ip

let ip_literals () =
  List.iter
    (fun value -> assert (Config.Ip_literal.is_ipv4 value && is_ip value))
    [ "0.0.0.0"; "1.1.1.1"; "192.0.2.53"; "255.255.255.255"; "10.0.0.1" ];
  List.iter
    (fun value -> assert (Config.Ip_literal.is_ipv6 value && is_ip value))
    [
      "::";
      "::1";
      "1::";
      "2606:4700:4700::1111";
      "2001:DB8:0:0:0:0:0:1";
      "1:2:3:4:5:6:7:8";
      "1:2:3:4:5:6::8";
      "1::8";
      "::ffff:192.0.2.1";
      "64:ff9b::192.0.2.1";
      "1:2:3:4:5:6:192.0.2.1";
    ];
  List.iter
    (fun value -> assert (not (is_ip value)))
    [
      "";
      "localhost";
      "dns.example";
      "1.1.1";
      "1.1.1.1.1";
      "256.0.0.1";
      "01.1.1.1";
      "127.1";
      "0x7f.0.0.1";
      " 1.1.1.1";
      "1.1.1.1 ";
      "1.1.1.";
      "-1.1.1.1";
      ":";
      ":::";
      "1:2:3:4:5:6:7";
      "1:2:3:4:5:6:7:8:9";
      "1:2:3:4:5:6:7::8";
      "1::2::3";
      ":1::";
      "1:::2";
      "12345::";
      "g::1";
      "fe80::1%eth0";
      "[::1]";
      "::1/128";
      "1.2.3.4::";
      "::1.2.3";
      "1:2:3:4:5:6:7:1.2.3.4";
    ]

let loopback () =
  List.iter
    (fun value -> assert (Config.Ip_literal.is_loopback value))
    [ "127.0.0.1"; "127.255.0.9"; "::1"; "0:0:0:0:0:0:0:1"; "::0:1"; "0::1" ];
  List.iter
    (fun value -> assert (not (Config.Ip_literal.is_loopback value)))
    [
      "0.0.0.0";
      "128.0.0.1";
      "10.127.0.1";
      "::";
      "::2";
      "1::1";
      "::ffff:127.0.0.1";
      "fe80::1";
      "localhost";
      "127.1";
      "";
    ]

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "ip_literal"
    [
      ( "ip literal",
        [ case "IPv4 and IPv6" ip_literals; case "loopback" loopback ] );
    ]
