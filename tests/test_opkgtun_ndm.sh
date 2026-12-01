#!/bin/sh
# libs/opkgtun: туннель регистрируется в NDM (иначе прошивка режет транзит из LAN);
# успех — только по перечитанному security-level, а не по кодам возврата ndmc.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"

# curl отдаёт уровень из $TMP/level; ndmc пишет команды в $TMP/log и, если не
# задан $TMP/broken, «применяет» security-level
cat >"$TMP/bin/curl" <<EOF
#!/bin/sh
[ -s "$TMP/level" ] && printf '{\n  "id": "OpkgTun31",\n  "security-level": "%s",\n  "global": false\n}\n' "\$(cat "$TMP/level")"
exit 0
EOF
cat >"$TMP/bin/ndmc" <<EOF
#!/bin/sh
echo "\$2" >>"$TMP/log"
case "\$2" in *"security-level public") [ -f "$TMP/broken" ] || echo public >"$TMP/level" ;; esac
exit 0
EOF
chmod +x "$TMP/bin/curl" "$TMP/bin/ndmc"
PATH="$TMP/bin:$PATH"
# shellcheck source=opt/bin/libs/opkgtun
. "$ROOT/opt/bin/libs/opkgtun"

# 1) не зарегистрирован → регистрирует (без ip global) и сохраняет конфиг
: >"$TMP/log"; rm -f "$TMP/level"
opkgtun_ndm_register opkgtun31
grep -qx 'interface OpkgTun31' "$TMP/log"
grep -qx 'interface OpkgTun31 security-level public' "$TMP/log"
grep -qx 'system configuration save' "$TMP/log"
grep -q 'ip global' "$TMP/log" && exit 1

# 2) уже public → ndmc не трогаем
: >"$TMP/log"
opkgtun_ndm_register opkgtun31
[ ! -s "$TMP/log" ]

# 3) ndmc «успешен», но уровень не применился → ошибка
rm -f "$TMP/level"; touch "$TMP/broken"
if opkgtun_ndm_register opkgtun31; then echo "успех без readback"; exit 1; fi
rm -f "$TMP/broken"

# 4) мусор в имени — отказ, ndmc не вызывается
: >"$TMP/log"
for bad in opkgtun 'opkgtun1;reboot' opkgtun123 eth3; do
	if opkgtun_ndm_register "$bad"; then echo "принято: $bad"; exit 1; fi
done
[ ! -s "$TMP/log" ]

exit 0
