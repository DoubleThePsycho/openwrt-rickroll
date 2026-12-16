// Runs the portal page's own script with a stand-in DOM: the video must not be
// requested before the visitor presses the button, and no type may be forced on it.
//
//   node tests/portal.test.js
const fs = require('fs');
const path = require('path');
const html = fs.readFileSync(path.join(__dirname, '..', 'rickroll', 'files', 'usr', 'share', 'rickroll', 'portal.html'), 'utf8');
let fails = 0;
const ok = (c, m) => { console.log((c ? '  PASS  ' : '  FAIL  ') + m); if (!c) fails++; };

const videoTag = (html.match(/<video[^>]*>[\s\S]*?<\/video>/) || [ '' ])[0];
ok(videoTag && !/\ssrc=/.test(videoTag) && !/<source/.test(html), 'the markup gives the video no source');
ok(/preload="none"/.test(videoTag), 'and asks for no preloading');
ok(!/video\/(mp4|webm)/.test(html), 'no content type is hard-coded (the server sends it)');

const requests = [];
const element = () => ({ style: {}, listeners: {}, addEventListener(e, f) { this.listeners[e] = f; } });
const els = { continue: element(), landing: element(), rick: element(), text: element() };
Object.defineProperty(els.rick, 'src', { set(v) { requests.push(v); }, get() { return requests.length ? requests[requests.length - 1] : ''; } });
els.rick.play = async () => {};
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
new Function('document', script)({ getElementById: id => els[id] });

(async () => {
	ok(requests.length === 0, 'loading the page requests nothing');
	await els.continue.listeners.click();
	ok(requests.join() === 'video', 'the click requests the video');
	els.rick.listeners.error();
	ok(els.landing.style.display === 'flex' && /temporarily unavailable/.test(els.text.textContent), 'a video that cannot load shows the message');
	console.log(fails ? ('\n' + fails + ' FAILED') : '\nall passed');
	process.exit(fails ? 1 : 0);
})().catch(e => { console.log('HARNESS ERROR', e); process.exit(2); });
