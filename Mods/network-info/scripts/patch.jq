# Builds the patch of read.sh. Input: system_profiler's Wi-Fi report, or null. Raw text from
# scutil and ifconfig arrives as --arg strings; $interface is empty when the Mac is offline.
# Every key is always present, null when unknown, so nothing stale stays on the page.

def text: if . == "" then null else . end;

def sc_field($name):
    split("\n")
    | map(select(test("^\\s*" + $name + "\\s+: ")) | sub("^[^:]*: "; "") | select(. != ""))
    | first // null;

def sc_items($name):
    reduce split("\n")[] as $line ({inside: false, done: false, items: []};
        if .done then .
        elif .inside then
            if ($line | test("^ *\\}")) then .inside = false | .done = true
            elif ($line | test("^[^:]*: ")) then
                ($line | sub("^[^:]*: "; "")) as $v
                | if $v != "" then .items += [$v] else . end
            else .
            end
        elif ($line | test("^\\s*" + $name + "\\s+:\\s+<array>")) then
            .inside = true
        else .
        end
    ) | .items | if . == [] then null else . end;

# "0xffffff00" → "255.255.255.0"
def hex_byte:
    explode | map(if . >= 97 then . - 87 elif . >= 65 then . - 55 else . - 48 end) | .[0] * 16 + .[1];
def hex_mask:
    if test("^0x[0-9a-f]{8}$") then
        [.[2:4], .[4:6], .[6:8], .[8:10]] | map(hex_byte | tostring) | join(".")
    else null end;

# The current network of $interface in system_profiler's report: channel "36 (5GHz, 80MHz)",
# signal "-46 dBm / -92 dBm", security "spairport_security_mode_wpa2_personal" (macOS 27 drops the first
# letter: "pairport_security_mode_wpa3_transition").
def wifi($none):
    [.SPAirPortDataType[]?.spairport_airport_interfaces[]? | select(._name == $interface)
     | .spairport_current_network_information? // empty][0] // {}
    | (.spairport_network_channel // "" | capture("^(?<channel>[0-9]+)( \\((?<band>[0-9.]+)GHz(, (?<width>[0-9]+)MHz)?\\))?") // {}) as $channel
    | (.spairport_signal_noise // "" | capture("^(?<signal>-?[0-9]+) dBm / (?<noise>-?[0-9]+) dBm") // {}) as $levels
    | ($levels.signal // null | if . then tonumber else null end) as $signal
    | {channel: $channel.channel, band: $channel.band, width: $channel.width,
       phyMode: .spairport_network_phymode, txRate: .spairport_network_rate,
       signal: $signal, noise: ($levels.noise // null | if . then tonumber else null end),
       signalLevel: (if $signal == null then null elif $signal >= -60 then "ok" elif $signal >= -70 then "warn" else "error" end),
       security: (.spairport_security_mode // null | if . == null then null
           else sub("^.*security_mode_"; "") | if . == "none" then $none
           else split("_") | map(if test("^(wpa|wep)") then ascii_upcase else (.[0:1] | ascii_upcase) + .[1:] end) | join(" ") end end)};

. as $report
| (($locale | split("-")[0]) == "ru") as $ru
| (if $ru then {
    offline: "Нет подключения",
    offlineShort: "Нет сети",
    none: "Нет",
    temporary: "Временный",
    stable: "Постоянный",
    assigned: "Назначенный",
    Manual: "Вручную",
    INFORM: "DHCP с ручным адресом",
    LinkLocal: "Только локальный адрес"
  } else {
    offline: "Not connected",
    offlineShort: "Offline",
    none: "None",
    temporary: "Temporary",
    stable: "Stable",
    assigned: "Assigned",
    Manual: "Manually",
    INFORM: "DHCP with a manual address",
    LinkLocal: "Link-local only"
  } end) as $t
| ($interface | text) as $iface
| ($addresses | split("\n")) as $addrLines
| (if $iface == null then null
   else ($setup | sc_field("UserDefinedName")) // (if ($iface | test("^(utun|ipsec|ppp)")) then "VPN" else $iface end)
   end) as $kind
| ($addrLines | map(select(test("^\\s*inet\\s+")) | capture("^\\s*inet\\s+(?<ip>\\S+)").ip) | first // null) as $ipv4
| ($addrLines | map(select(test("^\\s*inet\\s+"))) | first // ""
   | if test("\\s+netmask\\s+(0x[0-9a-f]{8})(\\s|$)") then
       capture("\\s+netmask\\s+(?<m>0x[0-9a-f]{8})(\\s|$)").m | hex_mask
     else null end) as $mask
# Global IPv6 addresses as [address, kind]; deprecated addresses are left out, and the stable one
# is preferred, as temporary ones rotate.
| ($addrLines | map(
    select(test("^\\s*inet6\\s+") and (test("^\\s*inet6\\s+fe80:") | not) and (test(" deprecated") | not))
    | [capture("^\\s*inet6\\s+(?<ip>\\S+)").ip,
       (if test(" temporary") then "temporary" elif test(" autoconf") then "stable" else "assigned" end)]
  )) as $global
| ($addrLines | map(select(test("^\\s*inet6\\s+fe80:")) | capture("^\\s*inet6\\s+(?<ip>[^%\\s]+)").ip) | first // null) as $linkLocal
| ($addrLines | map(select(test("^\\s*ether\\s+")) | capture("^\\s*ether\\s+(?<m>\\S+)").m) | first // null) as $mac
| (($addrLines[0] // "") | if test("\\s+mtu\\s+[0-9]+") then capture("\\s+mtu\\s+(?<m>[0-9]+)").m | tonumber else null end) as $mtu
| (($global | map(select(.[1] == "stable")) + $global)[0][0]) as $ipv6
| ($ipv4 // $ipv6) as $address
| {
    interface: $iface, kind: $kind, address: $address,
    ipv4: $ipv4, mask: $mask, router: ($global4 | sc_field("Router")),
    ipv6: $ipv6,
    ipv6All: ($global | map({title: .[0], subtitle: $t[.[1]]}) | if . == [] then null else . end),
    linkLocal: $linkLocal, router6: ($global6 | sc_field("Router")),
    dns: ($dns | sc_items("ServerAddresses")),
    searchDomains: ($dns | sc_items("SearchDomains")),
    configMethod: ($ipv4cfg | sc_field("ConfigMethod") | if . == null then null else ($t[.] // .) end),
    mac: $mac, mtu: $mtu,
    channel: null, band: null, width: null, phyMode: null, txRate: null, signal: null, noise: null,
    signalLevel: null, security: null, wifiProblem: ($wifiProblem | text)
  }
| . + (if $report == null then {} else ($report | wifi($t.none)) end)
| .status = (if .interface then [.kind, .address] | map(select(.)) | join(" · ") else $t.offline end)
| .level = (if .interface then "ok" else "off" end)
# What the dashboard tile shows. It is null only until the first report, so the tile can tell
# "not read yet" from "offline".
| .headline = (.address // (if .interface then .kind else $t.offlineShort end))
