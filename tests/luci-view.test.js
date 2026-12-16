// Checks the LuCI settings page logic (luci-app-rickroll) with plain Node.js and
// small stand-ins for LuCI's classes; needs no browser, no router and no npm packages.
//
//   node tests/luci-view.test.js [path/to/settings.js]
const fsmod = require('fs');
const path = require('path');
const target = process.argv[2] || path.join(__dirname, '..', 'luci-app-rickroll', 'htdocs',
	'luci-static', 'resources', 'view', 'rickroll', 'settings.js');
const src = fsmod.readFileSync(target, 'utf8');
let fails = 0;
const ok = (c, m) => { console.log((c ? '  PASS  ' : '  FAIL  ') + m); if (!c) fails++; };

// --- stand-ins ---------------------------------------------------------------
global.Promise = Promise;
const E = (tag, attrs, kids) => {
	if (Array.isArray(tag)) return { tag: 'frag', attrs: {}, kids: tag };
	if (attrs && (typeof attrs === 'string' || Array.isArray(attrs) || attrs.tag)) { kids = attrs; attrs = {}; }
	return { tag, attrs: attrs || {}, kids: kids == null ? [] : (Array.isArray(kids) ? kids : [ kids ]),
		click() { this.attrs.click && this.attrs.click({ preventDefault() {} }); },
		insertBefore(n) { this.kids.unshift(n); }, querySelector(s) { return find(this, s); }, firstChild: null };
};
const find = (n, sel) => { if (n.tag === sel) return n; for (const k of (n.kids||[])) if (k && typeof k === 'object') { const r = find(k, sel); if (r) return r; } return null; };
const text = n => (typeof n === 'string' ? n : (n.kids||[]).map(text).join(''));
global.E = E;
global._ = s => s;
String.prototype.format = function(...a) { let i = 0; return this.replace(/%[ds]/g, () => String(a[i++])); };
global.L = { resolveDefault: (p, d) => p.catch(() => d), env: { cgi_base: '/cgi-bin' } };

const calls = [];
const rec = (n, v) => { calls.push(n); return v; };
let uploadResult = { ok: true, status: 200, json: async () => ({ size: 5, checksum: 'x' }) };
const fsStub = {
	exec: async (c, a) => rec('exec ' + c + ' ' + (a||[]).join(' ')),
	exec_direct: async () => ({}), read: async () => 'A\nB\n',
	write: async (p, t) => rec('write ' + p + ' ' + JSON.stringify(t))
};
const requestStub = { post: async (u, d) => { calls.push('post ' + u + ' ' + d.get('filename')); return uploadResult; } };
global.FormData = class { constructor(){ this.m = {}; } append(k, v) { this.m[k] = v; } get(k) { return this.m[k]; } };
global.TextEncoder = require('util').TextEncoder;

class Value {
	constructor() { this.parsed = 0; }
	static extend(proto) { const P = this; const C = class extends P {}; Object.assign(C.prototype, proto); return C; }
	renderWidget() { return E('input', { id: 'f' }); }
	getUIElement() { return this.ui || (this.ui = { v: this.cur || '', setValue(v) { this.v = v; } }); }
	parse() { this.parsed++; this.lastForce = this.forcewrite; return Promise.resolve('parsed'); }
	formvalue() { return this.getUIElement().v; }
}
class TextValue extends Value {}
const form = { Value, TextValue, Button: class extends Value {}, Flag: Value, ListValue: class extends Value { value(){} }, FileUpload: Value,
	Map: class { constructor(){ this.secs = []; } section(C, ...a) { const s = new C(); s.args = a; s.children = []; s.option = (O, n, ...r) => { const o = new O(); o.name = n; s.children.push(o); return o; }; s.render = () => E('div', {}, [ E('h3', {}, 'Wi-Fi name list') ]); this.secs.push(s); return s; }
		render() { return Promise.resolve(E('div', {})); } },
	NamedSection: class {}
};
const modal = []; 
const ui = { showModal: () => modal.push('show'), hideModal: () => modal.push('hide'), addNotification: (t, n) => { notes.push(text(n)); }, createHandlerFn: (t, f) => f };
const notes = [];
const dom = { content: (n, c) => { n.kids = [ c ]; } };
const rpc = { getSessionID: () => 'sid' };
const view = { extend: o => o };
const uci = { load: async () => {}, sections: () => [ { '.name': 'radio0', band: '2g' } ] };
const poll = { add() {} };

const run = new Function('view','form','uci','fs','ui','poll','dom','request','rpc', src);
const page = run(view, form, uci, fsStub, ui, poll, dom, requestStub, rpc);

(async () => {
	console.log('status list');
	// pull renderStatus through load/render path
	const data = [ null, 'One\nTwo\n', { enabled: 1, applied: 1, redirect: 1, web_up: 1, ssids: ['Alpha','Beta','Gamma'], visits: 3, media_present: 1 } ];
	form.Map.prototype.__proto__ = null;
	const out = await page.render.call({}, data);
	const flat = JSON.stringify(out);
	ok(flat.includes('"tag":"ul"') && (flat.match(/"tag":"li"/g) || []).length === 3, 'networks are rendered as a list (3 items)');
	ok(!flat.includes('Alpha, Beta'), 'no comma separated string');
	const trs = []; (function walk(n){ if (n && n.tag === 'tr') trs.push(n); (n && n.kids || []).forEach(k => k && typeof k === 'object' && walk(k)); })(out);
	ok(trs.length === 4 && /border-top:0/.test(trs[0].attrs.style) && trs[0].kids.every(td => /border-top:0/.test(td.attrs.style)), 'first status row has no top border');
	ok(trs.slice(1).every(t => !t.attrs.style && t.kids.every(td => !td.attrs.style)), 'other rows keep the theme separators');

	// find the option classes via a second render capturing the map
	let map; const OrigMap = form.Map; form.Map = class extends OrigMap { constructor(...a){ super(...a); map = this; } };
	const page2 = new Function('view','form','uci','fs','ui','poll','dom','request','rpc', src)(view, form, uci, fsStub, ui, poll, dom, requestStub, rpc);
	await page2.render.call({}, data);
	const main = map.secs[0], names = map.secs[1];
	const video = main.children.find(o => o.name === 'media_path');
	const nv = names.children[0];
	ok(map.secs.length === 2, 'two sections: settings and name list');
	ok(names.args[2] === 'Wi-Fi name list', 'name list section has its heading');
	ok(!JSON.stringify(out).includes('Save names'), 'no "Save names" button');

	console.log('rotate button');
	const h3 = find(await names.render(), 'h3');
	ok(h3.kids.length === 1 && h3.kids[0] === 'Wi-Fi name list', 'heading is plain: no button injected into it');
	const rot = names.children[1];
	ok(rot instanceof form.Button && rot.inputtitle === 'Rotate now', 'Rotate now is a stock form.Button row after the list');
	console.log('names value');
	ok(nv.cfgvalue() === 'One\nTwo\n', 'cfgvalue is the file text');
	calls.length = 0; await nv.write('main', 'X\r\nY\n\n\n');
	ok(calls[0] === 'write /etc/rickroll/names.txt "X\\nY\\n"', 'write normalises line endings and trailing blanks');
	ok(nv.validate('main', 'short\nFree WiFi ###\n') === true, 'valid names accepted');
	ok(nv.validate('main', 'a'.repeat(33)) !== true, 'over-long name rejected');
	ok(nv.validate('main', 'a'.repeat(32)) === true, 'exactly 32 bytes accepted');
	ok(nv.validate('main', 'å'.repeat(17)) !== true, 'counts bytes, not characters (17 x 2 bytes)');
	ok(nv.validate('main', 'x\\#' + 'a'.repeat(30)) === true, 'escaped \\# counts as one byte');
	ok(nv.remove() === undefined, 'remove() does not delete anything');

	console.log('rotate now writes the list, then rotates');
	nv.getUIElement().v = 'New1\nNew2\n'; calls.length = 0;
	await rot.onclick({}, 'main');
	ok(calls[0].startsWith('write /etc/rickroll/names.txt "New1\\nNew2\\n"') && calls[1] === 'exec /etc/init.d/rickroll rotate', 'save then rotate');
	ok(notes.pop() === 'Names saved and rotated.', 'success notice');
	nv.getUIElement().v = 'a'.repeat(40); calls.length = 0;
	await rot.onclick({}, 'main');
	ok(calls.length === 0, 'invalid list: nothing written, nothing rotated');
	nv.getUIElement().v = '  \n\n'; calls.length = 0; notes.length = 0;
	await rot.onclick({}, 'main');
	ok(calls.length === 0 && notes[0] === 'The name list is empty.', 'empty list: nothing written, nothing rotated');

	console.log('video value');
	ok(video.validate('main', 'relative.mp4') !== true, 'relative path rejected');
	ok(video.validate('main', '/mnt/usb/x.mp4') === true && video.validate('main', '') === true, 'absolute path and empty accepted');
	const widget = video.renderWidget('main', 0, '');
	ok(JSON.stringify(widget).includes('Upload'), 'real Upload button present');
	const uploadBtn = JSON.stringify(widget).includes('"tag":"button"');
	ok(uploadBtn && !JSON.stringify(widget).includes('href'), 'button, not an href="#" link');
	// no pending file: plain parse, no upload
	calls.length = 0; modal.length = 0;
	await video.parse('main');
	ok(video.parsed === 1 && !calls.some(c => c.startsWith('post')) && modal.length === 0, 'no file chosen: normal save, no upload');
	// choose a file
	const chooser = find(widget, 'div').kids[0].kids[2];
	chooser.attrs.change({ target: { files: [ { name: 'clip.mp4', size: 5 } ], value: 'x' } });
	ok(video.pendingFile && video.getUIElement().v === '/etc/luci-uploads/rickroll.mp4', 'choosing a file only stages it and fills the path');
	ok(!calls.some(c => c.startsWith('post')), 'nothing uploaded before Save & Apply');
	calls.length = 0; modal.length = 0;
	await video.parse('main');
	ok(calls[0] === 'exec /bin/mkdir -p /etc/luci-uploads' && calls[1] === 'post /cgi-bin/cgi-upload /etc/luci-uploads/rickroll.mp4', 'Save: mkdir, then upload to the fixed path');
	ok(video.pendingFile === null && video.parsed === 2 && video.lastForce === true, 'then the path is stored (forced) and the pending file cleared');
	ok(modal.join() === 'show,hide', 'progress modal shown and removed');
	// failed upload
	chooser.attrs.change({ target: { files: [ { name: 'b.mp4', size: 5 } ], value: 'x' } });
	uploadResult = { ok: false, status: 500, statusText: 'Server Error', json: async () => ({}) };
	modal.length = 0; let err = null;
	try { await video.parse('main'); } catch (e) { err = e; }
	ok(err && /Uploading the video failed: Server Error/.test(err.message), 'failed upload: save aborted with a clear message');
	ok(video.pendingFile !== null && video.parsed === 2 && modal.join() === 'show,hide', 'file stays staged, config not changed, modal removed');
	// size mismatch
	uploadResult = { ok: true, status: 200, json: async () => ({ size: 4 }) }; err = null;
	try { await video.parse('main'); } catch (e) { err = e; }
	ok(err && /stored 4 bytes, expected 5/.test(err.message), 'size mismatch detected');

	console.log(fails ? ('\n' + fails + ' FAILED') : '\nall passed');
	process.exit(fails ? 1 : 0);
})().catch(e => { console.log('HARNESS ERROR', e); process.exit(2); });
