#!/bin/bash
# Боевая проверка root-сторожа на реальной системе: sudo ./tools/live_test.sh
# Создаёт настоящие feth/bridge, проверяет 2 и 5 адаптеров, убивает «GUI» через kill -9 и
# убеждается, что все интерфейсы сессии удалены, а чужие не тронуты.
[ "$(id -u)" = 0 ] || { echo "Запустите: sudo $0"; exit 1; }
cd "$(dirname "$0")/.."
H="dist/VirtualPatchcord.app/Contents/MacOS/patchcord-helper"
[ -x "$H" ] || { echo "Сначала ./build.sh"; exit 1; }
U="${SUDO_UID:-501}"
FIFO="/var/run/virtualpatchcord.$U.ctl"
STATE=/tmp/virtualpatchcord_state.json
FAIL=0
ok()  { echo "  ✔ $1"; }
bad() { echo "  ✘ $1"; FAIL=1; }
chk() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
st()  { plutil -extract "$1" raw -o - "$STATE" 2>/dev/null; }

gen() { # gen N seq
  local j="" i
  for i in $(seq 1 "$1"); do j+="{\"ip\":\"10.9.0.$i\",\"mask\":\"255.0.0.0\",\"broadcast\":\"10.255.255.255\",\"mtu\":1500,\"mac\":\"\",\"label\":\"T$i\"},"; done
  printf '{"cmd":"apply","seq":%s,"adapters":[%s],"multicastToFirst":false}\n' "$2" "${j%,}"
}
svc() { networksetup -listallnetworkservices | grep -c "^VP · "; }
waitseq() { for _ in $(seq 1 100); do [ "$(st seq)" -ge "$1" ] 2>/dev/null && return 0; sleep 0.2; done; return 1; }

BEFORE="$(ifconfig -l | tr ' ' '\n' | sort)"
echo "Интерфейсы до теста: $(echo $BEFORE | wc -w)"

sleep 600 & GUI=$!
"$H" --run --pid $GUI --uid "$U" & HP=$!
for _ in $(seq 1 50); do [ -p "$FIFO" ] && [ -f "$STATE" ] && break; sleep 0.1; done
chk "сторож запущен, канал создан" '[ -p "$FIFO" ]'

echo "== 2 адаптера (прямой peer)"
gen 2 1 > "$FIFO"; waitseq 1
chk "статус ready" '[ "$(st status)" = ready ]'
C0="$(st ifaces.clients.0)"; C1="$(st ifaces.clients.1)"
chk "имена выданы системой ($C0, $C1)" '[[ "$C0" == feth* && "$C1" == feth* ]]'
chk "IP 10.9.0.1 на $C0" 'ifconfig "$C0" | grep -q "inet 10.9.0.1 "'
chk "peer: $C0 ↔ $C1" 'ifconfig "$C0" | grep -q "peer: $C1"'
chk "моста нет" '[ -z "$(st ifaces.bridge)" ]'
chk "созданы 2 сетевые службы VP" '[ "$(svc)" = 2 ]'

echo "== 5 адаптеров (bridge)"
gen 5 2 > "$FIFO"; waitseq 2
chk "статус ready" '[ "$(st status)" = ready ]'
BR="$(st ifaces.bridge)"
chk "bridge создан ($BR)" '[[ "$BR" == bridge* ]]'
chk "в мосту 5 служебных портов" '[ "$(ifconfig "$BR" | grep -c "member:")" = 5 ]'
chk "созданы 5 сетевых служб VP (старые заменены)" '[ "$(svc)" = 5 ]'
chk "клиентов 5" '[ -n "$(st ifaces.clients.4)" ]'
chk "IP 10.9.0.5 на пятом клиенте" 'ifconfig "$(st ifaces.clients.4)" | grep -q "inet 10.9.0.5 "'
SESSION="$(plutil -extract ifaces json -o - "$STATE" | grep -oE '(feth|bridge)[0-9]+' | sort -u)"

echo "== разрыв (teardown)"
printf '{"cmd":"teardown","seq":3,"adapters":[],"multicastToFirst":false}\n' > "$FIFO"; waitseq 3
chk "сетевые службы удалены" '[ "$(svc)" = 0 ]'
chk "интерфейсы сессии удалены" '! ifconfig -l | tr " " "\n" | grep -qxF -f <(echo "$SESSION")'

echo "== снова 3 адаптера, затем kill -9 «GUI»"
gen 3 4 > "$FIFO"; waitseq 4
SESSION="$(plutil -extract ifaces json -o - "$STATE" | grep -oE '(feth|bridge)[0-9]+' | sort -u)"
chk "создано интерфейсов: $(echo $SESSION | wc -w)" '[ "$(echo "$SESSION" | wc -w | tr -d " ")" = 7 ]'
kill -9 $GUI; wait $GUI 2>/dev/null
for _ in $(seq 1 60); do kill -0 $HP 2>/dev/null || break; sleep 0.2; done
chk "сетевые службы удалены после kill -9" '[ "$(svc)" = 0 ]'
chk "сторож завершился сам" '! kill -0 $HP 2>/dev/null'
chk "интерфейсы сессии удалены после kill -9" '! ifconfig -l | tr " " "\n" | grep -qxF -f <(echo "$SESSION")'
chk "state-файл и канал удалены" '[ ! -e "$STATE" ] && [ ! -e "$FIFO" ]'

AFTER="$(ifconfig -l | tr ' ' '\n' | sort)"
chk "список интерфейсов системы совпал с исходным (чужие не тронуты)" '[ "$BEFORE" = "$AFTER" ]'
[ $FAIL = 0 ] && echo "ВСЁ ПРОШЛО" || { echo "ЕСТЬ ОШИБКИ; журнал сторожа:"; cat /tmp/virtualpatchcord_helper.log 2>/dev/null | tail -30; }
exit $FAIL
