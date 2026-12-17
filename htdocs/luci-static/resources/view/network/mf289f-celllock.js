'use strict';
'require view';
'require rpc';
'require poll';
'require ui';

function method(name, params) {
	return rpc.declare({ object: 'mf289f.celllock', method: name, params: params, reject: true });
}

const status = method('status', []);
const commands = {
	test: method('test', [ 'generation', 'earfcn', 'pci' ]),
	confirm: method('confirm', [ 'generation' ]),
	restore: method('restore', [ 'generation' ]),
	unlock: method('unlock', [ 'generation' ])
};

const messages = {
	starting: _('Reading the modem…'),
	stopped: _('The cell lock service is stopped. Start it under System → Startup.'),
	unsupported: _('Check the MF289F, Vodafone DE B05 modem and QMI interface “lte” on /dev/cdc-wdm0.'),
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
	fallback: _('The service released the lock after losing the LTE link or the selected cell.'),
	changed: _('Another tool changed the selection. Automatic release is off.'),
	rpc: _('No reply from the service. Check the connection and LuCI permissions.')
};

function pair(cell) {
	return cell ? 'EARFCN %d · PCI %d'.format(cell.earfcn, cell.pci) : _('Automatic');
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

return view.extend({
	handleSaveApply: null,
	handleSave: null,
	handleReset: null,

	render: function() {
		const writable = !!L.hasViewPermission();
		const freq = field('earfcn', 65535), pci = field('pci', 503);
		const current = E('strong'), lock = E('strong'), width = E('strong');
		const bands = E('div', { 'class': 'cl-bands' });
		const message = E('div', { 'class': 'cl-note', 'role': 'status' });
		const hint = E('p', { 'class': 'cl-hint' });
		const progress = E('strong'), details = E('p');
		const start = button(_('Test lock'), 'cbi-button-action important', () => ask('test'));
		const unlock = button(_('Unlock'), 'cbi-button-reset', () => ask('unlock'));
		const confirm = button(_('Keep this cell'), 'cbi-button-apply important', () => submit('confirm'));
		const restore = button(_('Restore previous selection'), 'cbi-button-reset', () => submit('restore'));
		let state = {}, pending = false, queued = false, error = '', lastBands = '', serial = 0;

		function updateForm() {
			const locked = !writable || pending || queued || state.phase !== 'ready' || !!state.reason;
			const same = state.lock && state.lock.earfcn === +freq.value && state.lock.pci === +pci.value;
			const invalid = !valid(freq, 65535) || !valid(pci, 503);
			freq.disabled = pci.disabled = locked;
			start.disabled = locked || !state.online || invalid || same;
			unlock.disabled = locked || !state.lock;
			unlock.hidden = !state.lock;
			for (const [ input, max ] of [ [freq, 65535], [pci, 503] ])
				input.setAttribute('aria-invalid', String(!!input.value && !valid(input, max)));
			hint.textContent = !writable ? _('You have read-only access.') :
				invalid && (freq.getAttribute('aria-invalid') === 'true' || pci.getAttribute('aria-invalid') === 'true')
					? _('Use whole numbers. EARFCN is 0–65535 and PCI is 0–503.') :
				same && !invalid ? _('This cell is already locked.') :
				!state.online && !locked ? _('Connect LTE before starting a test.') :
				_('Select a carrier above or enter a local cell. Band settings stay unchanged.');
			for (const [ i, b ] of Array.from(bands.children).entries()) {
				const carrier = state.carriers[i];
				const selected = !invalid && carrier.earfcn === +freq.value && carrier.pci === +pci.value;
				b.disabled = locked;
				b.setAttribute('aria-pressed', String(selected && !locked));
			}
		}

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
			const test = action === 'test';
			if (test ? start.disabled : unlock.disabled) return;
			const args = test ? [ +freq.value, +pci.value ] : [];
			const key = state.generation;
			ui.showModal(test ? _('Test this cell?') : _('Remove the cell lock?'), [
				E('p', {}, test ? pair({ earfcn: args[0], pci: args[1] }) : pair(state.lock)),
				E('p', {}, _('LTE will disconnect briefly. Stay connected over local Wi-Fi or Ethernet.')),
				E('p', {}, test
					? _('The modem can retain a lock after reboot. If you do not confirm within 120 seconds of reconnecting, the service restores the previous selection.')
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

		const inputs = E('div', { 'class': 'cl-card' }, [
			E('h3', {}, _('Select the primary cell')),
			E('div', { 'class': 'cl-fields' }, [
				E('label', { 'for': 'cell-earfcn' }, [ 'EARFCN', freq ]),
				E('label', { 'for': 'cell-pci' }, [ 'PCI', pci ]),
				start, unlock
			]),
			hint
		]);
		const trial = E('div', { 'class': 'cl-card cl-trial', 'hidden': '' }, [
			progress, details, E('div', { 'class': 'cl-actions' }, [ confirm, restore ])
		]);

		function paint(data) {
			state = data.state || {};
			const p = state.phase;
			const changing = [ 'applying', 'connecting', 'trial', 'restoring', 'recovery' ].includes(p);
			const stale = data.age > 25 && !changing;
			queued = !!data.queued || stale;
			const cells = state.carriers || [];
			current.textContent = state.serving ? pair(state.serving) : '—';
			lock.textContent = !p || [ 'unsupported', 'unreadable', 'storage' ].includes(state.reason)
				? '—' : pair(state.lock);
			width.textContent = cells.length
				? (cells.length === 1 ? '1' : cells.length + 'CA') + ' · ' +
					Number(cells.reduce((sum, item) => sum + item.mhz, 0).toFixed(1)) + ' MHz' : '—';
			showBands(cells);
			const code = data.error || state.reason || error || (stale ? 'starting' : '') || (!changing && state.notice);
			message.hidden = !code && !(!changing && data.queued);
			message.textContent = code ? messages[code] || messages.rpc : _('Request queued…');
			error = '';
			inputs.hidden = changing || p === 'blocked' || !p;
			monitor.hidden = !state.managed || changing || p === 'blocked';
			trial.hidden = !changing;
			if (changing) {
				const left = data.remaining || 0;
				progress.textContent = p === 'trial' ? _('Confirm within %d seconds').format(left) :
					p === 'connecting' ? _('Waiting for LTE · %d s').format(left) :
					p === 'applying' ? _('Applying cell lock…') : _('Restoring cell selection…');
				details.textContent = p === 'trial'
					? _('Check your connection now. Without confirmation the router returns to %s.').format(pair(state.previous))
					: p === 'connecting' || p === 'applying' ? pair(state.target) : pair(state.previous);
				confirm.hidden = p !== 'trial';
				confirm.disabled = !writable || pending || queued || !left || !state.online ||
					!!state.reason || !state.serving || pair(state.serving) !== pair(state.target);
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
			if (request === serial) paint(data || { error: 'rpc' });
		}

		const monitor = E('p', { 'class': 'cl-foot' },
			_('Automatic release is active. The service clears this lock if the LTE link or the selected cell is lost for 180 seconds.'));
		freq.addEventListener('input', updateForm);
		pci.addEventListener('input', updateForm);
		paint({ error: 'starting' });
		poll.add(refresh, 3);
		const metric = (title, value) => E('div', {}, [ E('span', {}, title), value ]);
		return E('div', { 'class': 'mf-cell' }, [
			E('link', { 'rel': 'stylesheet', 'href': L.resource('view/network/mf289f-celllock.css') }),
			E('h2', {}, _('LTE cell lock')),
			E('div', { 'class': 'cl-card' }, [
				E('div', { 'class': 'cl-metrics' }, [
					metric(_('Serving cell'), current),
					metric(_('Modem lock'), lock),
					metric(_('Active carriers'), width)
				]),
				bands
			]),
			message, monitor, inputs, trial,
			E('p', { 'class': 'cl-foot' }, _('ZTE MF289F · Vodafone DE B05 · The network decides which secondary carriers to activate.'))
		]);
	}
});
