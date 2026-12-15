#!/bin/sh
# main/awg-rotate: ротация порта по расписанию и смена порта при заморозке потока
# (нет рукопожатия дольше FREEZE_SEC — сразу новый порт, повтор не чаще FREEZE_RETRY_SEC).
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
ROT="$ROOT/opt/bin/main/awg-rotate"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT HUP INT TERM
sh -n "$ROT"
mkdir -p "$WORK/bin"

# заглушки: awg отдаёт рукопожатие/порт из файлов и пишет смену порта; состояние линка — флаги в «/sys»
cat > "$WORK/bin/awg" <<EOF
#!/bin/sh
case "\$*" in
	"show opkgtun10") exit 0 ;;
	"show opkgtun10 latest-handshakes") printf 'PEERKEY=\t%s\n' "\$(cat "$WORK/hs")" ;;
	"show opkgtun10 listen-port") cat "$WORK/port" ;;
	"set opkgtun10 listen-port "*) echo "\$4" > "$WORK/port"; echo "\$4" >> "$WORK/sets" ;;
	*) exit 1 ;;
esac
EOF
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/ping"
chmod +x "$WORK/bin/awg" "$WORK/bin/ping"
mkdir -p "$WORK/net/opkgtun10"

export AWG_BIN="$WORK/bin/awg" KVAS_CONF="$WORK/kvas.conf" SYS_NET="$WORK/net" \
	ROTATE_FLAG="$WORK/rotate-enabled" ROTATE_FREEZE_FLAG="$WORK/rotate-freeze" \
	ROTATE_LAST="$WORK/rotate.last" ROTATE_FREEZE_LAST="$WORK/freeze.last" ROTATE_LOG="$WORK/rotate.log"

for impl in sh "busybox sh"; do
	[ "$impl" = sh ] || command -v busybox >/dev/null 2>&1 || continue
	rm -f "$WORK"/rotate-* "$WORK"/*.last "$WORK/rotate.log" "$WORK/sets"
	echo 'INFACE_ENT=opkgtun10' > "$KVAS_CONF"
	echo 40000 > "$WORK/port"
	echo 0x10d1 > "$WORK/net/opkgtun10/flags"   # UP|POINTOPOINT|NOARP|LOWER_UP
	run() { PATH="$WORK/bin:$PATH" $impl "$ROT" "$@"; }
	sets() { [ -f "$WORK/sets" ] && wc -l < "$WORK/sets" | tr -d ' ' || echo 0; }
	now=$(date +%s)

	# опция выключена — заморозку не трогаем, даже если рукопожатие старое
	echo $((now - 600)) > "$WORK/hs"
	run freeze; [ "$(sets)" = 0 ] || { echo "FAIL [$impl] сработало без флага"; exit 1; }

	touch "$ROTATE_FREEZE_FLAG"
	# свежее рукопожатие — поток жив
	echo $((now - 30)) > "$WORK/hs"
	run freeze; [ "$(sets)" = 0 ] || { echo "FAIL [$impl] сменил порт при живом потоке"; exit 1; }

	# рукопожатия нет 5 минут — новый порт сразу
	echo $((now - 300)) > "$WORK/hs"
	run freeze; [ "$(sets)" = 1 ] || { echo "FAIL [$impl] не сменил порт при заморозке"; exit 1; }
	p=$(cat "$WORK/port"); [ "$p" -ge 20000 ] && [ "$p" -le 59999 ] || { echo "FAIL [$impl] порт вне диапазона: $p"; exit 1; }
	grep -q 'заморозка: рукопожатия нет [0-9]* с — порт 40000 -> ' "$ROTATE_LOG" || { echo "FAIL [$impl] нет записи в журнале"; exit 1; }
	[ -s "$ROTATE_FREEZE_LAST" ] && [ -s "$ROTATE_LAST" ] || { echo "FAIL [$impl] не записано время смены"; exit 1; }

	# сразу ещё раз — ждём: новому порту нужно время на рукопожатие
	run freeze; [ "$(sets)" = 1 ] || { echo "FAIL [$impl] повтор раньше FREEZE_RETRY_SEC"; exit 1; }
	# спустя FREEZE_RETRY_SEC рукопожатия всё нет — снова меняем
	echo $((now - 100)) > "$ROTATE_FREEZE_LAST"; echo $((now - 100)) > "$ROTATE_LAST"
	run freeze; [ "$(sets)" = 2 ] || { echo "FAIL [$impl] не повторил после паузы"; exit 1; }

	# рукопожатия не было вообще (0) — тоже заморозка
	rm -f "$ROTATE_FREEZE_LAST" "$ROTATE_LAST"; echo 0 > "$WORK/hs"
	run freeze; [ "$(sets)" = 3 ] || { echo "FAIL [$impl] не сработало без рукопожатий"; exit 1; }
	grep -q 'рукопожатия не было' "$ROTATE_LOG"

	# интерфейс опущен (туннель выключен в awg-manager) — порт не трогаем
	rm -f "$ROTATE_FREEZE_LAST" "$ROTATE_LAST"; echo 0x1090 > "$WORK/net/opkgtun10/flags"
	run freeze; [ "$(sets)" = 3 ] || { echo "FAIL [$impl] сработало на опущенном интерфейсе"; exit 1; }
	echo 0x10d1 > "$WORK/net/opkgtun10/flags"

	# kvas идёт через OpenVPN — ротация AWG не действует
	echo 'INFACE_ENT=opkgtun31' > "$KVAS_CONF"
	run freeze; [ "$(sets)" = 3 ] || { echo "FAIL [$impl] сработало не на AWG"; exit 1; }
	echo 'INFACE_ENT=opkgtun10' > "$KVAS_CONF"

	# по расписанию: флага нет — ничего; интервал не прошёл — ничего; прошёл — смена
	echo $((now - 30)) > "$WORK/hs"
	run; [ "$(sets)" = 3 ] || { echo "FAIL [$impl] расписание без флага"; exit 1; }
	echo 10 > "$ROTATE_FLAG"; echo "$now" > "$ROTATE_LAST"
	run; [ "$(sets)" = 3 ] || { echo "FAIL [$impl] расписание раньше интервала"; exit 1; }
	echo $((now - 700)) > "$ROTATE_LAST"
	run; [ "$(sets)" = 4 ] || { echo "FAIL [$impl] расписание не сработало"; exit 1; }
	run force; [ "$(sets)" = 5 ] || { echo "FAIL [$impl] force не сработал"; exit 1; }

	# только что сменили порт по расписанию — заморозку не трогаем, ждём рукопожатия
	rm -f "$ROTATE_FREEZE_LAST"; echo "$now" > "$ROTATE_LAST"; echo $((now - 400)) > "$WORK/hs"
	n=$(sets); run freeze; [ "$(sets)" = "$n" ] || { echo "FAIL [$impl] заморозка сразу после ротации по расписанию"; exit 1; }
	echo $((now - 100)) > "$ROTATE_LAST"
	run freeze; [ "$(sets)" = "$((n + 1))" ] || { echo "FAIL [$impl] заморозка не сработала после паузы"; exit 1; }

	# расписание не включено, а заморозка включена — работает сама по себе
	rm -f "$ROTATE_FLAG" "$ROTATE_FREEZE_LAST" "$ROTATE_LAST"; echo $((now - 400)) > "$WORK/hs"
	n=$(sets); run freeze; [ "$(sets)" = "$((n + 1))" ] || { echo "FAIL [$impl] заморозка зависит от расписания"; exit 1; }
done

exit 0
