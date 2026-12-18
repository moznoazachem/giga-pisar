#!/bin/sh
# The command socket under bad clients: silent ones, a flood, a second copy of the app.
#   test-command-socket.sh SERVER PISAR_CLI EMPTY_HOME
set -eu
server=$1; cli=$2; home=$3
export CFFIXED_USER_HOME="$home"
sock="$home/.giga/pisar.sock"
fail() { echo "FAIL $1"; exit 1; }

"$cli" last 2>/dev/null && fail "answered with no app running"
"$server" > "$home/server.log" &
pid=$!
trap 'kill $pid 2>/dev/null || true' EXIT
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -S "$sock" ] && break; sleep 0.2; done
[ -S "$sock" ] || fail "socket did not appear"
[ "$(stat -f %Lp "$sock")" = 600 ] || fail "socket is not owner-only"
[ "$("$cli" last)" = hello ] || fail "plain request"
echo "PASS owner-only socket, plain request"

# Twenty clients that connect and say nothing: the next request is still answered at once.
i=0
while [ $i -lt 20 ]; do (sleep 5 | nc -U "$sock" >/dev/null 2>&1 &); i=$((i + 1)); done
sleep 0.3
start=$(date +%s)
answered=no
for _ in 1 2 3 4 5 6 7 8; do
    if [ "$("$cli" last 2>/dev/null)" = hello ]; then answered=yes; break; fi
    sleep 0.5
done
[ $answered = yes ] || fail "silent clients blocked the socket"
[ $(($(date +%s) - start)) -le 4 ] || fail "silent clients held the socket too long"
echo "PASS silent clients are dropped"

[ "$("$cli" record start 2>&1 || true)" = "pisar-cli: unknown" ] || fail "error answer"
# A second copy must not take the socket away from the first.
[ "$("$server" || true)" = "NOT SERVING" ] || fail "second copy took the socket"
[ "$("$cli" last)" = hello ] || fail "first copy lost the socket"
echo "PASS errors, second copy"

sleep 3 # the silent clients are gone by now
printf 'stop\n' | nc -U "$sock" >/dev/null
wait $pid 2>/dev/null || true
[ ! -e "$sock" ] || fail "socket left behind after stop"
echo "PASS stop removes the socket"
