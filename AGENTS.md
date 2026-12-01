# KVAS Session Memory

## Ключевые исправления (сессия 2026-07-30)

### 1. VPN-трафик не идёт через KVAS_LIST на v25+ → v10-330+

**Проблема**: SSTP/OpenConnect клиенты (172.16.x.x) не маршрутизируются через KVAS_LIST.  
**Причина**: `RULE_PRIORITY=1778` в ndm — правило fwmark стоит **ниже** system rule 104 (`from all lookup 4098`), которая перехватывает трафик раньше.  
**Фикс**: `RULE_PRIORITY=1778` → `99` (чтобы правило fwmark стояло выше правила 104).  
**Файл**: `opt/apps/kvas/etc/ndm/ndm` + `opt/apps/kvas/bin/libs/ndm` (оба экземпляра).

### 2. Web UI: страница маршрутизации — «Известные устройства — Нет устройств»

> Вкладка «Маршрутизация» и `route_devices` удалены 2026-11-21 (всё покрывает «Устройства»); #2–#3 — история.

**Проблема**: Вкладка «Маршрутизация» показывает «Нет устройств» в блоке известных устройств.  
**Причина**: В `manage.sh` у `action=route_devices` отсутствовал вывод `printf '{"ok":true,"devices":['` перед списком устройств → `JSON.parse` падал в catch.  
**Фикс**: Добавить `printf '{"ok":true,"devices":['` перед awk-выводом устройств.  
**Файл**: `opt/apps/kvas/bin/monitor/www/cgi-bin/manage.sh` (хэндлер `route_devices`).

### 3. Web UI: куча лишних IP (в т.ч. IPv6) в известных устройствах

**Проблема**: После фикса #2 устройства показывались, но с IPv6 адресами из ARP и публичными IP из conntrack.  
**Фиксы в `manage.sh` (`route_devices`)**:
- **ARP**: добавить фильтр `$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/` — только IPv4.
- **Conntrack**: добавить фильтр RFC 1918 — `_priv_re='src=(10\.[0-9]+\.[0-9]+\.[0-9]+|172\.(1[6-9]|2[0-9]|3[01])\.[0-9]+\.[0-9]+|192\.168\.[0-9]+\.[0-9]+)'` — только частные диапазоны.

**Версия с этими фиксами**: `kvas_1.1.9_beta-10-343_all.ipk`.

### 4. postinst не копирует ndm в libs

**Проблема**: На свежих прошивках (v10-330+) ndm используется из `/opt/apps/kvas/bin/libs/ndm`, но postinst базового ipk не копирует его туда из `/opt/apps/kvas/etc/ndm/ndm`.  
**Фикс**: Добавить `cp -f /opt/apps/kvas/etc/ndm/ndm /opt/apps/kvas/bin/libs/ndm` в postinst.  
**Реализовано**: В `mod331` скрипта сборки `build_fixed.ps1`.

### 5. conntrack flush при route refresh

**Проблема**: При обновлении маршрутов (`kvas route refresh`) сбрасывается вся таблица conntrack (`conntrack -D`), что разрывает активные соединения.  
**Фикс**: Удалить `conntrack -D` из `cmd_route_refresh` в файле route.  
**Реализовано**: В `mod332` скрипта сборки `build_fixed.ps1`.

### 6. data.sh: BusyBox sed не поддерживает \n

**Проблема**: В `data.sh` для парсинга DHCP bindings используется `sed 's/},{/}\n{/g'`. На BusyBox `\n` не интерпретируется как перевод строки.  
**Фикс**: Заменить sed на awk:  
```sh
awk -F'"' '/"ip":/ { ip = $4 } /"name":/ { name = $4; if (ip) { print ip "|" name; ip=""; name="" } }'
```  
**Примечание**: jq доступен на роутере, так что этот fallback используется редко, но на всякий случай.
**Статус**: до 2026-11-20 фикс в коде НЕ был применён (оставался sed). Применён в аудите: RCI отдаёт JSON
построчно с пробелом (`"ip": "x"`), поэтому разбор по полям `-F'"'` + сброс на `{`/`}`.

## Adblock-фиксы (сессия 2026-08-01, v344–v347)

### 7. kvas adblock on зависал на «Удаляем хосты, находящиеся в защищенном списке»

**Проблема**: `remove_white_hosts()` (main/adblock) строил гигантский regex из **всего** `/opt/etc/kvas.list` (`exclude_com=".*.$(cat kvas.list | tr -d '*' | sed ':a;N;$!ba;s/\n/$|.*./g')$"`) и гонял `grep -vE` по hosts-файлу — на BusyBox квадратично (27с на 1.5K записей × 1M строк; у пользователя список больше → «зависание»).  
**Фикс**: awk-фильтр с хэш-таблицей и перебором всех суффиксов хоста — **1:1 совпадение** со старым regex, 2с:
```awk
NR==FNR { gsub(/\*/, "", $0); if ($0 !~ /^#/ && $0 != "") wl[$0]=1; next }
{ host=$2; keep=1; h=host
  while (h != "") { if (h in wl) { keep=0; break }; h=substr(h,2) }
  if (keep) print }
```
**Файлы**: `bin/main/adblock` (`remove_white_hosts`, ~строки 145-164) + `bin/libs/adblock` (`ads_remove_white_hosts`, ~строки 229-248).

### 8. Загрузка источников падала при неудачном curl

**Проблема**: если `curl` не скачал источник (нет соединения / GitHub rate-limit с HTML), `/opt/tmp/hosts.tmp` не создавался → `cat` падал («can't open /opt/tmp/hosts.tmp»).  
**Фикс**: после curl проверка `[ ! -s "${TMP_FILE}" ]` → источник пишется в `/opt/tmp/kvas.err.log` и пропускается (как HTML-ошибки).  
**Файл**: `bin/main/adblock`, `load_adblock_hosts()`.

### 9. Семантика `kvas adblock add/del` перевернута + новый постоянный список block.list

**Проблема**: `kvas adblock add <host>` добавлял домен в **список исключений** (`exception.list`, белый список) — т.е. убирал из блокировки, что неочевидно. А `del` из-за бага правил **не тот файл** (sed по `ADBLOCK_HOSTS_FILE` вместо `ADBLOCK_LIST_EXCEPTION`), поэтому домен не возвращался в блокировку.  
**Фикс (v346-v347)**: семантика перевернута:
- `kvas adblock add <host>` — добавляет в постоянный `/opt/etc/adblock/block.list` + сразу в `ads.kvas.list`, и **убирает домен из `exception.list`**; перезапуск dnsmasq.
- `kvas adblock del <host>` — удаляет из `block.list`, `ads.kvas.list` и `exception.list`.
- `block.list` подхватывается при каждом обновлении: `main/adblock` в `add_regular_ads()` дописывает `sed 's/^/0.0.0.0 /' block.list` в hosts-файл — добавленные домены не теряются.

**Файлы**: `bin/libs/adblock` (`cmd_ads_add_host`, `cmd_ads_del_from_skip_list`), `bin/libs/main` (`ADBLOCK_BLOCK_FILE=/opt/etc/adblock/block.list`), `bin/main/adblock` (`add_regular_ads`).

### 10. mail.ru-реклама (rs.mail.ru, ads.vk.com) не покрывалась источниками

**Проблема**: ни StevenBlack, ни другие активные источники не содержали `rs.mail.ru` (лента-реклама mail.ru) и `ads.vk.com` (VK Ads). `rs.mail.ru` есть только в blocklistproject (закомментирован в sources.list), `ads.vk.com` — нигде.  
**Фикс**: домены зашиты в `add_regular_ads()` (`main/adblock`) — блокируются при каждом обновлении.

## Сборка

Пакет собирается **из git-дерева**: `./build.sh <version>` (или `make build`), раскладка —
каталог `opt/`. Правки в репо попадают в ipk напрямую. CI (`.github/workflows/build.yml`):
сборка → `make test` → `make lint` (shellcheck, блокирует) → GitHub Release, откуда
тянет `kvas upgrade`. Подробности — `BUILD.md`.

Проверки перед коммитом: `make verify`, `make test`, `make lint`.

**История**: до ~окт. 2026 ipk собирался на Windows (`build_fixed.ps1`, номера
`kvas_1.1.9_beta-10-3xx`); эта схема удалена. Номера v331–v352 в разделах выше — ссылки на
те сборки (346/347 использовались дважды: proxy и adblock — разные ветки).

## External SOCKS5 Proxy (v347, на базе 3proxy)

> ⚠ (аудит 2026-11-20) Кода этой функции в репозитории НЕТ: `libs/vless`, `proxy_ext_*`, `kvas proxy` —
> отсутствуют (жили в старой Windows-сборке). Раздел — историческая справка, не описание текущего пакета.

### Зачем 3proxy
xray-вариант (v346) не зашёл: внешние клиенты с SOCKS5 auth (Chrome) не подключались (ERR_UNEXPECTED_PROXY_AUTH). По статье форума Keenetic (forum.keenetic.ru/topic/3543) рабочая схема — 3proxy. Доступ извне через KeenDNS без проброса портов.

### Исполнение
- **3proxy** слушает на `0.0.0.0:<port>` (по умолч. 1080), `auth strong`, пароли в `/opt/etc/3proxy/passwd`
- **Routing по KVAS_LIST** через `allow`+`parent`:
  - `allow * * *<домены KVAS_LIST> * CONNECT,UDPASSOC` → `parent 1000 socks5 127.0.0.1 1097` (туннель)
  - `allow * * * * CONNECT,UDPASSOC` → direct
- **Внутренний xray (1097) не трогается** — работает как раньше
- Конфиг: `/opt/etc/3proxy/3proxy.cfg`, авто-перезагрузка через `monitor`
- **3proxy ставится автоматически** при `kvas proxy on` (`opkg install 3proxy`), если не установлен
- **Миграция с v346**: `_proxy_ext_cleanup_xray()` удаляет лишний proxy-ext/direct из xray.json
- Пароль генерируется автоматически (md5 от timestamp) при `kvas proxy on`, если не задан

### Команды
- `kvas proxy on [port] [password]` — включить прокси (авто-установка 3proxy)
- `kvas proxy off` — выключить прокси (стоп 3proxy)
- `kvas proxy status` — статус
- `kvas proxy passwd <user> <pass>` — сменить логин/пароль

### Файлы
- `opt/apps/kvas/bin/libs/vless` — `proxy_ext_on/off/status/passwd`, `_proxy_ext_*`
- `opt/apps/kvas/bin/kvas` — `proxy)` case в CLI

## Родительский контроль в WebUI (v348)

**Идея**: вкладка «Родительский контроль» между «Маршрутизация» и «Мониторинг трафика» блокирует сайты через `kvas adblock add/del` (тот же механизм, что перманентный block.list). Домены резолвятся в 0.0.0.0.

**Изменения**:
- `index.html`:
  - Вкладка `tab-parental` (между route и monitor), карточка с `#parentalList` + `#parentalInput`.
  - Скрытая parental-карточка из tab-manage удалена (строки ~174-183).
  - `loadParentalList()` добавлен в `showMain()` (рядом с loadRouteLists).
  - JS `loadParentalList/parentalAdd/parentalDel` — уже были, формат ответа `{"ok":true,"sites":[...]}`.
- `manage.sh`:
  - `PARENTAL_LIST=/opt/etc/adblock/block.list` (строка 12).
  - `parental_add` = `$KVAS_BIN adblock add <domain>`; `parental_del` = `$KVAS_BIN adblock del <domain>`.
  - Старый механизм через `/opt/etc/hosts` (update_parental_hosts, строка 137) **удалён** — блокировка только через adblock.
  - `parental_list` по-прежнему читает PARENTAL_LIST (теперь block.list).

**Примечание**: PARENTAL_PAGE (`blocked.html`) больше не используется — блокировка идёт на 0.0.0.0, а не на страницу-заглушку.

### 12. v348 баг: кнопки «Добавить»/«Удалить» в parental не работали (TypeError)

**Проблема**: `parentalAdd()`/`parentalDel()` вызывали `apiBtn(url, null, cb)`. В `apiBtn` первым делом выполняется `loadingBtn(btn, true)`, а `loadingBtn` при `btn=null` падал на `btn._text` (TypeError) → `fetch` вообще не выполнялся, кнопки «не работали».
**Фикс (v349)**: добавить guard в `loadingBtn`: `if (!btn) return;`.
**Файл**: `index.html` — `loadingBtn()` (строка ~372).
**Версия**: `kvas_1.1.9_beta-10-349_all.ipk`.

### 13. v350: «Заблокировано» но сайт не блочит + долгий рестарт dnsmasq

**Симптомы**: WebUI пишет «Заблокировано», но домен открывается; блокировка нестабильна / долго ждать.

**Диагностика (роутер)**: механизм исправен — запись `0.0.0.0 <domain>` попадает в `/opt/etc/adblock/ads.kvas.list`, `dig <domain> @127.0.0.1 -p 9753 +short` → `0.0.0.0`, ПК через 192.168.4.1 → `nslookup` → `0.0.0.0`. Не срабатывал повторный add (ya.ru уже был в block.list).

**Причины**:
1. `cmd_ads_add_host` (libs/adblock) использовал `grep -q "${host}"` без точного совпадения по block.list → если домен уже в списке (или совпадает как подстрока) → warning «уже добавлен» → запись `0.0.0.0 <host>` в `ads.kvas.list` НЕ дописывалась, но WebUI всё равно показывал «Заблокировано».
2. `restart_dns_service` делал полный `S56dnsmasq restart` — с 514k-строк файлом ads.kvas.list это медленно.

**Фикс (v350, libs/adblock)**:
- `cmd_ads_add_host`: точная проверка `grep -qxF "${host}"` в block.list; домен в `ads.kvas.list` гарантируется отдельной проверкой `grep -qF "0.0.0.0 ${host}"` → дописывается при необходимости; рестарт вызывается всегда.
- `restart_dns_service`: вместо полного рестарта — `kill -HUP "$(pidof dnsmasq)"` (dnsmasq мгновенно перечитывает addn-hosts), fallback на `S56dnsmasq restart`.

**Версия**: `kvas_1.1.9_beta-10-350_all.ipk`.

### 14. v351: кнопки Adblock on/off + авто-включение adblock в родительском контроле

**Проблема**: если `kvas adblock on` не включён, в dnsmasq.conf нет `addn-hosts=/opt/etc/adblock/ads.kvas.list` → parental-домены в ads.kvas.list не читаются → родительский контроль не работает. Плюс `kvas adblock on` из CLI жёстко передаёт `ask` (задаёт вопросы) — для CGI не годится.

**Решение (v351)**:
- Вкладка «Родительский контроль»: блок статуса adblock + кнопки **Adblock on** / **Adblock off**.
- `manage.sh` новые actions (без вопросов, напрямую правят dnsmasq.conf):
  - `adblock_status` — `{"ok":true,"adblock":"on"/"off"}` (по наличию addn-hosts).
  - `adblock_on` — добавить `addn-hosts=/opt/etc/adblock/ads.kvas.list` в dnsmasq.conf (если нет); если ads.kvas.list отсутствует — сгенерировать `sh /opt/apps/kvas/bin/main/adblock`; рестарт dnsmasq.
  - `adblock_off` — `sed -i '/addn-hosts=.../d'` dnsmasq.conf + рестарт.
- `parental_add` — перед `kvas adblock add` авто-включает adblock (если выключен).
- `index.html` — `loadAdblockStatus()` в `showMain()`, JS `adblockOn/adblockOff`.

**Скорость**: задержка блокировки = время, которое dnsmasq тратит на перечитывание ads.kvas.list (~514k строк) по SIGHUP/рестарту. hostsdir (inotify) мог бы дать мгновенную блокировку, но рискованно — не внедрялось.

**Версия**: `kvas_1.1.9_beta-10-351_all.ipk`.

### 15. v352: upgrade падал на «Файл списка хостов-исключений ... не восстановлен»

**Симптом**: при `kvas upgrade` (после установки нового ipk) на шаге восстановления конфигов из бэкапа:
```
cp: can't create '/opt/etc/adblock/exception.list': No such file or directory
ОШИБКА
```
**Причина**: `restore_backup()` (`main/setup`, строки ~96-135) делал `cp -f backup dest` без создания родительской директории. `/opt/etc/adblock/` появляется только при `kvas adblock on`, поэтому при чистой установке/апгрейде cp для `exception.list` (и `ads.kvas.list`, `sources.list`) падал.
**Фикс (v352)**: в `restore_backup()` перед обоими `cp` добавить `mkdir -p "$(dirname "${dest_file}")"`.
**Примечание (исправлено аудитом 2026-11-20)**: утверждение «`/opt/etc/adblock/` не удаляется при upgrade» НЕВЕРНО —
`kvas upgrade` делает `kvas uninstall` → `rm_dir /opt/etc/adblock`, `block.list` в бэкап не входит и теряется.
Лечится переходом upgrade на `opkg install --force-reinstall` без uninstall (план аудита, п.3.1).

**Версия**: `kvas_1.1.9_beta-10-352_all.ipk`.

## Управление устройствами в WebUI (вкладка «Устройства»)

**Идея**: вкладка `tab-devices` (после «Управление», перед «Родительский контроль») даёт
по-устройственный выбор режима доступа в интернет — без ручного ввода IP в списки.

**Четыре режима**. Первые три — маршрутизация (поверх per-source-IP ключей
`/opt/etc/kvas.conf`); четвёртый — доступ (штатный механизм Keenetic, по MAC):
- **По спискам** (`list`, по умолчанию) — устройства НЕТ ни в одном поадресном ключе;
  обход даёт общее home-правило (`ip4__add_routing_for_home`, ndm:589) для всей LAN.
- **Напрямую** (`exclude`) — IP в `route_excluded_ip` → правило `-s <ip> -j RETURN` в
  начале цепочки `KVAS_MARK`, весь трафик мимо тоннеля.
- **Всё в тоннель** (`full`) — IP в `route_full_ip` → весь трафик устройства в VPN.
- **Нет интернета** (`blocked`) — Keenetic hotspot `access=deny` по MAC через RCI
  (`POST /rci/ip/hotspot/host {mac,access:deny}` + `POST /rci/system/configuration/save`).
  Персистентно (переживает перезагрузку), НЕ iptables (иначе NDM сбрасывал бы правило).
  Доступно только для зарегистрированных устройств (есть MAC); для arp/conntrack-only
  IP без MAC кнопка блокировки неактивна. `blocked` имеет приоритет над маршрутным
  режимом в отображении; при переключении на любой маршрутный режим блокировка
  автоматически снимается (permit+save).

**Важно (архитектура)**: home-правило тоннелит listed-домены для ВСЕЙ LAN, поэтому
«по спискам» = просто отсутствие IP в `full`/`exclude` (отдельный ключ не нужен; из-за
этого `route_by_list_ip` фактически избыточен и вкладкой не используется). Маршрутизация —
по IP, блокировка интернета — по MAC.

**Файлы**:
- `opt/bin/monitor/www/cgi-bin/manage.sh`:
  - `device_modes` — список устройств; авторитетный источник — Keenetic hotspot
    (`rci/show/ip/hotspot` → `ip|name|mac|access`), плюс DHCP/ARP/conntrack для IP, не
    попавших в hotspot. Режим считается awk-ом: `deny`→`blocked` (приоритет), иначе по
    множествам `route_full_ip`/`route_excluded_ip` (`ENVIRON`). Имена JSON-экранируются.
    **Фильтр `in_lan`** (denylist, не allowlist): устройство = on-link сосед в подсети
    ЛЮБОГО интерфейса (кроме lo), но НЕ собственный адрес роутера и НЕ broadcast. Данные —
    `KVAS_IFADDR` из `ip -o -f inet addr show` в формате `ip/prefix|broadcast` (broadcast
    берётся из поля `brd`, только если `$5=="brd"` — у /32-интерфейсов его нет). Собственные
    IP (все интерфейсы) → set `selfip`; broadcast’ы → set `bcast`; принадлежность подсети —
    целочисленной арифметикой (`blk=2^(32-pfx)`, без битовых операций, которых может не быть
    в busybox awk). Настроенные `full`/`exclude` IP показываем ВСЕГДА (в обход фильтра).
    Так отсекаются адреса роутера, broadcast, WAN/туннель и удалённые служебные IP (из
    conntrack), а реальные LAN- и VPN-клиенты (на своих интерфейсах, напр. 172.16.x SSTP/OC)
    остаются. Нет интерфейсов → fail-open (показываем всё). ВАЖНО: jq на роутере собран БЕЗ
    oniguruma → `gsub/test/match` недоступны, для очистки `|` в имени — `split("|")|join(" ")`.
  - `device_set_mode&ip=&mac=&mode=list|full|exclude|block`:
    - `block` — hotspot `deny` по MAC + config save (требует MAC, иначе ошибка).
    - маршрутные — если устройство было `deny`, сперва `permit`+save; затем убирает IP из
      обоих ключей, добавляет в целевой (для `list` — никуда), один `kvas route refresh`.
- `opt/bin/monitor/www/index.html`: вкладка `tab-devices`, хук в `switchTab` (lazy
  `loadDeviceModes()`), JS `loadDeviceModes`/`setDeviceMode` (кнопки через DOM-API,
  имена устройств — `textContent`, без innerHTML → без XSS из DHCP-имён).

**Проверено на живом роутере**: `device_modes` отдаёт валидный JSON с реальными именами;
`device_set_mode exclude` пишет ключ, `route refresh` создаёт `-A KVAS_MARK -s <ip>/32 -j
RETURN`, возврат в `list` чистит ключ.

### Фикс: «Напрямую» (route_excluded_ip) ломал DNS устройству

**Симптом**: устройство в режиме «Напрямую» теряло интернет (DNS-запросы к 192.168.1.1:53
уходили в `[UNREPLIED]`), хотя уже установленные по IP соединения работали.
**Причина**: `ip4__chain__exclude_source_by_config` (ndm) вызывалась ДВАЖДЫ — для
`KVAS_MARK` (ndm:416, верно: убирает из туннеля) И для `KVAS_DNS` (ndm:618). Второй вызов
добавлял `-A KVAS_DNS -s <ip> -j RETURN`, т.е. исключал устройство из DNS-редиректа. Но
kvas dnsmasq слушает ТОЛЬКО `127.0.0.1:9753`, а на `:53` для не-завёрнутых клиентов ответа
нет (нативный Keenetic DNS не отвечает — у юзера он не фолбэчит) → DNS ломался.
**Фикс**: закомментирован вызов `ip4__chain__exclude_source_by_config` для DNS-цепочки в
`ip4__dns__create_chain` (ndm:618). Теперь «Напрямую» убирает устройство только из туннеля
(KVAS_MARK), а DNS по-прежнему резолвится через kvas dnsmasq (adblock тоже применяется).
**Файл**: `opt/etc/ndm/ndm` (`ip4__dns__create_chain`). KVAS_DNS кэшируется, но `kvas route
refresh` её пересоздаёт, так что фикс подхватывается. Проверено: в режиме exclude у
устройства есть `KVAS_MARK ... RETURN`, но НЕТ `KVAS_DNS ... RETURN`.

## Веб-монитор: источник DNS для «Проверить последние 100 DNS»

**Как наполняется**: вкладка «Мониторинг обхода» → «Проверить последние 100 DNS» читает
журнал DNS-запросов (`bypass_check.sh` → `observed_dns_domains`). Источник: если активен
AdGuard — его query-лог; иначе `/tmp/kvas-dns.log`. **С 1.4.5 журнал постоянный**: drop-in
`/opt/etc/dnsmasq.d/kvas-dns-log.dnsmasq` (`log-queries=extra`, `log-facility=/tmp/kvas-dns.log`,
`log-async`) ставит postinst (рестарт dnsmasq — только если drop-in новый/изменился и dnsmasq
запущен). Файл в RAM, не на флешке; размер держит cron `monitor/dns_log_trim.sh` (20000 строк,
обрезка НА МЕСТЕ через `cat >` — dnsmasq держит файл открытым; `rm`/`mv` журнала запрещены, иначе
dnsmasq пишет в удалённый inode до рестарта — поэтому `monitor__enable/disable_dns_log` пустые).
postrm снимает drop-in и cron-строку. Журнал же даёт имена доменов мониторингу трафика (data.sh).

В историю идут только запросы устройств: без `127.0.0.1`/адресов роутера (ipset-обход списка),
`*.arpa` и доменов, которые dnsmasq сам ответил `0.0.0.0`/`::` (adblock, DoH-блок); порядок — по
последнему запросу. Резолв в проверке — через kvas dnsmasq `127.0.0.1:9753` (`dig @… -p`) +
`curl --resolve`: `resolv.conf` роутера смотрит на DNS провайдера, тот для заблокированных
доменов отдаёт заглушку → ложный «через AWG не открылся».

**Классификация** (`bypass_check.sh`, 2026-11-21): «в VPN» = домен совпадает с записью kvas.list
или её поддомен (как `ipset=/x/` в dnsmasq; `vpn_entry` отдаёт саму запись — её удаляет «Убрать из
VPN»). Раньше сравнивалось точное имя: поддомены `*.facebook.com`, `*.googleapis.com` проверялись
напрямую и предлагались «к добавлению». curl 60/51 (сертификат не для имени) — сервер ОТВЕТИЛ:
оба пути так → `no_web` (служебный адрес CDN/API); напрямую нет, через AWG так → AWG помогает.
403/451 напрямую для домена вне списка повторяется через AWG: 2xx/3xx → `geo_blocked_awg_ok`.
UI: группы (AWG поможет → не работает через VPN → недоступно → отказ сайта → доступно),
«Только проблемы», 404 у API = «доступен», «Добавить *.<основной домен>».

Сбор «Последняя минута: подозрительные блокировки» (`block_watch.sh`, conntrack UNREPLIED)
удалён 2026-11-21 по решению владельца; postinst гасит его при обновлении со старых версий.

### Фикс: «призрак» AdGuard подавлял живой захват DNS

**Симптом**: watcher включён, но `/tmp/kvas-dns.log`/drop-in не создаются, «последние 100
DNS» пусто или устарело.
**Причина**: `adguard_querylog_active()` (auto) проверял только `pidof AdGuardHome`. Если
AdGuard оставлен запущенным, но НЕ резолвер (DNS идёт через kvas dnsmasq :9753), его
query-лог протухает, а код всё равно считал его источником → `enable_dns_capture` пропускал
живой dnsmasq-захват (ранний `return 0`), а `observed_dns_domains` читал мёртвый AdGuard-лог.
**Фикс**: `adguard_querylog_active` теперь требует И живой процесс, И свежий лог
(`find "$ADGUARD_QUERY_LOG" -mmin -${ADGUARD_QUERYLOG_FRESH_MIN:-60}`). Протухший AdGuard →
считается неактивным → используется dnsmasq-захват.
**Файлы**: `opt/bin/monitor/adguard_querylog.sh` (`adguard_querylog_active`).

## Изоляция устройств от админки роутера (вкладка «Устройства», 2026-10-14)

**Идея**: защита от «пивота» со взломанного IoT — запрет недоверенным устройствам (по MAC)
доступа к портам управления роутера (**SSH 22, Telnet 23, RCI 79, админка 80/443,
веб-монитор 8085**). Интернет/DNS устройства НЕ затрагиваются. Ортогонально режиму
маршрутизации: устройство может быть «по спискам» И изолировано одновременно.

**Почему именно так**: устройства в одной подсети общаются на L2 (свитч), роутер этот
трафик не видит → firewall’ом нельзя блокировать «IoT → ПК» в одном сегменте. Но можно
блокировать «IoT → сам роутер» (цепочка INPUT). Полная L2-изоляция требует отдельного
сегмента+SSID с переподключением устройств (не реализовано в UI).

**Механизм**:
- **Источник правды** — `/opt/etc/kvas-iot-lockdown.list` (один MAC в строке, нижний регистр).
- **Хук** `opt/etc/ndm/netfilter.d/090-iot-lockdown`: читает список, строит цепочку
  `_IOT_LOCKDOWN` (правило `-m mac --mac-source <mac> -p tcp --dport <port> -j DROP` на порт),
  джампит в неё из `INPUT -i br0`. Идемпотентен, срабатывает при каждой пересборке netfilter
  (переживает перезагрузку/`kvas route refresh`). **ВАЖНО**: ядро Keenetic БЕЗ `xt_multiport`
  → правила по одному порту (матч `mac` есть); `br0` = LAN-мост.
- **CGI** (`manage.sh`):
  - `device_modes` отдаёт доп. флаг `"isolated":true/false` (MAC в списке; env `KVAS_LOCKED`
    → awk-set `locked`, сравнение `tolower(mac)`).
  - `device_set_isolation&mac=&state=on|off`: `normalize_mac` (валидация+нижний регистр,
    `grep -Eo` с якорями гасит инъекцию `%0A`), проверяет что хук `-x` ДО правки списка,
    правит список (`grep -ivxF` убирает без дублей, добавляет если on), перезапускает хук
    и **делает readback** (`iptables -S _IOT_LOCKDOWN | grep -iF -- "--mac-source $mac"`) —
    не рапортует успех вслепую (принцип AGENTS #13). Хук экспортит свой PATH (iptables в
    /opt/sbin), т.к. вызывается и из NDM, и из CGI.
  - Хелперы `normalize_mac`, `iot_locked_macs`; константы `IOT_LOCKDOWN_LIST/HOOK`.
- **UI** (`index.html`): в строке устройства кнопка-тумблер «🔒 Изолировать»/«🔒 Изолировано»
  (класс `.btn.warn`, янтарный), только при наличии MAC; JS `setDeviceIsolation`.

**Проверено на живом роутере**: флаг isolated корректен (доверенные=false, IoT=true),
on/off правит список и число правил (11 MAC×6 портов=66 ⇄ 60), дедуп без учёта регистра,
плохой MAC отклоняется. Список host-specific (MAC юзера) — в ipk кладём хук пустым (список
создаётся в рантайме через UI).

## Хардненинг CGI веб-UI (2026-10-14, п.3 security-аудита)

Все правки — defense-in-depth поверх токен-аутентификации (панель LAN-only). Цель —
закрыть пост-ауth инъекции (config/argument/sed/info-disclosure), найденные аудитом.

**manage.sh** — валидация ввода перед использованием:
- Хелпер `valid_ip_or_cidr` (IPv4[/CIDR]); `valid_ifname` удалён вместе с вкладкой «Маршрутизация».
  **Ловушка awk**: в `valid_ip_or_cidr` НЕ использовать `END{exit 0}` — `exit N` в
  основном блоке выполняет END, который перезатёр бы код выхода (из-за этого `1.2.3.999`
  сначала проходил). Проверка октетов `$i+0>255` без END.
- `device_set_mode`: `mac` через `normalize_mac` (шёл в RCI-JSON и jq-фильтр без валидации),
  `ip` через `valid_ip_or_cidr`.
- `host_add`: очищенный домен в lower + `valid_domain` ДО `sed -i "s|^${clean}$|…"`
  (раньше без проверки → sed-инъекция/порча kvas.list).
- (закваски/`tags_*` удалены целиком 2026-11-20 — стандартного add/del/import достаточно.)
- Мин. длина пароля панели 4→8 (`set_pass`/`change_pass`); тест обновлён.

**data.sh**: `action=debug` и `action=test_data` (раскрывали `$PATH`, DNS-лог, срезы
conntrack) выключены по умолчанию — гейт `[ -f /opt/etc/kvas-monitor-debug ]`. В UI не
используются; включать флаг-файлом только для траблшутинга.

**launcher.sh**: python-fallback слушал `0.0.0.0` — теперь `bind='${MONITOR_BIND}'`
(LAN-IP), чтобы при отсутствии socat панель не выставлялась на WAN.

Проверено на живом роутере: плохие ip/mac/domain/iface отклоняются, валидные проходят,
`debug disabled`, все `make test` зелёные.

## Аудит 2026-11-20 (ветка build-from-repo): инварианты, которые не ломать

- **Токен WebUI** — только 32 hex (`check_token`); иначе `../<файл>` проходил как токен.
- **Пользовательский ввод не вклеивается в код awk/sed/регэкспы**: `awk -v` + сравнение строк.
- **Списки** (kvas.list, kvas.ipset, hosts, ads, exception, inface_equals) — только точное сравнение:
  `list_has_entry`/`list_remove_entry`, `inface_field` (libs/main). Никаких `sed "/$x/d"`, `grep "$x"`.
- **JSON из awk** — через `AWK_JESC`/`jesc()` (manage.sh): экранирование в замене `gsub` у busybox
  awk и mawk РАЗНОЕ. `url_decode` — на awk (printf `%b` в dash не знает `\x`).
- **innerHTML** в index.html — только через `esc()`.
- **Тело POST** — `head -c "$CONTENT_LENGTH"` (httpd экспортирует), не `cat`.
- **Импорт** только ДОПИСЫВАЕТ kvas.list (раньше `clear_file_content` переписывал весь список).
- **Закваски (tags) удалены целиком** — стандартных add/del/import достаточно.
- **CI**: версия = max git-тег + 1 PATCH; существующий релиз не перезаписывается.
  (2026-11-10 старый CI перезалил ассеты v1.4.0/v1.4.1 — их содержимое не соответствует исходным.)
- **build.sh** пакует только файлы под git, права фиксированные.
- **iptables-save и `iptables -S` по всей таблице на Keenetic ОБРЫВАЮТСЯ** (rc=1) на match'е прошивки
  `connndmmark`/`ndmmark` в INPUT: объявления цепочек (`:KVAS_MARK`) в выводе есть, правил после INPUT
  нет. Полный дамп обрывался ещё в nat (порядок nat, mangle, filter) — mangle не попадал вовсе,
  и проверки ndm «прыжок в KVAS_MARK уже есть?» всегда отвечали «нет» → дубль на каждом прогоне
  хука (сторож удалял ~470 в сутки). Исправлено: хелперы `ipt_chain_rules`/`ipt_chain_exists`
  (libs/main), `save_iptables` — поцепочечная эмуляция; проверки ndm — по нужной цепочке.
- **Целостность цепочек**: KVAS_MARK «целая» = есть `CONNMARK --save-mark`, KVAS_DNS = два DNAT на
  :9753. Пустую/неполную (NDM делает -F, не -X) хук очищает и наполняет заново, не удаляя
  (на неё ссылаются прыжки). Проверка KVAS_DNS — ДО проверки прыжка в ip4__dns__add_routing.
- Shadowsocks и libs/keen_api удалены полностью (вкл. ветки в ndm и заглушки). Остались только
  уборка после старых версий: S22shadowsocks/цепочки SHADOWSOCKS в uninstall, KVAS_DNAT_TO_PORT в ip4__flush.
- Локально `mkdir` — uutils coreutils 0.10, он НЕ атомарен (два процесса могут оба «создать»
  каталог); тесты локов подставляют `busybox mkdir`, как на роутере.
- Брутфорс WebUI: лимит 5 ошибок на адрес + общий 30 на всех. Общий потолок — компромисс:
  хост, меняющий 6+ IP, всё ещё может на 5 мин запереть вход всем; зато перебор с ротацией
  адресов упирается в лимит.
- **Флешка**: всё, что пишется постоянно (лог/PID/лок сторожа, `dpi_history`, `kvas_errors.log`), — сразу
  в `/tmp`, не в `/opt/tmp`. Симлинк `/opt/tmp → /tmp` делает `S96kvas start` только при загрузке; из
  postinst его не сделать — opkg в этот момент распаковывает через `/opt/tmp`. Замер 2026-11-21: 0 КБ
  записи на флешку за 10 мин в обычной работе.
- **Проверка обхода (bypass_check.sh)**: PID-файл/лок общие; прогон пишет прогресс/результат и снимает
  лок, только пока в PID-файле его `$$` (`is_owner`). Ловушка TERM обязана делать `exit` (иначе ash
  продолжает цикл — «Остановить» оставляла живые прогоны, они потом снимали лок нового и UI показывал
  пустой список). `stop_bypass_check` гасит и потомков (curl до 8 с). UI при открытии вкладки
  подхватывает идущую проверку/последний результат.
- **Вкладка «Маршрутизация» удалена** (2026-11-21, решение владельца): режимы устройств — во
  «Устройствах». Подсети/IP вручную — `kvas route add|del|list`, гостевые сети (сегменты, напр.
  `ikev2`) — `kvas vpn guest add|del`. Уже заданные `route_*_ip` и `INFACE_GUEST_ENT` в kvas.conf
  работают как прежде; `route_by_list_ip` по-прежнему избыточен (home-правило покрывает LAN).
- **Пауза** (`/opt/etc/kvas.paused`) проверяется в `ip4_mark_vpn_network` (ndm): иначе kvas init при
  загрузке (S96kvas), route refresh, postinst и хук 100-vpn-mark возвращали маршрутизацию — пауза
  держалась только для сторожа. Перехват DNS пауза не снимает.
- **Лок цепочек ndm** (`/tmp/kvas-ndm-chain.lock`) хранит PID держателя: мёртвый держатель — лок
  снимается сразу; без PID/зависший — по возрасту 120 с.
- **purge_unmarked** не трогает: адреса роутера, `route_excluded_ip` (IP, CIDR, диапазон a-b) и
  подсети интерфейсов без прыжка в KVAS_MARK (их трафик законно без метки). Прыжки читаются из
  `iptables -S PREROUTING` (mangle); обрыв дампа на ndmmark → запасной вариант br0. В awk — без `^`
  (busybox без math). Тест под локальным `busybox sh` не показателен: его встроенный `ip`
  игнорирует заглушку и видит интерфейсы ПК.
- План и статус аудита — локальный `docs/audit-2026-11.md` (вне git).

## Формат ipk
gzip(tar( debian-binary + control.tar.gz + data.tar.gz )), строки с LF.

## Сторож S99kvas-awg-route: утечки мимо туннеля (2026-11-09)

**Симптом**: PhpStorm периодически «License required … export control regulations» — запрос
к JetBrains ушёл с российского IP, хотя все домены лицензирования в KVAS_LIST.
**Причины** (все в стороже `opt/etc/init.d/S99kvas-awg-route`):
1. KeeneticOS периодически стирает KVAS_MARK (в логе `KVAS_MARK восстановлен`, несколько раз
   в сутки). Соединение, открытое в это окно, получает connmark 0, а цепочка делает
   `restore-mark` → `! NEW → RETURN` — оно идёт мимо туннеля **до закрытия** (keep-alive).
   **Фикс**: `purge_unmarked_conns` после восстановления — `conntrack -D -m 0 -s <lan> -d <ip>`
   для адресатов из KVAS_LIST (собственные IP роутера пропускаются).
2. Туннель лёг → default в table 1001 исчезает → помеченный трафик проваливается в main → WAN.
   **Фикс**: fail-closed `unreachable default metric 4000` в table 1001 (ndm
   `ip4__route__add_table` смотрит только на `^default … dev`, не мешает).
3. Два сторожа одновременно (два параллельных `restart`) → гонка check-then-add в ndm →
   дубли `PREROUTING -j KVAS_MARK`. **Фикс**: mkdir-лок + `kill_others` в stop + `dedupe_rules`
   (PREROUTING-прыжки, DoT 853) и дедуп ip rule.

## Переключатель туннеля: AmneziaWG ⇄ OpenVPN (2026-12-01)

**Зачем**: AWG-сервер заблокировали по IP — нужен был запасной туннель без переделки kvas.
**Приём**: OpenVPN из Entware (`openvpn-openssl`, `/opt/etc/init.d/S20openvpn`, конфиг
`/opt/etc/openvpn/openvpn.conf`) с **`dev opkgtunNN`** вместо `dev tun` — kvas уже работает с
любым `opkgtun*`, NDM в него не лезет. В конфиге обязательно **`route-nopull`** (иначе сервер
пушит маршруты/redirect-gateway и перехватывает весь трафик роутера) и `log /tmp/…` (не флеш).
NAT отдельно не нужен: правило прошивки `_NDM_MASQ -s 192.168.1.0/24 ! -o br0` маскирует LAN
на любом исходящем интерфейсе.

**Тип туннеля** (`tunnel_kind` в libs/main и manage.sh): `awg show <if>` срабатывает → `awg`,
иначе → `openvpn`; в `ip -d link` у AWG `amneziawg`, у OpenVPN `tun`.
- `kvas vpn use [opkgtunN]` (libs/vpn `cmd_vpn_use`) — неинтерактивное переключение поверх
  `switch_vpn_on`; без аргумента — список. Дописывает строку в inface_equals (`inface_ensure`,
  точное сравнение), перезапускает сторож.
- Сторож `S99kvas-awg-route` **перечитывает INFACE_ENT на каждом проходе** (раньше читал один
  раз при старте и после переключения возвращал table 1001 на старый туннель). Строка в
  inface_equals — точное сравнение (`grep -q "$IFACE"` путал opkgtun1/opkgtun10); IPGW — строго с
  устройства (`ip -4 addr show dev`). Маршрут `default via <свой IP> dev` годится и для OpenVPN /24.
- `libs/check` `opkgtun_check`: хэндшейк только у AWG, у OpenVPN — процесс openvpn.
- WebUI «Управление» → карточка **«VPN-туннель»**: `tunnel_list` (туннели, тип, IP, текущий) и
  `tunnel_set` (**POST**, через `kvas vpn use`; успех только после readback: INFACE_ENT + default в
  table 1001). `system_status.mode` = awg|openvpn + `iface`; `tunnel_dpi` отдаёт `kind`, дашборд
  судит по хэндшейку только для AWG.
- Ротация порта (`main/awg-rotate`) работает только если INFACE_ENT — AWG.
- Переключение ~35 с (внутри `kvas init`).
- **Загрузка .ovpn** — `main/ovpn-apply <файл> [--check]` (вывод `OK <ip>` / `ERR <причина>`);
  CLI `kvas vpn ovpn <файл>` (логин/пароль — env `OVPN_USER`/`OVPN_PASS`), WebUI — та же карточка,
  `openvpn_upload` (**POST**, тело = файл ≤64 КБ, пароль в заголовке `X-KVAS-Pass`, не в URL).
  Валидация — **allowlist** директив клиента (запрет по списку обходится, проверено на OpenVPN 2.7:
  `"up" /bin/sh` — кавычки снимаются и с имени; `setenv opt up …` исполняет `up`; третий аргумент
  `http-proxy` — файл логина, уходит на прокси). Имя — только `[a-z0-9-]`; `setenv opt`/
  `FORWARD_COMPATIBLE` выбрасываются; ссылки на файлы (`ca/cert/key/tls-*/auth-user-pass <файл>`,
  authfile у прокси) — отказ, только inline-блоки; `verb` >4 → 3; нужны `client` и `remote`.
  Подъём = IP на dev у НОВОГО pid (строку «Initialization Sequence Completed» не ждать — `mute` её глушит). Срезаются
  `dev/route*/redirect-gateway/log/status/daemon/cd/chroot…`, дописываются `dev opkgtun31`,
  `route-nopull`, `log /tmp/openvpn-kvas.log`. Ставит `client.ovpn` + `openvpn.conf` (бэкап `.bak`),
  ждёт IP на opkgtun31 до 30 с, при неудаче откатывает. Тест — `tests/test_ovpn_apply.sh`.
- **opkgtun31** для OpenVPN: awg-manager нумерует свои с opkgtun10 подряд, а 31 — предел индекса
  `OpkgTun` в NDM (90 — «index is too large»).
- **Туннель ОБЯЗАТЕЛЬНО зарегистрирован в NDM** (`libs/opkgtun` `opkgtun_ndm_register` — зовут `ovpn-apply`
  и `kvas vpn use` ДО переключения: `interface OpkgTun31`, `security-level public`, БЕЗ `ip global` и
  адреса, `system configuration save`; успех — по перечитанному security-level, тест `test_opkgtun_ndm.sh`). Без этого политика
  FORWARD (DROP) режет транзит из LAN в незнакомый прошивке интерфейс: с роутера (`curl --interface`)
  туннель работает, пакеты помечаются, но tx туннеля 0 и у устройств сети трафик из списков пропадает
  (2026-12-01, так было на opkgtun90/opkgtun11). Проверять обход — по устройству/счётчикам, не с роутера.

**Известное, не исправлено**: ndm:69 `grep -zoP` (busybox без -z/-P — печатает справку, ветка ndw4
не работает); сторож при пустом наборе fwmark-правил чинит и table 4096 (fwmark 0xffffaaa — в
iptables её никто не ставит, спор с NDM за default, сотни строк в логе).
