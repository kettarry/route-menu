dns_instances() {
  dns_pids=$(pidof dnsmasq) || return 1
  for dns_pid in $dns_pids; do
    case "$dns_pid" in ''|*[!0-9]*) return 1;; esac
    dns_stat="/proc/$dns_pid/stat"
    # dnsmasq's task name has no spaces. Field 22 is the kernel start time.
    if ! awk -v pid="$dns_pid" '$1==pid && $2=="(dnsmasq)" && $3!="Z" && $22~/^[0-9]+$/ {
      print $1 ":" $22; seen=1
    } END {exit !seen}' "$dns_stat" 2>/dev/null; then
      [ ! -e "$dns_stat" ] || return 1
    fi
  done
}
