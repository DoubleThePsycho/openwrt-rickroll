#!/bin/bash
# Test harness: runs the real package scripts against a fake uci and stub
# service commands inside a throw-away sandbox. Nothing here touches a router.
#
#   tests/run.sh              run everything
#   SH=dash tests/run.sh      run the scripts under test with a stricter shell
#   KEEP=1 tests/run.sh       keep the sandboxes for inspection
#
# How it works: each scenario copies tests/fixtures and the package files
# into $WORK/<scenario>/ (a fake root filesystem), rewrites absolute paths in
# the scripts (/etc/..., /usr/..., /tmp/...) to point into that sandbox, and
# puts tests/stubs first on PATH.

set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$HERE")"
SH="${SH:-sh}"
WORK="${WORK:-$(mktemp -d "${TMPDIR:-/tmp}/rickroll-tests.XXXXXX")}"
WORK="$(cd "$WORK" && pwd -P)" # real path: the video checks compare resolved paths

# Find a working Python (on Windows `python` can be a Microsoft Store stub).
PYTHON="${PYTHON:-}"
if [ -z "$PYTHON" ]; then
	for c in python3 python py; do
		if command -v "$c" > /dev/null 2>&1 && "$c" -c 'import shlex, json' > /dev/null 2>&1; then
			PYTHON="$c"
			break
		fi
	done
fi
[ -n "$PYTHON" ] || { echo "No working Python found (set PYTHON=path/to/python)" >&2; exit 2; }
export PYTHON

export RICKROLL_VERIFY_TRIES=2 RICKROLL_VERIFY_SLEEP=0

PASS=0
FAIL=0
CURRENT=""

# ---------------------------------------------------------------- helpers

scenario() {
	CURRENT="$1"
	echo "== $1"
}

pass() { PASS=$((PASS + 1)); }

fail() {
	FAIL=$((FAIL + 1))
	echo "  FAIL [$CURRENT] $1"
	[ -n "${2:-}" ] && echo "       $2"
}

eq() { # desc expected actual
	if [ "$2" = "$3" ]; then pass; else fail "$1" "expected [$2], got [$3]"; fi
}

has() { # desc haystack needle
	case "$2" in *"$3"*) pass ;; *) fail "$1" "missing [$3] in: $2" ;; esac
}

hasnt() { # desc haystack needle
	case "$2" in *"$3"*) fail "$1" "unexpected [$3] in: $2" ;; *) pass ;; esac
}

exists() { # desc path
	if [ -e "$2" ] || [ -L "$2" ]; then pass; else fail "$1" "missing: $2"; fi
}

absent() { # desc path
	if [ -e "$2" ] || [ -L "$2" ]; then fail "$1" "should not exist: $2"; else pass; fi
}

unset_uci() { # desc ref  -> ref must not exist
	if uci -q get "$2" > /dev/null; then fail "$1" "$2 still exists"; else pass; fi
}

new_sandbox() {
	ROOT="$WORK/$1"
	rm -rf "$ROOT"
	mkdir -p "$ROOT/etc/config" "$ROOT/etc/init.d" "$ROOT/etc/crontabs" "$ROOT/tmp" \
		"$ROOT/run" "$ROOT/proc/sys/kernel/random" "$ROOT/usr/share/libubox" "$ROOT/media" \
		"$ROOT/etc/nftables.d"

	for f in network wireless dhcp firewall uhttpd opennds; do
		cp "$HERE/fixtures/$f" "$ROOT/etc/config/$f"
	done
	cp "$HERE/fixtures/crontab-root" "$ROOT/etc/crontabs/root"
	cp -r "$REPO/rickroll/files/." "$ROOT/"
	cp "$HERE/stubs/jshn.sh" "$ROOT/usr/share/libubox/jshn.sh"
	for s in network dnsmasq odhcpd firewall uhttpd opennds cron; do
		cp "$HERE/stubs/initd" "$ROOT/etc/init.d/$s"
		chmod +x "$ROOT/etc/init.d/$s"
	done
	export STUB_DIR="$HERE/stubs"
	echo "11111111-1111-1111-1111-111111111111" > "$ROOT/proc/sys/kernel/random/uuid"
	: > "$ROOT/calls.log"
	: > "$ROOT/syslog"

	# Point absolute paths inside the scripts under test at the sandbox.
	for f in "$ROOT"/usr/libexec/rickroll/* "$ROOT/etc/hotplug.d/dhcp/95-rickroll" "$ROOT/etc/init.d/rickroll-guard"; do
		sed -E -i "s#(^|[^A-Za-z0-9_./-])/(etc|usr|tmp|proc)/#\\1$ROOT/\\2/#g" "$f"
		# BusyBox ash runs its own logger/pidof/netstat applets without consulting
		# PATH, which would bypass our stubs; call the stubs by absolute path there.
		case "$SH" in
		*busybox*) sed -E -i "s#(^|[^A-Za-z0-9_./-])(logger|pidof|netstat) #\\1$HERE/stubs/\\2 #g" "$f" ;;
		esac
		chmod +x "$f"
	done

	export UCI_ROOT="$ROOT" STUB_ROOT="$ROOT"
	export PATH="$HERE/stubs:$ORIG_PATH"
}

libexec() { echo "$ROOT/usr/libexec/rickroll/$1"; }

run_apply() { # args... ; sets RC, leaves output in $ROOT/out.txt
	$SH "$(libexec apply)" "$@" > "$ROOT/out.txt" 2>&1
	RC=$?
}

run_rotate() {
	$SH "$(libexec rotate)" "$@" > "$ROOT/out.txt" 2>&1
	RC=$?
}

ucfg() { uci set "$1" && uci commit "${1%%.*}"; } # set + commit

enable() { ucfg rickroll.main.enabled=1; }

calls() { cat "$ROOT/calls.log"; }
ncalls() { wc -l < "$ROOT/calls.log" | tr -d ' '; }
syslog() { cat "$ROOT/syslog"; }
cronfile() { cat "$ROOT/etc/crontabs/root"; }
mkmp4() { printf '\000\000\000\030ftypisom\000\000\002\000isomiso2mp41' > "$1"; head -c "${2:-2000}" /dev/zero >> "$1"; }
mkwebm() { printf '\032\105\337\243\237B\206\201\001B\367\201\001' > "$1"; head -c "${2:-2000}" /dev/zero >> "$1"; }
pending() { uci changes | tr '\n' ' '; }
committed_sum() { cat "$ROOT"/etc/config/{network,wireless,dhcp,firewall,uhttpd} | cksum; }
runstatus() { $SH "$(libexec status)" > "$ROOT/status.json" 2> "$ROOT/status.err"; }
js() { "$PYTHON" -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$ROOT/status.json" "$1"; }
refuse() { # desc ; expects the last run_apply to have refused without changing anything
	eq "$1: exit code" 1 "$RC"
	has "$1: logged" "$(syslog)" "refusing to apply"
	eq "$1: nothing pending" "" "$(pending)"
	eq "$1: no service calls" 0 "$(ncalls)"
	eq "$1: no rickroll ssids" 0 "$(managed_ifaces)"
	absent "$1: no signature" "$ROOT/etc/rickroll/applied.sig"
}

# What is on air for interface N: what the netifd stand-in last loaded, or the
# committed config if nothing was ever loaded. Empty when switched off.
ssid() {
	if [ -f "$ROOT/run/netifd-wireless" ]; then
		awk -F'\t' -v s="rickroll_ap$1" '$2 == s { print $3 }' "$ROOT/run/netifd-wireless"
	elif [ "$(uci -q get "wireless.rickroll_ap$1.disabled")" != 1 ]; then
		uci -q get "wireless.rickroll_ap$1.ssid"
	fi
}
is_off() { [ -z "$(ssid "$1")" ]; }
ssid_list() {
	local i=1
	while uci -q get "wireless.rickroll_ap$i" > /dev/null; do
		ssid "$i"
		i=$((i + 1))
	done
}
managed_ifaces() { uci -q show wireless | grep -c '^wireless\.rickroll_ap[0-9]*=wifi-iface'; }

line_of() { # first line number in calls.log containing $1
	grep -n -F -- "$1" "$ROOT/calls.log" | head -1 | cut -d: -f1
}

ORIG_PATH="$PATH"
GUARD_REL=etc/nftables.d/rickroll.nft # relative to the sandbox

# ================================================================ scenarios

scenario "disabled by default: apply changes nothing"
new_sandbox disabled
run_apply apply
eq "exit code" 0 "$RC"
eq "no pending uci changes" "" "$(pending)"
eq "no service calls" 0 "$(ncalls)"
absent "no signature written" "$ROOT/etc/rickroll/applied.sig"
eq "crontab untouched" "$(cat "$HERE/fixtures/crontab-root")" "$(cronfile)"
unset_uci "no network.rickroll" network.rickroll

scenario "enable -> apply creates everything"
new_sandbox enable
# Fixed names without placeholders, so membership can be checked literally.
printf 'Alpha\nBravo\nCharlie\nDelta\nEcho\nFoxtrot\n' > "$ROOT/etc/rickroll/names.txt"
mkmp4 "$ROOT/media/video.mp4"
ucfg rickroll.main.media_path="$ROOT/media/video.mp4"
enable
run_apply apply
eq "exit code" 0 "$RC"
eq "network ipaddr" "192.168.253.1/24" "$(uci -q get network.rickroll.ipaddr)"
eq "bridge name" "br-rickroll" "$(uci -q get network.rickroll_dev.name)"
eq "bridge_empty" "1" "$(uci -q get network.rickroll_dev.bridge_empty)"
eq "default ssid count" 3 "$(managed_ifaces)"
for i in 1 2 3; do
	s="$(ssid "$i")"
	grep -qxF -- "$s" "$ROOT/etc/rickroll/names.txt" && pass || fail "ap$i ssid '$s' comes from names.txt"
	eq "ap$i encryption" none "$(uci -q get "wireless.rickroll_ap$i.encryption")"
	eq "ap$i isolate" 1 "$(uci -q get "wireless.rickroll_ap$i.isolate")"
	eq "ap$i network" rickroll "$(uci -q get "wireless.rickroll_ap$i.network")"
	eq "ap$i device" radio0 "$(uci -q get "wireless.rickroll_ap$i.device")"
done
unset_uci "no 4th ap" wireless.rickroll_ap4
eq "distinct ssids" 3 "$(ssid_list | sort -u | wc -l | tr -d ' ')"
eq "firewall zone name" rickroll "$(uci -q get firewall.rickroll_zone.name)"
eq "zone forward" REJECT "$(uci -q get firewall.rickroll_zone.forward)"
eq "zone network" rickroll "$(uci -q get firewall.rickroll_zone.network)"
eq "dhcp rule port" 67 "$(uci -q get firewall.rickroll_dhcp.dest_port)"
eq "dns rule protos" "tcp udp" "$(uci -q get firewall.rickroll_dns.proto)"
unset_uci "no rule opens the portal port" firewall.rickroll_portal
eq "dhcp pool start" 100 "$(uci -q get dhcp.rickroll.start)"
eq "dhcp option 114 points at the router" "114,http://192.168.253.1/" "$(uci -q get dhcp.rickroll.dhcp_option_force)"
unset_uci "no fake dnsmasq address entries: real DNS is kept" 'dhcp.@dnsmasq[0].address'
unset_uci "dnsmasq interface list left alone when empty" 'dhcp.@dnsmasq[0].interface'
eq "uhttpd listen" "192.168.253.1:2080" "$(uci -q get uhttpd.rickroll.listen_http)"
eq "uhttpd home" "$ROOT/tmp/rickroll/www" "$(uci -q get uhttpd.rickroll.home)"
eq "uhttpd rfc1918 filter off" 0 "$(uci -q get uhttpd.rickroll.rfc1918_filter)"
eq "uhttpd cgi prefix" /cgi-bin "$(uci -q get uhttpd.rickroll.cgi_prefix)"
eq "uhttpd 404 handler" /cgi-bin/portal "$(uci -q get uhttpd.rickroll.error_page)"
eq "http redirect name" Rickroll-HTTP "$(uci -q get firewall.rickroll_http.name)"
eq "http redirect type" redirect "$(uci -q get firewall.rickroll_http)"
eq "http redirect zone" rickroll "$(uci -q get firewall.rickroll_http.src)"
eq "http redirect proto" tcp "$(uci -q get firewall.rickroll_http.proto)"
eq "http redirect matches port 80" 80 "$(uci -q get firewall.rickroll_http.src_dport)"
unset_uci "http redirect matches any original destination" firewall.rickroll_http.src_dip
unset_uci "http redirect targets the router itself" firewall.rickroll_http.dest_ip
eq "http redirect target port" 2080 "$(uci -q get firewall.rickroll_http.dest_port)"
eq "http redirect is DNAT" DNAT "$(uci -q get firewall.rickroll_http.target)"
eq "someone else's openNDS config is untouched" br-lan "$(uci -q get opennds.setup.gatewayinterface)"
has "cron line added" "$(cronfile)" "*/15 * * * * $ROOT/usr/libexec/rickroll/rotate # rickroll-managed"
has "cron keeps weekly line" "$(cronfile)" "weekly-backup.sh"
has "cron keeps daily line" "$(cronfile)" "example reload"
has "portal title" "$(cat "$ROOT/tmp/rickroll/www/index.html")" "<title>Free Wi-Fi</title>"
eq "video handler registered with uhttpd" "/video=$ROOT/usr/share/rickroll/media.uc" "$(uci -q get uhttpd.rickroll.ucode_prefix)"
eq "video path handed to the handler" "$ROOT/media/video.mp4" "$(sed -n 1p "$ROOT/tmp/rickroll/media.path")"
eq "... with its content type" video/mp4 "$(sed -n 2p "$ROOT/tmp/rickroll/media.path")"
absent "no cgi video script any more" "$ROOT/tmp/rickroll/www/cgi-bin/media"
absent "media path not inside the web root" "$ROOT/tmp/rickroll/www/media.path"
eq "uhttpd allows several concurrent requests" 6 "$(uci -q get uhttpd.rickroll.max_requests)"
eq "uhttpd transfer timeout" 600 "$(uci -q get uhttpd.rickroll.script_timeout)"
exists "signature written" "$ROOT/etc/rickroll/applied.sig"
eq "everything committed" "" "$(pending)"
eq "main wifi untouched" HomeNet "$(uci -q get wireless.default_radio0.ssid)"
eq "lan untouched" 192.168.1.1/24 "$(uci -q get network.lan.ipaddr)"
has "network reloaded" "$(calls)" "initd network reload"
has "wifi reloaded" "$(calls)" "wifi reload"
has "dnsmasq reloaded" "$(calls)" "initd dnsmasq reload"
has "firewall reloaded" "$(calls)" "initd firewall reload"
has "uhttpd reloaded" "$(calls)" "initd uhttpd reload"
hasnt "openNDS is never started, stopped or enabled" "$(calls)" "opennds"
exists "404 handler written" "$ROOT/tmp/rickroll/www/cgi-bin/portal"
[ -x "$ROOT/tmp/rickroll/www/cgi-bin/portal" ] && pass || fail "404 handler is executable"
has "404 handler answers 302" "$(cat "$ROOT/tmp/rickroll/www/cgi-bin/portal")" "Status: 302 Found"
has "404 handler redirects to the router" "$(cat "$ROOT/tmp/rickroll/www/cgi-bin/portal")" "Location: http://192.168.253.1/"

scenario "re-apply with no changes is a no-op"
before="$(ncalls)"
sig_before="$(cat "$ROOT/etc/rickroll/applied.sig")"
run_apply apply
eq "exit code" 0 "$RC"
eq "no new service calls" "$before" "$(ncalls)"
eq "no pending changes" "" "$(pending)"
eq "signature unchanged" "$sig_before" "$(cat "$ROOT/etc/rickroll/applied.sig")"

scenario "rotation does not trigger a re-apply"
printf 'Alpha\nBravo\nCharlie\nDelta\nEcho\n' > "$ROOT/etc/rickroll/names.txt"
ucfg rickroll.main.ssid_order=listed
before_rot="$(ncalls)"
run_rotate
eq "rotate exit code" 0 "$RC"
eq "ap1" Alpha "$(ssid 1)"
eq "ap2" Bravo "$(ssid 2)"
eq "ap3" Charlie "$(ssid 3)"
has "radio reloaded" "$(calls)" "wifi reload radio0"
has "rotation logged" "$(syslog)" "rickroll: Rotated SSIDs: Alpha | Bravo | Charlie"
eq "rotation committed" "" "$(pending)"
n="$(ncalls)"
run_rotate
eq "second rotate with same names: no reload" "$n" "$(ncalls)"
# ssid_order changed rickroll config -> signature changes -> one full re-apply is legitimate
run_apply apply
n="$(ncalls)"
run_rotate
run_apply apply
eq "apply after rotate does nothing" "$n" "$(ncalls)"

scenario "rotation edge cases"
printf 'One\nTwo\n' > "$ROOT/etc/rickroll/names.txt"
run_rotate
eq "ap1" One "$(ssid 1)"
eq "ap2" Two "$(ssid 2)"
is_off 3 && pass || fail "spare ap3 switched off"
has "only live names logged" "$(syslog)" "Rotated SSIDs: One | Two"
printf 'Alpha\nBravo\nCharlie\n' > "$ROOT/etc/rickroll/names.txt"
run_rotate
is_off 3 && fail "spare ap3 re-enabled" || pass
eq "ap3 name" Charlie "$(ssid 3)"
ucfg rickroll.main.ssid_count=1 > /dev/null
printf 'Net ###\n' > "$ROOT/etc/rickroll/names.txt"
run_apply apply
case "$(ssid 1)" in
Net\ [0-9][0-9][0-9]) pass ;;
*) fail "placeholder expands to three digits" "got [$(ssid 1)]" ;;
esac
printf 'Room \\#5\n' > "$ROOT/etc/rickroll/names.txt"
run_rotate
eq "escaped hash is literal" 'Room #5' "$(ssid 1)"
ucfg rickroll.main.ssid_count=3 > /dev/null
ucfg rickroll.main.ssid_order=random > /dev/null
printf 'A1\nB2\nC3\nD4\nE5\nF6\n' > "$ROOT/etc/rickroll/names.txt"
run_apply apply
eq "random picks 3 distinct names" 3 "$(ssid_list | sort -u | wc -l | tr -d ' ')"
bad=0
for s in $(ssid_list); do grep -qxF "$s" "$ROOT/etc/rickroll/names.txt" || bad=1; done
eq "random picks come from the list" 0 "$bad"
printf 'This name is much too long to be a valid ssid\n' > "$ROOT/etc/rickroll/names.txt"
run_rotate
eq "over-long names never become ssids (only spares disabled)" 3 "$(managed_ifaces)"
eq "no live ssid left" 0 "$(ssid_list | grep -c .)"

scenario "rotation writes nothing to flash, and falls back safely"
new_sandbox flash
enable
printf 'Alpha\nBravo\nCharlie\nDelta\nEcho\nFoxtrot\n' > "$ROOT/etc/rickroll/names.txt"
ucfg rickroll.main.ssid_order=listed > /dev/null
run_apply apply
eq "apply committed the first names" Alpha "$(uci -q get wireless.rickroll_ap1.ssid)"
WL="$ROOT/etc/config/wireless"
sum0="$(cksum < "$WL")"
printf 'Golf\nHotel\nIndia\n' > "$ROOT/etc/rickroll/names.txt"
run_rotate
eq "rotate exit code" 0 "$RC"
eq "new names on air (ap1)" Golf "$(ssid 1)"
eq "new names on air (ap3)" India "$(ssid 3)"
eq "committed config file is byte-for-byte unchanged (no flash write)" "$sum0" "$(cksum < "$WL")"
eq "the committed name is still the old one" Alpha "$(uci -q get wireless.rickroll_ap1.ssid)"
eq "nothing is left staged (LuCI would show no unsaved changes)" "" "$(pending)"
has "radio reloaded" "$(calls)" "wifi reload radio0"
has "rotation logged" "$(syslog)" "Rotated SSIDs: Golf | Hotel | India"
eq "netifd was given the new names" 1 "$(ubus call network.wireless status | tr -d ' \t\n' | grep -c '"ssid":"Golf"')"
$SH "$(libexec status)" > "$ROOT/status.json"
eq "status shows what is on air, not what is committed" "Golf" "$(js "d['ssids'][0]")"
n="$(ncalls)"
run_rotate
eq "same names again: no reload" "$n" "$(ncalls)"
printf 'Juliet\nKilo\nLima\n' > "$ROOT/etc/rickroll/names.txt"
run_rotate
eq "second rotation on air" Juliet "$(ssid 1)"
eq "still no flash write" "$sum0" "$(cksum < "$WL")"
uci set wireless.default_radio0.ssid=MyUnsavedEdit
printf 'Mike\nNovember\nOscar\n' > "$ROOT/etc/rickroll/names.txt"
run_rotate
eq "an unsaved wireless edit: rotate refuses" 1 "$RC"
eq "... the names on air stay" Juliet "$(ssid 1)"
eq "... still no flash write" "$sum0" "$(cksum < "$WL")"
eq "... the user's unsaved edit is untouched" MyUnsavedEdit "$(uci -q get wireless.default_radio0.ssid)"
has "... and is still the only thing pending" "$(pending)" "wireless.default_radio0.ssid='MyUnsavedEdit'"
eq "... exactly one pending change" 1 "$(uci changes | wc -l | tr -d ' ')"
has "... and it says why" "$(syslog)" "uncommitted changes that rickroll did not make"
uci revert wireless
ucfg rickroll.main.ssid_count=2 > /dev/null
run_apply apply
eq "a re-apply commits the names it chose (one legitimate write)" 2 "$(managed_ifaces)"

new_sandbox flash-fallback
enable
printf 'Alpha\nBravo\nCharlie\n' > "$ROOT/etc/rickroll/names.txt"
ucfg rickroll.main.ssid_order=listed > /dev/null
run_apply apply
printf 'Golf\nHotel\nIndia\n' > "$ROOT/etc/rickroll/names.txt"
export STUB_NETIFD_BLIND=1
run_rotate
unset STUB_NETIFD_BLIND
eq "rotate exit code" 0 "$RC"
has "falls back and says so" "$(syslog)" "netifd did not pick up the new names"
eq "fallback committed the names" Golf "$(uci -q get wireless.rickroll_ap1.ssid)"
eq "nothing left staged" "" "$(pending)"
eq "names visible" Golf "$(ssid 1)"

new_sandbox flash-persist
enable
ucfg rickroll.main.rotate_persist=1 > /dev/null
printf 'Alpha\nBravo\nCharlie\n' > "$ROOT/etc/rickroll/names.txt"
ucfg rickroll.main.ssid_order=listed > /dev/null
run_apply apply
printf 'Golf\nHotel\nIndia\n' > "$ROOT/etc/rickroll/names.txt"
run_rotate
eq "rotate_persist 1 commits as before" Golf "$(uci -q get wireless.rickroll_ap1.ssid)"

scenario "client isolation covers different SSIDs on the same bridge"
new_sandbox isolation
enable
run_apply apply
for i in 1 2 3; do
	eq "ap$i: isolate (clients of one SSID)" 1 "$(uci -q get wireless.rickroll_ap$i.isolate)"
	eq "ap$i: bridge_isolate (SSID vs SSID)" 1 "$(uci -q get wireless.rickroll_ap$i.bridge_isolate)"
done
ucfg rickroll.main.isolate=0 > /dev/null
run_apply apply
eq "isolate 0 turns both off" "0 0" "$(uci -q get wireless.rickroll_ap1.isolate) $(uci -q get wireless.rickroll_ap1.bridge_isolate)"

scenario "portal_hostname: an optional friendly name"
new_sandbox hostname
uci add_list 'dhcp.@dnsmasq[0].address=/mynas.lan/192.168.1.10' && uci commit dhcp
ucfg rickroll.main.portal_hostname=free.wifi > /dev/null
enable
run_apply apply
eq "exit code" 0 "$RC"
eq "dnsmasq answers the name (and keeps the user's own entry)" "/mynas.lan/192.168.1.10 /free.wifi/192.168.253.1" "$(uci -q get 'dhcp.@dnsmasq[0].address')"
eq "DHCP option 114 uses the name" "114,http://free.wifi/" "$(uci -q get dhcp.rickroll.dhcp_option_force)"
has "404 handler redirects to the name" "$(cat "$ROOT/tmp/rickroll/www/cgi-bin/portal")" "Location: http://free.wifi/"
run_apply apply
eq "re-apply keeps exactly one entry" "/mynas.lan/192.168.1.10 /free.wifi/192.168.253.1" "$(uci -q get 'dhcp.@dnsmasq[0].address')"
ucfg rickroll.main.portal_hostname=portal.lan > /dev/null
run_apply apply
eq "changing the name replaces our entry only" "/mynas.lan/192.168.1.10 /portal.lan/192.168.253.1" "$(uci -q get 'dhcp.@dnsmasq[0].address')"
uci delete rickroll.main.portal_hostname && uci commit rickroll
run_apply apply
eq "without a name only the user's entry is left" "/mynas.lan/192.168.1.10" "$(uci -q get 'dhcp.@dnsmasq[0].address')"
eq "option 114 is the address again" "114,http://192.168.253.1/" "$(uci -q get dhcp.rickroll.dhcp_option_force)"
ucfg rickroll.main.portal_hostname=free.wifi > /dev/null
run_apply apply
ucfg rickroll.main.enabled=0 > /dev/null
run_apply apply
eq "disabling removes our entry and keeps the user's" "/mynas.lan/192.168.1.10" "$(uci -q get 'dhcp.@dnsmasq[0].address')"

new_sandbox hostname-bad
ucfg rickroll.main.portal_hostname='bad_name!' > /dev/null
enable
run_apply apply
refuse "invalid host name"
new_sandbox hostname-clash
uci add_list 'dhcp.@dnsmasq[0].address=/free.wifi/10.9.9.9' && uci commit dhcp
ucfg rickroll.main.portal_hostname=free.wifi > /dev/null
enable
run_apply apply
refuse "a foreign dnsmasq override for the same name"
eq "foreign override intact" "/free.wifi/10.9.9.9" "$(uci -q get 'dhcp.@dnsmasq[0].address')"

scenario "removal never touches a hand-built dnsmasq setup"
new_sandbox legacy-safe
uci add_list 'dhcp.@dnsmasq[0].interface=rickroll' && uci add_list 'dhcp.@dnsmasq[0].address=/free.wifi/192.168.253.1'
uci set dhcp.rickroll=dhcp && uci set dhcp.rickroll.interface=rickroll && uci commit dhcp
before="$(uci export dhcp)"
run_apply apply
eq "disabled package: exit code" 0 "$RC"
eq "hand-built dhcp config is byte-identical after apply/remove" "$before" "$(uci export dhcp)"
run_apply remove
eq "explicit remove leaves it alone too" "$before" "$(uci export dhcp)"

scenario "settings changes"
new_sandbox changes
enable
run_apply apply
ucfg rickroll.main.ssid_count=2 > /dev/null
run_apply apply
eq "now 2 ifaces" 2 "$(managed_ifaces)"
unset_uci "ap3 removed" wireless.rickroll_ap3
ucfg rickroll.main.rotate_interval=120 > /dev/null
run_apply apply
has "120 min -> every 2 hours" "$(cronfile)" "0 */2 * * * $ROOT/usr/libexec/rickroll/rotate # rickroll-managed"
eq "exactly one managed cron line" 1 "$(cronfile | grep -c 'rickroll-managed')"
ucfg rickroll.main.rotate_interval=30 > /dev/null
run_apply apply
has "30 min" "$(cronfile)" "*/30 * * * *"
eq "still exactly one managed cron line" 1 "$(cronfile | grep -c 'rickroll-managed')"
ucfg rickroll.main.rotate_interval=0 > /dev/null
run_apply apply
eq "interval 0 removes cron line" 0 "$(cronfile | grep -c 'rickroll-managed')"
has "other cron lines kept" "$(cronfile)" "weekly-backup.sh"
ucfg rickroll.main.ipaddr=192.168.77.1 > /dev/null
run_apply apply
eq "network ip follows" "192.168.77.1/24" "$(uci -q get network.rickroll.ipaddr)"
eq "dhcp option 114 follows the ip" "114,http://192.168.77.1/" "$(uci -q get dhcp.rickroll.dhcp_option_force)"
has "404 handler follows the ip" "$(cat "$ROOT/tmp/rickroll/www/cgi-bin/portal")" "Location: http://192.168.77.1/"
eq "uhttpd listen follows" "192.168.77.1:2080" "$(uci -q get uhttpd.rickroll.listen_http)"
eq "exactly one listen entry" 1 "$(uci -q get uhttpd.rickroll.listen_http | wc -w | tr -d ' ')"
ucfg rickroll.main.max_clients=10 > /dev/null
run_apply apply
eq "maxassoc set" 10 "$(uci -q get wireless.rickroll_ap1.maxassoc)"
ucfg rickroll.main.advertise_portal=0 > /dev/null
run_apply apply
unset_uci "no option 114 when off" dhcp.rickroll.dhcp_option_force
ucfg rickroll.main.portal_port=8080 > /dev/null
run_apply apply
eq "custom port: uhttpd listen" "192.168.77.1:8080" "$(uci -q get uhttpd.rickroll.listen_http)"
eq "custom port: redirect target" 8080 "$(uci -q get firewall.rickroll_http.dest_port)"
unset_uci "custom port: still no rule opening it" firewall.rickroll_portal
ucfg rickroll.main.portal_text='Tom & "Jerry" <b>' > /dev/null
run_apply apply
has "portal text escaped" "$(cat "$ROOT/tmp/rickroll/www/index.html")" 'Tom &amp; &quot;Jerry&quot; &lt;b&gt;'
before="$(ncalls)"
run_apply force
eq "force exit code" 0 "$RC"
[ "$(ncalls)" -gt "$before" ] && pass || fail "force re-applies and reloads"

scenario "dnsmasq interface list is extended and restored"
new_sandbox dnsiface
uci add_list 'dhcp.@dnsmasq[0].interface=lan' && uci commit dhcp
enable
run_apply apply
eq "rickroll added to list" "lan rickroll" "$(uci -q get 'dhcp.@dnsmasq[0].interface')"
ucfg rickroll.main.enabled=0 > /dev/null
run_apply apply
eq "list restored" lan "$(uci -q get 'dhcp.@dnsmasq[0].interface')"

scenario "disable -> full teardown, then re-enable works"
new_sandbox teardown
enable
run_apply apply
ucfg rickroll.main.enabled=0 > /dev/null
: > "$ROOT/calls.log"
run_apply apply
eq "exit code" 0 "$RC"
for r in network.rickroll network.rickroll_dev dhcp.rickroll firewall.rickroll_zone \
	firewall.rickroll_dhcp firewall.rickroll_dns firewall.rickroll_portal firewall.rickroll_http uhttpd.rickroll \
	wireless.rickroll_ap1 wireless.rickroll_ap2 wireless.rickroll_ap3; do
	unset_uci "$r removed" "$r"
done
unset_uci "dnsmasq addresses removed" 'dhcp.@dnsmasq[0].address'
eq "someone else's openNDS config still untouched" br-lan "$(uci -q get opennds.setup.gatewayinterface)"
hasnt "openNDS never touched on teardown" "$(calls)" "opennds"
absent "media path removed on teardown" "$ROOT/tmp/rickroll/media.path"
eq "no managed cron line" 0 "$(cronfile | grep -c 'rickroll-managed')"
has "other cron lines kept" "$(cronfile)" "example reload"
absent "signature removed" "$ROOT/etc/rickroll/applied.sig"
absent "web root removed" "$ROOT/tmp/rickroll/www"
eq "main wifi untouched" HomeNet "$(uci -q get wireless.default_radio0.ssid)"
eq "lan untouched" 192.168.1.1/24 "$(uci -q get network.lan.ipaddr)"
eq "nothing pending" "" "$(pending)"
n="$(ncalls)"
run_apply apply
eq "second disabled apply is a no-op" "$n" "$(ncalls)"
run_apply remove
eq "explicit remove is idempotent" 0 "$RC"
enable
run_apply apply
eq "re-enable exit code" 0 "$RC"
eq "re-enable recreates network" "192.168.253.1/24" "$(uci -q get network.rickroll.ipaddr)"
eq "re-enable recreates ssids" 3 "$(managed_ifaces)"

scenario "refuses to overwrite foreign config"
new_sandbox conflict-network
uci set network.rickroll=interface && uci set network.rickroll.proto=dhcp && uci commit network
enable
run_apply apply
refuse "hand-made network.rickroll"
has "names the section" "$(syslog)" "network.rickroll"
eq "foreign section intact" dhcp "$(uci -q get network.rickroll.proto)"

new_sandbox conflict-firewall
uci set firewall.rickroll_dns=rule && uci set firewall.rickroll_dns.name=Allow-Troll-DNS && uci commit firewall
enable
run_apply apply
refuse "hand-made firewall rule"
eq "foreign rule intact" Allow-Troll-DNS "$(uci -q get firewall.rickroll_dns.name)"


new_sandbox conflict-old-wifi
uci set wireless.rickroll1=wifi-iface && uci set wireless.rickroll1.device=radio0 && uci set wireless.rickroll1.network=rickroll && uci set wireless.rickroll1.ssid="Old Decoy" && uci commit wireless
enable
run_apply apply
refuse "old hand-made wifi-iface on the rickroll network"
has "names the wifi section" "$(syslog)" "wireless.rickroll1"
eq "old ssid intact" "Old Decoy" "$(uci -q get wireless.rickroll1.ssid)"

new_sandbox conflict-old-zone
uci set firewall.rickroll=zone && uci set firewall.rickroll.name=rickroll && uci set firewall.rickroll.network=rickroll && uci commit firewall
enable
run_apply apply
refuse "old hand-made firewall zone with the same name"
has "names the zone" "$(syslog)" "firewall.rickroll"

new_sandbox conflict-opennds
uci set opennds.setup.gatewayinterface=br-rickroll && uci commit opennds
enable
run_apply apply
refuse "openNDS configured for the decoy bridge"
has "names openNDS" "$(syslog)" "opennds.setup"
eq "openNDS config intact" br-rickroll "$(uci -q get opennds.setup.gatewayinterface)"

new_sandbox conflict-opennds-anon
uci add opennds opennds > /dev/null && uci set 'opennds.@opennds[0].gatewayinterface=br-rickroll' && uci commit opennds
enable
run_apply apply
refuse "openNDS (unnamed section, as in a hand-built setup) on the decoy bridge"


new_sandbox conflict-radio
ucfg rickroll.main.radio=radio9 > /dev/null
enable
run_apply apply
refuse "unknown radio"

for bad in "ssid_count=9" "ssid_count=0" "ssid_count=abc" "ipaddr=not-an-ip" "portal_port=http" "rotate_interval=soon"; do
	new_sandbox "badvalue-${bad%%=*}-$$"
	ucfg "rickroll.main.$bad" > /dev/null
	enable
	run_apply apply
	refuse "bad value $bad"
done

scenario "foreign dnsmasq / openNDS config is never touched"
new_sandbox bystanders
uci add_list 'dhcp.@dnsmasq[0].address=/mynas.lan/192.168.1.10' && uci add_list 'dhcp.@dnsmasq[0].address=/free.wifi/10.0.0.9' && uci commit dhcp
enable
run_apply apply
eq "exit code" 0 "$RC"
eq "user's own dnsmasq address entries survive apply" "/mynas.lan/192.168.1.10 /free.wifi/10.0.0.9" "$(uci -q get 'dhcp.@dnsmasq[0].address')"
ucfg rickroll.main.enabled=0 > /dev/null
run_apply apply
eq "... and teardown" "/mynas.lan/192.168.1.10 /free.wifi/10.0.0.9" "$(uci -q get 'dhcp.@dnsmasq[0].address')"
eq "openNDS config for the LAN still intact" br-lan "$(uci -q get opennds.setup.gatewayinterface)"

scenario "works when openNDS is not installed at all"
new_sandbox no-opennds
rm -f "$ROOT/etc/config/opennds"
enable
run_apply apply
eq "exit code" 0 "$RC"
eq "network created" "192.168.253.1/24" "$(uci -q get network.rickroll.ipaddr)"
absent "no opennds config invented" "$ROOT/etc/config/opennds"

scenario "unknown argument"
new_sandbox usage
run_apply bogus
eq "exit code" 1 "$RC"

scenario "missing video"
new_sandbox novideo
enable
run_apply apply
eq "apply still succeeds" 0 "$RC"
has "warning logged" "$(syslog)" "no usable video file"
exists "page still rendered" "$ROOT/tmp/rickroll/www/index.html"
absent "no media path without a video" "$ROOT/tmp/rickroll/media.path"
exists "but the 404 handler is still there" "$ROOT/tmp/rickroll/www/cgi-bin/portal"

scenario "visitor hook"
new_sandbox hook
HOOK="$ROOT/etc/hotplug.d/dhcp/95-rickroll"
hook() { # ACTION IPADDR HOSTNAME
	ACTION="$1" IPADDR="$2" HOSTNAME="${3:-}" MACADDR="aa:bb:cc:dd:ee:ff" $SH "$HOOK"
}
hook add 192.168.253.150 handset
eq "disabled: nothing logged" "" "$(syslog)"
enable
hook add 192.168.253.150 handset
has "generic log line" "$(syslog)" "rickroll-visitor: New device connected"
hasnt "hostname not logged by default" "$(syslog)" "handset"
hasnt "ip never logged" "$(syslog)" "192.168.253.150"
hasnt "mac never logged" "$(syslog)" "aa:bb"
eq "visit counted" 1 "$(cat "$ROOT/tmp/rickroll/visits")"
hook add 192.168.1.50 laptop
hook old 192.168.253.151 tablet
hook del 192.168.253.152 tablet
eq "other subnets / actions ignored" 1 "$(cat "$ROOT/tmp/rickroll/visits")"
hook add 192.168.253.153 second
eq "counter keeps counting" 2 "$(cat "$ROOT/tmp/rickroll/visits")"
eq "counter is one small number, not a log of devices" 1 "$(wc -l < "$ROOT/tmp/rickroll/visits" | tr -d ' ')"
ucfg rickroll.main.log_hostnames=1 > /dev/null
hook add 192.168.253.160 handset
has "hostname logged when opted in" "$(syslog)" "rickroll-visitor: Device: handset"
hook add 192.168.253.161 '*'
has "unknown hostname" "$(syslog)" "Device: Unknown device"
ucfg rickroll.main.log_visitors=0 > /dev/null
n="$(syslog | wc -l | tr -d ' ')"
hook add 192.168.253.170 quiet
eq "log_visitors=0 silences it" "$n" "$(syslog | wc -l | tr -d ' ')"
ucfg rickroll.main.ipaddr=10.9.8.1 > /dev/null
ucfg rickroll.main.log_visitors=1 > /dev/null
hook add 10.9.8.50 custom
has "custom subnet honoured" "$(syslog)" "Device: custom"

scenario "status json"
new_sandbox status
mkmp4 "$ROOT/media/video.mp4" 1
ucfg rickroll.main.media_path="$ROOT/media/video.mp4" > /dev/null
enable
run_apply apply
printf '1 aa:bb:cc:dd:ee:01 192.168.253.101 phone *\n2 aa:bb:cc:dd:ee:02 192.168.253.102 tablet *\n3 aa:bb:cc:dd:ee:03 192.168.1.50 laptop *\n' > "$ROOT/tmp/dhcp.leases"
printf 'tcp        0      0 192.168.253.1:2080      0.0.0.0:*               LISTEN\n' > "$ROOT/netstat.out"
echo 7 > "$ROOT/tmp/rickroll/visits"
$SH "$(libexec status)" > "$ROOT/status.json" 2> "$ROOT/status.err"
eq "status exit code" 0 "$?"
eq "valid json, enabled" True "$(js "d['enabled']")"
eq "applied" True "$(js "d['applied']")"
eq "redirect configured" True "$(js "d['redirect']")"
eq "web up" True "$(js "d['web_up']")"
eq "ssid count" 3 "$(js "len(d['ssids'])")"
eq "clients only from decoy subnet" 2 "$(js "d['clients']")"
eq "visits" 7 "$(js "d['visits']")"
eq "media present" True "$(js "d['media_present']")"
eq "media bytes" "$(wc -c < "$ROOT/media/video.mp4" | tr -d ' ')" "$(js "d['media_bytes']")"
ucfg rickroll.main.enabled=0 > /dev/null
run_apply apply
rm -f "$ROOT/netstat.out"
$SH "$(libexec status)" > "$ROOT/status.json" 2>&1
eq "after disable: enabled false" False "$(js "d['enabled']")"
eq "after disable: not applied" False "$(js "d['applied']")"
eq "after disable: redirect gone" False "$(js "d['redirect']")"
eq "after disable: no ssids" 0 "$(js "len(d['ssids'])")"

scenario "render"
new_sandbox render
R="$(libexec render)"
T="$ROOT/usr/share/rickroll/portal.html"
mkmp4 "$ROOT/media/v.mp4"
$SH "$R" "$ROOT/out1" "$T" 'A & B <x> "q" | \ z' 'text' 'btn' "$ROOT/media/v.mp4"
eq "exit code" 0 "$?"
has "title escaped" "$(cat "$ROOT/out1/index.html")" '<title>A &amp; B &lt;x&gt; &quot;q&quot; | \ z</title>'
eq "media path file written next to the web root" "$ROOT/media/v.mp4" "$(sed -n 1p "$ROOT/media.path")"
has "page asks for the video by relative url, on click" "$(cat "$ROOT/out1/index.html")" "video.src = 'video';"
hasnt "... and not before" "$(cat "$ROOT/out1/index.html")" 'src="video"'
hasnt "page has no hardcoded address" "$(cat "$ROOT/out1/index.html")" "192.168"
$SH "$R" "$ROOT/out2" "$T" t t t /nonexistent.mp4 2> /dev/null
eq "missing media -> exit 2" 2 "$?"
exists "page still written" "$ROOT/out2/index.html"
$SH "$R" 2> /dev/null
eq "usage error" 1 "$?"
$SH "$R" "$ROOT/out4" "$T" t t t "$ROOT/media/v.mp4" 10.1.2.3
eq "with router ip: exit code" 0 "$?"
has "handler redirects to that ip" "$(cat "$ROOT/out4/cgi-bin/portal")" "Location: http://10.1.2.3/"
[ -x "$ROOT/out4/cgi-bin/portal" ] && pass || fail "handler executable"
absent "no 404 handler without a router ip" "$ROOT/out1/cgi-bin/portal"
$SH "$R" "$ROOT/out5" "$T" t t t "$ROOT/media/v.mp4" '1.2.3.4"; rm -rf /' 2> /dev/null
eq "hostile router ip rejected" 1 "$?"
absent "nothing written for it" "$ROOT/out5/cgi-bin/portal"

scenario "video handler (ranges themselves are tested by tests/real-range.sh)"
H="$REPO/rickroll/files/usr/share/rickroll/media.uc"
exists "handler ships" "$H"
has "handler reads the Range header" "$(cat "$H")" "env.headers?.range"
has "handler answers 206" "$(cat "$H")" "206"
has "handler answers 416" "$(cat "$H")" "416"
has "handler advertises ranges" "$(cat "$H")" "Accept-Ranges"
if command -v ucode > /dev/null 2>&1; then
	# Compile-only syntax check, when a ucode is around (the router has one).
	ucode -c "$H" > /dev/null 2>&1 && pass || fail "handler compiles"
fi

scenario "shipped name list"
NAMES="$REPO/rickroll/files/etc/rickroll/names.txt"
[ "$(grep -c . "$NAMES")" -ge 10 ] && pass || fail "has a reasonable number of names"
eq "no CRLF line endings" 0 "$(grep -c "$(printf '\r')" "$NAMES")"
eq "no duplicates" 0 "$(sort "$NAMES" | uniq -d | grep -c .)"
long=0
while IFS= read -r line; do
	# '#' expands to exactly one digit, so the expanded length equals the raw length.
	[ "$(printf '%s' "$line" | LC_ALL=C wc -c | tr -d ' ')" -le 32 ] || { long=1; echo "  too long: $line"; }
done < "$NAMES"
eq "every name fits in 32 bytes" 0 "$long"

# ---------------------------------------------------------------- validation
# Everything is checked before the first uci change. `refuse` asserts exit 1, a
# log line, nothing pending, no service calls, no rickroll ssids, no signature.

N=0
bad_cfg() { # desc expected-log-fragment option=value...
	local desc="$1" frag="$2" kv
	shift 2
	N=$((N + 1))
	new_sandbox "bad$N"
	for kv in "$@"; do ucfg "rickroll.main.$kv" > /dev/null; done
	enable
	run_apply apply
	refuse "$desc"
	has "$desc: says why" "$(syslog)" "$frag"
}
good_cfg() { # desc option=value...
	local desc="$1" kv
	shift
	N=$((N + 1))
	new_sandbox "good$N"
	for kv in "$@"; do ucfg "rickroll.main.$kv" > /dev/null; done
	enable
	run_apply apply
	eq "$desc: accepted" 0 "$RC"
	eq "$desc: applied" 1 "$(uci -q get network.rickroll.rickroll_managed)"
}

scenario "validation: decoy address"
for a in 999.999.999.999 1.2.3 10.0.0 1.2.3.4.5 192.168.253 192.168.253.1/24 010.1.1.1 1.2.3.x; do
	bad_cfg "ipaddr $a" "not a valid IPv4 address" "ipaddr=$a"
done
for a in 0.1.2.3 127.0.0.1 224.0.0.1 255.255.255.1; do
	bad_cfg "ipaddr $a" "not a usable" "ipaddr=$a"
done
for a in 192.168.77.0 192.168.77.255; do
	bad_cfg "ipaddr $a" "network or broadcast" "ipaddr=$a"
done
good_cfg "ipaddr on another free /24" ipaddr=192.168.77.1
eq "uses that address" "192.168.77.1/24" "$(uci -q get network.rickroll.ipaddr)"

scenario "validation: overlap with the LAN (network config) and live addresses"
bad_cfg "the LAN's own address" "overlaps 192.168.1.1/24" ipaddr=192.168.1.1
bad_cfg "inside the LAN /24" "overlaps 192.168.1.1/24" ipaddr=192.168.1.200
# A live address that is not in /etc/config/network (DHCP uplink, VPN, ...).
new_sandbox ov-live
printf '3: wan    inet 203.0.113.9/24 brd 203.0.113.255 scope global wan\\\n' > "$ROOT/ip.out"
ucfg rickroll.main.ipaddr=203.0.113.77 > /dev/null
enable
run_apply apply
refuse "inside the uplink's live /24"
has "names it" "$(syslog)" "overlaps 203.0.113.9/24"
new_sandbox ov-wide
printf '3: vpn    inet 10.0.0.5/8 scope global vpn\\\n' > "$ROOT/ip.out"
ucfg rickroll.main.ipaddr=10.9.9.1 > /dev/null
enable
run_apply apply
refuse "inside a wide /8 network"
new_sandbox ov-host
printf '3: vpn    inet 10.50.0.7/32 scope global vpn\\\n' > "$ROOT/ip.out"
ucfg rickroll.main.ipaddr=10.50.0.1 > /dev/null
enable
run_apply apply
refuse "a /32 inside the decoy /24"
new_sandbox ov-mask
uci set network.vpn=interface && uci set network.vpn.proto=static && uci set network.vpn.ipaddr=10.8.0.2 && uci set network.vpn.netmask=255.255.255.0 && uci commit network
ucfg rickroll.main.ipaddr=10.8.0.1 > /dev/null
enable
run_apply apply
refuse "another interface using ipaddr + dotted netmask"
new_sandbox ov-ok
printf '3: wan    inet 203.0.113.9/24 scope global wan\\\n4: br-lan    inet 192.168.1.1/24 scope global br-lan\\\n5: br-rickroll    inet 192.168.253.1/24 scope global br-rickroll\\\n' > "$ROOT/ip.out"
enable
run_apply apply
eq "unrelated networks (and our own bridge) do not count" 0 "$RC"

scenario "validation: gateway and DNS conflicts"
new_sandbox gw
uci set network.lan.gateway=192.168.77.9 && uci commit network
ucfg rickroll.main.ipaddr=192.168.77.1 > /dev/null
enable
run_apply apply
refuse "another interface's gateway inside the decoy network"
has "names it" "$(syslog)" "192.168.77.9"
new_sandbox dns
uci set network.lan.dns='1.1.1.1 192.168.77.2' && uci commit network
ucfg rickroll.main.ipaddr=192.168.77.1 > /dev/null
enable
run_apply apply
refuse "another interface's DNS server inside the decoy network"

scenario "validation: DHCP pool boundaries"
bad_cfg "start 0" "DHCP pool" dhcp_start=0
bad_cfg "limit 0" "DHCP pool" dhcp_limit=0
bad_cfg "pool past .254" "DHCP pool" dhcp_start=200 dhcp_limit=60
bad_cfg "pool of 255" "DHCP pool" dhcp_start=1 dhcp_limit=255
bad_cfg "non-numeric start" "whole numbers" dhcp_start=abc
bad_cfg "non-numeric limit" "whole numbers" dhcp_limit=10x
bad_cfg "negative start" "whole numbers" dhcp_start=-5
bad_cfg "huge limit" "out of range" dhcp_limit=99999
bad_cfg "pool contains the router (.1)" "contains the router" dhcp_start=1 dhcp_limit=10
bad_cfg "pool contains the router (custom)" "contains the router" ipaddr=192.168.77.150 dhcp_start=100 dhcp_limit=100
good_cfg "pool ending exactly at .254" dhcp_start=250 dhcp_limit=5
eq "pool start applied" 250 "$(uci -q get dhcp.rickroll.start)"
good_cfg "pool just below the router" ipaddr=192.168.77.100 dhcp_start=1 dhcp_limit=99
good_cfg "pool just above the router" ipaddr=192.168.77.100 dhcp_start=101 dhcp_limit=100

scenario "validation: lease time"
for v in 1x abc 30s 1m 0 0h 1.5h -5 h 99999999h; do
	bad_cfg "leasetime $v" "leasetime" "leasetime=$v"
done
for v in 12h 2m 120 1w infinite; do
	good_cfg "leasetime $v" "leasetime=$v"
done

scenario "validation: rotation interval, port, switches"
for v in 1 7 20 45 61 1441 -5 abc 5.5; do
	bad_cfg "rotate_interval $v" "rotate_interval" "rotate_interval=$v"
done
good_cfg "interval 60" rotate_interval=60
has "1 h -> cron" "$(cronfile)" "0 */1 * * * "
good_cfg "interval 5" rotate_interval=5
has "5 min -> cron" "$(cronfile)" "*/5 * * * * "
good_cfg "interval 240" rotate_interval=240
has "4 h -> cron" "$(cronfile)" "0 */4 * * * "
good_cfg "interval 1440" rotate_interval=1440
has "daily -> cron" "$(cronfile)" "0 0 * * * "
good_cfg "interval 0" rotate_interval=0
eq "never -> no cron line" 0 "$(cronfile | grep -c rickroll-managed)"
for v in 0 22 80 443 1023 65536 99999 abc 08080 -1; do
	bad_cfg "portal_port $v" "portal_port" "portal_port=$v"
done
for v in 1024 65535; do
	good_cfg "portal_port $v" "portal_port=$v"
done
bad_cfg "isolate 2" "isolate must be 0 or 1" isolate=2
bad_cfg "rotate_persist yes" "rotate_persist must be 0 or 1" rotate_persist=yes
bad_cfg "advertise_portal x" "advertise_portal must be 0 or 1" advertise_portal=x
bad_cfg "ssid_order sorted" "ssid_order" ssid_order=sorted
bad_cfg "max_clients -1" "max_clients" max_clients=-1
bad_cfg "max_clients abc" "max_clients" max_clients=abc
bad_cfg "radio with shell characters" "not a valid radio name" 'radio=radio0;reboot'
good_cfg "max_clients 20" max_clients=20

scenario "an invalid change leaves the working setup alone"
new_sandbox keep
mkmp4 "$ROOT/media/video.mp4"
ucfg rickroll.main.media_path="$ROOT/media/video.mp4" > /dev/null
enable
run_apply apply
eq "first apply works" 0 "$RC"
snap() { { for c in network wireless dhcp firewall uhttpd; do uci export "$c"; done; cronfile; cat "$ROOT/etc/rickroll/applied.sig"; } | md5sum; }
before="$(snap)"
calls_before="$(ncalls)"
ssids_before="$(ssid_list)"
for kv in ipaddr=192.168.1.9 dhcp_limit=500 leasetime=soon rotate_interval=7 portal_port=80 "media_path=$ROOT/etc/config/rickroll"; do
	was="$(uci -q get "rickroll.main.${kv%%=*}")"
	ucfg "rickroll.main.$kv" > /dev/null
	: > "$ROOT/syslog"
	run_apply apply
	eq "$kv: refused" 1 "$RC"
	has "$kv: logged" "$(syslog)" "refusing to apply"
	eq "$kv: network/wireless/dhcp/firewall/uhttpd, cron and signature unchanged" "$before" "$(snap)"
	eq "$kv: no service reloaded" "$calls_before" "$(ncalls)"
	eq "$kv: nothing pending" "" "$(pending)"
	eq "$kv: same networks still on air" "$ssids_before" "$(ssid_list)"
	exists "$kv: decoy still configured" "$ROOT/tmp/rickroll/www/index.html"
	if [ -n "$was" ]; then ucfg "rickroll.main.${kv%%=*}=$was" > /dev/null; else uci delete "rickroll.main.${kv%%=*}"; uci commit rickroll; fi
done
run_apply apply
eq "back to the good settings: accepted again" 0 "$RC"
eq "... and unchanged" "$before" "$(snap)"
unset -f snap

scenario "rotate refuses invalid settings too"
new_sandbox rot-bad
enable
run_apply apply
ucfg rickroll.main.ssid_count=9 > /dev/null
: > "$ROOT/calls.log"
run_rotate
eq "exit code" 1 "$RC"
has "logged" "$(syslog)" "ssid_count must be 1-8"
eq "radio not touched" 0 "$(ncalls)"

# ---------------------------------------------------------------- the video file

scenario "video file: what is accepted"
new_sandbox media-ok
R="$(libexec render)"
mkdir -p "$ROOT/mnt/usb" "$ROOT/etc/luci-uploads"
mkmp4 "$ROOT/mnt/usb/clip.mp4"
out="$($SH "$R" --check-media "$ROOT/mnt/usb/clip.mp4")"; rc=$?
eq "an MP4 anywhere is fine" 0 "$rc"
eq "reports the real path and type" "$ROOT/mnt/usb/clip.mp4
video/mp4" "$out"
mkmp4 "$ROOT/mnt/usb/noextension"
$SH "$R" --check-media "$ROOT/mnt/usb/noextension" > /dev/null 2>&1
eq "the name does not matter: no extension" 0 "$?"
mkmp4 "$ROOT/mnt/usb/clip.txt"
$SH "$R" --check-media "$ROOT/mnt/usb/clip.txt" > /dev/null 2>&1
eq "the name does not matter: .txt" 0 "$?"
mkwebm "$ROOT/mnt/usb/clip.webm"
out="$($SH "$R" --check-media "$ROOT/mnt/usb/clip.webm")"; rc=$?
eq "WebM accepted" 0 "$rc"
has "... as video/webm" "$out" "video/webm"
mkmp4 "$ROOT/etc/luci-uploads/rickroll.mp4"
$SH "$R" --check-media "$ROOT/etc/luci-uploads/rickroll.mp4" > /dev/null 2>&1
eq "the LuCI upload folder is allowed" 0 "$?"
mkdir -p "$ROOT/srv/real"
mkmp4 "$ROOT/srv/real/v.mp4"
ln -s "$ROOT/srv/real/v.mp4" "$ROOT/mnt/usb/link.mp4"
if [ -L "$ROOT/mnt/usb/link.mp4" ]; then
	out="$($SH "$R" --check-media "$ROOT/mnt/usb/link.mp4")"; rc=$?
	eq "a link to a real video is accepted" 0 "$rc"
	eq "... and the real path is what gets served" "$ROOT/srv/real/v.mp4" "$(echo "$out" | sed -n 1p)"
	ln -s "$ROOT/mnt/usb/nothing.mp4" "$ROOT/mnt/usb/dangling.mp4"
	$SH "$R" --check-media "$ROOT/mnt/usb/dangling.mp4" > /dev/null 2>&1
	eq "a broken link counts as missing" 2 "$?"
fi
$SH "$R" --check-media "$ROOT/mnt/usb/gone.mp4" > /dev/null 2>&1
eq "missing file -> 2" 2 "$?"
$SH "$R" --check-media "" > /dev/null 2>&1
eq "no path -> 2" 2 "$?"

scenario "video file: what is refused"
new_sandbox media-bad
R="$(libexec render)"
mkdir -p "$ROOT/mnt/usb"
chk() { # desc path  -> must exit 3, with a reason
	err="$($SH "$R" --check-media "$2" 2>&1 > /dev/null)"
	eq "$1: exit code" 3 "$?"
	[ -n "$err" ] && pass || fail "$1: gives a reason"
}
printf 'root:$6$hash:0:0:99999:7:::\n' > "$ROOT/mnt/usb/looks-like-video.mp4"
chk "a text file named .mp4" "$ROOT/mnt/usb/looks-like-video.mp4"
has "... and says it checked the contents" "$($SH "$R" --check-media "$ROOT/mnt/usb/looks-like-video.mp4" 2>&1)" "not an MP4 or WebM"
chk "the router's own config" "$ROOT/etc/config/rickroll"
mkmp4 "$ROOT/etc/secret.mp4"
chk "a perfectly valid MP4 inside /etc" "$ROOT/etc/secret.mp4"
mkdir -p "$ROOT/mnt/usb/dir.mp4"
chk "a directory" "$ROOT/mnt/usb/dir.mp4"
: > "$ROOT/mnt/usb/empty.mp4"
chk "an empty file" "$ROOT/mnt/usb/empty.mp4"
chk "a relative path" "media/clip.mp4"
chk "a path with a newline in it" "$ROOT/mnt/usb/a
b.mp4"
mkmp4 "$ROOT/mnt/usb/real.mp4"
chk "a path with a control character" "$ROOT/mnt/usb/real$(printf '\001').mp4"
if ln -s "$ROOT/etc/config/rickroll" "$ROOT/mnt/usb/sneaky.mp4" 2> /dev/null && [ -L "$ROOT/mnt/usb/sneaky.mp4" ]; then
	chk "a link that points at the router's config" "$ROOT/mnt/usb/sneaky.mp4"
	ln -s "$ROOT/etc/secret.mp4" "$ROOT/mnt/usb/sneaky2.mp4"
	chk "a link into /etc, even to a valid MP4" "$ROOT/mnt/usb/sneaky2.mp4"
	ln -s "$ROOT/mnt/usb" "$ROOT/mnt/dirlink"
	chk "a link to a directory" "$ROOT/mnt/dirlink"
	ln -s "$ROOT/etc" "$ROOT/mnt/usb/etclink"
	chk "a path that walks through a link into /etc" "$ROOT/mnt/usb/etclink/secret.mp4"
fi
if command -v mkfifo > /dev/null 2>&1 && mkfifo "$ROOT/mnt/usb/pipe.mp4" 2> /dev/null && [ -p "$ROOT/mnt/usb/pipe.mp4" ]; then
	chk "a named pipe" "$ROOT/mnt/usb/pipe.mp4"
fi
chk "a device node" /dev/null

scenario "video file: apply refuses a bad one, tolerates a missing one"
new_sandbox media-apply
printf 'not a video\n' > "$ROOT/media/fake.mp4"
ucfg rickroll.main.media_path="$ROOT/media/fake.mp4" > /dev/null
enable
run_apply apply
refuse "text file named .mp4"
has "log says what is wrong" "$(syslog)" "media_path"
absent "nothing is served" "$ROOT/tmp/rickroll/media.path"
new_sandbox media-etc
ucfg rickroll.main.media_path="$ROOT/etc/config/rickroll" > /dev/null
enable
run_apply apply
refuse "router config as the video"
new_sandbox media-link
mkmp4 "$ROOT/media/real.mp4"
ln -s "$ROOT/media/real.mp4" "$ROOT/media/link.mp4"
ucfg rickroll.main.media_path="$ROOT/media/link.mp4" > /dev/null
enable
run_apply apply
eq "link to a real video: accepted" 0 "$RC"
eq "the resolved path is recorded" "$ROOT/media/real.mp4" "$(sed -n 1p "$ROOT/tmp/rickroll/media.path")"
new_sandbox media-webm
mkwebm "$ROOT/media/v.webm"
ucfg rickroll.main.media_path="$ROOT/media/v.webm" > /dev/null
enable
run_apply apply
eq "WebM: accepted" 0 "$RC"
eq "its content type is recorded" video/webm "$(sed -n 2p "$ROOT/tmp/rickroll/media.path")"
new_sandbox media-status
printf 'not a video\n' > "$ROOT/media/fake.mp4"
ucfg rickroll.main.media_path="$ROOT/media/fake.mp4" > /dev/null
$SH "$(libexec status)" > "$ROOT/status.json" 2>&1
eq "status does not call a non-video 'present'" False "$(js "d['media_present']")"
eq "... and reports no size" 0 "$(js "d['media_bytes']")"

# ---------------------------------------------------------------- locking

scenario "locking: apply, remove and rotate never overlap"
new_sandbox lock
enable
run_apply apply
eq "baseline apply" 0 "$RC"
LOCK="$ROOT/tmp/rickroll.flock"
# hold the lock the way the scripts do; $! is the holder itself
hold_lock() { # seconds
	(
		exec 9>> "$LOCK"
		flock 9
		: > "$ROOT/held"
		exec sleep "$1"
	) &
	HOLDER=$!
	while [ ! -e "$ROOT/held" ]; do sleep 0.1; done
	rm -f "$ROOT/held"
}
hold_lock 30
export RICKROLL_LOCK_WAIT=1
calls_before="$(ncalls)"
for what in "apply force" "apply remove" "rotate"; do
	: > "$ROOT/syslog"
	if [ "$what" = rotate ]; then run_rotate; else run_apply ${what#apply }; fi
	eq "$what while another operation runs: gives up" 1 "$RC"
	has "$what: says so" "$(syslog)" "another rickroll operation is still running"
	eq "$what: touched nothing" "$calls_before" "$(ncalls)"
done
eq "still configured" 1 "$(uci -q get network.rickroll.rickroll_managed)"

# a killed holder leaves nothing to clean up: the kernel drops its lock
kill -9 "$HOLDER" 2> /dev/null
wait "$HOLDER" 2> /dev/null
run_apply apply
eq "the lock of a killed process is free" 0 "$RC"

# A holder that finishes while we wait: we get the lock after it, and run.
hold_lock 3
export RICKROLL_LOCK_WAIT=30
t0="$(date +%s)"
run_rotate
t1="$(date +%s)"
eq "waits for the running operation, then runs" 0 "$RC"
[ $((t1 - t0)) -ge 2 ] && pass || fail "it really waited (took $((t1 - t0))s)"
wait "$HOLDER" 2> /dev/null
unset RICKROLL_LOCK_WAIT

ucfg rickroll.main.ipaddr=192.168.1.9 > /dev/null
run_apply apply
eq "a refused apply" 1 "$RC"
flock -n "$LOCK" true && pass || fail "the lock is released on the error path too"
ucfg rickroll.main.ipaddr=192.168.253.1 > /dev/null

# Many contenders at once, one of them killed while holding it: never two inside.
cat > "$ROOT/contender.sh" << EOF
. "$ROOT/usr/libexec/rickroll/lock.sh"
take_lock || exit 1
echo "in \$1" >> "$ROOT/trace"
sleep 1 9>&-
echo "out \$1" >> "$ROOT/trace"
EOF
: > "$ROOT/trace"
hold_lock 30
pids=""
for i in 1 2 3 4; do
	$SH "$ROOT/contender.sh" "$i" &
	pids="$pids $!"
done
kill -9 "$HOLDER" 2> /dev/null
wait "$HOLDER" 2> /dev/null
failed=0
for p in $pids; do wait "$p" || failed=$((failed + 1)); done
eq "every contender got its turn" 0 "$failed"
eq "four turns" 8 "$(wc -l < "$ROOT/trace" | tr -d ' ')"
eq "never two at once" 0 "$(awk '$1 == "in" { if (inside) bad++; inside = $2 } $1 == "out" { if (inside != $2) bad++; inside = "" } END { print bad + 0 }' "$ROOT/trace")"

scenario "locking: simultaneous rotate and apply both finish cleanly"
new_sandbox lock-race
enable
run_apply apply
export RICKROLL_LOCK_WAIT=60
$SH "$(libexec rotate)" > "$ROOT/o1.txt" 2>&1 &
p1=$!
$SH "$(libexec apply)" force > "$ROOT/o2.txt" 2>&1 &
p2=$!
$SH "$(libexec rotate)" > "$ROOT/o3.txt" 2>&1 &
p3=$!
wait "$p1"; r1=$?
wait "$p2"; r2=$?
wait "$p3"; r3=$?
unset RICKROLL_LOCK_WAIT
eq "all three exit 0" "0 0 0" "$r1 $r2 $r3"
eq "three decoy networks" 3 "$(managed_ifaces)"
eq "three names on air" 3 "$(ssid_list | grep -c .)"
eq "nothing left pending" "" "$(pending)"

scenario "removal leaves nothing behind"
new_sandbox clean
mkmp4 "$ROOT/media/video.mp4"
ucfg rickroll.main.media_path="$ROOT/media/video.mp4" > /dev/null
enable
run_apply apply
ACTION=add IPADDR=192.168.253.150 HOSTNAME=handset $SH "$ROOT/etc/hotplug.d/dhcp/95-rickroll"
exists "state exists while enabled" "$ROOT/tmp/rickroll/visits"
run_apply remove
eq "remove: exit code" 0 "$RC"
absent "no /tmp/rickroll left" "$ROOT/tmp/rickroll"
flock -n "$ROOT/tmp/rickroll.flock" true && pass || fail "no lock held"
absent "no signature left" "$ROOT/etc/rickroll/applied.sig"
absent "no nftables file left" "$ROOT/etc/nftables.d/rickroll.nft"
eq "only the empty lock file in /tmp" "rickroll.flock" "$(ls "$ROOT/tmp" | grep rickroll)"
run_apply remove
eq "removing twice is fine" 0 "$RC"

scenario "other people's pending uci changes: never committed, reverted or activated"
new_sandbox foreign-disabled
for c in network.lan.mtu=1400 wireless.default_radio0.ssid=Draft dhcp.lan.limit=10 \
	firewall.@zone[0].input=DROP uhttpd.main.home=/draft; do uci set "$c"; done
before="$(committed_sum)"
pend="$(pending)"
run_apply apply
eq "disabled install: exit 0" 0 "$RC"
eq "disabled install: nothing committed" "$before" "$(committed_sum)"
eq "disabled install: pending changes untouched" "$pend" "$(pending)"
eq "disabled install: no service calls" 0 "$(ncalls)"
eq "disabled install: crontab untouched" "$(cat "$HERE/fixtures/crontab-root")" "$(cronfile)"
run_apply remove
eq "remove with nothing installed: exit 0" 0 "$RC"
eq "... nothing committed" "$before" "$(committed_sum)"
eq "... pending changes untouched" "$pend" "$(pending)"

for c in network.lan.mtu=1400 wireless.default_radio0.ssid=Draft dhcp.lan.limit=10 \
	firewall.@zone[0].input=DROP uhttpd.main.home=/draft; do
	new_sandbox "foreign-${c%%.*}"
	enable
	uci set "$c"
	before="$(committed_sum)"
	pend="$(pending)"
	run_apply apply
	eq "enable with a pending ${c%%.*} edit: refused" 1 "$RC"
	has "... says which file" "$(syslog)" "/etc/config/${c%%.*} has uncommitted changes"
	eq "... nothing committed" "$before" "$(committed_sum)"
	eq "... the edit is still pending, alone" "$pend" "$(pending)"
	eq "... no service calls" 0 "$(ncalls)"
	absent "... not recorded as applied" "$ROOT/etc/rickroll/applied.sig"
done
uci revert uhttpd
run_apply apply
eq "once it is gone, the next run succeeds" 0 "$RC"

# the same when disabling / uninstalling
uci set firewall.@zone[0].input=DROP
ucfg rickroll.main.enabled=0 > /dev/null
before="$(committed_sum)"
: > "$ROOT/calls.log"
for mode in apply remove; do
	run_apply "$mode"
	eq "$mode (disabled) with a pending edit: refused" 1 "$RC"
done
eq "... still configured" 1 "$(uci -q get network.rickroll.rickroll_managed)"
eq "... nothing committed" "$before" "$(committed_sum)"
eq "... no service calls" 0 "$(ncalls)"
has "... the edit survives" "$(pending)" "DROP"
uci revert firewall
run_apply apply
eq "teardown works afterwards" 0 "$RC"
unset_uci "... and removes the network" network.rickroll

new_sandbox foreign-address
ucfg rickroll.main.portal_hostname=free.wifi > /dev/null
enable
uci add_list 'dhcp.@dnsmasq[0].address=/other.lan/10.0.0.9'
before="$(committed_sum)"
run_apply apply
eq "someone else's pending dnsmasq address: refused" 1 "$RC"
eq "... nothing committed" "$before" "$(committed_sum)"

# leftovers of our own interrupted run are not somebody else's
new_sandbox own-leftover
enable
run_apply apply
uci set wireless.rickroll_ap1.ssid=Half-Done
ucfg rickroll.main.ssid_count=2 > /dev/null
run_apply apply
eq "pending edits in our own sections do not block" 0 "$RC"
eq "... and nothing stays pending" "" "$(pending)"

# persistent rotation must not sweep a foreign edit into flash either
new_sandbox foreign-persist
enable
ucfg rickroll.main.rotate_persist=1 > /dev/null
ucfg rickroll.main.ssid_order=listed > /dev/null
printf 'Alpha\nBravo\nCharlie\n' > "$ROOT/etc/rickroll/names.txt"
run_apply apply
printf 'Golf\nHotel\nIndia\n' > "$ROOT/etc/rickroll/names.txt"
uci set wireless.default_radio0.ssid=Draft
before="$(committed_sum)"
: > "$ROOT/calls.log"
run_rotate
eq "persistent rotate with a foreign edit: refused" 1 "$RC"
eq "... nothing committed" "$before" "$(committed_sum)"
eq "... no radio reload" 0 "$(ncalls)"
eq "... the edit is still pending" Draft "$(uci -q get wireless.default_radio0.ssid)"

scenario "failures are reported, not recorded as applied, and retried"
new_sandbox fail-commit
enable
export UCI_FAIL="commit firewall"
run_apply apply
unset UCI_FAIL
eq "a failed commit: exit 1" 1 "$RC"
absent "... not recorded" "$ROOT/etc/rickroll/applied.sig"
has "... logged" "$(syslog)" "config/firewall"
eq "... nothing of ours left staged" "" "$(pending)"
hasnt "... wireless not reloaded on a half-saved setup" "$(calls)" "wifi"
runstatus
eq "... status: not applied" False "$(js "d['applied']")"
has "... status says why" "$(js "d['problem']")" "failed to save"
run_apply apply
eq "the next run succeeds" 0 "$RC"
exists "... and records it" "$ROOT/etc/rickroll/applied.sig"
has "... reloading the network" "$(calls)" "initd network reload"
has "... and the radio" "$(calls)" "wifi reload"
runstatus
eq "... problem cleared" "" "$(js "d['problem']")"

new_sandbox fail-set
enable
before="$(committed_sum)"
export UCI_FAIL="set dhcp.rickroll.limit"
run_apply apply
unset UCI_FAIL
eq "a failed uci set: exit 1" 1 "$RC"
eq "... nothing committed" "$before" "$(committed_sum)"
eq "... nothing left staged" "" "$(pending)"
eq "... no service calls" 0 "$(ncalls)"
absent "... not recorded" "$ROOT/etc/rickroll/applied.sig"

for svc in network firewall dnsmasq uhttpd cron; do
	new_sandbox "fail-reload-$svc"
	enable
	export STUB_FAIL_INITD="$svc"
	run_apply apply
	unset STUB_FAIL_INITD
	eq "failing $svc reload: exit 1" 1 "$RC"
	absent "... not recorded ($svc)" "$ROOT/etc/rickroll/applied.sig"
	has "... logged ($svc)" "$(syslog)" "failed to reload"
	: > "$ROOT/calls.log"
	run_apply apply
	eq "... retry succeeds ($svc)" 0 "$RC"
	has "... and reloads $svc again" "$(calls)" "initd $svc"
	exists "... now recorded ($svc)" "$ROOT/etc/rickroll/applied.sig"
done

new_sandbox fail-wifi
enable
export STUB_WIFI_FAIL=1
run_apply apply
unset STUB_WIFI_FAIL
eq "failing wifi reload: exit 1" 1 "$RC"
absent "... not recorded" "$ROOT/etc/rickroll/applied.sig"
: > "$ROOT/calls.log"
run_apply apply
eq "... retry succeeds" 0 "$RC"
has "... and reloads the radio" "$(calls)" "wifi reload"

new_sandbox fail-remove
enable
run_apply apply
export UCI_FAIL="commit network"
run_apply remove
unset UCI_FAIL
eq "teardown with a failed commit: exit 1" 1 "$RC"
eq "... the network section is still there" 1 "$(uci -q get network.rickroll.rickroll_managed)"
export STUB_FAIL_INITD=firewall
run_apply remove
unset STUB_FAIL_INITD
eq "teardown with a failed reload: exit 1" 1 "$RC"
exists "... remembers what is left to do" "$ROOT/tmp/rickroll/reload_pending"
uci set firewall.@zone[0].input=DROP
: > "$ROOT/calls.log"
run_apply remove
eq "retry with someone's pending edit: refused" 1 "$RC"
eq "... so no reload activates it" 0 "$(ncalls)"
uci revert firewall
: > "$ROOT/calls.log"
run_apply remove
eq "retry succeeds" 0 "$RC"
has "... reloading the firewall" "$(calls)" "initd firewall reload"
unset_uci "... all gone" network.rickroll
unset_uci "... firewall zone too" firewall.rickroll_zone
absent "... state removed" "$ROOT/tmp/rickroll"

scenario "package removal reports a failed teardown"
new_sandbox prerm
sed -n '/^define Package\/rickroll\/prerm$/,/^endef$/p' "$REPO/rickroll/Makefile" | sed '1d;$d;s/\$\$/$/g' > "$ROOT/prerm"
printf '#!/bin/sh\necho "disable" >> "%s/calls.log"\n' "$ROOT" > "$ROOT/etc/init.d/rickroll"
sed -i -E "s#(^|[^A-Za-z0-9_./-])/(etc|usr)/#\\1$ROOT/\\2/#g" "$ROOT/prerm"
printf '#!/bin/sh\necho "guard disable" >> "%s/calls.log"\n' "$ROOT" > "$ROOT/etc/init.d/rickroll-guard"
chmod +x "$ROOT/etc/init.d/rickroll"
enable
run_apply apply
uci set firewall.@zone[0].input=DROP
: > "$ROOT/calls.log"
$SH "$ROOT/prerm" > "$ROOT/out.txt" 2>&1
eq "teardown refused: prerm fails" 1 "$?"
has "... and says so" "$(cat "$ROOT/out.txt")" "TEARDOWN FAILED"
exists "... keeping a copy of the teardown" "$ROOT/etc/rickroll/teardown/apply"
uci revert firewall
# apk has deleted the package files by now; the copy must do the job alone
mv "$ROOT/usr/libexec/rickroll" "$ROOT/gone"
$SH "$ROOT/etc/rickroll/teardown/apply" remove > "$ROOT/out.txt" 2>&1
eq "the kept copy finishes the teardown" 0 "$?"
unset_uci "... removing the network" network.rickroll
absent "... and itself" "$ROOT/etc/rickroll/teardown"
mv "$ROOT/gone" "$ROOT/usr/libexec/rickroll"
enable
run_apply apply
$SH "$ROOT/prerm" > "$ROOT/out.txt" 2>&1
eq "teardown worked: prerm succeeds" 0 "$?"
has "... and disables the service" "$(calls)" "disable"
has "... and the boot guard" "$(calls)" "guard disable"

scenario "the master switch must be readable and 0 or 1"
new_sandbox enabled-values
enable
run_apply apply
before="$(committed_sum)"
for v in yes 2 true on; do
	ucfg "rickroll.main.enabled=$v" > /dev/null
	: > "$ROOT/calls.log"
	run_apply apply
	eq "enabled=$v: refused" 1 "$RC"
	eq "enabled=$v: nothing torn down" "$before" "$(committed_sum)"
	eq "enabled=$v: no service calls" 0 "$(ncalls)"
done
printf 'config rickroll\n\toption enabled "1\n' > "$ROOT/etc/config/rickroll"
run_apply apply
eq "unparsable config: refused" 1 "$RC"
eq "... nothing torn down" "$before" "$(committed_sum)"
: > "$ROOT/etc/config/rickroll"
run_apply apply
eq "no main section: refused" 1 "$RC"
eq "... nothing torn down" "$before" "$(committed_sum)"
exists "... still recorded as applied" "$ROOT/etc/rickroll/applied.sig"

scenario "firewall sections are ours only if exactly as written, next to marked ones"
new_sandbox fw-prefix
uci set firewall.rickroll_dns=rule && uci set firewall.rickroll_dns.name=Rickroll-Mine && uci set firewall.rickroll_dns.src=lan && uci commit firewall
enable
run_apply apply
refuse "a rule merely named Rickroll-something"
new_sandbox fw-unmarked
uci set firewall.rickroll_dns=rule && uci set firewall.rickroll_dns.name=Rickroll-DNS && uci set firewall.rickroll_dns.src=rickroll && uci commit firewall
enable
run_apply apply
refuse "even the exact name, with nothing of ours around"
new_sandbox fw-changed
enable
run_apply apply
ucfg firewall.rickroll_dns.src=lan > /dev/null
ucfg rickroll.main.enabled=0 > /dev/null
run_apply apply
eq "teardown still works" 0 "$RC"
eq "... and leaves a rule that is no longer ours" lan "$(uci -q get firewall.rickroll_dns.src)"
unset_uci "... while removing ours" firewall.rickroll_http

# upgrading from a version that opened the portal port
new_sandbox fw-upgrade
enable
run_apply apply
for kv in rickroll_portal=rule rickroll_portal.name=Rickroll-Portal rickroll_portal.src=rickroll \
	rickroll_portal.proto=tcp rickroll_portal.dest_port=2080 rickroll_portal.target=ACCEPT; do
	uci set "firewall.$kv"
done
uci commit firewall
rm -f "$ROOT/etc/rickroll/applied.sig"
run_apply apply
eq "upgrade: exit 0" 0 "$RC"
unset_uci "... the old accept rule is removed" firewall.rickroll_portal

scenario "portal port: nothing else on the router may be behind it"
listening() { printf 'tcp        0      0 %-23s %-23s LISTEN\n' "$1" "0.0.0.0:*" > "$ROOT/netstat.out"; }
n=0
for l in 0.0.0.0:2080 :::2080 192.168.253.1:2080; do
	n=$((n + 1))
	new_sandbox "port-busy$n"
	listening "$l"
	enable
	run_apply apply
	refuse "a service listening on $l"
	has "... says so" "$(syslog)" "portal_port 2080 is used by another service"
done
for l in 192.168.1.1:2080 127.0.0.1:2080 0.0.0.0:12080; do
	n=$((n + 1))
	new_sandbox "port-free$n"
	listening "$l"
	enable
	run_apply apply
	eq "a listener on $l does not matter" 0 "$RC"
done
listening 192.168.253.1:2080
run_apply force
eq "our own web server on the port is fine" 0 "$RC"
# still running although its config entry is gone (a reload that failed)
new_sandbox port-orphan
printf 'tcp        0      0 192.168.253.1:2080      0.0.0.0:*               LISTEN      4242/uhttpd\n' > "$ROOT/netstat.out"
mkdir -p "$ROOT/proc/4242"
printf '/usr/sbin/uhttpd\0-f\0-h\0%s\0' "$ROOT/tmp/rickroll/www" > "$ROOT/proc/4242/cmdline"
enable
run_apply apply
eq "our own left-over web server does not block" 0 "$RC"
new_sandbox port-other-uhttpd
printf 'tcp        0      0 192.168.253.1:2080      0.0.0.0:*               LISTEN      4242/uhttpd\n' > "$ROOT/netstat.out"
mkdir -p "$ROOT/proc/4242"
printf '/usr/sbin/uhttpd\0-f\0-h\0/www\0' > "$ROOT/proc/4242/cmdline"
enable
run_apply apply
refuse "somebody else's web server on the decoy address"
new_sandbox port-uhttpd
uci add_list uhttpd.main.listen_http=0.0.0.0:8080 && uci commit uhttpd
ucfg rickroll.main.portal_port=8080 > /dev/null
enable
run_apply apply
refuse "a port another web server is configured for"
new_sandbox port-dropbear
printf "config dropbear 'main'\n\toption Port '2222'\n" > "$ROOT/etc/config/dropbear"
ucfg rickroll.main.portal_port=2222 > /dev/null
enable
run_apply apply
refuse "the SSH port"

scenario "rotation follows what netifd really has on air"
new_sandbox netifd
enable
ucfg rickroll.main.ssid_order=listed > /dev/null
printf 'Alpha\nBravo\nCharlie\n' > "$ROOT/etc/rickroll/names.txt"
run_apply apply
printf 'Golf\nHotel\nIndia\n' > "$ROOT/etc/rickroll/names.txt"
run_rotate
eq "rotated" "Golf Hotel India" "$(ssid_list | tr '\n' ' ' | sed 's/ $//')"
wifi reload # somebody else's reload brings the committed names back
runstatus
eq "status reports what is really on air" Alpha "$(js "d['ssids'][0]")"
: > "$ROOT/calls.log"
run_rotate
eq "the same list again is not mistaken for 'unchanged'" 1 "$(grep -c '^wifi reload' "$ROOT/calls.log")"
eq "... all three are back" "Golf Hotel India" "$(ssid_list | tr '\n' ' ' | sed 's/ $//')"
printf 'Golf\nHotel\nKilo\n' > "$ROOT/etc/rickroll/names.txt"
run_rotate
eq "changing one name keeps the other two (they differ from the committed ones)" "Golf Hotel Kilo" "$(ssid_list | tr '\n' ' ' | sed 's/ $//')"
printf 'Lima\nMike\nNovember\n' > "$ROOT/etc/rickroll/names.txt"
before="$(committed_sum)"
: > "$ROOT/syslog"
export STUB_RADIO_DOWN=1
run_rotate
eq "radio not up: failure" 1 "$RC"
has "... says so" "$(cat "$ROOT/out.txt")" "is not up"
hasnt "... no success message" "$(syslog)" "Rotated SSIDs"
eq "... no flash write" "$before" "$(committed_sum)"
eq "... nothing left staged" "" "$(pending)"
runstatus
eq "... status shows nothing on air" 0 "$(js "len(d['ssids'])")"
unset STUB_RADIO_DOWN
printf 'Oscar\nPapa\nQuebec\n' > "$ROOT/etc/rickroll/names.txt"
export STUB_WIFI_FAIL=1
run_rotate
unset STUB_WIFI_FAIL
eq "failing reload: failure" 1 "$RC"
eq "... nothing left staged" "" "$(pending)"
hasnt "... no success message" "$(syslog)" "Rotated SSIDs"
printf 'Romeo\nSierra\nTango\n' > "$ROOT/etc/rickroll/names.txt"
export STUB_NETIFD_BLIND=1 UCI_FAIL="commit wireless"
run_rotate
unset STUB_NETIFD_BLIND UCI_FAIL
eq "fallback that cannot be saved: failure" 1 "$RC"
eq "... nothing left staged" "" "$(pending)"
hasnt "... no success message" "$(syslog)" "Rotated SSIDs"
ucfg rickroll.main.enabled=0 > /dev/null
run_rotate
eq "rotate while disabled says so" 2 "$RC"
eq "netifd's status (it holds the Wi-Fi keys) is never written to a file" 0 "$(ls "$ROOT/tmp/rickroll" 2> /dev/null | grep -c json)"

scenario "video uploads: the old one survives until the new one is applied"
new_sandbox prune
U="$ROOT/etc/luci-uploads"
mkdir -p "$U"
video() { mkmp4 "$U/$1"; touch -d "2026-01-0$2 00:00:00" "$U/$1"; }
use() { ucfg "rickroll.main.media_path=$U/$1" > /dev/null; run_apply apply; }
video rickroll.mp4 1
mkmp4 "$U/holiday.mp4"
enable
use rickroll.mp4
eq "applied" 0 "$RC"
video rickroll-upload-2.mp4 2
use rickroll-upload-2.mp4
exists "the previous video is kept" "$U/rickroll.mp4"
video rickroll-upload-3.mp4 3
video rickroll-upload-9.mp4 9 # uploaded, not saved yet
export STUB_FAIL_INITD=firewall
use rickroll-upload-3.mp4
unset STUB_FAIL_INITD
eq "applying fails" 1 "$RC"
has "... the previous video is still the one served" "$(sed -n 1p "$ROOT/tmp/rickroll/media.path")" "rickroll-upload-2.mp4"
exists "... nothing is deleted" "$U/rickroll.mp4"
exists "... nothing is deleted (previous)" "$U/rickroll-upload-2.mp4"
run_apply apply
eq "retry" 0 "$RC"
exists "current kept" "$U/rickroll-upload-3.mp4"
exists "previous kept" "$U/rickroll-upload-2.mp4"
absent "the one before that is removed" "$U/rickroll.mp4"
exists "a newer, unsaved upload is kept" "$U/rickroll-upload-9.mp4"
exists "files that are not our uploads are never touched" "$U/holiday.mp4"
# a rejected replacement changes nothing that is being served
served="$(sed -n 1p "$ROOT/tmp/rickroll/media.path")"
printf 'not a video' > "$U/rickroll-upload-4.mp4"
use rickroll-upload-4.mp4
eq "a bad replacement is refused" 1 "$RC"
eq "... the old video is still the one served" "$served" "$(sed -n 1p "$ROOT/tmp/rickroll/media.path")"
exists "... and still there" "$U/rickroll-upload-3.mp4"

# ---------------------------------------------- isolation: activation fails closed

never_exposed() { absent "$1: no decoy SSID was ever on air without isolation" "$ROOT/run/exposed"; }
on_air_count() { grep -c "	rickroll_ap" "$ROOT/run/netifd-wireless" 2> /dev/null || true; }
lose_firewall() { rm -f "$ROOT/run/fw4"; } # the loaded ruleset no longer has our zone

scenario "first activation: the SSIDs come last, after the firewall is seen to isolate them"
new_sandbox order
enable
run_apply apply
eq "applied" 0 "$RC"
eq "... the zone is tied to the bridge itself" br-rickroll "$(uci -q get firewall.rickroll_zone.device)"
eq "... on air" 3 "$(on_air_count)"
never_exposed "activation"
fw_line="$(line_of 'initd firewall reload')"
wifi_line="$(line_of 'wifi reload')"
if [ -n "$fw_line" ] && [ -n "$wifi_line" ] && [ "$fw_line" -lt "$wifi_line" ]; then pass; else
	fail "the radio is reloaded only after the firewall" "$(calls)"
fi
absent "... nothing blocked" "$ROOT/run/block"
: > "$ROOT/calls.log"
ucfg rickroll.main.rotate_interval=30 > /dev/null
run_apply apply
eq "a later change applies" 0 "$RC"
eq "... with a single radio reload, as isolation already holds" 1 "$(grep -c '^wifi reload' "$ROOT/calls.log")"
never_exposed "later change"

for how in "STUB_FAIL_INITD=firewall" "STUB_FW_NOLOAD=1"; do
	scenario "first activation with a firewall that does not load ($how): no SSIDs"
	new_sandbox "closed-${how%%=*}"
	enable
	export "${how?}"
	run_apply apply
	unset "${how%%=*}"
	eq "exit 1" 1 "$RC"
	eq "... no decoy interface configured" 0 "$(managed_ifaces)"
	eq "... none on air" 0 "$(on_air_count)"
	never_exposed "failed activation"
	absent "... not recorded" "$ROOT/etc/rickroll/applied.sig"
	has "... logged" "$(syslog)" "failed"
	runstatus
	eq "... status: nothing broadcasting" 0 "$(js "len(d['ssids'])")"
	eq "... status: not isolated" False "$(js "d['isolated']")"
	run_apply apply
	eq "the retry succeeds" 0 "$RC"
	eq "... on air" 3 "$(on_air_count)"
	never_exposed "retry"
done

scenario "a firewall configuration that does not load is refused before anything changes"
new_sandbox closed-check
enable
export STUB_FW_CHECK_FAIL=1
run_apply apply
unset STUB_FW_CHECK_FAIL
refuse "fw4 check fails"

scenario "a forwarding out of the decoy zone keeps the SSIDs off air"
new_sandbox closed-forwarding
uci set firewall.leftover=forwarding
uci set firewall.leftover.src=rickroll
uci set firewall.leftover.dest=lan
uci commit firewall
enable
run_apply apply
eq "exit 1" 1 "$RC"
eq "... no decoy interface configured" 0 "$(managed_ifaces)"
never_exposed "forwarding"
has "... says where to look" "$(syslog)" "forwarded from the zone"
uci delete firewall.leftover
uci commit firewall
run_apply apply
eq "without it: applied" 0 "$RC"
eq "... on air" 3 "$(on_air_count)"

scenario "another zone claiming the decoy bridge or network is not isolation"
for opt in network=rickroll device=br-rickroll; do
	new_sandbox "shared-${opt%%=*}"
	enable
	run_apply apply
	uci add_list "firewall.@zone[0].$opt"
	uci commit firewall
	"$ROOT/etc/init.d/firewall" reload
	run_rotate
	eq "$opt: rotate refuses" 1 "$RC"
	exists "$opt: ... blocking the decoy traffic" "$ROOT/run/block"
	run_apply apply
	eq "$opt: apply fails" 1 "$RC"
	eq "$opt: ... SSIDs off air" 0 "$(on_air_count)"
	uci del_list "firewall.@zone[0].$opt"
	uci commit firewall
	run_apply apply
	eq "$opt: undone: applied again" 0 "$RC"
	absent "$opt: ... block lifted" "$ROOT/run/block"
done

scenario "isolation lost while broadcasting: traffic blocked, SSIDs taken down, then restored"
new_sandbox lost
enable
run_apply apply
lose_firewall
: > "$ROOT/calls.log"
run_rotate
eq "rotate refuses" 1 "$RC"
has "... and says why" "$(cat "$ROOT/out.txt")" "not isolating"
exists "... blocking the decoy traffic" "$ROOT/run/block"
hasnt "... without reloading the radio" "$(calls)" "wifi"
runstatus
eq "... status: still broadcasting" 3 "$(js "len(d['ssids'])")"
eq "... status: not isolated" False "$(js "d['isolated']")"
eq "... status: blocked" True "$(js "d['blocked']")"
export STUB_FW_NOLOAD=1
run_apply apply # nothing changed in the settings
unset STUB_FW_NOLOAD
eq "apply with a firewall that stays broken: exit 1" 1 "$RC"
eq "... takes the SSIDs down" 0 "$(on_air_count)"
absent "... not recorded as applied" "$ROOT/etc/rickroll/applied.sig"
never_exposed "broken firewall"
run_apply apply
eq "once it loads again" 0 "$RC"
eq "... on air again" 3 "$(on_air_count)"
absent "... block lifted" "$ROOT/run/block"
never_exposed "recovery"

scenario "isolation lost while someone's edit is pending: blocked without touching uci"
new_sandbox lost-pending
enable
run_apply apply
lose_firewall
uci set wireless.default_radio0.ssid=Draft
before="$(committed_sum)"
run_apply apply
eq "apply refuses" 1 "$RC"
exists "... but blocks the decoy traffic" "$ROOT/run/block"
eq "... nothing committed" "$before" "$(committed_sum)"
has "... and says so" "$(cat "$ROOT/tmp/rickroll/problem")" "blocked"
export STUB_NFT_FAIL=1
unblock="$ROOT/run/block"
rm -f "$unblock"
run_apply apply
unset STUB_NFT_FAIL
has "a block that cannot be loaded is not claimed" "$(cat "$ROOT/tmp/rickroll/problem")" "blocking their traffic failed"

scenario "a change that fails while isolation holds: broadcasting stays protected, not recorded"
new_sandbox change-fails
enable
run_apply apply
ucfg rickroll.main.ssid_count=2 > /dev/null
export STUB_FAIL_INITD=firewall
run_apply apply
unset STUB_FAIL_INITD
eq "exit 1" 1 "$RC"
absent "... not recorded" "$ROOT/etc/rickroll/applied.sig"
absent "... nothing to block: the loaded rules still cover the bridge" "$ROOT/run/block"
never_exposed "failed change"
runstatus
eq "... status: not applied" False "$(js "d['applied']")"
eq "... status: isolated" True "$(js "d['isolated']")"

scenario "boot guard: configured SSIDs without isolation are blocked before netifd starts"
new_sandbox boot
boot_guard() { $SH -c '. "$1"; start' guard "$ROOT/etc/init.d/rickroll-guard" > "$ROOT/out.txt" 2>&1; }
boot_guard
absent "nothing configured: nothing blocked" "$ROOT/run/block"
enable
run_apply apply
boot_guard
absent "isolated: nothing blocked" "$ROOT/run/block"
lose_firewall
rm -f "$ROOT/run/netifd-wireless" # netifd has not started yet
export STUB_UBUS_FAIL=1
boot_guard
exists "firewall without the zone: blocked" "$ROOT/run/block"
unset STUB_UBUS_FAIL
"$STUB_DIR/netsim" netifd
never_exposed "boot"

# ---------------------------------------------- teardown order

for how in STUB_WIFI_FAIL STUB_NETIFD_STUCK STUB_UBUS_FAIL; do
	scenario "disable with the SSIDs not confirmed off air ($how): isolation stays"
	new_sandbox "teardown-$how"
	enable
	run_apply apply
	ucfg rickroll.main.enabled=0 > /dev/null
	: > "$ROOT/calls.log"
	export "${how?}=1"
	run_apply apply
	eq "exit 1" 1 "$RC"
	eq "... the firewall zone stays" rickroll "$(uci -q get firewall.rickroll_zone.name)"
	exists "... and the guest restrictions" "$ROOT/etc/nftables.d/rickroll.nft"
	eq "... and the network" 1 "$(uci -q get network.rickroll.rickroll_managed)"
	hasnt "... firewall not reloaded" "$(calls)" "initd firewall"
	hasnt "... network not reloaded" "$(calls)" "initd network"
	has "... says why" "$(cat "$ROOT/tmp/rickroll/problem")" "off air"
	never_exposed "failed teardown"
	absent "... and nothing needs blocking" "$ROOT/run/block"
	unset "$how"
	run_apply apply
	eq "retry succeeds" 0 "$RC"
	eq "... off air" 0 "$(on_air_count)"
	unset_uci "... zone removed" firewall.rickroll_zone
	absent "... restrictions removed" "$ROOT/etc/nftables.d/rickroll.nft"
	never_exposed "retry"
done

scenario "teardown order: the radio is reloaded before the firewall"
new_sandbox teardown-order
enable
run_apply apply
: > "$ROOT/calls.log"
run_apply remove
eq "removed" 0 "$RC"
fw_line="$(line_of 'initd firewall reload')"
wifi_line="$(line_of 'wifi reload')"
if [ -n "$fw_line" ] && [ -n "$wifi_line" ] && [ "$wifi_line" -lt "$fw_line" ]; then pass; else
	fail "SSIDs go first" "$(calls)"
fi
never_exposed "teardown"
absent "... nothing left blocked" "$ROOT/run/block"

# ---------------------------------------------- requested versus actual state

scenario "status: a refused disable still reports the networks on air"
new_sandbox status-refused
enable
run_apply apply
runstatus
eq "running: enabled" True "$(js "d['enabled']")"
eq "... netifd answered" True "$(js "d['wireless_known']")"
eq "... isolated" True "$(js "d['isolated']")"
uci set wireless.default_radio0.ssid=Draft
ucfg rickroll.main.enabled=0 > /dev/null
run_apply apply
eq "disable refused" 1 "$RC"
runstatus
eq "... requested: disabled" False "$(js "d['enabled']")"
eq "... actual: still three on air" 3 "$(js "len(d['ssids'])")"
eq "... still installed" True "$(js "d['installed']")"
ucfg rickroll.main.radio=radio1 > /dev/null
runstatus
eq "on air is reported whatever radio the settings name now" 3 "$(js "len(d['ssids'])")"
for i in 1 2 3; do uci delete "wireless.rickroll_ap$i"; done
uci commit wireless # the config no longer lists them, netifd has not reloaded
runstatus
eq "... and whether or not the config still lists them" 3 "$(js "len(d['ssids'])")"
export STUB_UBUS_FAIL=1
runstatus
unset STUB_UBUS_FAIL
eq "netifd not answering is reported as unknown, not as nothing on air" False "$(js "d['wireless_known']")"

# ---------------------------------------------- the portal being served

scenario "a failed change does not switch the portal or video"
new_sandbox publish
U="$ROOT/etc/luci-uploads"
mkdir -p "$U"
mkmp4 "$U/rickroll-upload-1.mp4"
mkwebm "$U/rickroll-upload-2.webm"
ucfg "rickroll.main.media_path=$U/rickroll-upload-1.mp4" > /dev/null
ucfg rickroll.main.portal_title=Before > /dev/null
enable
run_apply apply
served() { sed -n 1p "$ROOT/tmp/rickroll/media.path"; }
page() { cat "$ROOT/tmp/rickroll/www/index.html"; }
has "first video served" "$(served)" "rickroll-upload-1.mp4"
ucfg "rickroll.main.media_path=$U/rickroll-upload-2.webm" > /dev/null
ucfg rickroll.main.portal_title=After > /dev/null
ucfg rickroll.main.rotate_interval=30 > /dev/null # so that the crontab changes too
for how in STUB_FAIL_INITD=cron STUB_FAIL_INITD=firewall STUB_FAIL_INITD=uhttpd STUB_FW_CHECK_FAIL=1 "UCI_FAIL=commit dhcp"; do
	export "${how?}"
	run_apply apply
	unset "${how%%=*}"
	eq "$how: exit 1" 1 "$RC"
	has "$how: still the old video" "$(served)" "rickroll-upload-1.mp4"
	has "$how: still the old page" "$(page)" "Before"
done
run_apply apply
eq "once it works" 0 "$RC"
has "... the new video is served" "$(served)" "rickroll-upload-2.webm"
has "... and the new page" "$(page)" "After"
rm -rf "$ROOT/tmp/rickroll/www" "$ROOT/tmp/rickroll/media.path" # reboot: nothing served
ucfg rickroll.main.portal_title=Later > /dev/null
export STUB_FAIL_INITD=cron
ucfg rickroll.main.rotate_interval=60 > /dev/null
run_apply apply
unset STUB_FAIL_INITD
eq "a failing run after a reboot" 1 "$RC"
has "... still provides a page, there being none to keep" "$(page)" "Later"

# ---------------------------------------------- restrictions no other rule can undo

scenario "guest restrictions are chains of our own, loaded before any SSID"
new_sandbox guard
G="$ROOT/$GUARD_REL"
enable
run_apply apply
eq "applied" 0 "$RC"
has "written" "$(cat "$G")" "chain rickroll_guard_input"
has "... only the portal port, and only when redirected" "$(cat "$G")" "ct status dnat tcp dport 2080 accept"
has "... nothing forwarded" "$(cat "$G")" 'iifname "br-rickroll" reject'
eq "... and loaded" 1 "$(grep -cx guard "$ROOT/run/fw4")"
never_exposed "activation"
ucfg rickroll.main.portal_port=2099 > /dev/null
run_apply apply
eq "portal port change applies" 0 "$RC"
has "... and reaches the restrictions" "$(cat "$G")" "ct status dnat tcp dport 2099 accept"
never_exposed "port change"

scenario "a firewall that does not include the restrictions: no SSIDs"
new_sandbox guard-noinclude
enable
export STUB_FW_NOINCLUDE=1
run_apply apply
unset STUB_FW_NOINCLUDE
eq "exit 1" 1 "$RC"
eq "... none on air" 0 "$(on_air_count)"
eq "... none configured" 0 "$(managed_ifaces)"
never_exposed "not included"

scenario "loaded restrictions that are not as written are not isolation"
new_sandbox guard-altered
enable
run_apply apply
sed -i 's/^\(\t*\)iifname != "br-rickroll" return/&\n\1tcp dport 22 accept/' "$ROOT/run/guard.nft"
run_rotate
eq "rotate refuses" 1 "$RC"
exists "... and blocks" "$ROOT/run/block"
run_apply apply
eq "apply loads them again" 0 "$RC"
absent "... block lifted" "$ROOT/run/block"
hasnt "... as written" "$(cat "$ROOT/run/guard.nft")" "dport 22"

scenario "restrictions the firewall does not accept are not left behind"
new_sandbox guard-rejected
enable
export STUB_FW_REJECT_GUARD=1
run_apply apply
unset STUB_FW_REJECT_GUARD
eq "exit 1" 1 "$RC"
absent "... file removed, so the firewall still loads at boot" "$ROOT/$GUARD_REL"
eq "... no SSIDs" 0 "$(managed_ifaces)"
eq "... nothing left staged" "" "$(pending)"
run_apply apply
eq "the retry succeeds" 0 "$RC"

scenario "a file of that name that rickroll did not write is left alone"
new_sandbox guard-foreign
printf 'chain mine {\n}\n' > "$ROOT/$GUARD_REL"
enable
run_apply apply
refuse "foreign nftables file"
run_apply remove
eq "... not removed by teardown" "chain mine {" "$(sed -n 1p "$ROOT/$GUARD_REL")"

# rotate has several ways to stop early; none may come before the isolation check
for why in disabled ssid_count radio foreign-pending no-names; do
	scenario "isolation lost, and rotate would stop early ($why): still enforced"
	new_sandbox "early-$why"
	enable
	run_apply apply
	case "$why" in
	disabled) ucfg rickroll.main.enabled=0 > /dev/null ;;
	ssid_count) ucfg rickroll.main.ssid_count=99 > /dev/null ;;
	radio) ucfg "rickroll.main.radio=no such" > /dev/null ;;
	foreign-pending) uci set wireless.default_radio0.ssid=Draft ;;
	no-names) rm "$ROOT/etc/rickroll/names.txt" ;;
	esac
	lose_firewall
	before="$(committed_sum)"
	: > "$ROOT/calls.log"
	run_rotate
	eq "rotate fails" 1 "$RC"
	exists "... the decoy traffic is blocked" "$ROOT/run/block"
	has "... for that reason" "$(cat "$ROOT/out.txt")" "not isolating"
	hasnt "... no radio reload" "$(calls)" "wifi"
	eq "... nothing committed" "$before" "$(committed_sum)"
done

scenario "shell syntax of every script"
for f in "$REPO"/rickroll/files/usr/libexec/rickroll/* "$REPO/rickroll/files/etc/init.d/rickroll" \
	"$REPO/rickroll/files/etc/init.d/rickroll-guard" \
	"$REPO/rickroll/files/etc/hotplug.d/dhcp/95-rickroll"; do
	if $SH -n "$f" 2> "$WORK/syntax.err"; then pass; else fail "syntax: $f" "$(cat "$WORK/syntax.err")"; fi
done

# ================================================================ summary

echo
echo "passed: $PASS   failed: $FAIL"
[ "${KEEP:-0}" = 1 ] && echo "sandboxes kept in: $WORK" || rm -rf "$WORK"
[ "$FAIL" -eq 0 ]
