# Sourced by apply and rotate: the lock they share, and the check for uncommitted
# uci changes that are somebody else's.
#
# apply (including remove), the cron rotation and "Rotate now" all share the
# staged uci state, the radio and files under /tmp/rickroll, so they must not
# overlap. take_lock waits for the other one to finish (up to RICKROLL_LOCK_WAIT
# seconds, default 180) and returns 1 if it never gets the lock.
#
# The lock is an flock on a file descriptor, so the kernel releases it when the
# holder ends, however it ends: there is no stale lock to clean up or take over.
# The file is never deleted (that would let two processes lock two different
# files) and lives outside /tmp/rickroll. A child started by the holder (apply
# runs "rotate stage") inherits RICKROLL_LOCKED and does not wait for the lock
# its parent already holds.

LOCKFILE=/tmp/rickroll.flock

take_lock() {
	local left="${RICKROLL_LOCK_WAIT:-180}"
	[ -n "$RICKROLL_LOCKED" ] && return 0

	command -v flock > /dev/null 2>&1 || {
		logger -t rickroll "$(basename "$0"): flock is not available; doing nothing"
		return 1
	}
	exec 9>> "$LOCKFILE" || return 1
	while ! flock -n 9; do
		if [ "$left" -le 0 ]; then
			logger -t rickroll "$(basename "$0"): another rickroll operation is still running; giving up"
			return 1
		fi
		sleep 1 9>&-
		left=$((left - 1))
	done

	RICKROLL_LOCKED=1
	export RICKROLL_LOCKED
	return 0
}

# foreign_changes PACKAGE -> prints the uncommitted changes in that uci package
# that are not ours. "uci commit" writes, and a netifd / firewall reload reads,
# everything that is pending, so rickroll must not do either while somebody
# else's half-finished edit is in there. Changes to our own rickroll* sections
# (left behind by an interrupted run) are ours, and so are the dnsmasq address
# entries listed in $RICKROLL_ADDRS, which apply is adding or removing right now.
foreign_changes() {
	uci -q changes "$1" | awk -v p="$1" -v mine="$RICKROLL_ADDRS" '{
		line = $0
		sub(/^[-+^@]/, "", line)
		if (line ~ ("^" p "\\.(rickroll|rickroll_dev|rickroll_zone|rickroll_dhcp|rickroll_dns|rickroll_portal|rickroll_http|rickroll_ap[0-9]+)([.=+-]|$)"))
			next
		if (p == "dhcp" && line ~ /^dhcp\.[^.]+\.interface[+-]=.rickroll.$/)
			next
		if (p == "dhcp" && line ~ /^dhcp\.[^.]+\.address[+-]=/) {
			value = line
			sub(/^[^=]*=./, "", value)
			sub(/.$/, "", value)
			if (index(" " mine " ", " " value " "))
				next
		}
		print
	}'
}
