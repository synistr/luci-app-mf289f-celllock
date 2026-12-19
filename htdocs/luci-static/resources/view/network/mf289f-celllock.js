'use strict';
'require view';
'require rpc';
'require poll';
'require ui';

function method(name, params) {
	return rpc.declare({ object: 'mf289f.celllock', method: name, params: params, reject: true });
}

const status = method('status', []);
const getEvents = method('events', []);
const getDiagnostics = method('diagnostics', []);
const getCells = method('cells', []);
const saveCell = method('savecell', [ 'earfcn', 'pci', 'name' ]);
const removeCell = method('removecell', [ 'earfcn', 'pci' ]);
const maxCells = 20;
const commands = {
	configure: method('configure', [ 'generation', 'interface', 'atPort' ]),
	allow: method('allow', [ 'generation' ]),
	test: method('test', [ 'generation', 'earfcn', 'pci', 'extraBand' ]),
	confirm: method('confirm', [ 'generation' ]),
	restore: method('restore', [ 'generation' ]),
	unlock: method('unlock', [ 'generation' ]),
	refresh: method('refresh', [ 'generation' ]),
	autorefresh: method('autorefresh', [ 'generation', 'enabled' ])
};

const messages = {
	starting: _('Reading the modem…'),
	stopped: _('The cell lock service is stopped. Start it under System → Startup.'),
	unsupported: _('This app requires a ZTE MF289F router.'),
	no_qmi: _('No enabled QMI interface found. Check the protocol under Network → Interfaces. Any interface name works.'),
	no_control: _('The QMI control device is missing. Check the modem device in the interface settings.'),
	wrong_modem: _('Cannot verify the MF289F modem. Check the USB model and QMI driver.'),
	multiple_qmi: _('Several QMI interfaces match. Select one under Modem connection.'),
	shared_modem: _('Another interface may be using the same modem. Check the other QMI profiles under Network → Interfaces.'),
	missing_interface: _('The selected QMI interface is unavailable. Check Modem connection or switch back to automatic detection.'),
	modem_changed: _('The modem no longer matches the saved lock. Recovery will wait for the original USB device.'),
	no_netdev: _('Cannot identify the network device for this QMI port. Check the QMI driver.'),
	no_at: _('No AT port found on the QMI modem. Check the USB serial driver.'),
	missing_port: _('The selected AT port is unavailable on this modem. Check Modem connection.'),
	invalid_selection: _('Invalid modem settings. Save automatic detection under Modem connection.'),
	network_unavailable: _('Waiting for OpenWrt to report the QMI interface status.'),
	network_pending: _('OpenWrt is changing the LTE connection. Modem access will resume automatically.'),
	wrong_link: _('The active data device does not match the QMI modem. Check the interface settings.'),
	selection_failed: _('Could not save the selection. Check the available interfaces and ports.'),
	unidentified: _('Cannot read the modem firmware version.'),
	at_busy: _('The AT port is busy. The service will retry automatically.'),
	at_timeout: _('The modem did not respond in time. Check the AT port under Modem connection.'),
	untested: _('Untested modem firmware. Automatic recovery may fail.'),
	unreadable: _('Cannot read a supported cell list. Check the QMI connection.'),
	legacy: _('The existing mf289f-celllock service controls this modem. This page is read-only while that service is running or enabled.'),
	storage: _('Cannot read or save the recovery record. Check free space and the system log.'),
	conflict: _('Another tool changed the lock. Recovery is paused to protect that change.'),
	restore_failed: _('Recovery is incomplete. Keep the router powered on while the service retries.'),
	invalid: _('Check both numbers.'),
	busy: _('Another request is in progress.'),
	stale: _('The modem state changed. Check the current values before trying again.'),
	unavailable: _('This action is unavailable in the current state.'),
	confirmed: _('Cell lock saved. Automatic release is active.'),
	restored: _('Previous selection restored.'),
	cleared: _('Lock removed. The network can select the primary cell.'),
	expired: _('Confirmation timed out. The previous selection was restored.'),
	failed: _('The test failed. The previous selection was restored.'),
	fallback: _('The service released the lock to restore internet access.'),
	no_internet: _('Internet check failed on LTE.'),
	band_blocked: _('The saved band mask excludes this primary cell.'),
	unsupported_band: _('This EARFCN is outside the supported primary bands.'),
	band_failed: _('Could not verify the temporary band. Check both band masks.'),
	changed: _('Another tool changed the selection. Automatic release is off.'),
	refreshed: _('Carrier refresh completed.'),
	refresh_failed: _('Could not refresh carriers. Check the LTE connection.'),
	auto_refresh_on: _('Automatic carrier refresh enabled.'),
	auto_refresh_off: _('Automatic carrier refresh disabled.'),
	full: _('You can save up to 20 cells. Remove one first.'),
	cells_failed: _('Could not save the cell list. Check free space and the system log.'),
	rpc: _('No reply from the service. Check the connection and LuCI permissions.')
};

const eventLabels = {
	...messages,
	started: _('Service started'),
	stopped: _('Service stopped'),
	resumed: _('Modem checks resumed'),
	testing: _('Cell test started'),
	connected: _('Internet check passed · waiting for confirmation'),
	offline: _('Internet check failed on LTE.'),
	online: _('Internet access restored'),
	no_cell: _('Target cell unavailable for 90 seconds'),
	no_internet: _('Internet unavailable for 180 seconds'),
	band_on: _('B%d enabled temporarily'),
	band_off: _('Previous band mask restored'),
	retry: _('Retrying LTE connection'),
	ca_drop: _('Secondary carrier dropped'),
	ca_restored: _('Carriers restored'),
	ca_refresh: _('Carrier refresh triggered'),
	ca_auto_refresh: _('Automatic carrier refresh triggered'),
	setup_stopped: _('Stopped stalled LTE setup to restore the previous cell'),
	ca_reconnect: _('LTE reconnect triggered to refresh carriers')
};

function pair(cell) {
	return cell ? 'EARFCN %d · PCI %d'.format(cell.earfcn, cell.pci) : _('Automatic');
}

function modemWarning(state) {
	switch (state.simStatus) {
		case 'missing': return _('No SIM detected. Check that the SIM is inserted.');
		case 'pin': return _('SIM PIN required. Check the PIN in the QMI interface settings.');
		case 'puk': return _('SIM locked. Contact your operator for the PUK.');
		case 'busy': return _('The SIM is busy. The service will retry automatically.');
		case 'failure': return _('The modem reports a SIM error. Check the SIM card.');
	}
	switch (state.registration) {
		case 'unregistered': return _('The modem is not registered on the LTE network.');
		case 'searching': return _('The modem is searching for an LTE network.');
		case 'denied': return _('The network refused LTE registration. Check the SIM and operator settings.');
		case 'emergency': return _('Only emergency service is available.');
	}
	if (state.cellStatus === 'timeout') return messages.at_timeout;
	if (state.cellStatus === 'empty') return _('No serving cell reported. Wait for reception before testing a lock.');
	if (['invalid', 'error', 'unknown'].includes(state.cellStatus))
		return _('Cannot read the serving cell. Check the AT port under Modem connection.');
	if (!state.online && ['home', 'roaming'].includes(state.registration))
		return _('Registered on LTE, but the internet check failed.');
	return '';
}

function button(label, type, click) {
	return E('button', { 'class': 'btn cbi-button ' + type, 'type': 'button', 'click': click }, label);
}

function field(name, max) {
	return E('input', {
		'id': 'cell-' + name, 'class': 'cbi-input-text', 'type': 'text', 'inputmode': 'numeric',
		'autocomplete': 'off', 'maxlength': String(max).length, 'placeholder': '0–' + max
	});
}

function valid(input, max) {
	return /^(0|[1-9]\d*)$/.test(input.value) && Number(input.value) <= max;
}

// The service accepts up to 64 bytes without quotes, backslashes or control characters.
function cleanName(value) {
	let name = value.replace(/[\u0000-\u001f\u007f"\\]/g, '').trim();
	while (new TextEncoder().encode(name).length > 64)
		name = Array.from(name).slice(0, -1).join('').trim();
	return name;
}

function sameCell(a, b) {
	return !!a && !!b && a.earfcn === b.earfcn && a.pci === b.pci;
}

return view.extend({
	handleSaveApply: null,
	handleSave: null,
	handleReset: null,

	render: function() {
		const writable = !!L.hasViewPermission();
		const freq = field('earfcn', 65535), pci = field('pci', 503);
		const current = E('strong'), lock = E('strong'), width = E('strong');
		const caDrop = E('span', { 'class': 'cl-drop', 'hidden': '' });
		const bands = E('div', { 'class': 'cl-bands' });
		const note = E('span');
		const allow = button(_('Use anyway'), 'cbi-button-action', () => submit('allow'));
		const message = E('div', { 'class': 'cl-note', 'role': 'status' }, [ note, allow ]);
		const hint = E('p', { 'class': 'cl-hint' });
		const progress = E('strong'), details = E('p');
		const extra = E('select', { 'class': 'cbi-input-select', 'id': 'cell-extra' });
		const optionalBand = E('label', { 'for': 'cell-extra' }, [ _('Temporary band'), extra ]);
		let choicesKey = '';
		const active = E('code'), saved = E('code');
		const history = E('ol', { 'class': 'cl-events' });
		const diagnostics = button(_('Show diagnostics'), 'cbi-button-neutral cl-diagnostics', async () => {
			diagnostics.disabled = true;
			let report;
			try { report = await getDiagnostics(); }
			catch (e) { report = { error: 'rpc' }; }
			finally { diagnostics.disabled = false; }
			if (!report?.diagnostics) {
				ui.addNotification(null, E('p', {}, messages[report?.error] || messages.rpc));
				return;
			}
			const json = JSON.stringify({ stale: report.stale, diagnostics: report.diagnostics }, null, 2);
			const preview = E('pre', { 'class': 'cl-report' });
			preview.textContent = json;
			ui.showModal(_('Anonymized diagnostics'), [
				E('p', {}, _('Review the report before sharing. Nothing is uploaded.')),
				report.stale ? E('p', {}, _('This snapshot is old. Wait for an update and reopen the report.')) : '',
				preview,
				E('div', { 'class': 'right' }, [
					button(_('Close'), 'cbi-button-neutral', () => ui.hideModal()), ' ',
					button(_('Download JSON'), 'cbi-button-action important', () => {
						const href = URL.createObjectURL(new Blob([json + '\n'], { type: 'application/json' }));
						const link = E('a', { href, download: 'mf289f-diagnostics.json' });
						link.click();
						setTimeout(() => URL.revokeObjectURL(href), 1000);
					})
				])
			]);
		});
		const log = E('details', { 'class': 'cl-card cl-log' }, [
			E('summary', {}, _('Event log')),
			E('p', { 'class': 'cl-foot' }, _('Last 24 hours · up to 100 events · cleared on reboot')),
			history, diagnostics
		]);
		let logSerial = 0, formKey = '';
		async function refreshLog() {
			if (!log.open) return;
			const token = ++logSerial;
			let rows;
			try { rows = (await getEvents()).events; } catch (e) { rows = null; }
			if (token !== logSerial || !log.open) return;
			if (!rows || !rows.length) {
				history.replaceChildren(E('li', {}, rows ? _('No events yet.') : messages.rpc));
				return;
			}
			history.replaceChildren(...rows.slice().reverse().map(item => {
				const when = new Date(Date.now() - item.age * 1000);
				return E('li', {}, [
					E('time', { 'datetime': when.toISOString(), 'title': when.toLocaleString() }, when.toLocaleTimeString()),
					E('span', {}, item.code === 'band_on' ? eventLabels.band_on.format(item.band) :
						eventLabels[item.code] || _('Status changed')),
					E('span', { 'class': 'cl-pair' }, item.cell ? pair(item.cell) : '')
				]);
			}));
		}
		log.addEventListener('toggle', refreshLog);
		let cells = [], cellsBusy = false, cellsKey = '', nearbyKey = '';
		const savedList = E('select', { 'class': 'cbi-input-select', 'id': 'cell-saved' });
		const saveToggle = button(_('Save cell'), 'cbi-button-neutral cl-save', () => toggleSaved());
		const savedRow = E('div', { 'class': 'cl-fields cl-saved' }, [
			E('label', { 'for': 'cell-saved' }, [ _('Saved cells'), savedList ]), saveToggle
		]);
		const nearbyTitle = E('summary');
		const nearbyRows = E('tbody');
		const nearby = E('details', { 'class': 'cl-card cl-nearby', 'open': '', 'hidden': '' }, [
			nearbyTitle,
			E('div', { 'class': 'cl-scroll' }, E('table', { 'class': 'cl-table' }, [
				E('thead', {}, E('tr', {}, [
					E('th', {}, _('Band')), E('th', {}, 'EARFCN'), E('th', {}, 'PCI'), E('th', {}, 'RSRP'), E('th', {}, 'RSRQ')
				])),
				nearbyRows
			])),
			E('p', { 'class': 'cl-foot' }, _('RSRP in dBm and RSRQ in dB, as measured by the modem. Cells on other frequencies can be missing.'))
		]);
		const start = button(_('Test lock'), 'cbi-button-action important', () => ask('test'));
		const unlock = button(_('Unlock'), 'cbi-button-reset', () => ask('unlock'));
		const refreshBtn = button(_('Refresh carriers'), 'cbi-button-neutral cl-refresh', () => ask('refresh'));
		const autoRefreshInput = E('input', { 'type': 'checkbox', 'id': 'cell-auto-refresh' });
		const autoRefreshBox = E('label', { 'class': 'cl-check', 'for': 'cell-auto-refresh', 'hidden': '' }, [
			autoRefreshInput,
			E('span', {}, _('Automatically refresh dropped carriers via temporary band (brief interruption, max 4×/day)'))
		]);
		const confirm = button(_('Keep this cell'), 'cbi-button-apply important', () => submit('confirm'));
		const restore = button(_('Restore previous selection'), 'cbi-button-reset', () => submit('restore'));
		let state = {}, pending = false, queued = false, error = '', lastBands = '', serial = 0;

		const network = E('select', { 'class': 'cbi-input-select', 'id': 'cell-interface' });
		const port = E('select', { 'class': 'cbi-input-select', 'id': 'cell-port' });
		const deviceTitle = E('summary');
		const detected = E('p', { 'class': 'cl-foot' });
		const apply = button(_('Save selection'), 'cbi-button-action', () => {
			if (!apply.disabled) submit('configure', state.generation, [ network.value, port.value ]);
		});
		const selection = E('div', { 'class': 'cl-fields cl-selection' }, [
			E('label', { 'for': 'cell-interface' }, [ _('QMI interface'), network ]),
			E('label', { 'for': 'cell-port' }, [ _('AT port'), port ]), apply
		]);
		const connection = E('details', { 'class': 'cl-connection' }, [ deviceTitle, detected, selection ]);
		let deviceKey;

		function fillSelect(input, names, current) {
			input.replaceChildren(E('option', { value: '-' }, _('Automatic')),
				...(names || []).map(name => E('option', { value: name }, name)));
			input.value = current || '-';
			if (!input.value) input.value = '-';
		}

		function updateSelection() {
			const disabled = !writable || pending || queued || state.reason === 'storage' ||
				![ 'ready', 'blocked', 'recovery' ].includes(state.phase);
			network.disabled = disabled;
			port.disabled = disabled || !state.atPorts?.length ||
				(network.value !== '-' && network.value !== state.interface);
			apply.disabled = disabled || (network.value === (state.preferredInterface || '-') &&
				port.value === (state.preferredPort || '-') && state.reason !== 'invalid_selection');
		}

		network.addEventListener('change', () => { port.value = '-'; updateSelection(); });
		port.addEventListener('change', updateSelection);

		function showConnection() {
			const choices = JSON.stringify([state.interfaces, state.atPorts, state.preferredInterface, state.preferredPort]);
			connection.hidden = !state.interfaces?.length && !state.preferredInterface && !state.preferredPort &&
				state.reason !== 'invalid_selection';
			deviceTitle.textContent = [ _('Modem connection'), state.interface, state.l3Device || state.netDevice ]
				.filter(Boolean).join(' · ');
			detected.textContent = [ state.qmi, state.atPort, state.firmware ].filter(Boolean).join(' · ');
			detected.hidden = !detected.textContent;
			selection.hidden = !writable;
			if (deviceKey === choices) return;
			deviceKey = choices;
			fillSelect(network, state.interfaces, state.preferredInterface);
			fillSelect(port, state.atPorts, state.preferredPort);
			if ([ 'multiple_qmi', 'missing_interface', 'missing_port', 'invalid_selection' ].includes(state.reason))
				connection.open = true;
		}

		function bandOf(earfcn) {
			const plan = (state.bandPlan || []).find(b => earfcn >= b.low && earfcn <= b.high);
			return plan ? 'B' + plan.band : '';
		}

		function cellLabel(c) {
			return [ c.name, bandOf(c.earfcn), pair(c) ].filter(Boolean).join(' · ');
		}

		function pick(c) {
			freq.value = c.earfcn;
			pci.value = c.pci;
			updateForm();
			start.focus();
		}

		function showCells() {
			const key = JSON.stringify([ cells, state.bandPlan ]);
			if (cellsKey === key) return;
			cellsKey = key;
			savedList.replaceChildren(
				E('option', { value: '' }, cells.length ? _('Choose a saved cell') : _('No saved cells yet')),
				...cells.map(c => E('option', { value: c.earfcn + '/' + c.pci }, cellLabel(c))));
		}

		async function loadCells(request) {
			cellsBusy = true;
			updateForm();
			let result;
			try { result = await (request || getCells)(); } catch (e) { result = { error: 'rpc' }; }
			cellsBusy = false;
			if (Array.isArray(result?.cells)) cells = result.cells;
			else if (request) error = result?.error || 'rpc';
			showCells();
			if (error) await refresh();
			else updateForm();
		}

		function toggleSaved() {
			const cell = { earfcn: +freq.value, pci: +pci.value };
			if (saveToggle.disabled) return;
			if (cells.some(c => sameCell(c, cell))) {
				loadCells(() => removeCell(cell.earfcn, cell.pci));
				return;
			}
			const name = E('input', {
				'id': 'cell-name', 'class': 'cbi-input-text', 'type': 'text', 'maxlength': '32', 'autocomplete': 'off'
			});
			const save = () => {
				ui.hideModal();
				loadCells(() => saveCell(cell.earfcn, cell.pci, cleanName(name.value)));
			};
			name.addEventListener('keydown', ev => { if (ev.key === 'Enter') save(); });
			ui.showModal(_('Save this cell?'), [
				E('p', {}, [ bandOf(cell.earfcn), pair(cell) ].filter(Boolean).join(' · ')),
				E('label', { 'class': 'cl-name', 'for': 'cell-name' }, [ _('Name (optional)'), name ]),
				E('div', { 'class': 'right' }, [
					button(_('Cancel'), 'cbi-button-neutral', () => ui.hideModal()), ' ',
					button(_('Save'), 'cbi-button-action important', save)
				])
			]);
			name.focus();
		}

		function showNearby(list) {
			const key = JSON.stringify([ list, state.carriers, state.bandPlan ]);
			if (nearbyKey === key) return;
			nearbyKey = key;
			nearbyTitle.textContent = _('Nearby cells') + ' · ' + list.length;
			const carriers = state.carriers || [];
			nearbyRows.replaceChildren(...list.slice().sort((a, b) => b.rsrp - a.rsrp).map(c => {
				const role = carriers.findIndex(item => sameCell(item, c));
				const choose = E('button', {
					'type': 'button', 'class': 'cl-pick', 'click': () => pick(c),
					'aria-label': _('Use EARFCN %d · PCI %d').format(c.earfcn, c.pci)
				}, bandOf(c.earfcn) || '—');
				const row = E('tr', { 'data-earfcn': String(c.earfcn), 'data-pci': String(c.pci) }, [
					E('td', {}, role < 0 ? choose : [ choose, ' ', E('span', { 'class': 'cl-tag' },
						role ? _('Secondary', 'mf289f-celllock') : _('Primary', 'mf289f-celllock')) ]),
					E('td', {}, String(c.earfcn)),
					E('td', {}, String(c.pci)),
					E('td', {}, c.rsrp.toFixed(1)),
					E('td', {}, typeof c.rsrq === 'number' ? c.rsrq.toFixed(1) : '—')
				]);
				row.addEventListener('click', ev => { if (!choose.contains(ev.target)) choose.click(); });
				return row;
			}));
		}

		function updateForm() {
			updateSelection();
			allow.disabled = !writable || pending || queued || allow.hidden;
			const locked = !writable || pending || queued || state.phase !== 'ready' || !!state.reason;
			const same = state.lock && state.lock.earfcn === +freq.value && state.lock.pci === +pci.value;
			const invalid = !valid(freq, 65535) || !valid(pci, 503);
			freq.disabled = pci.disabled = locked;
			const primary = (state.bandPlan || []).find(b => +freq.value >= b.low && +freq.value <= b.high);
			const unsupported = !invalid && (!primary || !primary.primary);
			const blocked = !invalid && primary && primary.saved === false;
			extra.disabled = locked || !state.canExtend || blocked || unsupported;
			const unchanged = same && state.managed && (state.extraBand || 0) === +extra.value;
			start.disabled = !!(locked || !state.online || !state.serving || invalid || unsupported || blocked || unchanged ||
				(+extra.value && extra.disabled));
			unlock.disabled = locked || !state.lock;
			unlock.hidden = !state.lock;
			refreshBtn.disabled = locked || !state.lock || !state.online ||
				!['band', 'reconnect'].includes(state.refreshMode);
			autoRefreshInput.disabled = locked || !state.managed || !state.extraBand;
			for (const [ input, max ] of [ [freq, 65535], [pci, 503] ])
				input.setAttribute('aria-invalid', String(!!input.value && !valid(input, max)));
			hint.textContent = !writable ? _('You have read-only access.') :
				invalid && (freq.getAttribute('aria-invalid') === 'true' || pci.getAttribute('aria-invalid') === 'true')
					? _('Use whole numbers. EARFCN is 0–65535 and PCI is 0–503.') :
				unsupported ? messages.unsupported_band :
				blocked ? messages.band_blocked :
				!state.online && !locked ? _('LTE must pass the internet check before a test.') :
				!optionalBand.hidden && !state.canExtend ? _('The active and saved masks must match first.') :
				unchanged && !invalid ? _('This cell is already locked.') :
				same && !invalid ? _('Use the existing lock without reconnecting LTE.') :
				+extra.value ? _('The extra band is allowed only while locked. Saved bands stay unchanged.') :
				_('Pick a carrier or nearby cell above, or enter EARFCN and PCI.');
			for (const [ i, b ] of Array.from(bands.children).entries()) {
				const carrier = state.carriers[i];
				const selected = !invalid && carrier.earfcn === +freq.value && carrier.pci === +pci.value;
				b.disabled = locked;
				b.setAttribute('aria-pressed', String(selected && !locked));
			}
			for (const row of nearbyRows.children) {
				const selected = !invalid && +row.dataset.earfcn === +freq.value && +row.dataset.pci === +pci.value;
				const choose = row.querySelector('button');
				choose.disabled = locked;
				choose.setAttribute('aria-pressed', String(selected && !locked));
				row.classList.toggle('cl-selected', selected && !locked);
				row.classList.toggle('cl-locked', locked);
			}
			const typed = { earfcn: +freq.value, pci: +pci.value };
			const known = !invalid && cells.find(c => sameCell(c, typed));
			savedList.value = known ? known.earfcn + '/' + known.pci : '';
			savedList.disabled = locked || !cells.length;
			saveToggle.textContent = known ? _('Remove saved cell') : _('Save cell');
			saveToggle.disabled = !writable || cellsBusy || invalid || (!known && cells.length >= maxCells);
			saveToggle.title = !known && cells.length >= maxCells ? messages.full : '';
			savedRow.hidden = !writable;
		}

		savedList.addEventListener('change', () => {
			const cell = cells.find(c => c.earfcn + '/' + c.pci === savedList.value);
			if (cell) pick(cell);
		});

		function showBands(cells) {
			const key = JSON.stringify(cells);
			if (lastBands === key) return;
			lastBands = key;
			bands.replaceChildren();
			for (const [ i, c ] of cells.entries()) {
				const b = E('button', { 'type': 'button', 'class': 'cl-band', 'click': () => {
					freq.value = c.earfcn;
					pci.value = c.pci;
					updateForm();
					start.focus();
				} }, [
					E('span', { 'class': 'cl-role' }, i ? _('Secondary', 'mf289f-celllock') : _('Primary', 'mf289f-celllock')),
					E('span', { 'class': 'cl-band-title' }, [ E('b', {}, 'B' + c.band), ' ' + c.mhz + ' MHz' ]),
					E('span', { 'class': 'cl-pair' }, pair(c))
				]);
				bands.appendChild(b);
			}
			bands.hidden = !cells.length;
		}

		function ask(action) {
			if (action === 'refresh') {
				if (refreshBtn.disabled) return;
				const fast = state.refreshMode === 'band';
				const key = state.generation;
				ui.showModal(_('Refresh LTE carriers?'), [
					E('p', {}, fast
						? _('The router will briefly toggle temporary band B%d without restarting LTE. Data transfers may pause for a few seconds.').format(state.extraBand)
						: _('LTE will disconnect to request all carriers from the tower again. Stay on local Wi-Fi or Ethernet. Reconnecting can take about a minute.')),
					E('div', { 'class': 'right' }, [
						button(_('Cancel'), 'cbi-button-neutral', () => ui.hideModal()), ' ',
						button(_('Refresh carriers'), 'cbi-button-action important', () => {
							ui.hideModal();
							submit('refresh', key);
						})
					])
				]);
				return;
			}
			const test = action === 'test';
			if (test ? start.disabled : unlock.disabled) return;
			const args = test ? [ +freq.value, +pci.value, +extra.value ] : [];
			const same = test && state.lock && state.lock.earfcn === args[0] && state.lock.pci === args[1];
			const key = state.generation;
			ui.showModal(test ? _('Test this cell?') : _('Remove the cell lock?'), [
				E('p', {}, test ? pair({ earfcn: args[0], pci: args[1] }) : pair(state.lock)),
				E('p', {}, same ? _('Use the existing lock without reconnecting LTE.') :
					_('LTE will disconnect. Stay on local Wi-Fi or Ethernet. Reconnecting can take about a minute.')),
				test && args[2] ? E('p', {}, _('B%d will be allowed temporarily with this cell.').format(args[2])) : '',
				E('p', {}, test
					? _('After the internet check passes, you have 30 seconds to keep the cell. Otherwise the router restores the previous selection automatically.')
					: _('The modem will return to automatic cell selection.')),
				E('div', { 'class': 'right' }, [
					button(_('Cancel'), 'cbi-button-neutral', () => ui.hideModal()), ' ',
					button(test ? _('Start test') : _('Unlock'), 'cbi-button-action important', () => {
						ui.hideModal();
						submit(action, key, args);
					})
				])
			]);
		}

		async function submit(action, key = state.generation, args = []) {
			if (!writable || pending || queued || !key) return;
			pending = true;
			serial++;
			confirm.disabled = restore.disabled = true;
			updateForm();
			try {
				const result = await commands[action](key, ...args);
				error = result.error || '';
			} catch (e) {
				error = 'rpc';
			} finally {
				pending = false;
				await refresh();
			}
		}

		autoRefreshInput.addEventListener('change', () => {
			if (autoRefreshInput.disabled) return;
			submit('autorefresh', state.generation, [ !!autoRefreshInput.checked ]);
		});

		const inputs = E('div', { 'class': 'cl-card' }, [
			E('h3', {}, _('Select the primary cell')),
			savedRow,
			E('div', { 'class': 'cl-fields' }, [
				E('label', { 'for': 'cell-earfcn' }, [ 'EARFCN', freq ]),
				E('label', { 'for': 'cell-pci' }, [ 'PCI', pci ]),
				optionalBand, start, unlock
			]),
			hint
		]);
		const trial = E('div', { 'class': 'cl-card cl-trial', 'hidden': '' }, [
			progress, details, E('div', { 'class': 'cl-actions' }, [ confirm, restore ])
		]);
		const cardActions = E('div', { 'class': 'cl-actions cl-card-actions', 'hidden': '' }, [ refreshBtn ]);
		const caNote = E('p', { 'class': 'cl-foot cl-ca-note', 'hidden': '' },
			_('A single-cell lock suppresses neighbor measurements (A3/A4/A5) in the modem. Secondary carriers only attach when the tower configures them on connection setup.'));

		function paint(data) {
			state = data.state || {};
			showConnection();
			const p = state.phase;
			const choices = (state.bandPlan || []).filter(b => b.saved === false).map(b => b.band);
			if (state.extraBand && !choices.includes(state.extraBand)) choices.push(state.extraBand);
			const key = choices.join(',');
			if (choicesKey !== key || !extra.children.length) {
				choicesKey = key;
				extra.replaceChildren(E('option', { value: '0' }, _('None')),
					...choices.map(band => E('option', { value: String(band) }, 'B' + band)));
				optionalBand.hidden = !choices.length;
				extra.value = String(state.extraBand || 0);
			}
			if (state.generation && formKey !== state.generation) {
				formKey = state.generation;
				extra.value = String(state.extraBand || 0);
				if (state.lock && !freq.value && !pci.value) {
					freq.value = state.lock.earfcn;
					pci.value = state.lock.pci;
				}
			}
			active.textContent = state.activeMask ? state.activeMask.replace(/^0+(?=.)/, '') : '—';
			saved.textContent = state.savedMask ? state.savedMask.replace(/^0+(?=.)/, '') : '—';
			masks.hidden = !state.activeMask && !state.savedMask;
			const changing = [ 'applying', 'connecting', 'trial', 'restoring', 'recovery', 'refreshing' ].includes(p);
			const stale = data.age > 25 && (!changing || state.reason === 'untested');
			queued = !!data.queued || stale;
			const cells = state.carriers || [];
			current.textContent = state.serving ? pair(state.serving) : '—';
			lock.textContent = !p || (state.reason && !state.lock && state.reason !== 'untested')
				? '—' : pair(state.lock);
			width.textContent = cells.length
				? (cells.length === 1 ? '1' : cells.length + 'CA') + ' · ' +
					Number(cells.reduce((sum, item) => sum + item.mhz, 0).toFixed(1)) + ' MHz' : '—';
			const dropped = state.droppedBands || [];
			if (dropped.length && state.peakCarriers > 1) {
				caDrop.hidden = false;
				caDrop.textContent = _('Missing %s (previously %dCA)').format(
					dropped.map(b => 'B' + b).join(', '), state.peakCarriers);
			} else {
				caDrop.hidden = true;
			}
			showBands(cells);
			cardActions.hidden = !state.lock || changing || p === 'blocked' || !p || !!state.reason;
			caNote.hidden = !state.lock || !p;
			const warning = !stale && (p === 'ready' || ['untested', 'unreadable'].includes(state.reason))
				? modemWarning(state) : '';
			const code = data.error || error || (state.notice === 'selection_failed' && state.notice) || state.reason ||
				(stale ? 'starting' : '') || (!warning && ((state.bandError && 'band_failed') || (!changing && state.notice)));
			message.hidden = !code && !warning && !(!changing && data.queued);
			note.textContent = code ? messages[code] || messages.rpc : warning || _('Request queued…');
			if (code === 'untested') note.textContent = state.firmware + ' · ' + messages.untested;
			if (warning && (code === 'untested' || code === 'unreadable')) note.textContent += ' ' + warning;
			allow.hidden = !writable || code !== 'untested' || ![ 'blocked', 'recovery' ].includes(p);
			error = '';
			inputs.hidden = changing || p === 'blocked' || !p;
			const neighbors = Array.isArray(state.neighbors) ? state.neighbors : [];
			showNearby(neighbors);
			nearby.hidden = inputs.hidden || !neighbors.length;
			showCells();
			monitor.hidden = !state.managed || changing || p === 'blocked';
			const paused = ['timeout', 'unknown', 'invalid'].includes(state.cellStatus) ||
				(state.simStatus && !['ready', 'unknown'].includes(state.simStatus));
			monitor.textContent = paused ? _('Automatic release is paused until the modem and SIM respond normally.') :
				state.offlineSince ? _('Internet check failed. The service is monitoring the connection.') :
				_('Automatic release during an outage · 90 s without the selected cell or 180 s without internet.');
			autoRefreshBox.hidden = !state.managed || !state.extraBand || changing || p === 'blocked' || !!state.reason;
			autoRefreshInput.checked = !!state.autoRefresh;
			trial.hidden = !changing;
			if (changing) {
				const left = data.remaining || 0;
				progress.textContent = p === 'trial' ? _('Confirm within %d seconds').format(left) :
					p === 'connecting' ? _('Checking the cell and internet access · %d s').format(left) :
					p === 'applying' ? _('Applying cell lock…') :
					p === 'refreshing' ? _('Refreshing LTE carriers…') : _('Restoring cell selection…');
				details.textContent = p === 'trial'
					? _('Check your connection now. Without confirmation the router returns to %s.').format(pair(state.previous))
					: p === 'refreshing' ? pair(state.lock)
					: p === 'connecting' || p === 'applying' ? pair(state.target) : pair(state.previous);
				confirm.hidden = p !== 'trial';
				confirm.disabled = !writable || pending || queued || !left || !state.online ||
					!!state.reason || !state.serving || pair(state.serving) !== pair(state.target) ||
					pair(state.lock) !== pair(state.target) || (state.extraBand && (!state.canExtend || state.activeMask === state.savedMask));
				restore.hidden = ![ 'connecting', 'trial' ].includes(p);
				restore.disabled = !writable || pending || queued;
			}
			updateForm();
		}

		async function refresh() {
			if (pending) return;
			const request = ++serial;
			let data;
			try { data = await status(); } catch (e) { data = { error: 'rpc' }; }
			if (request === serial) {
				paint(data || { error: 'rpc' });
				refreshLog();
			}
		}

		const monitor = E('p', { 'class': 'cl-foot' });
		const masks = E('details', { 'class': 'cl-masks' }, [
			E('summary', {}, _('LTE band masks')),
			E('div', {}, [ _('Active mask'), active ]),
			E('div', {}, [ _('Saved mask'), saved ])
		]);
		extra.addEventListener('change', updateForm);
		freq.addEventListener('input', updateForm);
		pci.addEventListener('input', updateForm);
		paint({ error: 'starting' });
		loadCells();
		poll.add(refresh, 2);
		const metric = (title, value, extraNode) => E('div', {}, extraNode ? [ E('span', {}, title), value, extraNode ] : [ E('span', {}, title), value ]);
		return E('div', { 'class': 'mf-cell' }, [
			E('link', { 'rel': 'stylesheet', 'href': L.resource('view/network/mf289f-celllock.css') }),
			E('h2', {}, _('LTE cell lock')),
			E('div', { 'class': 'cl-card' }, [
				E('div', { 'class': 'cl-metrics' }, [
					metric(_('Serving cell'), current),
					metric(_('Modem lock'), lock),
					metric(_('Active carriers'), width, caDrop)
				]),
				bands, cardActions, masks, connection, caNote
			]),
			message, monitor, autoRefreshBox, nearby, inputs, trial, log
		]);
	}
});
