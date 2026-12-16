'use strict';
'require view';
'require form';
'require uci';
'require fs';
'require ui';
'require poll';
'require dom';
'require request';
'require rpc';

var NAMES_FILE = '/etc/rickroll/names.txt';
var STATUS_CMD = '/usr/libexec/rickroll/status';
var UPLOAD_DIR = '/etc/luci-uploads';
var UPLOAD_PREFIX = UPLOAD_DIR + '/rickroll-upload-';
var RENDER_CMD = '/usr/libexec/rickroll/render';
var MAX_NAME_BYTES = 32;

function loadStatus() {
	return L.resolveDefault(fs.exec_direct(STATUS_CMD, [], 'json'), {});
}

/*
 * What is actually the case, as opposed to what was asked for: a refused or
 * failed change leaves whatever was broadcasting on air.
 */
function describeState(st) {
	var onAir = !!(st.ssids && st.ssids.length);

	/* no status at all, or netifd did not answer */
	if (!st.wireless_known)
		return _('Unknown (the wireless status could not be read)');

	if (onAir && !st.isolated)
		return st.blocked
			? _('Broadcasting without firewall isolation: traffic from these networks is blocked')
			: _('Broadcasting WITHOUT firewall isolation');

	if (!st.enabled) {
		if (onAir)
			return _('Still broadcasting: disabling has not completed');
		return st.installed ? _('Not broadcasting, but not fully removed yet') : _('Stopped');
	}

	if (!onAir)
		return _('Not running');

	return (st.applied && st.redirect && st.web_up) ? _('Running') : _('Broadcasting, but not fully set up');
}

function renderStatus(st) {
	var ssids = (st.ssids && st.ssids.length)
		? E('ul', { 'style': 'margin:0; padding-left:1.2em' },
			st.ssids.map(function(name) { return E('li', {}, name); }))
		: (st.wireless_known ? '-' : _('Unknown'));

	var rows = [
		[ _('Setting'), st.enabled == null ? _('Unknown') : (st.enabled ? _('Enabled') : _('Disabled')) ],
		[ _('State'), describeState(st) ],
		[ _('Broadcasting'), ssids ],
		[ _('Devices seen since boot'), String(st.visits || 0) ],
		[ _('Video file'), st.media_present ? _('Found') : _('Missing') ]
	];

	/* a refused or failed Save & Apply is otherwise only visible in the system log */
	if (st.problem)
		rows.push([ _('Last problem'), st.problem ]);

	/* themes draw a separator above every row; the first one would sit right under the heading */
	return E('table', { 'class': 'table' }, rows.map(function(r, i) {
		var noTop = i === 0 ? 'border-top:0' : '';

		return E('tr', { 'class': 'tr', 'style': noTop }, [
			E('td', { 'class': 'td left', 'width': '33%', 'style': noTop }, E('strong', r[0])),
			E('td', { 'class': 'td left', 'style': noTop }, r[1])
		]);
	}));
}

function formatSize(bytes) {
	return bytes >= 1048576
		? (bytes / 1048576).toFixed(1) + ' MB'
		: Math.max(1, Math.round(bytes / 1024)) + ' kB';
}

/* Upload one file to PATH with the same cgi-io endpoint LuCI's own upload button uses. */
function uploadTo(path, file) {
	var data = new FormData();

	data.append('sessionid', rpc.getSessionID());
	data.append('filename', path);
	data.append('filedata', file);

	return fs.exec('/bin/mkdir', [ '-p', UPLOAD_DIR ]).then(function() {
		return request.post(L.env.cgi_base + '/cgi-upload', data, { timeout: 0 });
	}).then(function(res) {
		if (!res.ok)
			throw new Error(res.statusText || ('HTTP ' + res.status));
		return res.json();
	}).then(function(res) {
		if (res && res.size != null && res.size !== file.size)
			throw new Error(_('The router stored %d bytes, expected %d.').format(res.size, file.size));
	});
}

/*
 * The video setting: a path field and an Upload button. Choosing a file does not
 * upload it yet; Save and Save & Apply do. Every upload gets a new name, so the
 * video in use is never overwritten: it keeps playing until the new one has been
 * checked, saved and applied.
 */
var VideoValue = form.Value.extend({
	pendingFile: null,
	pendingPath: null,

	renderWidget: function(section_id, option_index, cfgvalue) {
		var self = this;
		var base = form.Value.prototype.renderWidget.apply(this, arguments);
		var note = E('div', { 'class': 'cbi-value-description', 'style': 'margin-top:.4em' });
		var chooser = E('input', {
			'type': 'file',
			'accept': 'video/mp4,video/webm,.mp4,.webm',
			'style': 'display:none',
			'change': function(ev) {
				var file = ev.target.files && ev.target.files[0];

				if (!file)
					return;

				self.pendingFile = file;
				self.pendingPath = UPLOAD_PREFIX + Date.now() + (/\.webm$/i.test(file.name) ? '.webm' : '.mp4');
				self.getUIElement(section_id).setValue(self.pendingPath);
				dom.content(note, _('Selected: %s (%s). It is uploaded and checked when you save; the current video stays until then.')
					.format(file.name, formatSize(file.size)));
				ev.target.value = '';
			}
		});
		var button = E('button', {
			'class': 'btn cbi-button cbi-button-action',
			'type': 'button',
			'style': 'margin-left:.5em',
			'click': function(ev) {
				ev.preventDefault();
				chooser.click();
			}
		}, _('Upload…'));

		var wrap = function(field) {
			return E('div', {
				/* typing another path drops the chosen file */
				'input': function(ev) {
					if (ev.target === chooser)
						return;

					self.pendingFile = null;
					dom.content(note, '');
				}
			}, [
				E('div', { 'style': 'display:flex; align-items:center; flex-wrap:wrap' }, [ field, button, chooser ]),
				note
			]);
		};

		// the stock text field may come back as a node or as a promise of one
		return (base instanceof Promise) ? base.then(wrap) : wrap(base);
	},

	parse: function(section_id) {
		var self = this, file = this.pendingFile, path = this.pendingPath;

		/* the field no longer points at the chosen file: the user changed it */
		if (file && this.formvalue(section_id) !== path)
			file = this.pendingFile = null;

		if (!file)
			return form.Value.prototype.parse.apply(this, arguments);

		ui.showModal(null, E('p', { 'class': 'spinning' }, _('Uploading the video…')));

		/* the router checks what the file really is before the path is stored */
		return uploadTo(path, file).then(function() {
			return fs.exec(RENDER_CMD, [ '--check-media', path ]);
		}).then(function(res) {
			if (res.code !== 0)
				throw new Error(String(res.stderr || '').replace(/^render: /, '').trim() || _('the file was refused'));
		}).catch(function(e) {
			return L.resolveDefault(fs.remove(path), null).then(function() {
				ui.hideModal();
				throw new Error(_('Uploading the video failed: %s').format(e.message));
			});
		}).then(function() {
			ui.hideModal();
			self.pendingFile = null;
			return form.Value.prototype.parse.call(self, section_id);
		});
	},

	validate: function(section_id, value) {
		if (value && value.charAt(0) !== '/')
			return _('Enter the full path of a file on the router, starting with /');
		return true;
	}
});

/*
 * The name list lives in a file, not in uci. write() only remembers the new text;
 * the view writes it once the whole form has been accepted.
 */
var NamesValue = form.TextValue.extend({
	pendingText: null,

	cfgvalue: function() {
		return this.fileText;
	},

	write: function(section_id, value) {
		this.pendingText = String(value).replace(/\r\n?/g, '\n').replace(/\n+$/, '') + '\n';
	},

	flush: function() {
		var self = this, text = this.pendingText;

		if (text == null)
			return Promise.resolve();

		return fs.write(NAMES_FILE, text).then(function() {
			self.fileText = text;
			self.pendingText = null;
		});
	},

	remove: function() {},

	validate: function(section_id, value) {
		var enc = new TextEncoder(), bad = [];

		String(value).split(/\r?\n/).forEach(function(line, i) {
			/* "\#" is a literal # (one byte); a plain # becomes one digit (one byte) */
			if (enc.encode(line.replace(/\\#/g, '#')).length > MAX_NAME_BYTES)
				bad.push(i + 1);
		});

		return bad.length
			? _('Longer than %d bytes on line %s. Such names are skipped.').format(MAX_NAME_BYTES, bad.join(', '))
			: true;
	}
});

return view.extend({
	/*
	 * Save (and Save & Apply, which calls this first): the name file is written
	 * only after every field has validated and any upload has been accepted.
	 * The file is not part of uci, so it takes effect on Save and is not undone
	 * by LuCI's revert or rollback.
	 */
	handleSave: function(ev) {
		var names = this.names;

		names.pendingText = null;
		return this.map.save(function() {
			return names.flush();
		});
	},

	load: function() {
		return Promise.all([
			uci.load('wireless'),
			L.resolveDefault(fs.read(NAMES_FILE), ''),
			loadStatus()
		]);
	},

	render: function(data) {
		var names = data[1], status = data[2];
		var self = this, m, s, o;

		m = new form.Map('rickroll', _('Rickroll'),
			_('Broadcasts a few open decoy Wi-Fi networks with rotating names. ' +
			  'Anyone who joins gets a page that plays your video. ' +
			  'The decoy networks are isolated from your LAN and have no internet access.'));

		s = m.section(form.NamedSection, 'main', 'rickroll');
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', _('Enable'),
			_('When disabled, everything this package added to the router configuration is removed.'));
		o.rmempty = false;

		o = s.option(form.ListValue, 'ssid_count', _('Number of networks'),
			_('Each network uses some of the radio\'s airtime.'));
		for (var n = 1; n <= 8; n++) o.value(String(n));
		o.default = '3';

		o = s.option(form.ListValue, 'rotate_interval', _('Rotate names every'),
			_('Rotating briefly restarts the radio, so every network on it drops for a moment.'));
		o.value('0', _('Never'));
		[ 5, 10, 15, 30, 60, 120, 240, 1440 ].forEach(function(mins) {
			o.value(String(mins), mins >= 60 ? _('%d h').format(mins / 60) : _('%d min').format(mins));
		});
		o.default = '15';

		o = s.option(VideoValue, 'media_path', _('Video file'),
			_('Upload a video, or enter the path of one already on the router. It must really be ' +
			  'MP4 or WebM (the contents are checked, not the name), and files in system folders ' +
			  'such as /etc are refused. Uploads are stored in ' + UPLOAD_DIR + '; the previous one is ' +
			  'kept until the next replacement. No video is bundled; use one you have the right to use.'));
		o.rmempty = true;
		o.placeholder = UPLOAD_DIR + '/video.mp4';

		o = s.option(form.ListValue, 'radio', _('Radio'),
			_('Which radio carries the decoy networks. 2.4 GHz is usually enough.'));
		uci.sections('wireless', 'wifi-device').forEach(function(r) {
			o.value(r['.name'], r['.name'] + (r.band ? ' (' + r.band + ')' : ''));
		});
		o.default = 'radio0';

		/* second section on the same uci section: the name list, with its own heading */
		var ns = m.section(form.NamedSection, 'main', 'rickroll', _('Wi-Fi name list'),
			_('One name per line, 32 bytes at most. Each # becomes a random digit ' +
			  '(for example "Free WiFi ###" gives "Free WiFi 417"); write \\# for a literal #. ' +
			  'Avoid names that impersonate real organisations or authorities. ' +
			  'The list is stored as soon as it is saved, even without Apply.'));
		ns.addremove = false;

		var namesOpt = o = ns.option(NamesValue, '_names');
		o.fileText = names;
		o.rows = 14;
		o.monospace = true;
		o.wrap = 'off';
		o.rmempty = false;
		o.modalonly = false;

		/* A stock button row under the list (no theme-specific placement). Saves nothing. */
		o = ns.option(form.Button, '_rotate', null,
			_('Changes the network names right away, using the settings and name list as last saved.'));
		o.inputtitle = _('Rotate now');
		o.inputstyle = 'action';
		o.onclick = function(ev, section_id) {
			var typed = String(namesOpt.formvalue(section_id) || '').replace(/\r\n?/g, '\n').replace(/\n+$/, '');
			var unsaved = typed !== String(namesOpt.fileText || '').replace(/\n+$/, '');

			return fs.exec('/etc/init.d/rickroll', [ 'rotate' ]).then(function(res) {
				if (res.code !== 0)
					throw new Error(String(res.stderr || res.stdout || '').trim() || _('exit code %d').format(res.code));

				ui.addNotification(null, E('p', unsaved
					? _('Names rotated. Your unsaved changes to the list were not used.')
					: _('Names rotated.')), 'info');
			}).catch(function(e) {
				ui.addNotification(null, E('p', _('Rotating failed: %s').format(e.message)));
			});
		};

		self.map = m;
		self.names = namesOpt;

		var statusBox = E('div', { 'id': 'rickroll-status' }, renderStatus(status));
		poll.add(function() {
			return loadStatus().then(function(st) {
				dom.content(statusBox, renderStatus(st));
			});
		}, 5);

		return m.render().then(function(formNode) {
			return E([
				E('div', { 'class': 'cbi-section' }, [ E('h3', _('Status')), statusBox ]),
				formNode
			]);
		});
	}
});
