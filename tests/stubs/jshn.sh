# Test stub covering the few libubox jshn.sh functions that `status` uses.
# The real library is not available off-device.

_json_esc() {
	printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

_json_sep() {
	case "$_J" in
	'' | *'{' | *'[') ;;
	*) _J="$_J," ;;
	esac
}

json_init() {
	_J=""
}

json_add_string() {
	_json_sep
	if [ -n "$1" ]; then
		_J="$_J\"$(_json_esc "$1")\":\"$(_json_esc "$2")\""
	else
		_J="$_J\"$(_json_esc "$2")\""
	fi
}

json_add_int() {
	_json_sep
	_J="$_J\"$1\":$2"
}

json_add_boolean() {
	_json_sep
	case "$2" in
	0 | false | '') _J="$_J\"$1\":false" ;;
	*) _J="$_J\"$1\":true" ;;
	esac
}

json_add_array() {
	_json_sep
	_J="$_J\"$1\":["
}

json_close_array() {
	_J="$_J]"
}

json_dump() {
	printf '{%s}\n' "$_J"
}
