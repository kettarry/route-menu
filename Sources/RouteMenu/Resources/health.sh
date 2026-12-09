# Fixed, read-only probes for the Entware dnsmasq and nfqws adapter.
export LC_ALL=C

cpu_sample() {
    awk '$1 == "cpu" && NF >= 5 {
        for (i=2; i<=9 && i<=NF; i++) {
            if ($i !~ /^[0-9]+$/) exit 1
            total += $i
        }
        printf "%.0f %.0f\n", total, $5 + $6
        exit
    }' /proc/stat 2>/dev/null
}

memory_sample() {
    awk '$2 ~ /^[0-9]+$/ && $3 == "kB" { v[$1] = $2 }
        END {
            total = v["MemTotal:"]
            if ("MemAvailable:" in v) available = v["MemAvailable:"]
            else if ("MemFree:" in v && "Buffers:" in v && "Cached:" in v)
                available = v["MemFree:"] + v["Buffers:"] + v["Cached:"] + v["SReclaimable:"] - v["Shmem:"]
            else exit 1
            if (total <= 0 || available < 0 || available > total) exit 1
            printf "%.0f %.0f\n", total - available, total
        }' /proc/meminfo 2>/dev/null
}

# kvas is an initializer. The supported runtime consists of dnsmasq
# with the generated configuration and the unblock ipset.
kvas_state() (
    [ "$kvas_enabled" = 1 ] && safe_relative "$kvas_init" && safe_relative "$derived" && [ -x "$etc_dir/$kvas_init" ] && [ -f "$etc_dir/$derived" ] &&
        command -v pidof >/dev/null && command -v ipset >/dev/null || { echo unknown; exit; }
    pidof dnsmasq >/dev/null 2>&1 || { echo stopped; exit; }
    sets=$(ipset list -n 2>/dev/null) || { echo unknown; exit; }
    if printf '%s\n' "$sets" | grep -Fxq -e "$kvas_set"; then echo running; else echo unknown; fi
)

nfqws_state() (
    [ "$nf_enabled" = 1 ] && safe_relative "$nf_init" && [ -x "$etc_dir/$nf_init" ] && command -v pidof >/dev/null || { echo unknown; exit; }
    pid=$(pidof nfqws 2>/dev/null) || { echo stopped; exit; }
    case "$pid" in ''|*[!0-9]*) echo unknown; exit;; esac
    [ "$pid" = "$(cat "$nf_pid" 2>/dev/null)" ] &&
        [ -r "/proc/$pid/cmdline" ] && [ -r /proc/net/netfilter/nfnetlink_queue ] || { echo unknown; exit; }
    q=$(tr '\000' '\n' < "/proc/$pid/cmdline" | sed -n 's/^--qnum=//p')
    case "$q" in ''|*[!0-9]*) echo unknown; exit;; esac
    if awk -v q="$q" '$1==q {found=1} END {exit !found}' /proc/net/netfilter/nfnetlink_queue; then
        echo running
    else
        echo unknown
    fi
)

internet_state() (
    command -v ping >/dev/null || { echo unknown; exit; }
    missing=0
    for target in 1.1.1.1 8.8.8.8; do
        if ping -c 1 -W 2 "$target" >/dev/null 2>&1; then echo reachable; exit; else
            [ "$?" = 1 ] || missing=1
        fi
    done
    if [ "$missing" = 1 ]; then echo unknown; else echo unreachable; fi
)

read_health() (
    before=$(cpu_sample)
    sleep 1
    after=$(cpu_sample)
    cpu=$(printf '%s\n' "$before" "$after" | awk '
        NF != 2 {invalid=1}
        NR==1 {total=$1; idle=$2}
        NR==2 {dt=$1-total; di=$2-idle}
        END {if (!invalid && NR==2 && dt>0 && di>=0 && di<=dt) printf "%.0f", 100*(dt-di)/dt; else print "-"}')
    mem=$(memory_sample) || mem='- -'
    printf 'HEALTH1 %s %s %s %s %s\n' "$cpu" "$mem" "$(internet_state)" "$(kvas_state)" "$(nfqws_state)"
)
