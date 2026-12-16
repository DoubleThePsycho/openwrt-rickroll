# Sourced by apply, rotate, status and the boot guard: is the firewall really
# isolating the decoy network, what is on air, and what to do if the two do not
# fit together.
#
# The answer comes from the ruleset that is LOADED, not from the configuration:
# "fw4 reload" reports success even when the new ruleset fails to load, and
# netifd applies the wireless config on any network reload, whether or not the
# firewall made it.

fw4_chain() { nft list chain inet fw4 "$1" 2> /dev/null; }

# The restrictions on guests are our own chains: DHCP, DNS and the portal, and
# nothing forwarded. fw4 includes this file in its table on every load (at boot
# and after a firewall restart too). A reject in any base chain is final, so no
# rule elsewhere gets a guest past them: not an earlier global accept, another
# zone, an extra rule in our zone, or a port forward.
GUARD_FILE=/etc/nftables.d/rickroll.nft
GUARD_MARK='# Written by rickroll and removed with the decoy networks. Do not edit.'

# guard_rules input|forward PORT -> that chain's rules, spelled as nft prints them
guard_rules() {
	case "$1" in
	input)
		cat << EOF
type filter hook input priority -10; policy accept;
iifname != "br-rickroll" return
meta nfproto ipv4 udp dport 67 accept
meta l4proto { tcp, udp } th dport 53 accept
ct status dnat tcp dport $2 accept
meta l4proto tcp reject with tcp reset
reject
EOF
		;;
	forward)
		cat << 'EOF'
type filter hook forward priority -10; policy accept;
iifname "br-rickroll" meta l4proto tcp reject with tcp reset
iifname "br-rickroll" reject
oifname "br-rickroll" reject
EOF
		;;
	esac
}

# guard_file PORTAL_PORT -> the content of $GUARD_FILE
guard_file() {
	local c
	echo "$GUARD_MARK"
	for c in input forward; do
		echo "chain rickroll_guard_$c {"
		guard_rules "$c" "$1" | sed 's/^/	/'
		echo "}"
	done
}

guard_ours() { [ "$(sed -n 1p "$GUARD_FILE" 2> /dev/null)" = "$GUARD_MARK" ]; }

guard_normalise() {
	sed 's/^[[:space:]]*//; s/priority [^;]*;/priority;/; s/tcp dport [0-9][0-9]* accept/tcp dport PORT accept/'
}

# 0 if both chains are LOADED exactly as written (whatever the portal port).
guard_loaded() {
	local c
	for c in input forward; do
		[ "$(fw4_chain "rickroll_guard_$c" | sed '1,2d; /^[[:space:]]*}/d' | guard_normalise)" = \
			"$(guard_rules "$c" 1 | guard_normalise)" ] || return 1
	done
}

# 0 if the jump into our zone is the ONLY thing the chain does with br-rickroll.
# Another zone that also claims the bridge (or its network) comes out as a jump
# of its own, possibly ahead of ours.
ours_only() {
	[ "$(fw4_chain "$1" | grep -F '"br-rickroll"' | sed 's/^[[:space:]]*//; s/ comment .*//')" = \
		"iifname \"br-rickroll\" jump ${1}_rickroll" ]
}

# 0 if our restrictions are loaded, br-rickroll is in our zone and no other, the
# zone rejects everything by default, and nothing in it forwards to another
# network.
isolated() {
	local rules
	guard_loaded || return 1
	ours_only input || return 1
	ours_only forward || return 1
	case "$(fw4_chain input_rickroll)" in *'jump reject_from_rickroll'*) ;; *) return 1 ;; esac
	rules="$(fw4_chain forward_rickroll)"
	case "$rules" in *'jump reject_to_rickroll'*) ;; *) return 1 ;; esac
	# A forwarding, or a rule accepting traffic to elsewhere, shows up here.
	# (Comments are dropped first; "dnat accept" is fw4's own port forward line.)
	! printf '%s\n' "$rules" | grep -v 'ct status dnat accept' | sed 's/comment ".*"//' | grep -q accept
}

# The last resort when isolation is missing: a table of our own that drops all
# traffic of the decoy bridge. It needs no uci change, so it also works while
# somebody's uncommitted changes forbid one, and it survives netifd and fw4
# reloads.
block_decoy() {
	nft -f - << 'EOF'
table inet rickroll_block
delete table inet rickroll_block
table inet rickroll_block {
	chain input {
		type filter hook input priority -10; policy accept;
		iifname "br-rickroll" drop
	}
	chain forward {
		type filter hook forward priority -10; policy accept;
		iifname "br-rickroll" drop
		oifname "br-rickroll" drop
	}
}
EOF
}

unblock_decoy() {
	nft delete table inet rickroll_block 2> /dev/null
	return 0
}

blocked() { nft list table inet rickroll_block > /dev/null 2>&1; }

decoy_configured() {
	uci -q show wireless | grep -q '^wireless\.rickroll_ap[0-9]*=wifi-iface$'
}

# netifd's status of all radios. (Kept in variables only: it includes the Wi-Fi
# keys of every network, so it must never be written to a file.)
netifd_wireless() { ubus call network.wireless status 2> /dev/null; }

# decoy_field STATUS N FIELD -> that field of decoy interface N, if netifd has it
# on air: on any radio, whatever the configuration says by now.
decoy_field() {
	local iface="@.*.interfaces[@.section=\"rickroll_ap$2\"]"
	[ -n "$(jsonfilter -s "$1" -e "$iface.ifname" 2> /dev/null)" ] &&
		jsonfilter -s "$1" -e "$iface.$3" 2> /dev/null
}

# SSIDs of the decoy networks on air, one per line. Fails if netifd cannot say.
decoy_ssids() {
	local ws i
	ws="$(netifd_wireless)" && [ -n "$ws" ] || return 1
	for i in 1 2 3 4 5 6 7 8; do
		decoy_field "$ws" "$i" config.ssid
	done
	return 0
}

# 0 only if netifd confirms it: no decoy interface on air, and no radio still
# being reconfigured.
decoy_off_air() {
	local ws i
	ws="$(netifd_wireless)" && [ -n "$ws" ] || return 1
	case "$(jsonfilter -s "$ws" -e '@.*.pending' 2> /dev/null)" in *true*) return 1 ;; esac
	for i in 1 2 3 4 5 6 7 8; do
		[ -z "$(decoy_field "$ws" "$i" ifname)" ] || return 1
	done
	return 0
}

# Is there anything a client could join? Assume so if netifd cannot say.
decoy_present() {
	local s
	decoy_configured && return 0
	s="$(decoy_ssids)" || return 0
	[ -n "$s" ]
}

# Block the decoy traffic if it could be joined without isolation, and lift an
# earlier block otherwise. Returns 1 if the isolation is missing.
enforce_isolation() {
	if isolated || ! decoy_present; then
		unblock_decoy
		return 0
	fi
	block_decoy
	return 1
}
