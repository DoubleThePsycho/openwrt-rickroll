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
// what the next fs.exec of a given command returns
const execResults = {};
const fsStub = {
	exec: async (c, a) => { calls.push('exec ' + c + ' ' + (a||[]).join(' ')); return execResults[c] || { code: 0, stdout: '', stderr: '' }; },
	remove: async p => rec('remove ' + p),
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
	Map: class { constructor(){ this.secs = []; }
		/* like LuCI: parse everything, run the callback only if all of it was accepted */
		save(cb) { return Promise.all(this.parsers.map(f => f())).then(cb).then(() => { calls.push('uci save'); }); }
		section(C, ...a) { const s = new C(); s.args = a; s.children = []; s.option = (O, n, ...r) => { const o = new O(); o.name = n; s.children.push(o); return o; }; s.render = () => E('div', {}, [ E('h3', {}, 'Wi-Fi name list') ]); this.secs.push(s); return s; }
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
	const data = [ null, 'One\nTwo\n', { enabled: 1, applied: 1, redirect: 1, web_up: 1, isolated: true, wireless_known: true, ssids: ['Alpha','Beta','Gamma'], visits: 3, media_present: 1 } ];
	form.Map.prototype.__proto__ = null;
	const out = await page.render.call({}, data);
	const flat = JSON.stringify(out);
	ok(flat.includes('"tag":"ul"') && (flat.match(/"tag":"li"/g) || []).length === 3, 'networks are rendered as a list (3 items)');
	ok(!flat.includes('Alpha, Beta'), 'no comma separated string');
	const trs = []; (function walk(n){ if (n && n.tag === 'tr') trs.push(n); (n && n.kids || []).forEach(k => k && typeof k === 'object' && walk(k)); })(out);
	ok(trs.length === 5 && /border-top:0/.test(trs[0].attrs.style) && trs[0].kids.every(td => /border-top:0/.test(td.attrs.style)), 'first status row has no top border');
	ok(trs.slice(1).every(t => !t.attrs.style && t.kids.every(td => !td.attrs.style)), 'other rows keep the theme separators');

	console.log('requested versus actual state');
	const statusRows = async st => {
		const rows = [];
		(function walk(n){ if (n && n.tag === 'tr') rows.push(text(n.kids[1])); (n && n.kids || []).forEach(k => k && typeof k === 'object' && walk(k)); })(await page.render.call({}, [ null, '', st ]));
		return { setting: rows[0], state: rows[1], broadcasting: rows[2] };
	};
	const running = { enabled: true, installed: true, applied: true, redirect: true, web_up: true, isolated: true, blocked: false, wireless_known: true, ssids: [ 'Alpha' ] };
	const is = async (change, setting, state, what) => {
		const r = await statusRows(Object.assign({}, running, change));
		ok(r.setting === setting && state.test(r.state), what + ' (' + r.setting + ' / ' + r.state + ')');
		return r;
	};
	await is({}, 'Enabled', /^Running$/, 'all good');
	let r = await is({ enabled: false }, 'Disabled', /^Still broadcasting: disabling has not completed$/, 'refused or failed disable is not reported as stopped');
	ok(r.broadcasting === 'Alpha', 'and the networks on air are still listed');
	await is({ enabled: false, installed: false, applied: false, redirect: false, web_up: false, isolated: false, ssids: [] }, 'Disabled', /^Stopped$/, 'fully removed');
	await is({ enabled: false, ssids: [] }, 'Disabled', /not fully removed/, 'off air but leftovers');
	await is({ ssids: [] }, 'Enabled', /^Not running$/, 'enabled, nothing on air');
	await is({ applied: false }, 'Enabled', /^Broadcasting, but not fully set up$/, 'failed change while broadcasting');
	await is({ isolated: false, blocked: true }, 'Enabled', /traffic .* is blocked$/, 'no isolation, blocked');
	await is({ isolated: false, blocked: false }, 'Enabled', /WITHOUT firewall isolation$/, 'no isolation, not blocked');
	r = await is({ wireless_known: false, ssids: [] }, 'Enabled', /^Unknown/, 'netifd not answering');
	ok(r.broadcasting === 'Unknown', 'and the list does not claim that nothing is on air');
	r = await statusRows({});
	ok(r.setting === 'Unknown' && /^Unknown/.test(r.state), 'no status at all: nothing is claimed');

	// find the option classes via a second render capturing the map
	let map; const OrigMap = form.Map; form.Map = class extends OrigMap { constructor(...a){ super(...a); map = this; } };
	const page2 = new Function('view','form','uci','fs','ui','poll','dom','request','rpc', src)(view, form, uci, fsStub, ui, poll, dom, requestStub, rpc);
	await page2.render(data);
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
	ok(calls.length === 0, 'write() only remembers the text');
	await nv.flush();
	ok(calls[0] === 'write /etc/rickroll/names.txt "X\\nY\\n"', 'flush() writes it, line endings and trailing blanks normalised');
	calls.length = 0; await nv.flush();
	ok(calls.length === 0, 'nothing left to flush');
	ok(nv.validate('main', 'short\nFree WiFi ###\n') === true, 'valid names accepted');
	ok(nv.validate('main', 'a'.repeat(33)) !== true, 'over-long name rejected');
	ok(nv.validate('main', 'a'.repeat(32)) === true, 'exactly 32 bytes accepted');
	ok(nv.validate('main', 'å'.repeat(17)) !== true, 'counts bytes, not characters (17 x 2 bytes)');
	ok(nv.validate('main', 'x\\#' + 'a'.repeat(30)) === true, 'escaped \\# counts as one byte');
	ok(nv.remove() === undefined, 'remove() does not delete anything');

	console.log('Save and Save & Apply');
	map.parsers = [ async () => nv.write('main', 'Kept\n') ];
	calls.length = 0;
	await page2.handleSave();
	ok(calls.join('|') === 'write /etc/rickroll/names.txt "Kept\\n"|uci save', 'form accepted: name file written, then uci saved');
	map.parsers = [ async () => nv.write('main', 'Rejected\n'), async () => { throw new Error('invalid'); } ];
	calls.length = 0; let failed = false;
	try { await page2.handleSave(); } catch (e) { failed = true; }
	ok(failed && calls.length === 0, 'another field invalid: names not written, nothing saved, Apply not reached');
	map.parsers = [];
	calls.length = 0;
	await page2.handleSave();
	ok(calls.join('|') === 'uci save', 'the rejected text is not written by a later save');

	console.log('rotate now');
	nv.fileText = 'Saved\n'; nv.getUIElement().v = 'Saved\n'; calls.length = 0; notes.length = 0;
	await rot.onclick({}, 'main');
	ok(calls.join('|') === 'exec /etc/init.d/rickroll rotate', 'only rotates: nothing is written');
	ok(notes.join() === 'Names rotated.', 'success notice');
	nv.getUIElement().v = 'Edited\n'; calls.length = 0; notes.length = 0;
	await rot.onclick({}, 'main');
	ok(calls.join('|') === 'exec /etc/init.d/rickroll rotate' && /unsaved changes to the list were not used/.test(notes[0]), 'unsaved edits are left alone, and the notice says so');
	execResults['/etc/init.d/rickroll'] = { code: 1, stderr: 'rotate: radio0 is not up; the names were not changed\n' };
	notes.length = 0;
	await rot.onclick({}, 'main');
	ok(notes.length === 1 && /^Rotating failed: rotate: radio0 is not up/.test(notes[0]), 'non-zero exit: reported as failure, with the reason');
	execResults['/etc/init.d/rickroll'] = { code: 2 };
	notes.length = 0;
	await rot.onclick({}, 'main');
	ok(notes[0] === 'Rotating failed: exit code 2', 'failure without output still reported');
	delete execResults['/etc/init.d/rickroll'];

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
	const choose = name => chooser.attrs.change({ target: { files: [ { name, size: 5 } ], value: 'x' } });
	const chosen = () => video.getUIElement().v;
	choose('clip.mp4');
	const first = chosen();
	ok(video.pendingFile && /^\/etc\/luci-uploads\/rickroll-upload-\d+\.mp4$/.test(first), 'choosing a file only stages it, under a new name');
	ok(!calls.some(c => c.startsWith('post')), 'nothing uploaded before Save');
	calls.length = 0; modal.length = 0;
	await video.parse('main');
	ok(calls[0] === 'exec /bin/mkdir -p /etc/luci-uploads' && calls[1] === 'post /cgi-bin/cgi-upload ' + first, 'Save: mkdir, then upload to the new name');
	ok(calls[2] === 'exec /usr/libexec/rickroll/render --check-media ' + first, 'then the router checks the file');
	ok(video.pendingFile === null && video.parsed === 2, 'then the path is stored and the pending file cleared');
	ok(!calls.some(c => c.startsWith('remove')) && modal.join() === 'show,hide', 'nothing removed; progress modal shown and closed');
	await new Promise(r => setTimeout(r, 5));
	choose('clip.WEBM');
	ok(/\.webm$/.test(chosen()) && chosen() !== first, 'WebM keeps its extension, and every upload has its own name');

	// failed upload
	choose('b.mp4');
	uploadResult = { ok: false, status: 500, statusText: 'Server Error', json: async () => ({}) };
	calls.length = 0; modal.length = 0; let err = null;
	try { await video.parse('main'); } catch (e) { err = e; }
	ok(err && /Uploading the video failed: Server Error/.test(err.message), 'failed upload: save aborted with a clear message');
	ok(video.parsed === 2 && calls.includes('remove ' + chosen()) && modal.join() === 'show,hide', 'config not changed, partial file removed, modal closed');
	ok(!calls.some(c => c.startsWith('remove') && c !== 'remove ' + chosen()), 'no other file is removed');
	// size mismatch
	uploadResult = { ok: true, status: 200, json: async () => ({ size: 4 }) }; err = null;
	try { await video.parse('main'); } catch (e) { err = e; }
	ok(err && /stored 4 bytes, expected 5/.test(err.message), 'size mismatch detected');
	// the router refuses the content
	uploadResult = { ok: true, status: 200, json: async () => ({ size: 5 }) }; err = null;
	execResults['/usr/libexec/rickroll/render'] = { code: 3, stderr: 'render: not an MP4 or WebM video\n' };
	calls.length = 0;
	try { await video.parse('main'); } catch (e) { err = e; }
	ok(err && /failed: not an MP4 or WebM video$/.test(err.message), 'refused content: save aborted with the reason');
	ok(video.parsed === 2 && calls.includes('remove ' + chosen()), 'and the refused file is removed');
	delete execResults['/usr/libexec/rickroll/render'];

	// typing another path drops the chosen file
	choose('c.mp4');
	const wrapper = widget.attrs.input;
	wrapper({ target: chooser });
	ok(video.pendingFile !== null, 'events from the file chooser do not drop it');
	video.getUIElement().v = '/mnt/usb/other.mp4';
	wrapper({ target: {} });
	ok(video.pendingFile === null, 'editing the path drops the pending upload');
	choose('d.mp4');
	video.getUIElement().v = '/mnt/usb/other.mp4'; // changed without an input event
	calls.length = 0; modal.length = 0;
	await video.parse('main');
	ok(!calls.some(c => c.startsWith('post')) && video.parsed === 3 && video.pendingFile === null, 'saving a changed path never uploads over it');

	console.log(fails ? ('\n' + fails + ' FAILED') : '\nall passed');
	process.exit(fails ? 1 : 0);
})().catch(e => { console.log('HARNESS ERROR', e); process.exit(2); });
