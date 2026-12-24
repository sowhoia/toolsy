#!/bin/sh
# Keep Awake's commands; $1 names one. The service holds a caffeinate assertion; everything else
# keeps `until`, the moment the hold ends, which is a setting so that it survives a restart of Toolsy.
set -eu

# Patches only contain validated integers, booleans and static localized strings, so they are
# emitted directly with printf without spawning external tools.

is_ru=0
case ${TOOLSY_LOCALE-} in
ru | ru-*) is_ru=1 ;;
esac

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

# require_whole VALUE MIN MAX EN_NAME RU_NAME: fails unless VALUE is a whole number between MIN and MAX.
require_whole() {
    case $1 in
    '' | 0?* | *[!0-9]* | ???????????*)
        if [ "$is_ru" -eq 1 ]; then
            fail "$5: ожидается целое число, получено «$1»"
        else
            fail "$4: expected a whole number, got «$1»"
        fi
        ;;
    esac
    if [ "$1" -lt "$2" ] || [ "$1" -gt "$3" ]; then
        if [ "$is_ru" -eq 1 ]; then
            fail "$5: ожидается от $2 до $3, получено $1"
        else
            fail "$4: expected $2 to $3, got $1"
        fi
    fi
}

# set_minutes_text SECONDS: sets $minutes_text to a time left in whole minutes, rounded up: "5 min", "1 h 05 min".
set_minutes_text() {
    minutes=$((($1 + 59) / 60))
    if [ "$minutes" -lt 60 ]; then
        if [ "$is_ru" -eq 1 ]; then
            minutes_text="$minutes мин"
        else
            minutes_text="$minutes min"
        fi
    else
        hours=$((minutes / 60))
        rem=$((minutes % 60))
        [ "$rem" -ge 10 ] || rem="0$rem"
        if [ "$is_ru" -eq 1 ]; then
            minutes_text="$hours ч $rem мин"
        else
            minutes_text="$hours h $rem min"
        fi
    fi
}

# Minutes to stay awake after switching on; 0 means until switched off.
duration=${TOOLSY_STATE_duration-}
# When the hold ends, in Unix seconds; 0 while it is off or has no end.
until=${TOOLSY_STATE_until-}
display=${TOOLSY_STATE_display-}
require_whole "$duration" 0 1440 "Duration" "Длительность"
require_whole "$until" 0 9999999999 "End time" "Время окончания"
case $display in
true | false) ;;
*)
    if [ "$is_ru" -eq 1 ]; then
        fail "Не выключать дисплей: ожидается true или false, получено «${display}»"
    else
        fail "Keep the display on: expected true or false, got «${display}»"
    fi
    ;;
esac

now=0
# report ON END: the patch for a hold switched ON (true/false) that ends at END. It sets `enabled`
# itself, so the buttons that run these commands switch the mod like its main switch does.
report() {
    if [ "$1" = false ]; then
        if [ "$is_ru" -eq 1 ]; then status="Выключено"; else status="Off"; fi
        level=off
    elif [ "$2" -eq 0 ]; then
        if [ "$is_ru" -eq 1 ]; then status="Включено"; else status="On"; fi
        level=ok
    else
        set_minutes_text $(($2 - now))
        if [ "$is_ru" -eq 1 ]; then
            status="Ещё $minutes_text"
        else
            status="$minutes_text left"
        fi
        level=ok
    fi
    printf '{"enabled":%s,"until":%d,"status":"%s","level":"%s"}\n' "$1" "$2" "$status" "$level"
}

# Sets $end to the end of a hold started now.
set_end_from_now() {
    if [ "$duration" -eq 0 ]; then
        end=0
    else
        now=$(date +%s)
        end=$((now + duration * 60))
    fi
}

case ${1-} in
start) # The main switch and the Turn On button.
    set_end_from_now
    report true "$end"
    ;;
stop) # The main switch and the Turn Off button.
    report false 0
    ;;
retime) # A new duration chosen while on counts from now; while off it applies at the next start.
    [ "${TOOLSY_STATE_enabled-}" = true ] || exit 0
    set_end_from_now
    report true "$end"
    ;;
status) # Refresh and wake: caffeinate's own timer may not count time the Mac sleeps, so a hold
    # whose end passed during sleep is switched off here.
    if [ "${TOOLSY_STATE_enabled-}" != true ]; then
        report false 0
    elif [ "$until" -ne 0 ]; then
        now=$(date +%s)
        if [ "$now" -ge "$until" ]; then
            report false 0
        else
            report true "$until"
        fi
    else
        report true 0
    fi
    ;;
hold) # The service. Toolsy restarts it when a setting changes and when it starts with the mod on.
    if ! command -v caffeinate >/dev/null; then
        if [ "$is_ru" -eq 1 ]; then
            fail "В /usr/bin нет caffeinate. Переустановите macOS, чтобы вернуть его."
        else
            fail "caffeinate is missing from /usr/bin. Reinstall macOS to restore it."
        fi
    fi
    # -i keeps the Mac from idle sleep, -d the display from sleeping as well.
    flags=-i
    [ "$display" = false ] || flags=-di
    [ "$until" -ne 0 ] || exec caffeinate "$flags"
    now=$(date +%s)
    # Exiting with status 0 switches the mod off: the end passed while Toolsy was not running.
    [ "$now" -lt "$until" ] || exit 0
    # caffeinate exits with status 0 when its timeout ends, which switches the mod off.
    exec caffeinate "$flags" -t $((until - now))
    ;;
*)
    if [ "$is_ru" -eq 1 ]; then
        fail "Неизвестная команда «${1-}»"
    else
        fail "Unknown command «${1-}»"
    fi
    ;;
esac
