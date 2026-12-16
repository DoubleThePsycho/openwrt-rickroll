{%
/*
 * Video handler for the decoy portal's uhttpd instance (uhttpd-mod-ucode).
 *
 * It exists because uhttpd's static file handler ignores "Range" requests and
 * does not pass that header to CGI scripts, and iOS Safari will not play a
 * <video> unless the server answers byte-range requests with 206.
 *
 * "render" has already vetted the video and records it in /tmp/rickroll/media.path
 * (line 1: the real path with symbolic links resolved, line 2: the content type).
 * Because the file can change afterwards, it is checked again for every request:
 * it must still be a regular file (not a link) at exactly that path, and still
 * start like the recorded type. Nothing here is built from user input.
 */
import { open, readfile, lstat, realpath } from 'fs';

const CHUNK = 65536;

function type_matches(fp, ctype) {
	let head = fp.read(8);
	if (ctype == 'video/mp4')
		return substr(head, 4, 4) == 'ftyp';
	if (ctype == 'video/webm')
		return hexenc(substr(head, 0, 4)) == '1a45dfa3';
	return false;
}

function reply(code, text, headers, body) {
	let out = `Status: ${code} ${text}\r\n`;
	for (let k, v in headers)
		out += `${k}: ${v}\r\n`;
	uhttpd.send(out + '\r\n');
	if (body != null)
		uhttpd.send(body);
}

global.handle_request = function(env) {
	let method = env.REQUEST_METHOD;

	if (method != 'GET' && method != 'HEAD')
		return reply(405, 'Method Not Allowed', { 'Allow': 'GET, HEAD', 'Content-Length': 0 });

	let rec = split(trim(readfile('/tmp/rickroll/media.path') ?? ''), '\n');
	let path = rec[0], ctype = rec[1];
	let st = length(path) ? lstat(path) : null;
	let fp = (st?.type == 'file' && st.size > 0 && realpath(path) == path) ? open(path, 'r') : null;
	if (fp && !type_matches(fp, ctype)) {
		fp.close();
		fp = null;
	}
	if (!fp)
		return reply(404, 'Not Found', { 'Content-Length': 0, 'Cache-Control': 'no-store' });

	let size = st.size;
	let start = 0, end = size - 1, code = 200, text = 'OK';
	let hdr = {
		'Content-Type': ctype,
		'Accept-Ranges': 'bytes',
		'Cache-Control': 'no-cache',
	};

	let range = env.headers?.range;
	if (range != null) {
		/* Only a single "bytes=a-b" / "bytes=a-" / "bytes=-n" range is honoured;
		 * anything else is served as the whole file, which the RFC allows. */
		let m = match(range, /^bytes=([0-9]*)-([0-9]*)$/);
		if (m && (m[1] != '' || m[2] != '')) {
			let a = m[1] == '' ? null : +m[1];
			let b = m[2] == '' ? null : +m[2];
			if (a == null) {			/* suffix: last b bytes */
				if (b < 1) a = size;		/* "bytes=-0" is unsatisfiable */
				else { a = size - b; if (a < 0) a = 0; b = size - 1; }
			} else if (b == null || b >= size) {
				b = size - 1;
			}
			if (a >= size || a > b) {
				fp.close();
				return reply(416, 'Range Not Satisfiable', {
					'Content-Range': `bytes */${size}`,
					'Content-Length': 0,
				});
			}
			start = a; end = b; code = 206; text = 'Partial Content';
			hdr['Content-Range'] = `bytes ${start}-${end}/${size}`;
		}
	}

	let len = end - start + 1;
	hdr['Content-Length'] = len;
	reply(code, text, hdr);

	if (method == 'GET') {
		fp.seek(start, 0);
		while (len > 0) {
			let chunk = fp.read(len < CHUNK ? len : CHUNK);
			if (!length(chunk))
				break;
			uhttpd.send(chunk);
			len -= length(chunk);
		}
	}
	fp.close();
};
%}
