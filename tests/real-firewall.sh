#!/bin/sh
# What can a guest on the decoy network actually reach on the router?
#
#   sudo tests/real-firewall.sh RULESET
#
# RULESET is the output of `fw4 print` on an OpenWrt system (router, VM or
# container) where rickroll is applied with the default address and port, with
# the zone tied to its device so fw4 can resolve it without netifd:
#
#   uci add_list firewall.rickroll_zone.device=br-rickroll && fw4 print
#
# Needs root, Linux network namespaces, nft, ip and python3. It builds two
# throw-away namespaces (router and guest), loads the ruleset into the router
# one, puts listeners on several ports there and connects from the guest. The
# host's own firewall is not touched.

[ -f "${1:-}" ] || { echo "usage: $0 RULESET" >&2; exit 2; }
RULESET="$1"
R="rr-router-$$"
G="rr-guest-$$"
pids=""
cleanup() {
	for p in $pids; do kill "$p" 2> /dev/null; done
	ip netns del "$R" 2> /dev/null
	ip netns del "$G" 2> /dev/null
}
trap cleanup EXIT INT TERM

ip netns add "$R" && ip netns add "$G" || exit 2
ip link add br-rickroll netns "$R" type veth peer name guest0 netns "$G" || exit 2
ip -n "$R" addr add 192.168.253.1/24 dev br-rickroll
ip -n "$R" link set br-rickroll up
ip -n "$R" link set lo up
ip -n "$G" addr add 192.168.253.100/24 dev guest0
ip -n "$G" link set guest0 up
ip -n "$G" route add default via 192.168.253.1
ip netns exec "$R" nft -f "$RULESET" || { echo "could not load the ruleset" >&2; exit 2; }

# 2080 stands for the portal; the others for services that listen on every address.
for port in 2080 22 443 8080 2222; do
	ip netns exec "$R" python3 -c '
import socket, sys
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("0.0.0.0", int(sys.argv[1]))); s.listen()
while True:
    c, _ = s.accept(); c.sendall(sys.argv[1].encode()); c.close()
' "$port" &
	pids="$pids $!"
done
sleep 1

probe() { # HOST PORT -> prints the port of the listener reached, or "blocked"
	ip netns exec "$G" python3 -c '
import socket, sys
try:
    s = socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=3)
    print(s.recv(16).decode())
except OSError:
    print("blocked")
' "$1" "$2"
}

fails=0
want() { # desc host port expected
	got="$(probe "$2" "$3")"
	if [ "$got" = "$4" ]; then
		echo "  PASS  $1"
	else
		echo "  FAIL  $1: $2:$3 gave '$got', expected '$4'"
		fails=$((fails + 1))
	fi
}
want "port 80 on the router reaches the portal" 192.168.253.1 80 2080
want "port 80 on any other address reaches the portal" 203.0.113.9 80 2080
want "the portal port itself cannot be connected to" 192.168.253.1 2080 blocked
for port in 22 443 8080 2222; do
	want "router port $port is closed to guests" 192.168.253.1 "$port" blocked
done

[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails FAILED"
[ "$fails" -eq 0 ]
