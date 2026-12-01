#!/bin/sh
# ovpn-apply: валидация .ovpn из веб-панели. Опасные директивы и ссылки на файлы
# роутера отклоняются, dev/лог/маршруты подменяются своими (режим --check).
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
APPLY="$ROOT/opt/bin/main/ovpn-apply"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
sh -n "$APPLY"

base() {
	cat <<'EOF'
client
dev tun
proto tcp-client
remote 203.0.113.10 1194
setenv UV_ID abc
key-direction 1
<ca>
-----BEGIN CERTIFICATE-----
script-security 2
-----END CERTIFICATE-----
</ca>
<tls-auth>
data
</tls-auth>
EOF
}
check() { OVPN_DIR="$TMP/etc" sh "$APPLY" "$1" --check 2>&1; }

# 1) рабочий конфиг: проходит; dev/лог/route-nopull — наши; локальные маршруты и
#    чужой лог (мог бы перезаписать файл роутера) вырезаны
{ base; printf 'redirect-gateway def1\nroute 10.0.0.0 255.0.0.0\nlog /opt/etc/kvas.conf\n'; } >"$TMP/ok.ovpn"
out=$(check "$TMP/ok.ovpn")
printf '%s\n' "$out" | tail -1 | grep -qx 'OK check'
printf '%s\n' "$out" | grep -qx 'dev opkgtun31'
printf '%s\n' "$out" | grep -qx 'route-nopull'
printf '%s\n' "$out" | grep -qx 'log /tmp/openvpn-kvas.log'
printf '%s\n' "$out" | grep -qx 'dev tun' && exit 1
printf '%s\n' "$out" | grep -q 'redirect-gateway' && exit 1
printf '%s\n' "$out" | grep -q '^route 10' && exit 1
printf '%s\n' "$out" | grep -q 'kvas.conf' && exit 1
# содержимое сертификатного блока — данные, не директивы
printf '%s\n' "$out" | grep -qx 'script-security 2'

# 2) запуск команд, управление, include и ссылки на файлы роутера — отклоняются
for bad in 'script-security 2' 'up /bin/sh' 'down /bin/sh' 'route-up /x' 'plugin /x.so' \
	'config /etc/x' 'management 127.0.0.1 7505' 'iproute /bin/sh' 'tls-verify /x' \
	'learn-address /x' 'auth-user-pass /etc/shadow' 'ca /etc/ssl/ca.pem' 'dev tap'; do
	{ base; printf '%s\n' "$bad"; } >"$TMP/bad.ovpn"
	check "$TMP/bad.ovpn" | tail -1 | grep -q '^ERR' || { echo "не отклонено: $bad"; exit 1; }
done
# обходы запрета по списку (проверено на OpenVPN 2.7): кавычки/экранирование в имени,
# setenv opt, файл логина у прокси, просто незнакомая директива — отказ
for bad in '"up" "/bin/sh"' '\\up /bin/sh' 'http-proxy 127.0.0.1 3128 /etc/shadow' \
	'socks-proxy 127.0.0.1 1080 /etc/shadow' 'engine dynamic' 'pkcs11-providers /x.so' \
	'providers /x.so' 'genkey secret /opt/etc/kvas.conf' 'tls-export-cert /opt' 'ifconfig 192.168.1.1 255.255.255.0'; do
	{ base; printf '%s\n' "$bad"; } >"$TMP/bad.ovpn"
	check "$TMP/bad.ovpn" | tail -1 | grep -q '^ERR' || { echo "не отклонено: $bad"; exit 1; }
done
# setenv opt X / FORWARD_COMPATIBLE — выбрасываются (X исполнялся бы как директива);
# обычные строки экспортёров (ignore-unknown-option, block-outside-dns) — проходят; verb 11 → 3
{ base; printf 'setenv opt script-security 2\nsetenv FORWARD_COMPATIBLE 1\nignore-unknown-option block-outside-dns\nblock-outside-dns\nverb 11\nhttp-proxy 10.0.0.1 3128 auto\nproto tcp-client\n'; } >"$TMP/ok2.ovpn"
out=$(check "$TMP/ok2.ovpn")
printf '%s\n' "$out" | tail -1 | grep -qx 'OK check'
printf '%s\n' "$out" | grep -q 'setenv opt' && exit 1
printf '%s\n' "$out" | grep -q 'FORWARD_COMPATIBLE' && exit 1
printf '%s\n' "$out" | grep -qx 'verb 3'
printf '%s\n' "$out" | grep -qx 'verb 11' && exit 1
{ base; printf '<foo>\nx\n</foo>\n'; } >"$TMP/bad.ovpn"
check "$TMP/bad.ovpn" | tail -1 | grep -q '^ERR'
# внутри <connection> — директивы, они тоже проверяются
{ base; printf '<connection>\nremote 198.51.100.1 1194\nup /bin/sh\n</connection>\n'; } >"$TMP/bad.ovpn"
check "$TMP/bad.ovpn" | tail -1 | grep -q '^ERR'

# 3) без remote / без client — не клиентский конфиг; remote в <connection> засчитывается
base | grep -v '^remote' >"$TMP/x.ovpn"
check "$TMP/x.ovpn" | tail -1 | grep -q 'remote'
base | grep -v '^client' >"$TMP/x.ovpn"
check "$TMP/x.ovpn" | tail -1 | grep -q 'client'
{ base | grep -v '^remote'; printf '<connection>\nremote 198.51.100.1 1194\n</connection>\n'; } >"$TMP/x.ovpn"
check "$TMP/x.ovpn" | tail -1 | grep -qx 'OK check'

# 4) auth-user-pass: без логина — ошибка; с логином — строка с нашим файлом паролей;
#    перевод строки в логине (подмешать директиву в auth.txt) — отказ
{ base; printf 'auth-user-pass\n'; } >"$TMP/auth.ovpn"
check "$TMP/auth.ovpn" | tail -1 | grep -q 'логин'
OVPN_USER=u OVPN_PASS=p OVPN_DIR="$TMP/etc" sh "$APPLY" "$TMP/auth.ovpn" --check \
	| grep -qx "auth-user-pass $TMP/etc/auth.txt"
OVPN_USER="$(printf 'u\nx')" OVPN_PASS=p OVPN_DIR="$TMP/etc" sh "$APPLY" "$TMP/auth.ovpn" --check \
	| tail -1 | grep -q '^ERR'

# 5) файл с CRLF (выгрузка из Windows) — проходит
base | sed 's/$/\r/' >"$TMP/crlf.ovpn"
check "$TMP/crlf.ovpn" | tail -1 | grep -qx 'OK check'

exit 0
