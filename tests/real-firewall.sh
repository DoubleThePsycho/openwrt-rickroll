#!/bin/sh
# What can a guest on the decoy network actually reach on the router and LAN?
#
#   sudo tests/real-firewall.sh RULESET GUARD
#
# From an OpenWrt system (router, VM or container) where rickroll is applied
# with the default address and port: RULESET is the output of `fw4 print`, and
# GUARD is its /etc/nftables.d/rickroll.nft.
#
# Needs root, Linux network namespaces, nft, ip and python3. It builds three
# throw-away namespaces (router, guest, LAN host), loads the rules into the
# router one, puts listeners on several ports and connects from the guest. It
# then adds rules of the kind that could let a guest past a zone (global accept,
# accept inside the zone, port forwards), and finally removes rickroll's own
# chains to show that those rules do open things up without them. The host's own
# firewall is not touched.

[ -f "${1:-}" ] && [ -f "${2:-}" ] || { echo "usage: $0 RULESET GUARD" >&2; exit 2; }
RULESET="$1"
GUARD="$2"
R="rr-router-$$"
G="rr-guest-$$"
L="rr-lan-$$"
pids=""
cleanup() {
	for p in $pids; do kill "$p" 2> /dev/null; done
	ip netns del "$R" 2> /dev/null
	ip netns del "$G" 2> /dev/null
	ip netns del "$L" 2> /dev/null
}
trap cleanup EXIT INT TERM

ip netns add "$R" && ip netns add "$G" && ip netns add "$L" || exit 2
ip link add br-lan netns "$R" type veth peer name lan0 netns "$L" || exit 2
ip -n "$R" addr add 192.168.1.1/24 dev br-lan
ip -n "$R" link set br-lan up
ip -n "$L" addr add 192.168.1.50/24 dev lan0
ip -n "$L" link set lan0 up
ip -n "$L" route add default via 192.168.1.1
ip netns exec "$R" sysctl -qw net.ipv4.ip_forward=1
ip link add br-rickroll netns "$R" type veth peer name guest0 netns "$G" || exit 2
ip -n "$R" addr add 192.168.253.1/24 dev br-rickroll
ip -n "$R" link set br-rickroll up
ip -n "$R" link set lo up
ip -n "$G" addr add 192.168.253.100/24 dev guest0
ip -n "$G" link set guest0 up
ip -n "$G" route add default via 192.168.253.1
# fw4 print only refers to the include directory; load the file from GUARD instead.
{
	grep -v 'include "/etc/nftables.d/' "$RULESET"
	echo 'table inet fw4 {'
	cat "$GUARD"
	echo '}'
} | ip netns exec "$R" nft -f - || { echo "could not load the ruleset" >&2; exit 2; }

# listen NAMESPACE PORT -> a TCP service that answers with its port number
listen() {
	ip netns exec "$1" python3 -c '
import socket, sys
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("0.0.0.0", int(sys.argv[1]))); s.listen()
while True:
    c, _ = s.accept(); c.sendall(sys.argv[1].encode()); c.close()
' "$2" &
	pids="$pids $!"
}
# 2080 stands for the portal, 53 for dnsmasq; the others for services that listen
# on every address. 8000 runs on a LAN host.
for port in 2080 53 22 443 8080 2222; do listen "$R" "$port"; done
listen "$L" 8000
# stands for dnsmasq's DHCP server
ip netns exec "$R" python3 -c '
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("0.0.0.0", 67))
while True:
    _, a = s.recvfrom(64); s.sendto(b"67", a)
' &
pids="$pids $!"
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
dhcp() {
	ip netns exec "$G" python3 -c '
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(3)
try:
    s.sendto(b"x", ("192.168.253.1", 67)); print(s.recv(16).decode())
except OSError:
    print("blocked")
'
}
guest_limits() {
	want "port 80 on the router reaches the portal" 192.168.253.1 80 2080
	want "port 80 on any other address reaches the portal" 203.0.113.9 80 2080
	want "DNS is reachable" 192.168.253.1 53 53
	got="$(dhcp)"
	if [ "$got" = 67 ]; then echo "  PASS  DHCP is reachable"; else
		echo "  FAIL  DHCP gave '$got'"; fails=$((fails + 1)); fi
	want "the portal port itself cannot be connected to" 192.168.253.1 2080 blocked
	for port in 22 443 8080 2222; do
		want "router port $port is closed to guests" 192.168.253.1 "$port" blocked
	done
	want "the router's LAN address is no way in either" 192.168.1.1 22 blocked
	want "a LAN host is out of reach" 192.168.1.50 8000 blocked
}

echo "as applied"
guest_limits

echo "with rules that would let a guest past the zone"
rule() { ip netns exec "$R" nft insert rule inet fw4 "$@" || { echo "could not add a rule" >&2; exit 2; }; }
rule input accept                             # a global rule, ahead of every zone
rule forward accept
rule input_rickroll accept                    # an extra rule in the zone itself
rule dstnat iifname br-rickroll tcp dport 9022 redirect to :22          # port forwards
rule dstnat iifname br-rickroll ip daddr 192.168.253.1 tcp dport 9000 dnat ip to 192.168.1.50:8000
guest_limits
want "a port forward to a router service is refused" 192.168.253.1 9022 blocked
want "a port forward to a LAN host is refused" 192.168.253.1 9000 blocked

echo "control: the same rules without rickroll's chains"
for c in rickroll_guard_input rickroll_guard_forward; do
	ip netns exec "$R" nft flush chain inet fw4 "$c"
done
want "router port 22 opens up" 192.168.253.1 22 22
want "the LAN host is reached" 192.168.1.50 8000 8000
want "the port forwards work" 192.168.253.1 9022 22
want "... both of them" 192.168.253.1 9000 8000

[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails FAILED"
[ "$fails" -eq 0 ]
