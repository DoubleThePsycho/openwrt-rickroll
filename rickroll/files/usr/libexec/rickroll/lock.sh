# Sourced by apply and rotate: one of them at a time.
#
# apply (including remove), the cron rotation and "Rotate now" all share the
# staged uci state, the radio and files under /tmp/rickroll, so they must not
# overlap. take_lock waits for the other one to finish (up to RICKROLL_LOCK_WAIT
# seconds, default 180) and returns 1 if it never gets the lock.
#
# The lock is a directory holding the owner's pid. A lock whose owner is gone
# (crash, kill -9) is taken over. It lives in /tmp itself, not in /tmp/rickroll,
# so cleaning up the state directory can never release it by accident. A child
# started by the lock holder (apply runs "rotate stage") inherits
# RICKROLL_LOCKED and does not wait for the lock its parent already holds.

LOCKDIR=/tmp/rickroll.lock

release_lock() {
	[ "$(cat "$LOCKDIR/pid" 2> /dev/null)" = "$RICKROLL_LOCKED" ] || return 0
	rm -rf "$LOCKDIR"
}

take_lock() {
	local left="${RICKROLL_LOCK_WAIT:-180}" owner
	[ -n "$RICKROLL_LOCKED" ] && return 0

	while ! mkdir "$LOCKDIR" 2> /dev/null; do
		owner="$(cat "$LOCKDIR/pid" 2> /dev/null)"
		if [ -n "$owner" ] && ! kill -0 "$owner" 2> /dev/null; then
			logger -t rickroll "removing stale lock left by process $owner"
			rm -rf "$LOCKDIR"
			continue
		fi
		if [ "$left" -le 0 ]; then
			logger -t rickroll "$(basename "$0"): another rickroll operation is still running; giving up"
			return 1
		fi
		sleep 1
		left=$((left - 1))
	done

	echo "$$" > "$LOCKDIR/pid"
	RICKROLL_LOCKED="$$"
	export RICKROLL_LOCKED
	trap release_lock EXIT
	trap 'exit 1' INT TERM HUP
	return 0
}
