#!/bin/sh
# Reads what the network looks like right now and prints it as one patch. Everything comes from
# this Mac: the System Configuration store (scutil), the interface (ifconfig) and, for Wi-Fi,
# system_profiler. Nothing is sent anywhere.
#
# The shell only collects text; patch.jq turns it into JSON with jq, which escapes whatever it is
# given, so a network service the user named `Desk "LAN"` cannot break the patch.
set -eu

is_ru=0
case ${TOOLSY_LOCALE-} in
ru | ru-*) is_ru=1 ;;
esac

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

wifi_pid=''
wifi_file=''
cleanup() {
    trap - EXIT HUP INT TERM
    [ -z "$wifi_pid" ] || kill "$wifi_pid" 2>/dev/null || true
    [ -z "$wifi_file" ] || rm -f "$wifi_file"
}
trap cleanup EXIT
trap 'cleanup; exit 129' HUP
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

nl='
'
global4='' global6='' dns='' setup='' ipv4cfg='' addresses='' problem=''
iface4='' svc4='' iface6='' svc6='' interface='' service='' hardware=''

# Batch 1: read Global IPv4, IPv6 and DNS in one scutil invocation.
batch1=$(printf 'show State:/Network/Global/IPv4\nshow State:/Network/Global/IPv6\nshow State:/Network/Global/DNS\n' | scutil || true)
idx=0
in_dict=0
while IFS= read -r line; do
    if [ "$in_dict" -eq 0 ]; then
        [ -n "$line" ] || continue
        idx=$((idx + 1))
        case $line in
        '<dictionary> {'*) in_dict=1 ;;
        esac
        continue
    fi
    if [ "$line" = '}' ]; then
        in_dict=0
        continue
    fi
    case $idx in
    1)
        global4="${global4}${line}${nl}"
        trimmed=${line#"${line%%[! ]*}"}
        case $trimmed in
        'PrimaryInterface : '*) [ -n "$iface4" ] || iface4=${trimmed#'PrimaryInterface : '} ;;
        'PrimaryService : '*) [ -n "$svc4" ] || svc4=${trimmed#'PrimaryService : '} ;;
        esac
        ;;
    2)
        global6="${global6}${line}${nl}"
        trimmed=${line#"${line%%[! ]*}"}
        case $trimmed in
        'PrimaryInterface : '*) [ -n "$iface6" ] || iface6=${trimmed#'PrimaryInterface : '} ;;
        'PrimaryService : '*) [ -n "$svc6" ] || svc6=${trimmed#'PrimaryService : '} ;;
        esac
        ;;
    3)
        dns="${dns}${line}${nl}"
        ;;
    esac
done <<EOF
$batch1
EOF

if [ -n "$iface4" ]; then
    interface=$iface4
    service=$svc4
else
    # An IPv6-only network has no IPv4 primary.
    interface=$iface6
    service=$svc6
fi

if [ -n "$interface" ]; then
    # Both go into further queries; anything else is not what the store holds.
    case $interface in
    *[!a-z0-9]*)
        if [ "$is_ru" -eq 1 ]; then
            fail "Неожиданное имя интерфейса «${interface}»"
        else
            fail "Unexpected interface name «${interface}»"
        fi
        ;;
    esac
    case $service in
    *[!A-Za-z0-9._-]* | *..*)
        if [ "$is_ru" -eq 1 ]; then
            fail "Неожиданная сетевая служба «${service}»"
        else
            fail "Unexpected network service «${service}»"
        fi
        ;;
    esac

    # Batch 2: the service as System Settings names it, its hardware and IPv4 configuration method.
    # A VPN that is the primary service may have no interface entry.
    if [ -n "$service" ]; then
        batch2=$(printf 'show Setup:/Network/Service/%s/Interface\nshow Setup:/Network/Service/%s/IPv4\n' "$service" "$service" | scutil || true)
        idx=0
        in_dict=0
        while IFS= read -r line; do
            if [ "$in_dict" -eq 0 ]; then
                [ -n "$line" ] || continue
                idx=$((idx + 1))
                case $line in
                '<dictionary> {'*) in_dict=1 ;;
                esac
                continue
            fi
            if [ "$line" = '}' ]; then
                in_dict=0
                continue
            fi
            case $idx in
            1)
                setup="${setup}${line}${nl}"
                trimmed=${line#"${line%%[! ]*}"}
                case $trimmed in
                'Hardware : '*) [ -n "$hardware" ] || hardware=${trimmed#'Hardware : '} ;;
                esac
                ;;
            2)
                ipv4cfg="${ipv4cfg}${line}${nl}"
                ;;
            esac
        done <<EOF
$batch2
EOF
    fi

    # Without the location permission macOS redacts the Wi-Fi network's name and the access point's
    # address; the rest of the report is readable. Start it before ifconfig so the two overlap.
    if [ "$hardware" = AirPort ]; then
        wifi_file=$(mktemp)
        system_profiler -detailLevel basic SPAirPortDataType -json >"$wifi_file" 2>/dev/null &
        wifi_pid=$!
    fi

    if ! addresses=$(ifconfig "$interface"); then
        if [ "$is_ru" -eq 1 ]; then
            fail "Не удалось прочитать интерфейс $interface"
        else
            fail "Cannot read the interface $interface"
        fi
    fi

    if [ -n "$wifi_pid" ]; then
        if wait "$wifi_pid"; then
            wifi_pid=''
        else
            wifi_pid=''
            rm -f "$wifi_file"
            wifi_file=''
            if [ "$is_ru" -eq 1 ]; then
                problem="Не удалось прочитать данные Wi-Fi: system_profiler завершился с ошибкой."
            else
                problem="Wi-Fi details could not be read: system_profiler failed."
            fi
        fi
    fi
else
    global4='' global6='' dns=''
fi

emit_patch() {
    /usr/bin/jq -c -f "${0%/*}/patch.jq" \
        --arg interface "$interface" --arg global4 "$global4" --arg global6 "$global6" \
        --arg dns "$dns" --arg setup "$setup" --arg ipv4cfg "$ipv4cfg" \
        --arg addresses "$addresses" --arg wifiProblem "$problem" \
        --arg locale "${TOOLSY_LOCALE-}"
}

if [ -n "$wifi_file" ] && [ -s "$wifi_file" ]; then
    if patch=$(emit_patch <"$wifi_file" 2>/dev/null) && [ -n "$patch" ]; then
        printf '%s\n' "$patch"
    else
        if [ "$is_ru" -eq 1 ]; then
            problem="Не удалось прочитать данные Wi-Fi: system_profiler вернул некорректные данные."
        else
            problem="Wi-Fi details could not be read: system_profiler returned invalid data."
        fi
        printf 'null' | emit_patch
    fi
else
    printf 'null' | emit_patch
fi
