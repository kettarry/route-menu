# Appended after health.sh. Serialize manual restarts with all rule transactions.
restart_service() (
    set -eu
    fail() { printf '%s\n' "$1" >&2; exit 1; }
    case "$1" in
        kvas) [ "$kvas_enabled" = 1 ] || fail 'kvas отключён в настройках.'; relative=$kvas_init; runtime=dnsmasq;;
        nfqws) [ "$nf_enabled" = 1 ] || fail 'nfqws отключён в настройках.'; relative=$nf_init; runtime=nfqws;;
        *) fail 'Неизвестная служба.';;
    esac
    service="$etc_dir/$relative"
    safe_relative "$relative" && [ -f "$service" ] && [ -x "$service" ] || fail "На роутере отсутствует $service."
    command -v timeout >/dev/null || fail 'Для ограничения времени перезапуска на роутере требуется timeout.'
    control() { timeout 120 "$service" "$1" </dev/null >/dev/null 2>&1; }
    wait_for_nf_stop() {
        for attempt in 1 2 3 4 5; do
            pidof nfqws >/dev/null 2>&1 || return 0
            sleep 1
        done
        ! pidof nfqws >/dev/null 2>&1
    }
    wait_for_health() {
        for attempt in 1 2 3 4 5; do
            if [ "$("${1}_state")" = running ]; then
                if [ "$1" = nfqws ]; then return 0; fi
                # A changed list can still contain the original daemon (child
                # processes or reordered pidof output). Compare all identities.
                if dns_instances > "$lock/dns-after" && [ -s "$lock/dns-after" ] &&
                    awk 'FILENAME==ARGV[1] {old[$0]=1; next} $0 in old {same=1} END {exit same}' \
                        "$lock/dns-before" "$lock/dns-after"; then return 0; fi
            fi
            sleep 1
        done
        return 1
    }
    restore_running_nf=0
    finish_restart() {
        rc=$?
        trap - EXIT
        trap '' HUP INT TERM
        if [ "$restore_running_nf" = 1 ]; then
            # A failed or interrupted stop can still have sent SIGTERM. Give
            # that process time to leave before attempting a replacement.
            if [ "$(pidof nfqws 2>/dev/null || true)" = "$previous" ]; then wait_for_nf_stop || true; fi
            if ! pidof nfqws >/dev/null 2>&1; then control start || true; fi
            if [ "$(nfqws_state)" = running ] || wait_for_health nfqws; then
                echo 'После ошибки подтверждена работа nfqws.' >&2
            else
                echo 'Не удалось восстановить работу nfqws. Проверьте службу на роутере.' >&2
            fi
        fi
        rm -f "$lock/owner" "$lock/dns-before" "$lock/dns-after"
        rmdir "$lock"
        exit "$rc"
    }

    umask 077
    lock=/tmp/routemenu-lists.lock
    mkdir "$lock" 2>/dev/null || fail 'На роутере идёт другая операция RouteMenu. Повторите после её завершения.'
    trap finish_restart EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s\n' "$$" > "$lock/owner"
    previous=$(pidof "$runtime" 2>/dev/null || true)
    if [ "$1" = nfqws ]; then
        case "$previous" in
            *[!0-9]*) fail 'Обнаружено несколько процессов nfqws. Проверьте службу на роутере.';;
            '') ;;
            *)
                restore_running_nf=1
                control stop || fail 'Команда остановки nfqws завершилась ошибкой.'
                wait_for_nf_stop || fail 'Не удалось подтвердить остановку nfqws.'
                ;;
        esac
        control start || fail 'Команда запуска nfqws завершилась ошибкой.'
    else
        : > "$lock/dns-before"
        if [ -n "$previous" ]; then
            dns_instances > "$lock/dns-before" && [ -s "$lock/dns-before" ] ||
                fail 'Не удалось определить исходные процессы dnsmasq.'
        fi
        control restart || fail 'Команда перезапуска kvas не завершилась успешно. Проверьте его состояние.'
    fi
    wait_for_health "$1" || fail 'Не удалось подтвердить перезапуск. Проверьте состояние службы.'
    restore_running_nf=0
    echo OK
)
