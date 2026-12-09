# Inputs are derived from a verified snapshot; no list text is evaluated.
operation=${operation:-append}
case "$operation" in append|remove|remove_list) ;; *) bad 'Неизвестная операция.';; esac
if [ "$operation" = remove_list ]; then
  case "$destination" in nfqws/include/*|nfqws/exclude/*) ;; *) bad 'Удалить целиком можно только файл группы nfqws.';; esac
fi
case "$destination" in
  hosts.list) target=kvas;;
  nfqws/*)
    if [ "$operation" = append ]; then
      case "$destination" in nfqws/include/routemenu-*|nfqws/exclude/routemenu-*) ;; *) bad 'Недопустимый путь списка.';; esac
    fi
    rel=${destination#nfqws/}
    case "$rel" in include/*|exclude/*) leaf=${rel#*/};; *.list) leaf=$rel;; *) bad 'Недопустимый путь списка.';; esac
    case "$leaf" in ''|.*|*[!a-zA-Z0-9._-]*) bad 'Недопустимое имя списка.';; esac
    target=nfqws;;
  *) bad 'Недопустимый путь списка.';;
esac
logical=$destination
case "$target" in
  kvas) [ "$kvas_enabled" = 1 ] || bad 'kvas отключён в настройках.';;
  nfqws) [ "$nf_enabled" = 1 ] || bad 'nfqws отключён в настройках.';;
esac
destination=$(physical_path "$logical") || bad 'Недопустимый путь списка.'
safe_relative "$destination" || bad 'Целевой путь содержит символическую ссылку.'
umask 077
state=.routemenu
[ ! -L "$state" ] || bad 'Каталог резервных копий является ссылкой.'
mkdir -p "$state"
# A directory survives abnormal termination on purpose: its owner and backup
# identify an interrupted transaction. /tmp is cleared when the router reboots.
mkdir "$lock" 2>/dev/null || bad "Другая операция с правилами не завершена. Проверьте $lock."
stage=''
backup=''
installed=0
done_ok=0
foreign_dns=0
dns_preflight=0
dns_bound=0
dns_unverified=0
had_file=0
action=reload
stopping=0
svc="$etc_dir/$nf_init"
dns_service="$etc_dir/$dns_init"
nf_healthy() {
  actual=$(pidof nfqws) || return 1
  case "$actual" in ''|*[!0-9]*) return 1;; esac
  [ "$actual" = "$(cat "$nf_pid")" ] &&
    queue=$(tr '\000' '\n' < "/proc/$actual/cmdline" | sed -n 's/^--qnum=//p') &&
    "$svc" status >/dev/null 2>&1 || return 1
  case "$queue" in ''|*[!0-9]*) return 1;; esac
  awk -v q="$queue" '$1==q {found=1} END{exit !found}' /proc/net/netfilter/nfnetlink_queue
}
nf_stop() {
  "$svc" stop >/dev/null 2>&1 || return 1
  # The installed init script sends SIGTERM and unlinks the pidfile before
  # the process necessarily exits. Observe the actual stop before starting.
  for attempt in 1 2 3 4 5; do
    pidof nfqws >/dev/null || return 0
    sleep 1
  done
  ! pidof nfqws >/dev/null
}
case "$logical" in nfqws/exclude/*) flag=--hostlist-exclude;; *) flag=--hostlist;; esac
binding="$flag=$etc_dir/$destination"
nf_manifest() { nf_bindings "$(pidof nfqws)"; }
has_binding() { awk -v binding="$binding" '$2==binding {found=1} END {exit !found}' "$1"; }
# For a new list, existing bindings must stay in exactly the same profiles.
nf_applied() {
  nf_manifest > "$stage/bindings.after" || return 1
  if [ "$operation" = remove_list ]; then
    cmp "$stage/bindings.expected" "$stage/bindings.after" >/dev/null
    return
  fi
  if [ "$operation" = remove ]; then
    cmp "$backup/bindings" "$stage/bindings.after" >/dev/null
    return
  fi
  has_binding "$stage/bindings.after" || return 1
  if [ "$action" = reload ]; then
    cmp "$backup/bindings" "$stage/bindings.after" >/dev/null
  else
    awk -v binding="$binding" '$2!=binding' "$stage/bindings.after" > "$stage/bindings.original"
    cmp "$backup/bindings" "$stage/bindings.original" >/dev/null
  fi
}
# The installed Kvas updater regenerates ipset= directives and appends matching
# server= entries. Unknown content or a replaced prefix belongs to another writer.
dns_owned() {
  regular "$extra" && regular "$derived" || return 1
  baseline="$backup/side"
  if ! head -c "$(wc -c < "$baseline")" "$extra" | cmp - "$baseline" >/dev/null; then
    baseline="$stage/side-installed"
    regular "$baseline" && head -c "$(wc -c < "$baseline")" "$extra" | cmp - "$baseline" >/dev/null || return 1
  fi
  awk -v setname="$kvas_set" -v serveraddr="$dns_server" '
    function allow(line, server) {
      generated[line]=1
      if (line ~ /^ipset=/ && substr(line,length(line)-length(setname)) == "/" setname) {
        server=line; sub(/^ipset=/,"server=",server); server=substr(server,1,length(server)-length(setname)) serveraddr; side[server]=1
      }
    }
    FILENAME==ARGV[1] {allow($0); next}
    FILENAME==ARGV[2] {
      n=split(substr($0,2),a,/[.]/); pattern=a[1]
      for(i=2;i<=n;i++) pattern=pattern sprintf("%c.",92) a[i]
      allow("ipset=/:.*" pattern ":/" setname); next
    }
    FILENAME==ARGV[3] {if (!($0 in generated)) bad=1; next}
    FILENAME==ARGV[4] {original=FNR; next}
    FNR>original && !($0 in side) {bad=1}
    END {exit bad}
  ' "$backup/generated" "$stage/requested" "$derived" "$baseline" "$extra"
}
save_dns_conflict() {
  regular "$derived" && cp -p "$derived" "$backup/observed-generated"
  regular "$extra" && cp -p "$extra" "$backup/observed-side"
  echo "Обнаружено стороннее изменение DNS. Файлы оставлены на месте. Копии в $etc_dir/$backup." >&2
  return 1
}
update_kvas() {
  # Calling the installed updater directly avoids the destructive normalization
  # of hosts.list performed by the CLI dispatcher before each kvas command.
  "$kvas_update" </dev/null >/dev/null 2>&1 && pidof dnsmasq >/dev/null
}
# The supported updater appends a server= line for each generated ipset
# directive on each run. Presence in the old prefix cannot establish that
# the selected file is the one the updater uses.
dns_append_matches() {
  before=$1; after=$2; generated=$3
  head -c "$(wc -c < "$before")" "$after" | cmp - "$before" >/dev/null || return 1
  awk -v setname="$kvas_set" -v serveraddr="$dns_server" -v bound="$dns_bound" '
    FILENAME==ARGV[1] {original=FNR; next}
    FILENAME==ARGV[2] {
      if ($0 ~ /^[[:space:]]*(#|$)/) next
      if ($0 !~ /^ipset=\// || substr($0,length($0)-length(setname)) != "/" setname) exit 1
      mapped=substr($0,1,length($0)-length(setname)) serveraddr
      sub(/^ipset=/,"server=",mapped); needed[mapped]=1; count++; next
    }
    FNR>original {delete needed[$0]}
    END {
      for (missing in needed) exit 1
      if (!count && !bound) exit 1
    }
  ' "$before" "$generated" "$after"
}
restore_dns_files() {
  for pair in "$derived:generated" "$extra:side"; do
    file=${pair%:*}; saved=${pair#*:}
    cp -p "$backup/$saved" "$stage/restore" && mv -f "$stage/restore" "$file" || return 1
  done
}
restart_dns() {
  if [ "$operation" = append ]; then
    "$dns_service" restart >/dev/null 2>&1 && pidof dnsmasq >/dev/null
    return
  fi
  : > "$stage/dns-before"
  if pidof dnsmasq >/dev/null; then
    dns_instances > "$stage/dns-before" && [ -s "$stage/dns-before" ] || return 1
  fi
  "$dns_service" restart >/dev/null 2>&1 || return 1
  dns_instances > "$stage/dns-after" && [ -s "$stage/dns-after" ] || return 1
  # rc.func can mask a failed stop if start sees the old daemon still running.
  awk 'FILENAME==ARGV[1] {old[$0]=1; next} $0 in old {same=1} END {exit same}' "$stage/dns-before" "$stage/dns-after"
}
rollback() {
  if [ "$stopping" = 1 ]; then
    # A failed start may already have launched a daemon with the edited list.
    # Quiesce it before restoring the old inode. finish restarts and verifies.
    if pidof nfqws >/dev/null; then
      if ! nf_stop; then
        [ "$operation" = remove_list ] || return 1
        # The daemon could not be quiesced. Reattach the saved group if its
        # name is free, while reporting that its runtime could not be verified.
        recovery_stop_failed=1
      fi
    else
      "$svc" firewall_stop >/dev/null 2>&1 || { [ "$operation" = remove_list ] || return 1; recovery_stop_failed=1; }
    fi
  fi
  if [ "$operation" = remove_list ]; then
    # The moved inode is the file observed at removal, even if an external
    # writer won the race with mv. Restore its directory entry without clobber.
    if [ -e "$removed" ] || [ -L "$removed" ]; then
      regular "$removed" && safe_relative "$destination" || return 1
      # Keep the original basename. ln into the parent directory will fail
      # atomically if *any* replacement exists, including a symlink or directory.
      ln "$removed" "${destination%/*}" || return 1
    fi
    [ "${recovery_stop_failed:-0}" = 0 ] && regular "$destination" && [ "$stage/source" -ef "$destination" ] &&
      [ "$(digest "$destination")" = "$old_hash" ]
    return
  fi
  # Never overwrite a third-party change made during service activation.
  if [ "$had_file" = 1 ] && regular "$destination" && [ "$(digest "$destination")" = "$old_hash" ]; then return 0; fi
  if [ "$had_file" = 0 ] && [ ! -e "$destination" ] && [ ! -L "$destination" ]; then return 0; fi
  if [ "$had_file" = 0 ] && ! [ "$stage/new" -ef "$destination" ]; then return 0; fi
  regular "$destination" && [ "$(digest "$destination")" = "$new_hash" ] || return 1
  if [ "$had_file" = 1 ]; then
    cp -p "$backup/original" "$stage/restore" && mv -f "$stage/restore" "$destination" || return 1
  else
    rm "$destination" || return 1
  fi
  if [ "$target" = kvas ]; then
    # Rebuild runtime state with old hosts, then restore this installation's
    # append-only DNS side file and generated config to their original bytes.
    if [ "$foreign_dns" = 1 ] || ! dns_owned; then save_dns_conflict; return 1; fi
    runtime_ok=1
    cp -p "$extra" "$stage/side-before-recovery" || return 1
    update_kvas || runtime_ok=0
    if ! dns_owned; then save_dns_conflict; return 1; fi
    cmp "$backup/generated" "$derived" >/dev/null &&
      dns_append_matches "$stage/side-before-recovery" "$extra" "$derived" || runtime_ok=0
    restore_dns_files || return 1
    restart_dns || return 1
    [ "$runtime_ok" = 1 ] || return 1
  elif [ "$stopping" = 0 ]; then
    if pidof nfqws >/dev/null; then
      "$svc" "$action" >/dev/null 2>&1 || return 1
    else
      # Remove this instance's leftover rules before registering a fresh queue.
      "$svc" firewall_stop >/dev/null 2>&1 || return 1
      "$svc" start >/dev/null 2>&1 || return 1
    fi
    sleep 1
    nf_healthy && nf_manifest > "$backup/bindings.recovered" &&
      cmp "$backup/bindings" "$backup/bindings.recovered" >/dev/null || return 1
  fi
}
finish() {
  rc=$?
  trap - EXIT HUP INT TERM
  if [ "$done_ok" = 0 ]; then
    recovered=1
    if [ "$installed" = 1 ]; then
      rollback || recovered=0
    elif [ "$dns_preflight" = 1 ]; then
      # The original list is still in place. Its updater may have touched an
      # unconfigured file, so an unverified path always needs manual review.
      if dns_owned; then restore_dns_files || recovered=0; else save_dns_conflict || recovered=0; fi
      [ "$dns_bound" = 1 ] || recovered=0
    fi
    if [ "$stopping" = 1 ]; then
      if ! pidof nfqws >/dev/null; then
        "$svc" start >/dev/null 2>&1 || recovered=0
        sleep 1
      elif [ "$installed" = 1 ]; then
        # A concurrent start prevented activating the restored bytes ourselves.
        recovered=0
      fi
      nf_healthy && nf_manifest > "$backup/bindings.recovered" &&
        cmp "$backup/bindings" "$backup/bindings.recovered" >/dev/null || recovered=0
      if [ "$operation" = remove_list ] && [ "$installed" = 1 ]; then
        regular "$destination" && [ "$stage/source" -ef "$destination" ] && [ "$(digest "$destination")" = "$old_hash" ] || recovered=0
      fi
    fi
    if [ "$recovered" = 0 ] || [ "$dns_unverified" = 1 ]; then
      echo "Требуется проверка роутера. Исходные файлы: $etc_dir/$backup." >&2
    elif [ "$installed" = 1 ]; then
      echo 'Изменения отменены. Служба проверена.' >&2
    fi
  fi
  [ -z "$stage" ] || rm -rf "$stage"
  rm -f "$lock/owner"
  rmdir "$lock"
  exit "$rc"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM
printf '%s\n' "$$" > "$lock/owner"
stage=$(mktemp -d "$state/stage.XXXXXX")
device() { df -P "$1" | awk 'NR==2 {print $1}'; }
stage_fs=$(device "$stage")
[ -n "$stage_fs" ] && [ "$stage_fs" = "$(device "$(dirname "$destination")")" ] || bad 'Список и резервная копия находятся на разных файловых системах.'
snapshot > "$stage/snapshot" || bad 'Не удалось проверить списки перед записью.'
if [ "$(digest "$stage/snapshot")" != "$expected" ]; then
  [ "$operation" != remove_list ] || bad 'Списки изменились после просмотра. Обновите список и выберите файл заново.'
  [ "$operation" != remove ] || bad 'Списки изменились после просмотра. Обновите список и выберите строку заново.'
  bad 'Списки изменились после проверки. Проверьте ссылку ещё раз.'
fi
if [ "$operation" != append ]; then
  awk -F '\t' -v path="$logical" '$1!="0" && $2==path {found=1} END{exit !found}' "$stage/snapshot" ||
    bad 'Выбранный список больше не подключён.'
fi
[ ! -L "$destination" ] || bad 'Целевой файл является ссылкой.'
if [ -e "$destination" ]; then
  regular "$destination" || bad 'Небезопасный тип файла.'
  had_file=1
  old_hash=$(digest "$destination")
  [ "$old_hash" = "$expected_file" ] || bad 'Целевой файл изменился.'
else
  [ "$expected_file" = absent ] || bad 'Целевой файл исчез.'
fi
if [ "$target" = kvas ]; then
  safe_relative "$dns_init" && safe_relative "$derived" && safe_relative "$extra" &&
    regular "$kvas_update" && [ -x "$kvas_update" ] && [ -x "$dns_service" ] && regular "$derived" && regular "$extra" &&
    pidof dnsmasq >/dev/null || bad 'Требуется работающий kvas с dnsmasq.'
  # Validate the selected backend before touching any list or invoking the updater.
  # Each generated ipset entry must already have its matching DNS directive.
  awk -v setname="$kvas_set" -v serveraddr="$dns_server" '
    FILENAME==ARGV[1] && /^[[:space:]]*(#|$)/ {next}
    FILENAME==ARGV[1] {
      if ($0 !~ /^ipset=\// || substr($0,length($0)-length(setname)) != "/" setname) exit 1
      mapped=substr($0,1,length($0)-length(setname)) serveraddr
      sub(/^ipset=/,"server=",mapped); required[mapped]=1; next
    }
    {delete required[$0]}
    END {for (missing in required) exit 1}
  ' "$derived" "$extra" || bad 'Конфигурация dnsmasq не соответствует выбранному ipset или DNS-серверу kvas.'
else
  safe_relative "$nf_init" && nf_healthy || bad 'Служба nfqws не готова к применению правил.'
  nf_manifest > "$stage/bindings" || bad 'Не удалось проверить исходные профили nfqws.'
  if [ "$operation" = remove_list ]; then
    # Reject a second process configuration that appeared since snapshot().
    [ "$(digest "$stage/bindings")" = "$(awk -F '\t' '$1=="profiles"{print $2}' "$stage/snapshot")" ] ||
      bad 'Профили nfqws изменились. Обновите список и выберите файл заново.'
    # A profile with its final inclusion removed would match unrestricted hosts.
    # Exclusion-only profiles may lose their final exclusion by explicit request.
    awk -v path="$etc_dir/$destination" '
      {
        include=($2 ~ /^--hostlist(-auto)?=/)
        if ($2=="--hostlist="path || $2=="--hostlist-auto="path || $2=="--hostlist-exclude="path) {
          seen=1; if (include) affected[$1]=1; next
        }
        if (include) other[$1]=1
        print
      }
      END {
        if (!seen) exit 1
        for (profile in affected) if (!(profile in other)) exit 2
      }
    ' "$stage/bindings" > "$stage/bindings.expected" || {
      case $? in 2) bad 'Это последний включающий список профиля nfqws. Удаление расширит действие профиля на другие домены.';; esac
      bad 'Выбранный файл больше не подключён к nfqws.'
    }
  fi
  if [ "$operation" != append ]; then
    action=start
  else
    [ "$had_file" = 1 ] && has_binding "$stage/bindings" || action=restart
  fi
fi
backup=$(mktemp -d "$state/backup.$(date +%Y%m%d-%H%M%S).XXXXXX")
printf '%s\n' "$destination" > "$backup/path"
if [ "$had_file" = 1 ]; then
  cp -p "$destination" "$backup/original"
  if [ "$operation" = remove_list ]; then
    mkdir "$backup/deleted"
    removed="$backup/deleted/$leaf"
    ln "$destination" "$stage/source" || bad 'Не удалось зафиксировать исходный файл группы.'
  else
    cp -p "$backup/original" "$stage/new"
  fi
  [ "$(digest "$backup/original")" = "$old_hash" ] || bad 'Список изменился во время копирования.'
  if [ "$operation" = remove ]; then
    # Copy the two byte ranges around this physical row. This preserves CRLF,
    # whitespace, empty lines and a missing final newline in every other row.
    : > "$stage/new"
    if [ "$remove_start" -gt 0 ]; then head -c "$remove_start" "$backup/original" > "$stage/new"; fi
    tail -c "+$tail_from" "$backup/original" >> "$stage/new"
  elif [ "$operation" = append ] && [ -s "$stage/new" ] && [ -n "$(tail -c 1 "$stage/new")" ]; then
    printf '\n' >> "$stage/new"
  fi
else
  : > "$backup/previously-absent"
  : > "$stage/new"
  chmod 0644 "$stage/new"
fi
if [ "$target" = kvas ]; then
  cp -p "$derived" "$backup/generated"
  cp -p "$extra" "$backup/side"
  [ ! -s "$extra" ] || [ -z "$(tail -c 1 "$extra")" ] || bad 'Дополнительная конфигурация dnsmasq не заканчивается переводом строки.'
  side_before="$backup/side"
  : > "$stage/requested"
  if [ "$operation" = append ]; then
    printf '%s\n' "$rules" > "$stage/requested"
  else
    # Only delete generated DNS state after identifying its exact directive.
    printf '%s\n' "$removed_ipset" > "$stage/removed-ipset"
    grep -Fxq -f "$stage/removed-ipset" "$backup/generated" || bad 'Директива выбранного правила не найдена в активной конфигурации kvas.'
    if [ "$last_copy" = 1 ] && ! grep -Fvx -f "$stage/removed-ipset" "$backup/generated" | grep -q '^ipset=/'; then
      # After removal the updater has zero mappings to append. Prove the
      # binding with the unchanged list while its original mapping still exists.
      dns_preflight=1
      update_kvas && cmp "$backup/generated" "$derived" >/dev/null &&
        dns_owned && dns_append_matches "$backup/side" "$extra" "$derived" ||
        bad 'Обновитель kvas не подтвердил пути DNS-файлов. Проверьте конфигурацию.'
      dns_bound=1
      side_before="$stage/side-before-removal"
      cp -p "$extra" "$side_before"
    fi
  fi
else
  cp "$stage/bindings" "$backup/bindings"
fi
if [ "$operation" = append ]; then printf '%s\n' "$rules" >> "$stage/new"; fi
if [ "$operation" != remove_list ]; then new_hash=$(digest "$stage/new"); fi
if [ "$had_file" = 1 ]; then
  # Verify a real restart for every deletion. A final append made by an
  # auto-hostlist writer during stop must also survive the hash check below.
  if [ "$action" = start ]; then
    stopping=1
    nf_stop || bad 'Не удалось подтвердить остановку nfqws. Проверьте состояние службы.'
  fi
  regular "$destination" && [ "$(digest "$destination")" = "$old_hash" ] || bad 'Целевой файл изменился.'
  installed=1
  if [ "$operation" = remove_list ]; then
    safe_relative "$destination" && [ "$stage/source" -ef "$destination" ] || bad 'Исходный файл группы заменён.'
    mv "$destination" "$removed" || bad 'Не удалось удалить файл группы.'
    regular "$removed" && [ "$stage/source" -ef "$removed" ] && [ "$(digest "$removed")" = "$old_hash" ] ||
      bad 'Файл группы изменился во время удаления.'
  else
    mv -f "$stage/new" "$destination"
  fi
else
  # Publish a complete new list without ever replacing a concurrently created one.
  installed=1
  ln "$stage/new" "$destination" || bad 'Целевой список уже появился. Повторите проверку.'
fi
if [ "$target" = kvas ]; then
  update_kvas || bad 'kvas не применил конфигурацию.'
  # Check existing directives and all requested generated entries in one pass.
  export removed_ipset="${removed_ipset:-}" last_copy="${last_copy:-0}"
  awk -v setname="$kvas_set" '
    function removed(line) { return ENVIRON["last_copy"]==1 && line==ENVIRON["removed_ipset"] }
    FILENAME==ARGV[1] { if (!removed($0) && $0 !~ /^[[:space:]]*(#|$)/) needed[$0]=1; next }
    FILENAME==ARGV[2] {
      host=substr($0,2); n=split(host,labels,/[.]/); escaped=labels[1]
      for (i=2;i<=n;i++) escaped=escaped sprintf("%c.",92) labels[i]
      needed["ipset=/:.*" escaped ":/" setname]=1; next
    }
    { if (removed($0)) stale=1; delete needed[$0] }
    END { for (rule in needed) exit 1; exit stale }
  ' "$backup/generated" "$stage/requested" "$derived" || {
    dns_unverified=1
    bad 'kvas пропустил новые или прежние правила dnsmasq.'
  }
  # This installation appends server= directives for *all* hosts on every update.
  # Preserve the original bytes and append only previously absent directives.
  cp -p "$extra" "$stage/side-after"
  original_size=$(wc -c < "$backup/side")
  if ! dns_owned || ! head -c "$original_size" "$stage/side-after" | cmp - "$backup/side" >/dev/null; then
    foreign_dns=1
    bad 'Изменились DNS-файлы во время применения.'
  fi
  dns_append_matches "$side_before" "$stage/side-after" "$derived" || {
    dns_unverified=1
    bad 'Обновитель kvas не записал ожидаемые правила в выбранный дополнительный DNS-файл.'
  }
  dns_bound=1
  cp -p "$backup/side" "$stage/side-merged"
  awk -v serveraddr="$dns_server" '
    FILENAME==ARGV[1] {old=FNR; seen[$0]=1; next}
    FNR<=old {next}
    /^server=/ && substr($0,length($0)-length(serveraddr)) == "/" serveraddr {if (!($0 in seen)) print; seen[$0]=1; next}
    {print}
  ' "$backup/side" "$stage/side-after" >> "$stage/side-merged"
  if [ "$operation" = remove ] && [ "$last_copy" = 1 ]; then
    # The updater only appends server= lines. Drop all exact copies of the
    # removed mapping while preserving every unrelated directive and comment.
    export removed_server
    awk '$0!=ENVIRON["removed_server"]' "$stage/side-merged" > "$stage/filtered"
    cat "$stage/filtered" > "$stage/side-merged"
    cp -p "$stage/side-merged" "$stage/side-installed"
  fi
  if ! cmp "$extra" "$stage/side-after" >/dev/null; then
    foreign_dns=1
    bad 'Параллельное изменение дополнительного конфига dnsmasq.'
  fi
  mv -f "$stage/side-merged" "$extra"
  if [ "$operation" = remove ] && [ "$last_copy" = 1 ]; then
    restart_dns || bad 'Не удалось подтвердить перезапуск dnsmasq с обновлёнными правилами.'
  fi
else
  "$svc" "$action" >/dev/null 2>&1 || bad 'Не удалось применить списки nfqws.'
  sleep 1
  nf_healthy && nf_applied || bad 'Изменился состав профилей nfqws либо целевой список не подключился.'
fi
if [ "$operation" = remove_list ]; then
  [ ! -e "$destination" ] && [ ! -L "$destination" ] && [ "$(digest "$removed")" = "$old_hash" ] ||
    bad 'Файл группы изменился во время применения.'
else
  [ "$(digest "$destination")" = "$new_hash" ] || bad 'Список изменился во время применения.'
fi
done_ok=1
printf 'OK\n'
