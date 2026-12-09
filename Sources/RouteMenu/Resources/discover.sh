# Inspect the selected configuration root. Prefer the configured path; pick a
# fallback only when a single matching regular file or directory exists.
set -eu
export LC_ALL=C
cd "$etc_dir" || exit 1
select_path() (
    kind=$1; preferred=$2; shift 2
    matches() {
        safe_relative "$1" && case "$kind" in
            service) [ -f "$1" ] && [ -x "$1" ];;
            file) [ -f "$1" ] && [ -r "$1" ];;
            directory) safe_relative "$1/$include_dir" && safe_relative "$1/$exclude_dir" && [ -d "$1" ] && [ -d "$1/$include_dir" ] && [ -d "$1/$exclude_dir" ];;
        esac
    }
    if matches "$preferred"; then printf '%s\n' "$preferred"; exit; fi
    candidate=''
    for path do
        matches "$path" || continue
        if [ -n "$candidate" ] && [ "$path" != "$candidate" ]; then
            echo "Поиск обнаружил несколько вариантов для $preferred. Укажите путь вручную." >&2
            exit 1
        fi
        candidate=$path
    done
    printf '%s\n' "${candidate:-$preferred}"
)
kvas_init=$(select_path service "$kvas_init" init.d/S[0-9][0-9]kvas)
dns_init=$(select_path service "$dns_init" init.d/S[0-9][0-9]dnsmasq)
nf_init=$(select_path service "$nf_init" init.d/S[0-9][0-9]nfqws)
kvas_list=$(select_path file "$kvas_list" hosts.list kvas/hosts.list)
derived=$(select_path file "$derived" dnsmasq.d/kvas.dnsmasq */dnsmasq.d/kvas.dnsmasq)
extra=$(select_path file "$extra" kvas.dnsmasq kvas/kvas.dnsmasq)
nf_dir=$(select_path directory "$nf_dir" *)
kvas_enabled=0
nf_enabled=0
if safe_relative "$kvas_init" && safe_relative "$kvas_list" && safe_relative "$derived" &&
    [ -x "$kvas_init" ] && [ -f "$kvas_list" ] && [ -f "$derived" ]; then kvas_enabled=1; fi
if safe_relative "$nf_init" && safe_relative "$nf_dir/$include_dir" && safe_relative "$nf_dir/$exclude_dir" &&
    [ -x "$nf_init" ] && [ -d "$nf_dir/$include_dir" ] && [ -d "$nf_dir/$exclude_dir" ]; then nf_enabled=1; fi
printf 'kvas_enabled\t%s\nnf_enabled\t%s\nkvas_init\t%s\ndns_init\t%s\nnf_init\t%s\n' \
    "$kvas_enabled" "$nf_enabled" "$kvas_init" "$dns_init" "$nf_init"
printf 'kvas_list\t%s\nderived\t%s\nextra\t%s\nnf_dir\t%s\n' "$kvas_list" "$derived" "$extra" "$nf_dir"
