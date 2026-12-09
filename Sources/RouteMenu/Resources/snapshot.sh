# Common to inspection and apply. Only domain lists and active list flags leave the router.
set -eu
export LC_ALL=C
cd "$etc_dir"
lock=/tmp/routemenu-lists.lock
bad() { printf '%s\n' "$*" >&2; exit 1; }
regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
digest() { sha256sum "$1" | cut -d' ' -f1; }

# Stable per-profile bindings. Mark even a profile with no hostlist so a changed
# --new layout is observable. Process credentials and unrelated flags stay private.
nf_bindings() {
  binding_pid=$1
  [ -r "/proc/$binding_pid/cmdline" ] || return 1
  binding_rows=$(tr '\000' '\n' < "/proc/$binding_pid/cmdline" | awk '
    BEGIN {profile=1; print profile, ":"}
    waiting {print profile, which "=" $0; waiting=0; next}
    /^--new$/ {profile++; print profile, ":"; next}
    /^--(hostlist|hostlist-auto|hostlist-exclude)$/ {waiting=1; which=$0; next}
    /^--(hostlist|hostlist-auto|hostlist-exclude)=/ {print profile, $0; next}
    /^--hostlist-(domains|exclude-domains)(=|$)/ {invalid=1}
    END {exit (!NR||waiting||invalid)}
  ') || return 1
  printf '%s\n' "$binding_rows" | sort -u
}

# Paths in the wire format identify the role independently of the physical
# filename. A configured directory or file may never redirect through a link.
physical_path() {
  case "$1" in
    hosts.list) printf '%s\n' "$kvas_list";;
    nfqws/include/*) printf '%s/%s/%s\n' "$nf_dir" "$include_dir" "${1##*/}";;
    nfqws/exclude/*) printf '%s/%s/%s\n' "$nf_dir" "$exclude_dir" "${1##*/}";;
    nfqws/*) printf '%s/%s\n' "$nf_dir" "${1##*/}";;
    *) return 1;;
  esac
}
snapshot() (
  pid=''
  if [ "$nf_enabled" = 1 ]; then
    for dir in "$nf_dir" "$nf_dir/$include_dir" "$nf_dir/$exclude_dir"; do
      [ -d "$dir" ] && safe_relative "$dir" || bad "Недоступен каталог $dir."
    done
    pid=$(pidof nfqws || true)
  fi
  bindings=''
  flags=''
  if [ -n "$pid" ]; then
    case "$pid" in *[!0-9]*) bad 'Обнаружено несколько процессов nfqws.';; esac
    bindings=$(nf_bindings "$pid") || bad 'Недоступные или неподдерживаемые параметры hostlist nfqws.'
    flags=$(printf '%s\n' "$bindings" | awk '$2!=":" {sub(/^[0-9]+ /,"");print}' )
  fi
  printf 'layout\t%s\n' "$layout_id" || return 1
  printf 'profiles\t%s\n' "$(printf '%s\n' "$bindings" | sha256sum | cut -d' ' -f1)" || return 1

  read_file() {
    logical=$1
    real=$(physical_path "$logical") || return 1
    regular "$real" && safe_relative "$real" || bad "Недоступен обычный файл $real."
    direction=0
    if [ "$logical" = hosts.list ]; then
      if pidof dnsmasq >/dev/null && regular "$derived" && safe_relative "$derived"; then direction=1; fi
    else
      if printf '%s\n' "$flags" | grep -Fqx -e "--hostlist=$etc_dir/$real"; then direction=i; fi
      if printf '%s\n' "$flags" | grep -Fqx -e "--hostlist-auto=$etc_dir/$real"; then direction=a; fi
      if printf '%s\n' "$flags" | grep -Fqx -e "--hostlist-exclude=$etc_dir/$real"; then
        case "$direction" in i) direction=b;; a) direction=x;; *) direction=e;; esac
      fi
    fi
    body=$(base64 < "$real") || bad "Ошибка чтения $real."
    printf '%s\t%s\t' "$direction" "$logical" || return 1
    printf '%s' "$body" | tr -d '\n\r' || return 1
    printf '\n' || return 1
  }

  if [ "$kvas_enabled" = 1 ]; then read_file hosts.list || return 1; fi
  if [ "$nf_enabled" = 1 ]; then
    # Active flat lists can have vendor-specific names. Also retain the
    # standard inactive files for duplicate checks whenever they exist.
    active_paths() {
      while IFS= read -r opt; do
        [ -n "$opt" ] || continue
        absolute=${opt#*=}
        case "$absolute" in "$etc_dir/$nf_dir/"*) rel=${absolute#"$etc_dir/$nf_dir/"};;
          *) bad "Активный hostlist за пределами $etc_dir/$nf_dir.";; esac
        case "$rel" in "$include_dir/"*|"$exclude_dir/"*) leaf=${rel#*/};;
          *.list) leaf=$rel;; *) bad 'Неподдерживаемый активный файл nfqws.';; esac
        case "$leaf" in ''|.*|*[!a-zA-Z0-9._-]*) bad 'Небезопасное имя активного списка nfqws.';; esac
        regular "$nf_dir/$rel" || bad 'Активный список недоступен.'
        case "$rel" in */*) ;; *) printf '%s\n' "$rel";; esac
      done
    }
    flat=$(printf '%s\n' "$flags" | active_paths) || return 1
    flat=$(printf '%s\n' user.list auto.list exclude.list "$flat" | sort -u)
    for leaf in $flat; do
      [ -e "$nf_dir/$leaf" ] || [ -L "$nf_dir/$leaf" ] || continue
      read_file "nfqws/$leaf" || return 1
    done
    for group in include exclude; do
      if [ "$group" = include ]; then dir=$include_dir; else dir=$exclude_dir; fi
      for real in "$nf_dir/$dir"/*; do
        [ -e "$real" ] || [ -L "$real" ] || continue
        leaf=${real##*/}
        case "$leaf" in ''|.*|*[!a-zA-Z0-9._-]*) bad 'Неподдерживаемое имя файла списка.';; esac
        read_file "nfqws/$group/$leaf" || return 1
      done
    done
  fi
  printf 'end\n'
)

# Public reads acquire the same lock as mutations. Stage the complete response
# before sending bytes, so a failed scan cannot populate the local cache.
snapshot_when_idle() {
  umask 077
  interrupted=0
  trap 'interrupted=1' HUP INT TERM
  mkdir "$lock" 2>/dev/null || bad 'На роутере уже идёт операция со списками. Обновите список после её завершения.'
  trap 'rm -f "$lock/snapshot" "$lock/owner"; rmdir "$lock"' EXIT
  trap 'exit 1' HUP INT TERM PIPE
  [ "$interrupted" = 0 ] || exit 1
  printf '%s\n' "$$" > "$lock/owner"
  snapshot > "$lock/snapshot" || bad 'Не удалось прочитать списки.'
  cat "$lock/snapshot"
}
