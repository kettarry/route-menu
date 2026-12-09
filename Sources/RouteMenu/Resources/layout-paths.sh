# Validate path components below the trusted configuration directory. The caller
# supplies only relative paths checked by RouterLayout or extracted by discovery.
safe_relative() (
  component=$1
  while :; do
    [ ! -L "$etc_dir/$component" ] || exit 1
    case "$component" in */*) component=${component%/*};; *) break;; esac
  done
)
