#!/bin/sh
# Focus Timer's commands; $1 names one.
#
# The timer is three settings, so it survives quitting Toolsy: `phase` (work or break), `endsAt`
# (when the running phase ends, in Unix seconds; 0 while stopped) and `pausedLeft` (seconds left
# in a paused phase; 0 when the phase has not started). Time left is always worked out from the
# wall clock, never by counting ticks, so it stays right across sleep and restarts.
#
# Every command first settles the phases that ended meanwhile. That is deterministic (a break
# starts exactly when its work phase ended), so the service and the commands that may settle the
# same ending at once report the same patch, and the repeated notification is dropped by Toolsy.
#
# Patches only contain validated integers, fixed identifiers and static localized strings, so they
# are emitted directly with printf without spawning external tools.
set -eu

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

work=${TOOLSY_STATE_workMinutes-}
rest=${TOOLSY_STATE_breakMinutes-}
phase=${TOOLSY_STATE_phase-}
ends=${TOOLSY_STATE_endsAt-}
paused=${TOOLSY_STATE_pausedLeft-}
running=${TOOLSY_STATE_enabled-false}
require_whole "$work" 1 180 "Work" "Работа"
require_whole "$rest" 1 60 "Break" "Перерыв"
require_whole "$ends" 0 9999999999 "End of the phase" "Конец этапа"
require_whole "$paused" 0 10800 "Time left" "Осталось"
case $phase in
work | break) ;;
*)
    if [ "$is_ru" -eq 1 ]; then
        fail "Неизвестный этап «${phase}»"
    else
        fail "Unknown phase «${phase}»"
    fi
    ;;
esac
# Stopped means no end: a paused phase keeps its time left in pausedLeft instead.
if [ "$running" != true ] || [ "$ends" -eq 0 ]; then running=false ends=0; fi
now=0
if [ "$running" = true ] || [ "${1-}" = start ]; then
    now=$(date +%s)
fi

phase_length() {
    if [ "$phase" = work ]; then total=$((work * 60)); else total=$((rest * 60)); fi
}

# Moves through the phases that ended by now. Work is followed by a break; after the break the
# timer stops, ready for the next work phase. Sets `settled` to the last phase that ended.
settled=
settle() {
    while [ "$running" = true ] && [ "$now" -ge "$ends" ]; do
        if [ "$phase" = work ]; then
            phase=break ends=$((ends + rest * 60)) settled=work
        else
            phase=work ends=0 paused=0 running=false settled=break
        fi
    done
}

# Prints the whole patch: the timer's settings, the switch, and what the page shows.
emit() {
    phase_length
    if [ "$running" = true ]; then
        left=$((ends - now))
    elif [ "$paused" -gt 0 ]; then
        left=$paused
    else
        left=$total
    fi
    progress=$((100 * (total - left) / total))
    [ "$progress" -ge 0 ] || progress=0
    if [ "$left" -ge 3600 ]; then
        h=$((left / 3600))
        m=$((left % 3600 / 60))
        s=$((left % 60))
        [ "$m" -ge 10 ] || m="0$m"
        [ "$s" -ge 10 ] || s="0$s"
        clock="$h:$m:$s"
    else
        m=$((left / 60))
        s=$((left % 60))
        [ "$m" -ge 10 ] || m="0$m"
        [ "$s" -ge 10 ] || s="0$s"
        clock="$m:$s"
    fi
    if [ "$phase" = work ]; then
        if [ "$is_ru" -eq 1 ]; then name="Работа"; else name="Work"; fi
    else
        if [ "$is_ru" -eq 1 ]; then name="Перерыв"; else name="Break"; fi
    fi
    if [ "$running" = true ]; then
        status="$name · $clock" level=ok
    elif [ "$paused" -gt 0 ]; then
        if [ "$is_ru" -eq 1 ]; then
            status="Пауза · $name $clock"
        else
            status="Paused · $name $clock"
        fi
        level=warn
    else
        if [ "$is_ru" -eq 1 ]; then status="Готов к запуску"; else status="Ready to start"; fi
        level=off
    fi
    if [ "$settled" = work ]; then
        if [ "$is_ru" -eq 1 ]; then
            notify=',"notify":{"title":"Пора отдохнуть","body":"Работа завершена. Отдохните '"$rest"' мин."}'
        else
            notify=',"notify":{"title":"Time for a break","body":"Work phase done. Take '"$rest"' min."}'
        fi
    elif [ "$settled" = break ]; then
        if [ "$is_ru" -eq 1 ]; then
            notify=',"notify":{"title":"Перерыв окончен","body":"Начните следующий этап работы, когда будете готовы."}'
        else
            notify=',"notify":{"title":"Break is over","body":"Start the next work phase when you are ready."}'
        fi
    else
        notify=
    fi
    printf '{"phase":"%s","endsAt":%d,"pausedLeft":%d,"enabled":%s,"left":%d,"progress":%d,"clock":"%s","phaseName":"%s","status":"%s","level":"%s"%s}\n' \
        "$phase" "$ends" "$paused" "$running" "$left" "$progress" "$clock" "$name" "$status" "$level" "$notify"
}

settle
case ${1-} in
start) # The main switch and the Start button: resumes a paused phase or starts a new one.
    if [ "$running" = false ]; then
        if [ "$paused" -gt 0 ]; then
            ends=$((now + paused))
        else
            phase_length
            ends=$((now + total))
        fi
        paused=0 running=true
    fi
    emit
    ;;
pause) # The main switch and the Pause button.
    if [ "$running" = true ]; then
        paused=$((ends - now)) ends=0 running=false
    fi
    emit
    ;;
reset) # Back to the start of a work phase.
    phase=work ends=0 paused=0 running=false
    emit
    ;;
show) # Refresh, and the wake event: a phase that ended during sleep is settled at once.
    emit
    ;;
wait) # The service: sleeps until the running phase ends, then reports and notifies.
    while :; do
        [ -z "$settled" ] || emit
        # The cycle is complete: exiting with status 0 switches the mod off.
        [ "$running" = true ] || exit 0
        # Sleep of the Mac may stretch this; the wake event settles that phase on time instead.
        sleep $((ends - now))
        now=$(date +%s) settled=
        settle
    done
    ;;
*)
    if [ "$is_ru" -eq 1 ]; then
        fail "Неизвестная команда «${1-}»"
    else
        fail "Unknown command «${1-}»"
    fi
    ;;
esac
