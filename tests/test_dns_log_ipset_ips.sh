#!/bin/sh
# Регрессия: kvas del *.x оставлял в KVAS_LIST IP поддоменов (резолвился только сам x),
# и они шли в туннель до перезагрузки. dns_log_ipset_ips берёт их из журнала dnsmasq,
# но не отдаёт IP, нужные записи, оставшейся в списке.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT HUP INT TERM

sed -n '/^dns_log_ipset_ips() {/,/^}/p' "$ROOT/opt/bin/libs/main" > "$WORK/h.sh"

printf '%s\n' '*.google.com' 'youtube.com' '# gstatic.com' > "$WORK/list"
cat > "$WORK/log" <<'EOF'
Dec  1 11:57:07 dnsmasq[1]: 23505 192.168.1.53/6887 ipset add KVAS_LIST 142.251.150.120 gstatic.com
Dec  1 11:57:07 dnsmasq[1]: 23506 192.168.1.53/6887 ipset add KVAS_LIST 142.251.150.121 gstatic.com
Dec  1 11:57:08 dnsmasq[1]: 23507 192.168.1.53/6888 ipset add KVAS_LIST 142.251.150.121 google.com
Dec  1 11:57:09 dnsmasq[1]: 23508 192.168.1.53/6889 ipset add KVAS_LIST 10.0.0.1 notgstatic.com
Dec  1 11:57:09 dnsmasq[1]: 23509 192.168.1.53/6889 ipset add OTHER 10.0.0.2 gstatic.com
Dec  1 11:57:10 dnsmasq[1]: 23510 192.168.1.53/6890 reply gstatic.com is 142.251.150.122
EOF

for impl in sh "busybox sh"; do
    [ "$impl" = sh ] || command -v busybox >/dev/null 2>&1 || continue
    out=$($impl -c '
        . "$1/h.sh"; IPSET_TABLE_NAME=KVAS_LIST; KVAS_LIST_FILE="$1/list"; MONITOR_DNS_LOG="$1/log"
        dns_log_ipset_ips "gstatic.com"
    ' _ "$WORK")
    # .121 нужен оставшемуся *.google.com; notgstatic.com и чужой набор — не наши
    [ "$out" = 142.251.150.120 ] || { echo "FAIL: got '$out' under $impl"; exit 1; }

    out=$($impl -c '
        . "$1/h.sh"; IPSET_TABLE_NAME=KVAS_LIST; KVAS_LIST_FILE="$1/list"; MONITOR_DNS_LOG="$1/nolog"
        dns_log_ipset_ips "gstatic.com"; echo "rc=$?"
    ' _ "$WORK")
    [ "$out" = rc=0 ] || { echo "FAIL: missing log under $impl: '$out'"; exit 1; }
done
