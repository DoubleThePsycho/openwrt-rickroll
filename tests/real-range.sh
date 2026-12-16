#!/bin/sh
# Byte-range test for the video handler against a REAL uhttpd + ucode.
# Needs: uhttpd, uhttpd-mod-ucode, ucode, ucode-mod-fs, curl, md5sum.
# Run it inside an OpenWrt rootfs (see README, "Tests"), not on a normal PC.
#
#   sh real-range.sh /path/to/media.uc
HANDLER="${1:-/usr/share/rickroll/media.uc}"
PORT=2999
D="$(mktemp -d)"
trap 'kill $PID 2>/dev/null; rm -rf "$D" /tmp/rickroll/media.path' EXIT
n=0; bad=0
ok() { n=$((n+1)); }
check() { # name expected actual
	n=$((n+1))
	[ "$2" = "$3" ] || { bad=$((bad+1)); echo "FAIL: $1: expected '$2' got '$3'"; }
}

mkdir -p /tmp/rickroll "$D/www"
VID="$D/it's a \"test\" & more | video.mp4"
# An MP4-looking header (the handler checks the first bytes) plus random data, 3000000 bytes in all.
{ printf '\000\000\000\030ftypisom'; head -c 2999988 /dev/urandom; } > "$VID"
SUM="$(md5sum < "$VID" | cut -d' ' -f1)"
# What "render" records: the real path and the content type.
D="$(readlink -f "$D")"
VID="$(readlink -f "$VID")"
printf '%s\nvideo/mp4\n' "$VID" > /tmp/rickroll/media.path

uhttpd -f -p 127.0.0.1:$PORT -h "$D/www" -o /video -O "$HANDLER" > "$D/log" 2>&1 &
PID=$!
sleep 1
U=http://127.0.0.1:$PORT/video

st() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
hd() { curl -s -D - -o /dev/null "$@" | tr -d '\r' | grep -i "^$1:" | cut -d' ' -f2-; }
body_sum() { curl -s "$@" | md5sum | cut -d' ' -f1; }

check "full: status" 200 "$(st $U)"
check "full: md5" "$SUM" "$(body_sum $U)"
check "full: accept-ranges" bytes "$(hd Accept-Ranges $U)"
check "full: length" 3000000 "$(hd Content-Length $U)"
check "full: type" video/mp4 "$(hd Content-Type $U)"

check "0-1: status" 206 "$(st -r 0-1 $U)"
check "0-1: content-range" "bytes 0-1/3000000" "$(hd Content-Range -r 0-1 $U)"
check "0-1: length" 2 "$(hd Content-Length -r 0-1 $U)"
check "0-1: body" "$(head -c 2 "$VID" | md5sum | cut -d' ' -f1)" "$(body_sum -r 0-1 $U)"
check "mid: body" "$(tail -c +1001 "$VID" | head -c 500 | md5sum | cut -d' ' -f1)" "$(body_sum -r 1000-1499 $U)"
check "open-ended: status" 206 "$(st -r 2999990- $U)"
check "open-ended: range" "bytes 2999990-2999999/3000000" "$(hd Content-Range -r 2999990- $U)"
check "open-ended: body" "$(tail -c 10 "$VID" | md5sum | cut -d' ' -f1)" "$(body_sum -r 2999990- $U)"
check "suffix: range" "bytes 2999900-2999999/3000000" "$(hd Content-Range -r -100 $U)"
check "suffix: body" "$(tail -c 100 "$VID" | md5sum | cut -d' ' -f1)" "$(body_sum -r -100 $U)"
check "suffix bigger than file: status" 206 "$(st -r -9999999 $U)"
check "suffix bigger than file: md5" "$SUM" "$(body_sum -r -9999999 $U)"
check "end past EOF is clamped" "bytes 2999990-2999999/3000000" "$(hd Content-Range -r 2999990-9999999 $U)"
check "start past EOF: 416" 416 "$(st -r 3000000- $U)"
check "start past EOF: content-range" "bytes */3000000" "$(hd Content-Range -r 3000000- $U)"
check "reversed: 416" 416 "$(st -r 10-5 $U)"
check "bytes=-0: 416" 416 "$(st -H 'Range: bytes=-0' $U)"
check "multi-range falls back to 200" 200 "$(st -H 'Range: bytes=0-1,5-6' $U)"
check "garbage range falls back to 200" 200 "$(st -H 'Range: lines=1-2' $U)"
check "HEAD: status" 200 "$(st -I $U)"
check "HEAD: length" 3000000 "$(curl -sI $U | tr -d '\r' | grep -i '^Content-Length:' | cut -d' ' -f2)"
check "HEAD: no body" 0 "$(curl -s -X HEAD -m 3 $U 2>/dev/null | wc -c)"
check "POST: 405" 405 "$(st -d x $U)"

# several viewers at once
PIDS=""
for i in 1 2 3 4 5 6; do body_sum $U > "$D/p$i" & PIDS="$PIDS $!"; done
wait $PIDS
for i in 1 2 3 4 5 6; do check "parallel $i" "$SUM" "$(cat "$D/p$i" 2>/dev/null)"; done

# video file gone -> 404, not a crash
mv "$VID" "$VID.gone"
check "missing file: 404" 404 "$(st $U)"
mv "$VID.gone" "$VID"
check "back again" 200 "$(st $U)"

# The file can change after "render" vetted it: the handler must notice.
mv "$VID" "$VID.keep"
ln -s "$VID.keep" "$VID"
check "path replaced by a symlink: 404" 404 "$(st $U)"
rm -f "$VID"
printf 'root:x:0:0:secret\n' > "$VID"
check "path replaced by a non-video: 404" 404 "$(st $U)"
rm -f "$VID"
mkdir "$VID"
check "path replaced by a directory: 404" 404 "$(st $U)"
rmdir "$VID"
mv "$VID.keep" "$VID"
check "original restored: 200" 200 "$(st $U)"
printf '%s\nvideo/webm\n' "$VID" > /tmp/rickroll/media.path
check "recorded type does not match the content: 404" 404 "$(st $U)"
{ printf '\032\105\337\243'; head -c 1000 /dev/urandom; } > "$D/clip.webm"
printf '%s\nvideo/webm\n' "$D/clip.webm" > /tmp/rickroll/media.path
check "webm: 200" 200 "$(st $U)"
check "webm: content type" video/webm "$(hd Content-Type $U)"
printf '/etc/passwd\nvideo/mp4\n' > /tmp/rickroll/media.path
check "a path to a non-video: 404" 404 "$(st $U)"
rm -f /tmp/rickroll/media.path
check "no path file: 404" 404 "$(st $U)"

echo "real-range: $((n-bad)) passed, $bad failed"
[ "$bad" -eq 0 ]
