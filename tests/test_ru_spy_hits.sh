#!/bin/sh
# Российские сервисы-«шпионы» в списке обхода: main/ru-spy-hits находит записи, которые их покрывают
# (через VPN такой сервис видит адрес VPN-сервера и может его передать), manage.sh отдаёт их веб-панели
# в ответе hosts (ru_spy). Зарубежные сервисы, заблокированные .ru-сайты и чужие CDN не предупреждаются.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
HITS="$ROOT/opt/bin/main/ru-spy-hits"
export RU_SPY_HOSTS="$ROOT/opt/etc/conf/ru-spy-hosts.list"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT HUP INT TERM
sh -n "$HITS"

# формат списка: домен<TAB>метка, без доменных зон целиком и без хостов на чужих CDN
awk -F'\t' '!/^#/ && NF && NF != 2 { bad = 1; print "строка без метки: " $0 } END { exit bad }' "$RU_SPY_HOSTS"
if grep -qE '^(ru|su|xn--p1ai)	' "$RU_SPY_HOSTS"; then echo "FAIL: в списке доменная зона целиком"; exit 1; fi
if grep -qE '\.(amazonaws\.com|akamaized\.net|cloudfront\.net)	' "$RU_SPY_HOSTS"; then echo "FAIL: хост на чужом CDN"; exit 1; fi

printf '%s\n' '*.2ip.ru' 'api.ozon.ru' '*.tbank.ru' 'gosuslugi.ru' '*.vk.com' 'ifconfig.me' \
	'*.rutracker.ru' '*.youtube.ru' '*.jetbrains.ru' '*.amazonaws.com' '*.akamaized.net' 'example.com' \
	'91.105.192.0/23' '# ozon.ru' 'not2ip.ru' 'ozon.ru.evil.com' > "$WORK/list"

for impl in sh "busybox sh"; do
	[ "$impl" = sh ] || command -v busybox >/dev/null 2>&1 || continue
	out=$($impl "$HITS" < "$WORK/list")
	has() { printf '%s\n' "$out" | grep -qE "$1" || { echo "FAIL [$impl] нет: $1"; printf '%s\n' "$out"; exit 1; }; }
	hasnt() { if printf '%s\n' "$out" | grep -qF "$1|"; then echo "FAIL [$impl] лишнее: $1"; printf '%s\n' "$out"; exit 1; fi; }
	has '^\*\.2ip\.ru\|2ip\.ru\|сервис определения IP$'
	has '^api\.ozon\.ru\|ozon\.ru\|'                # поддомен сервиса — тоже сервис
	has '^\*\.tbank\.ru\|tbank\.ru\|банк'
	has '^gosuslugi\.ru\|gosuslugi\.ru\|'
	has '^\*\.vk\.com\|vk\.com\|VK'
	for ok in ifconfig.me '*.rutracker.ru' '*.youtube.ru' '*.jetbrains.ru' '*.amazonaws.com' \
		'*.akamaized.net' example.com 91.105.192.0/23 not2ip.ru ozon.ru.evil.com; do
		hasnt "$ok"
	done
	# одна запись — одна строка, если совпала напрямую (поддомены сервиса не дублируются)
	[ "$(printf '%s\n' "$out" | grep -c '^\*\.tbank\.ru|')" -eq 1 ] || { echo "FAIL [$impl] дубли *.tbank.ru"; exit 1; }
done

# запись шире сервиса: *.sber.ru покрывает поддомены-сервисы
printf '%s\n' 'sber.ru' > "$WORK/one"
[ -n "$(sh "$HITS" < "$WORK/one")" ]

# нет файла сервисов — пусто и без ошибки
[ -z "$(RU_SPY_HOSTS=/nonexistent sh "$HITS" < "$WORK/list")" ]

# manage.sh: ответ hosts — валидный JSON с ru_spy
cp "$ROOT/opt/bin/monitor/www/cgi-bin/manage.sh" "$WORK/manage.sh"
sed -i \
	-e "s|^TOKEN_DIR=.*|TOKEN_DIR=$WORK/tokens|" \
	-e "s|^KVAS_LIST=.*|KVAS_LIST=$WORK/list|" \
	-e "s|/opt/apps/kvas/bin/main/ru-spy-hits|$HITS|" \
	"$WORK/manage.sh"
mkdir -p "$WORK/tokens"
token=0123456789abcdef0123456789abcdef
date +%s > "$WORK/tokens/$token"
resp=$(QUERY_STRING="action=hosts&token=$token" REQUEST_METHOD=GET sh "$WORK/manage.sh")
if command -v jq >/dev/null 2>&1; then
	printf '%s' "$resp" | jq -e '.ok and (.hosts | length) == 16' >/dev/null
	printf '%s' "$resp" | jq -e '[.ru_spy[] | select(.entry == "api.ozon.ru" and .service == "ozon.ru" and (.label | length > 0))] | length == 1' >/dev/null
	printf '%s' "$resp" | jq -e '[.ru_spy[] | select(.entry == "*.rutracker.ru" or .entry == "ifconfig.me")] | length == 0' >/dev/null
fi
: > "$WORK/list"
resp=$(QUERY_STRING="action=hosts&token=$token" REQUEST_METHOD=GET sh "$WORK/manage.sh")
printf '%s' "$resp" | grep -qF '"ru_spy":[]'

exit 0
