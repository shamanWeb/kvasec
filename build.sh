#!/bin/sh
# ---------------------------------------------------------------------------
#  Локальная сборка ipk-пакета KVASEC из текущего репозитория (Linux, без SDK).
#
#  Формат ipk: gzip(tar( debian-binary + control.tar.gz + data.tar.gz )),
#  идентичный отгружаемым релизам (проверено на v352).
#
#  Использование:
#     ./build.sh [VERSION]      # VERSION в формате MAJOR.MINOR.PATCH, по умолчанию из VERSION
#
#  Результат: ./kvasec_<VERSION>.ipk
#
#  Установка на роутер:
#     scp kvas_*.ipk root@192.168.1.1:/opt/tmp/     # порт 222 при необходимости
#     ssh root@192.168.1.1 'opkg install --force-reinstall /opt/tmp/kvas_*.ipk'
#     # затем: kvas setup   (или перезагрузка роутера)
# ---------------------------------------------------------------------------
set -eu

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"

PKG_NAME='kvas'
# Версия: аргумент → файл VERSION → PKG_VERSION из Makefile.
# Имя пакета в opkg остаётся kvas для бесшовного обновления старых установок.
if [ "${1:-}" ]; then
	PKG_VERSION="$1"
elif [ -f "${REPO_DIR}/VERSION" ]; then
	PKG_VERSION="$(tr -d '[:space:]' < "${REPO_DIR}/VERSION")"
else
	PKG_VERSION="$(grep -E '^PKG_VERSION' "${REPO_DIR}/Makefile" 2>/dev/null | sed 's/.*:= *//' | tr -d '[:space:]')"
fi
[ -n "${PKG_VERSION:-}" ] || PKG_VERSION=1.3.0
echo "${PKG_VERSION}" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || {
	echo "ERROR: version must use MAJOR.MINOR.PATCH, got: ${PKG_VERSION}" >&2
	exit 2
}

OUT_IPK="${REPO_DIR}/kvasec_${PKG_VERSION}.ipk"

echo "==> Сборка ${PKG_NAME} ${PKG_VERSION}"

BUILD="$(mktemp -d)"
trap 'rm -rf "${BUILD}"' EXIT
DATA="${BUILD}/data"
CTRL="${BUILD}/control"

mkdir -p \
	"${DATA}/opt/apps/kvas" \
	"${DATA}/opt/etc/init.d" \
	"${DATA}/opt/etc/ndm/fs.d" \
	"${DATA}/opt/etc/ndm/netfilter.d" \
	"${CTRL}"

# 1. Дерево пакета → /opt/apps/kvas/
#    Только файлы под git (в состоянии рабочей копии: изменения отслеживаемых
#    файлов попадают в локальную сборку; НОВЫЙ файл нужно сначала `git add`),
#    без мусора: раньше cp -a забирал всё подряд (бэкапы редактора, тестовые
#    артефакты). Вне git-репозитория — весь opt/.
SRC="${BUILD}/src"
mkdir -p "${SRC}"
if command -v git >/dev/null 2>&1 && git -C "${REPO_DIR}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
	# tar читает список сам (--null -T -): ошибка (отслеживаемый файл удалён из рабочей
	# копии) роняет сборку через set -e, а не теряется в конвейере
	( cd "${REPO_DIR}" && git ls-files -z -- opt | tar --null -T - -cf "${BUILD}/src.tar" )
	tar -xf "${BUILD}/src.tar" -C "${SRC}"
else
	cp -a "${REPO_DIR}/opt" "${SRC}/"
fi
cp -a "${SRC}/opt/." "${DATA}/opt/apps/kvas/"

# 2. Системные точки входа, которые читает сама прошивка (init.d/ndm),
#    дублируются в /opt/etc/ (как в отгружаемом релизе)
cp -a "${SRC}/opt/etc/init.d/S96kvas"                    "${DATA}/opt/etc/init.d/"
cp -a "${SRC}/opt/etc/init.d/S99kvas-awg-route"          "${DATA}/opt/etc/init.d/"
cp -a "${SRC}/opt/etc/ndm/fs.d/15-kvas-start.sh"         "${DATA}/opt/etc/ndm/fs.d/"
cp -a "${SRC}/opt/etc/ndm/netfilter.d/100-dns-local"     "${DATA}/opt/etc/ndm/netfilter.d/"
# 100-vpn-mark регистрируем в /opt/etc/ndm/ рядом с 100-dns-local, чтобы NDM
# пересоздавал маркировку KVAS_MARK на netfilter-сбросах (иначе выживал только
# DNS-редирект, а маркировка слетала — корень хрупкости KVAS_MARK).
cp -a "${SRC}/opt/etc/ndm/netfilter.d/100-vpn-mark"      "${DATA}/opt/etc/ndm/netfilter.d/"
# 090-iot-lockdown: изоляция недоверенных устройств от портов управления роутера
# (по MAC из /opt/etc/kvas-iot-lockdown.list, которым управляет веб-UI). Как и
# прочие хуки — в активный /opt/etc/ndm/netfilter.d/, иначе NDM его не запустит.
cp -a "${SRC}/opt/etc/ndm/netfilter.d/090-iot-lockdown"  "${DATA}/opt/etc/ndm/netfilter.d/"

# Права: фиксированные, не зависят от umask/прав в рабочей копии сборщика
# (с umask 077 каталоги в пакете получили бы 700).
find "${DATA}" -type d -exec chmod 755 {} +
find "${DATA}" -type f -exec chmod 644 {} +

# Права на исполнение
chmod -R a+x "${DATA}/opt/apps/kvas/bin"          2>/dev/null || true
chmod -R a+x "${DATA}/opt/apps/kvas/etc/init.d"   2>/dev/null || true
chmod -R a+x "${DATA}/opt/apps/kvas/etc/ndm"      2>/dev/null || true
chmod a+x   "${DATA}/opt/etc/init.d/S96kvas" \
            "${DATA}/opt/etc/init.d/S99kvas-awg-route" \
            "${DATA}/opt/etc/ndm/fs.d/15-kvas-start.sh" \
            "${DATA}/opt/etc/ndm/netfilter.d/100-dns-local" \
            "${DATA}/opt/etc/ndm/netfilter.d/100-vpn-mark" \
            "${DATA}/opt/etc/ndm/netfilter.d/090-iot-lockdown"

INSTALLED_SIZE="$(du -sb "${DATA}" | cut -f1)"

# 3. control
cat > "${CTRL}/control" <<EOF
Package: ${PKG_NAME}
Version: ${PKG_VERSION}
Depends: libpcre, jq, curl, knot-dig, nano-full, cron, bind-dig, dnsmasq-full, ipset, dnscrypt-proxy2, iptables
Source: https://github.com/shamanWeb/kvasec
Maintainer: shamanWeb
Architecture: all
Description: KVASEC VPN client for Keenetic (${PKG_VERSION})
Section: utils
Priority: optional
Installed-Size: ${INSTALLED_SIZE}
EOF

# 4. postinst
#    - генерирует bin/libs/ndm из etc/ndm/ndm (несёт RULE_PRIORITY=99);
#    - конфиги засеваются ТОЛЬКО при первой установке (upgrade не затирает).
cat > "${CTRL}/postinst" <<POSTINST
#!/bin/sh
if [ "\$1" = "configure" ] || [ -z "\$1" ]; then
    mkdir -p /opt/etc/ndm/watch.d /opt/etc/dnsmasq.d /opt/etc/adblock /opt/var/log
    chown root:root /opt/etc/ndm/watch.d 2>/dev/null

    # Сбор «Последняя минута» (block_watch) удалён в 1.4.5. При обновлении с
    # прежних версий гасим его, если он запущен, и убираем его drop-in dnsmasq
    # (журнал DNS теперь постоянный — kvas-dns-log.dnsmasq ниже).
    watch_pid_file=/tmp/kvas-block-watch.pid
    watch_lock_dir=/tmp/kvas-block-watch.lock.d
    watch_dns_conf=/opt/etc/dnsmasq.d/kvas-monitor-dns.dnsmasq
    bypass_pid_file=/tmp/kvas-bypass-check.pid
    bypass_lock_file=/tmp/kvas-bypass-check.lock
    bypass_lock_dir=/tmp/kvas-bypass-check.lock.d
    # Releases before the dedicated PID file used the lock file as PID storage.
    [ -s "\${bypass_pid_file}" ] || bypass_pid_file="\${bypass_lock_file}"
    if [ -s "\${bypass_pid_file}" ]; then
        bypass_pid=\$(cat "\${bypass_pid_file}" 2>/dev/null)
        case "\${bypass_pid}" in
            *[!0-9]*|'') ;;
            *)
                if [ -r "/proc/\${bypass_pid}/cmdline" ] && \
                    tr '\000' ' ' < "/proc/\${bypass_pid}/cmdline" | grep -q '[b]ypass_check.sh'; then
                    kill "\${bypass_pid}" 2>/dev/null || true
                    for bypass_wait in 1 2 3; do
                        kill -0 "\${bypass_pid}" 2>/dev/null || break
                        sleep 1
                    done
                fi
                ;;
        esac
    fi
    rm -f /tmp/kvas-bypass-check.pid "\${bypass_lock_file}" /tmp/kvas-bypass-check.progress /tmp/kvas-bypass-check.json /tmp/kvas-bypass-check.log
    rmdir "\${bypass_lock_dir}" 2>/dev/null || true
    if [ -s "\${watch_pid_file}" ]; then
        watch_pid=\$(cat "\${watch_pid_file}" 2>/dev/null)
        case "\${watch_pid}" in
            *[!0-9]*|'') ;;
            *)
                if [ -r "/proc/\${watch_pid}/cmdline" ] && \
                    tr '\000' ' ' < "/proc/\${watch_pid}/cmdline" | grep -q '[b]lock_watch.sh'; then
                    kill "\${watch_pid}" 2>/dev/null || true
                    for watch_wait in 1 2 3; do
                        kill -0 "\${watch_pid}" 2>/dev/null || break
                        sleep 1
                    done
                fi
                ;;
        esac
    fi
    rm -f "\${watch_pid_file}" /tmp/kvas-block-watch.events /tmp/kvas-block-watch.log
    rmdir "\${watch_lock_dir}" 2>/dev/null || true
    _dns_restart=""
    if [ -f "\${watch_dns_conf}" ]; then
        rm -f "\${watch_dns_conf}"
        _dns_restart=1
    fi
    # Постоянный журнал DNS в RAM (/tmp/kvas-dns.log) для «последних 100 DNS» и
    # мониторинга трафика. log-* — стартовые опции: нужен рестарт dnsmasq, только
    # если drop-in новый/изменился и dnsmasq запущен (при AdGuard он остановлен —
    # его не поднимаем, иначе конфликт за порт).
    if ! cmp -s /opt/apps/kvas/etc/conf/kvas-dns-log.dnsmasq /opt/etc/dnsmasq.d/kvas-dns-log.dnsmasq; then
        cp -f /opt/apps/kvas/etc/conf/kvas-dns-log.dnsmasq /opt/etc/dnsmasq.d/kvas-dns-log.dnsmasq
        _dns_restart=1
    fi
    if [ -n "\${_dns_restart}" ] && pidof dnsmasq >/dev/null 2>&1; then
        [ -f /tmp/kvas-dns.log ] || : > /tmp/kvas-dns.log
        chown nobody /tmp/kvas-dns.log 2>/dev/null
        [ -x /opt/etc/init.d/S56dnsmasq ] && /opt/etc/init.d/S56dnsmasq restart >/dev/null 2>&1
    fi

    ln -sf /opt/apps/kvas/bin/kvas /opt/bin/kvas

    # Migration from releases with VLESS/Xray.  These files and the init link
    # belonged to KVASEC; stop only this managed service and leave a separately
    # installed user Xray package untouched.
    [ -x /opt/etc/init.d/S97xray ] && /opt/etc/init.d/S97xray stop >/dev/null 2>&1 || true
    rm -f /opt/etc/init.d/S97xray /var/run/xray.pid /opt/etc/kvas.vless /opt/etc/xray/kvas.json
    rmdir /opt/etc/xray 2>/dev/null || true
    rm -f /opt/etc/cron.5mins/check_vpn

    # Старый выбранный клиент нельзя оставлять рабочей конфигурацией: в новой
    # версии поддерживается только AmneziaWG (opkgtunNN). Список доменов и DNS
    # настройки сохраняем, а выбор туннеля попросит повторить «kvas vpn set».
    legacy_inface=\$(sed -n 's/^INFACE_ENT=//p' /opt/etc/kvas.conf 2>/dev/null | head -n 1)
    case "\${legacy_inface}" in
        ''|opkgtun[0-9]*) ;;
        *) sed -i 's/^INFACE_ENT=.*/INFACE_ENT=/; s/^INFACE_CLI=.*/INFACE_CLI=/' /opt/etc/kvas.conf ;;
    esac

    # bin/libs/ndm генерируется из etc/ndm/ndm — так фикс RULE_PRIORITY попадает в рантайм-хук
    cp -f /opt/apps/kvas/etc/ndm/ndm /opt/apps/kvas/bin/libs/ndm

    # Значения по умолчанию только при первой установке (не затираем конфиг при upgrade)
    [ -f /opt/etc/kvas.conf ]            || cp -f /opt/apps/kvas/etc/conf/kvas.conf     /opt/etc/kvas.conf
    [ -f /opt/etc/kvas.list ]            || cp -f /opt/apps/kvas/etc/conf/kvas.list     /opt/etc/kvas.list
    [ -f /opt/etc/adblock/sources.list ] || cp -f /opt/apps/kvas/etc/conf/adblock.sources /opt/etc/adblock/sources.list

    # dnsmasq.conf: добавляем необходимые директивы если их нет.
    # conf-dir — загружает ipset=/домен/ правила из dnsmasq.d/kvas.dnsmasq.
    # server + no-resolv — форвардим через dnscrypt-proxy (порт из kvas.conf).
    # port=9753 — ОБЯЗАТЕЛЬНО: kvas DNAT'ит LAN-запросы (br0:53) на 127.0.0.1:9753
    #   (константа DNS_PORT=9753 в etc/ndm/ndm). Если dnsmasq слушает на 53, а не
    #   на 9753 — LAN-клиенты получают timeout, интернет на устройствах «не работает».
    dnsmasq_conf=/opt/etc/dnsmasq.conf
    touch "\${dnsmasq_conf}"
    grep -q 'conf-dir=/opt/etc/dnsmasq.d' "\${dnsmasq_conf}" 2>/dev/null || \
        echo 'conf-dir=/opt/etc/dnsmasq.d/,*.dnsmasq' >> "\${dnsmasq_conf}"
    if ! grep -q '^server=' "\${dnsmasq_conf}" 2>/dev/null; then
        dns_crypt_port=\$(grep '^DNS_CRYPT_PORT=' /opt/etc/kvas.conf 2>/dev/null | cut -d= -f2)
        dns_crypt_port=\${dns_crypt_port:-9153}
        printf 'no-resolv\nserver=127.0.0.1#%s\n' "\${dns_crypt_port}" >> "\${dnsmasq_conf}"
    fi
    if ! grep -q '^port=9753' "\${dnsmasq_conf}" 2>/dev/null; then
        sed -i '/^port=/d' "\${dnsmasq_conf}"
        echo 'port=9753' >> "\${dnsmasq_conf}"
    fi

    # Блокировка DoH: сниппет с именами публичных DoH-серверов -> 0.0.0.0,
    # чтобы браузеры не обходили dnsmasq (DoT/853 глушит watcher в iptables).
    cp -f /opt/apps/kvas/etc/conf/kvas-doh-block.dnsmasq /opt/etc/dnsmasq.d/kvas-doh-block.dnsmasq 2>/dev/null

    chmod -R +x /opt/apps/kvas/bin/*        2>/dev/null
    chmod -R +x /opt/apps/kvas/etc/init.d/* 2>/dev/null
    chmod -R +x /opt/apps/kvas/etc/ndm/*    2>/dev/null

    kvas_conf=/opt/etc/kvas.conf
    touch "\${kvas_conf}"
    if grep -q "^APP_VERSION=" "\${kvas_conf}" 2>/dev/null; then
        sed -i "s/^APP_VERSION=.*/APP_VERSION=${PKG_VERSION}/" "\${kvas_conf}"
    else
        echo "APP_VERSION=${PKG_VERSION}" >> "\${kvas_conf}"
    fi
    # В прежнем формате номер сборки хранился отдельно в APP_RELEASE.
    # SemVer теперь целиком в APP_VERSION; очищаем старое значение при миграции.
    if grep -q "^APP_RELEASE=" "\${kvas_conf}" 2>/dev/null; then
        sed -i "s/^APP_RELEASE=.*/APP_RELEASE=/" "\${kvas_conf}"
    else
        echo "APP_RELEASE=" >> "\${kvas_conf}"
    fi

    # Пересоздаём маршрутизацию kvas ПОСЛЕ установки (в фоне).
    # Критично: при --force-reinstall/upgrade старый пакет при удалении флашит
    # iptables (цепочка KVAS_MARK пропадает), а установка сама правила не создаёт →
    # selective-routing не работает до ручного 'kvas update'. init пересоздаёт
    # KVAS_MARK, таблицу 1001, ip rule (fwmark→1001) и наполняет ipset.
    # Запускается только если интерфейс уже настроен (INFACE_ENT задан);
    # на чистой установке маршрутизацию поднимет 'kvas setup'.
    # Сторож перезапускаем ПОСЛЕ init, одним фоновым заданием: параллельно они оба
    # видели «KVAS_MARK неполна» и собирали её дважды (18 правил вместо 9).
    _kvas_init=""
    grep -q '^INFACE_ENT=.\+' "\${kvas_conf}" 2>/dev/null && _kvas_init=1

    # Watcher маршрутизации для НЕ-NDM AmneziaWG-туннеля (opkgtunNN).
    # Держит default/rule/KVAS_MARK при переподключении туннеля и сбросах NDM.
    # Для не-opkgtun интерфейсов демон сам сразу выходит — ставим всегда.
    chmod +x /opt/etc/init.d/S99kvas-awg-route 2>/dev/null
    # rc.unslung запускает ВСЕ исполняемые /opt/etc/init.d/S* — ручные копии сторожа
    # (S99kvas-awg-route.bak, .pre-…) стартовали бы вторым сторожем, без флага паузы.
    for _old in /opt/etc/init.d/S99kvas-awg-route.*; do
        [ -f "\${_old}" ] && chmod -x "\${_old}"
    done
    (
        [ -n "\${_kvas_init}" ] && /opt/apps/kvas/bin/kvas init >/dev/null 2>&1
        /opt/etc/init.d/S99kvas-awg-route restart >/dev/null 2>&1
    ) </dev/null >/dev/null 2>&1 &

    # Сборщик истории DPI-интерференции для дашборда веб-монитора (раз в минуту).
    # Пишет дропы туннеля opkgtunNN в кольцевой буфер 24ч. Идемпотентно.
    chmod +x /opt/apps/kvas/bin/monitor/dpi_history.sh 2>/dev/null
    if [ -f /opt/etc/crontab ] && ! grep -q 'dpi_history.sh' /opt/etc/crontab; then
        echo '* * * * * root /opt/apps/kvas/bin/monitor/dpi_history.sh' >> /opt/etc/crontab
        _cron_restart=1
    fi
    # Ограничение журнала DNS (иначе растёт в RAM без предела).
    if [ -f /opt/etc/crontab ] && ! grep -q 'dns_log_trim.sh' /opt/etc/crontab; then
        echo '* * * * * root /opt/apps/kvas/bin/monitor/dns_log_trim.sh' >> /opt/etc/crontab
        _cron_restart=1
    fi
    [ -n "\${_cron_restart}" ] && [ -x /opt/etc/init.d/S10cron ] && /opt/etc/init.d/S10cron restart >/dev/null 2>&1

    # Web UI: если был включён, обязательно останавливаем старый socat/handler
    # перед стартом. Иначе «kvas monitor web» видит занятый порт и после upgrade
    # продолжает обслуживать старый handler из /tmp.
    if [ -f /opt/etc/kvas-monitor-web-enabled ]; then
        /opt/apps/kvas/bin/monitor/launcher.sh stop >/dev/null 2>&1
        /opt/apps/kvas/bin/kvas monitor web >/dev/null 2>&1 &
    fi
fi
exit 0
POSTINST
chmod +x "${CTRL}/postinst"

# 5. prerm / postrm.
#    ВНИМАНИЕ: opkg вызывает старые prerm/postrm с аргументом "remove" и при
#    `opkg install --force-reinstall` (так ставит kvas upgrade) — отличить обновление
#    от удаления по аргументам нельзя (проверено на роутере). Поэтому:
#    - prerm только останавливает сторож (на обновлении postinst его перезапустит);
#    - postrm запускает ОТЛОЖЕННУЮ уборку: если через 30 с пакета kvas нет — это было
#      удаление, убираем маршрутизацию (ip rule, table 1001, KVAS_MARK, DoT-блок) и
#      cron-строку. Перехват DNS и dnsmasq не трогаем: при dns-override родной DNS
#      Keenetic выключен, без перехвата LAN осталась бы без DNS. Полная уборка с
#      возвратом DNS — `kvas uninstall`.
cat > "${CTRL}/prerm" <<'PRERM'
#!/bin/sh
[ -x /opt/etc/init.d/S99kvas-awg-route ] && /opt/etc/init.d/S99kvas-awg-route stop >/dev/null 2>&1
exit 0
PRERM
cat > "${CTRL}/postrm" <<'POSTRM'
#!/bin/sh
(
    sleep 30
    opkg list-installed 2>/dev/null | grep -q '^kvas ' && exit 0
    # дубли правила (гонка сторожей) — до 8 штук; цикл ограничен, без риска зависнуть
    for _i in 1 2 3 4 5 6 7 8; do ip rule del fwmark 0xd1000/0xd1000 lookup 1001 2>/dev/null || break; done
    ip route flush table 1001 2>/dev/null
    for _r in $(iptables -w -t mangle -S PREROUTING 2>/dev/null | grep -n -- '-j KVAS_MARK' | cut -d: -f1 | sort -rn); do
        iptables -w -t mangle -D PREROUTING $((_r - 1)) 2>/dev/null
    done
    iptables -w -t mangle -F KVAS_MARK 2>/dev/null
    iptables -w -t mangle -X KVAS_MARK 2>/dev/null
    for _p in tcp udp; do
        while iptables -w -D FORWARD -i br0 -p $_p --dport 853 -j REJECT 2>/dev/null; do :; done
    done
    [ -f /opt/etc/crontab ] && sed -i '/dpi_history.sh/d; /dns_log_trim.sh/d' /opt/etc/crontab
    # дропины ротации зовут исполнитель из пакета — без пакета это ошибка cron раз в минуту;
    # флаги — вместе с ними, иначе после переустановки статус «включено», а ничего не запускается
    rm -f /opt/etc/cron.5mins/kvas-awg-rotate /opt/etc/cron.1min/kvas-awg-freeze \
        /opt/etc/kvas-rotate-enabled /opt/etc/kvas-rotate-freeze
    # Журнал DNS без обрезки рос бы в RAM — снимаем drop-in (рестарт dnsmasq
    # с тем же конфигом без log-*, DNS-перехват не трогаем).
    if [ -f /opt/etc/dnsmasq.d/kvas-dns-log.dnsmasq ]; then
        rm -f /opt/etc/dnsmasq.d/kvas-dns-log.dnsmasq
        pidof dnsmasq >/dev/null 2>&1 && [ -x /opt/etc/init.d/S56dnsmasq ] && /opt/etc/init.d/S56dnsmasq restart >/dev/null 2>&1
        rm -f /tmp/kvas-dns.log
    fi
    rm -f /opt/etc/kvas.paused
    logger -t kvas "postrm: пакет удалён — маршрутизация kvas убрана (DNS оставлен; полная уборка: kvas uninstall)"
) </dev/null >/dev/null 2>&1 &
exit 0
POSTRM
chmod +x "${CTRL}/prerm" "${CTRL}/postrm"

# 5. Упаковка (root:root, чтобы opkg ставил от root)
echo '2.0' > "${BUILD}/debian-binary"
tar --owner=0 --group=0 -czf "${BUILD}/control.tar.gz" -C "${CTRL}" .
tar --owner=0 --group=0 -czf "${BUILD}/data.tar.gz"    -C "${DATA}" ./opt
rm -f "${OUT_IPK}"
tar --owner=0 --group=0 -czf "${OUT_IPK}" -C "${BUILD}" ./debian-binary ./control.tar.gz ./data.tar.gz

echo "==> Готово: ${OUT_IPK}"
ls -l "${OUT_IPK}"
