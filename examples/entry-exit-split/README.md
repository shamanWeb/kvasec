# Пример: разделение входа и выхода VPN (два сервера)

Клиенты (роутер с KVASEC, телефоны) подключаются к серверу **входа**, а в интернет их трафик выходит с
другого адреса — сервера **выхода**. Между серверами обычный WireGuard (`wgx`).

```
роутер / телефон ──AmneziaWG/xray──▶ ВХОД ──WireGuard wgx──▶ ВЫХОД ──▶ интернет
                                  (адрес, на который        (адрес, который видят
                                   подключаются клиенты)     сайты и приложения)
```

## Зачем

Адреса VPN-серверов банят не только за протокол. По распространённой гипотезе
([Хабр, «Методичка по построению VPN, осень 2026»](https://habr.com/ru/articles/1103460/)) приложения на
устройствах узнают внешний IP и передают его дальше — так «светится» адрес, если трафик выходит с того же IP,
на который подключаются. При разделении приложения видят только адрес выхода. Даже если его заблокируют,
адрес входа продолжит работать (обратного трафика из РФ к выходу нет).

Это не защита от DPI: протокол на участке «клиент → вход» по-прежнему должен быть замаскирован
(AmneziaWG 3.1, VLESS/Reality — см. `SETUP-GUIDE.md` §6, §13).

## Что предполагается

- Вход: Linux-VPS, VPN-сервер в Docker (как его ставит Amnezia: контейнеры AmneziaWG/xray в сетях
  `172.16.0.0/12`, их исходящий трафик NAT-ится Docker'ом).
- Выход: любой Linux-VPS с публичным IPv4.
- На обоих: `wireguard-tools`, модуль `wireguard` в ядре, `iptables`.

## Файлы

| Файл | Куда | Что делает |
|------|------|------------|
| `exit-wgx.conf` | выход: `/etc/wireguard/wgx.conf` | тоннель только от входа, NAT в интернет, DROP чужих на порт тоннеля |
| `entry-wgx.conf` | вход: `/etc/wireguard/wgx.conf` | тоннель на выход; маршрут `0.0.0.0/0` только в таблицу 200 |
| `kvx-exit-policy` | вход: `/usr/local/sbin/` | метит исходящий трафик клиентов → таблица 200; fail-closed; страховка: помеченное через WAN — DROP |
| `kvx-exit-policy.service` | вход: `/etc/systemd/system/` | ставит правила при загрузке **до** Docker и wg-quick |
| `kvx-exit-check` + `.service` + `.timer` | вход: `/usr/local/sbin/`, `/etc/systemd/system/` | раз в минуту проверяет правило, маршрут и страховку; пропали — восстанавливает |
| `networkd-keep-foreign.conf` | вход: `/etc/systemd/networkd.conf.d/` | запрещает systemd-networkd удалять чужие `ip rule` и маршруты |
| `networkd-reapply.conf` | вход: `/etc/systemd/system/systemd-networkd.service.d/` | повторяет политику после каждого старта networkd |

## Установка

На каждом сервере — свой ключ (приватный ключ сервер не покидает):

```sh
apt-get install -y wireguard-tools
umask 077; mkdir -p /etc/wireguard; wg genkey > /etc/wireguard/wgx.key
wg pubkey < /etc/wireguard/wgx.key      # этот публичный ключ вписать в конфиг другого сервера
```

1. **Выход:** подставить `<ENTRY_IP>`, `<WAN_IF>`, `<ENTRY_PUBKEY>` в `exit-wgx.conf`, положить в
   `/etc/wireguard/wgx.conf`, `systemctl enable --now wg-quick@wgx`. Убрать с этого адреса всё лишнее
   (прокси, панели, прежние VPN) — снаружи достаточно SSH и порта тоннеля.
2. **Вход, сначала политика:** `kvx-exit-policy` → `/usr/local/sbin/`, unit → `/etc/systemd/system/`
   (`WAN_IF` — внешний интерфейс, по умолчанию `eth0`), `systemctl daemon-reload && systemctl enable --now
   kvx-exit-policy`. С этого момента клиенты без тоннеля остаются без интернета — это нормально.
3. **Вход, страховка от «чужих» перезапусков:** `kvx-exit-check` → `/usr/local/sbin/`, `.service` и `.timer` →
   `/etc/systemd/system/`, `systemctl enable --now kvx-exit-check.timer`. Если сетью управляет
   systemd-networkd (Ubuntu с netplan: `networkctl list` показывает `configured`), положить
   `networkd-keep-foreign.conf` и `networkd-reapply.conf` по путям из таблицы, затем `systemctl daemon-reload`
   (перезапуск networkd не нужен: настройки подхватятся при следующем старте, а политика уже стоит).
4. **Вход, тоннель:** подставить `<EXIT_IP>`, `<EXIT_PUBKEY>` в `entry-wgx.conf`, положить в
   `/etc/wireguard/wgx.conf`, `systemctl enable --now wg-quick@wgx`.

Клиентские конфиги не меняются: тот же endpoint (адрес входа) и те же ключи.

## Проверка

```sh
# на входе:
wg show wgx latest-handshakes                               # рукопожатие с выходом есть
curl -s https://api.ipify.org                               # сам сервер → адрес ВХОДА
docker exec <контейнер-vpn> wget -qO- https://api.ipify.org # клиенты  → адрес ВЫХОДА

# fail-closed: без тоннеля у клиентов нет интернета, а НЕ адрес входа
systemctl stop wg-quick@wgx
docker exec <контейнер-vpn> wget -qO- -T 6 https://api.ipify.org   # ошибка/таймаут
systemctl start wg-quick@wgx

# после перезагрузки входа — снова адрес выхода (правила встали до Docker)

# пропало правило (так его удаляет systemd-networkd): у клиентов обрыв, НЕ адрес входа; через минуту вернулось
ip rule del fwmark 0x200/0x200 lookup 200
docker exec <контейнер-vpn> wget -qO- -T 6 https://api.ipify.org   # ошибка/таймаут
sleep 70; ip rule | grep 0x200; journalctl -t kvx-exit-check | tail -1
systemctl restart systemd-networkd; ip rule | grep 0x200         # правило на месте
```

## Подводные камни

- **Метка только в прямом направлении** (`--ctdir ORIGINAL`). Если восстанавливать её и для ответов,
  ответы клиентам на их входящие подключения уйдут в тоннель вместо возврата клиенту.
- **DNAT не метить**: входящие подключения клиентов к порту VPN приходят через DNAT Docker'а, их ответы
  должны уходить через обычный WAN.
- **systemd-networkd удаляет «чужие» правила.** На Ubuntu с netplan networkd при каждом старте удаляет
  `ip rule` и маршруты, созданные не им, а перезапустить его может автообновление (`unattended-upgrades`,
  пакеты systemd/dbus). Без защиты клиенты молча начинают выходить с адреса входа — проверка остановкой
  тоннеля этого не показывает, правило при ней остаётся. Поэтому три слоя: настройки networkd, страховка
  `KVX_GUARD` (помеченный трафик через WAN отбрасывается) и таймер-проверка.
- **Порядок загрузки**: без отдельного сервиса до Docker после перезагрузки есть окно, когда клиенты выходят
  с адреса входа.
- **Приложение Amnezia**: если сервер входа настроен вручную (свой `start.sh`, пиры в `awg0.conf`), не
  подключайте его в приложении как «свой сервер» — оно пересоздаст контейнеры. Новых клиентов добавлять
  вручную: `[Peer]` в `awg0.conf` контейнера + `awg set awg0 peer …`.
- **MTU**: тоннель `wgx` с MTU 1420 внутри обычного 1500; TCP подстраивается через `TCPMSS
  --clamp-mss-to-pmtu` (есть в обоих конфигах).
- Адрес выхода тоже могут заблокировать в РФ — это не мешает: к нему подключается только вход.
