"""Render the actual view with a simulated LuCI RPC transport in Chromium."""
from pathlib import Path
import json
import os
import re
import sys

from playwright.sync_api import sync_playwright

root = Path(__file__).resolve().parents[1]
js = next((root / "htdocs").rglob("*.js")).read_text()
css = next((root / "htdocs").rglob("*.css")).read_text()
po = next((root / "po/de").glob("*.po")).read_text()
translations = dict(re.findall(r'msgid "(.+)"\nmsgstr "(.+)"', po))
assert set(re.findall(r"_\('([^']+)'", js)) == translations.keys()

# Only the LuCI APIs consumed by this view are mocked. All button handlers,
# RPC parameters, status changes, translations and responsive rules are real.
setup = """
window.L = {hasViewPermission: () => true, resource: () => 'data:text/css,'};
window._ = key => lang[key] || key;
String.prototype.format = function(...args) {
    return this.replace(/%[ds]/g, () => args.shift());
};
window.E = (tag, attrs, children) => {
    const node = document.createElement(tag);
    for (const [k,v] of Object.entries(attrs || {}))
        if (typeof v === 'function') node.addEventListener(k,v);
        else node.setAttribute(k,v);
    if (children !== undefined) node.append(...[children].flat());
    return node;
};
window.state = {
    interface:'mobile_WAN', qmi:'/dev/cdc-wdm3', atPort:'/dev/ttyUSB7',
    l3Device:'rmnet4', netDevice:'wwan3', interfaces:['mobile_WAN'],
    atPorts:['/dev/ttyUSB7','/dev/ttyUSB8'], preferredInterface:'', preferredPort:'',
    online:true, phase:'ready', generation:'initial', serving:{earfcn:100, pci:110},
    savedMask:'00000020880800c1', activeMask:'00000020880800c5', canExtend:true,
    bandPlan:[
        {band:1,low:0,high:599,primary:true,saved:true},
        {band:3,low:1200,high:1949,primary:true,saved:false},
        {band:7,low:2750,high:3449,primary:true,saved:true},
        {band:28,low:9210,high:9659,primary:true,saved:true}
    ],
    managed:true, extraBand:3, refreshMode:'band', lock:{earfcn:100, pci:110},
    carriers:[
        {earfcn:100, pci:110, band:1, mhz:20},
        {earfcn:2850, pci:201, band:7, mhz:20},
        {earfcn:9460, pci:210, band:28, mhz:10},
        {earfcn:1801, pci:127, band:3, mhz:20}
    ],
    neighbors:[
        {earfcn:100, pci:110, rsrp:-95, rsrq:-10},
        {earfcn:100, pci:120, rsrp:-101.5, rsrq:-15.5},
        {earfcn:2850, pci:201, rsrp:-99.2, rsrq:-9},
        {earfcn:1801, pci:98, rsrp:-89.3, rsrq:null}
    ]
};
window.cells = [{earfcn:2850, pci:201, name:'Tower north'}];
window.events = [
    {age:130, code:'started'}, {age:75, code:'testing', cell:state.serving},
    {age:32, code:'band_on',band:3, cell:state.serving}, {age:30, code:'connected', cell:state.serving},
    {age:4, code:'confirmed', cell:state.serving}
];
window.rpc = {declare: spec => async (...args) => {
    if (spec.method === 'status') return {state, remaining:29, queued:window.queued, age:window.age};
    if (spec.method === 'events') return {events};
    if (spec.method === 'cells') return {cells};
    if (spec.method === 'savecell' || spec.method === 'removecell') {
        window.sent=[spec.method, ...args];
        cells = cells.filter(c => c.earfcn !== args[0] || c.pci !== args[1]);
        if (spec.method === 'savecell') cells.push({earfcn:args[0], pci:args[1], name:args[2]});
        return {cells};
    }
    if (spec.method === 'diagnostics') return {
        stale:false, diagnostics:{reason:'',cellStatus:'ok',queryMode:'combined'}, state
    };
    window.sent=[spec.method, ...args]; return {queued:true};
}};
window.view = {extend: v => v};
window.poll = {add: (f, n) => window.refresh = f};
window.ui = {
    showModal: (t, children) => document.body.append(E('section', {id:'modal'}, children)),
    hideModal: () => document.querySelector('#modal').remove()
};
"""
style = """
body { color:#40454e; font:14px/1.5 Arial,sans-serif; margin:0; }
* { box-sizing:border-box; }
h2 { font-size:24px; }
.btn,input[type=text] { padding:.35rem .7rem; border:1px solid #c5c8cb; border-radius:.3rem; }
.btn { min-height:2.55rem; }
.important { background:#1262b5; border-color:#1262b5; color:white; }
.btn:disabled { opacity:.5; }
button { height:2.5rem; white-space:nowrap; }
button + button { margin-left:.25em; }
/* Rules for narrow screens from the OpenWrt 2020 and Proton2025 themes. */
@media (max-width: 800px) {
    table { display:flex; flex-direction:column; }
    tr { display:block; border-bottom:1px solid; margin-bottom:.5em; padding-bottom:.5em; }
    td { display:block; text-align:left !important; }
    th { display:none; }
    td[data-title]::before { content:attr(data-title) ": "; display:inline-block; min-width:100px; }
}
"""
# Every cell sits under its own heading, and no carrier tile spills over.
layout = """() => {
    const box = el => el.getBoundingClientRect();
    const heads = [...document.querySelectorAll('.cl-table th')].map(box);
    document.querySelectorAll('.cl-table td').forEach(cell => cell.dataset.title = 'Label');
    const scroll = document.querySelector('.cl-scroll');
    const rows = [...document.querySelectorAll('.cl-table tbody tr')].map(row => [...row.children].map(box));
    return heads.length === 5 && heads.every(h => h.height > 0) && rows.length > 0 &&
        rows.every(cells => cells.every((c, i) => Math.abs(c.left - heads[i].left) < 2 &&
            Math.abs(c.right - heads[i].right) < 2 && Math.abs(c.top - cells[0].top) < 2)) &&
        [...document.querySelectorAll('.cl-band')].every(b =>
            b.scrollHeight <= b.clientHeight + 1 && b.scrollWidth <= b.clientWidth + 1) &&
        scroll.scrollWidth <= scroll.clientWidth &&
        document.documentElement.scrollWidth <= window.innerWidth;
}"""

with sync_playwright() as pw:
    exe = os.environ.get("CHROMIUM_PATH")
    browser = pw.chromium.launch(executable_path=exe) if exe else pw.chromium.launch()
    for locale in ("en", "de"):
        page = browser.new_page(viewport={"width": 1120, "height": 900}, locale=locale)
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.add_style_tag(content=style + css)
        page.evaluate("dictionary => window.lang=dictionary", translations if locale == "de" else {})
        page.evaluate(setup)
        page.evaluate("source => document.body.append(new Function(source)().render())", js)
        page.evaluate("refresh()")
        assert not page.locator(".cl-note button").count()
        assert page.locator(".mf-cell > :last-child").evaluate("el => el.matches('.cl-log')")
        # Nearby cells: strongest first, roles from the carrier list, click to fill the form.
        rows = page.locator(".cl-nearby tbody tr")
        assert rows.count() == 4
        assert rows.first.locator("td").all_inner_texts()[:3] == ["B3", "1801", "98"]
        assert rows.first.locator("td").nth(4).inner_text() == "—"
        roles = page.locator(".cl-nearby .cl-tag").all_inner_texts()
        assert roles == (["Hauptträger", "Zusatzträger"] if locale == "de" else ["Primary", "Secondary"])
        assert page.locator("#cell-earfcn").input_value() == "100"
        rows.first.locator("td").nth(3).click()
        assert [page.locator("#cell-earfcn").input_value(), page.locator("#cell-pci").input_value()] == ["1801", "98"]
        assert rows.first.evaluate("el => el.classList.contains('cl-selected')")
        # Saved cells: save with a name, pick from the list, remove.
        save = page.locator(".cl-save")
        assert save.inner_text() == ("Zelle speichern" if locale == "de" else "Save cell")
        save.click()
        page.locator("#cell-name").fill('  Hill "7"  ')
        page.locator("#modal .important").click()
        assert page.evaluate("sent") == ["savecell", 1801, 98, "Hill 7"]
        page.locator("#cell-saved").select_option("1801/98")
        assert page.locator("#cell-saved option").nth(2).inner_text() == "Hill 7 · B3 · EARFCN 1801 · PCI 98"
        page.locator("#cell-saved").select_option("2850/201")
        assert page.locator("#cell-pci").input_value() == "201"
        assert save.inner_text() == ("Gespeicherte Zelle entfernen" if locale == "de" else "Remove saved cell")
        save.click()
        assert page.evaluate("sent") == ["removecell", 2850, 201]
        assert page.locator("#cell-saved option").count() == 2
        assert page.locator("#cell-saved").input_value() == ""
        page.locator(".cl-band").nth(1).click()
        page.locator("#cell-extra").select_option("3")
        page.locator(".cl-log summary").click()
        page.locator(".cl-events li").first.wait_for()
        assert page.locator(".cl-events li").count() == 5
        if "--screenshots" in sys.argv:
            page.locator(".mf-cell").screenshot(path=root / "assets" / f"panel-{locale}.png")
        for width in (1120, 800, 720, 345):
            page.set_viewport_size({"width": width, "height": 780})
            assert page.evaluate(layout), width
        page.locator(".cl-diagnostics").click()
        preview = page.locator(".cl-report").inner_text()
        assert json.loads(preview) == {"stale": False, "diagnostics": {
            "reason": "", "cellStatus": "ok", "queryMode": "combined"}}
        assert page.evaluate("document.documentElement.scrollWidth <= window.innerWidth")
        with page.expect_download() as save:
            page.locator("#modal .important").click()
        assert save.value.suggested_filename == "mf289f-diagnostics.json"
        assert save.value.path().read_text().strip() == preview
        page.locator("#modal .cbi-button-neutral").click()
        page.evaluate("() => { state.serving=null; state.cellStatus='error'; return refresh(); }")
        assert page.locator(".cl-fields .important").is_disabled()
        assert ("AT-Port" if locale == "de" else "AT port") in page.locator(".cl-note").inner_text()
        assert page.locator(".cl-fields .cbi-button-reset").is_enabled()
        page.evaluate("() => { state.online=false; state.simStatus='puk'; return refresh(); }")
        assert "PUK" in page.locator(".cl-note").inner_text()
        page.evaluate("() => { state.simStatus='ready'; state.registration='denied'; return refresh(); }")
        assert "LTE" in page.locator(".cl-note").inner_text()
        page.evaluate("""() => {
            state.online=true; state.serving=state.lock; state.registration='unknown';
            state.cellStatus='ok'; return refresh();
        }""")
        page.locator(".cl-fields .important").click()
        assert '30' in page.locator("#modal").inner_text()
        page.locator("#modal .important").click()
        assert page.evaluate("sent") == ["test", "initial", 2850, 201, 3]
        page.evaluate("""() => {
            state.phase='trial'; state.generation='pending';
            state.target=state.serving=state.lock=state.carriers[1]; return refresh();
        }""")
        page.locator(".cl-trial .important").click()
        assert page.evaluate("sent") == ["confirm", "pending"]
        page.evaluate("""() => {
            state.phase='ready'; state.generation='done'; state.managed=true;
            return refresh();
        }""")
        page.locator(".cl-band").nth(3).click()
        assert page.locator("#cell-extra").is_disabled()
        assert page.locator(".cl-fields .important").is_disabled()
        # Test dropped-carrier badge, fast refresh modal, and auto-refresh opt-in toggle.
        page.evaluate("""() => {
            state.peakCarriers=4; state.droppedBands=[7];
            state.carriers=state.carriers.filter(c => c.band !== 7);
            state.generation='degraded';
            return refresh();
        }""")
        assert page.locator(".cl-drop").is_visible()
        assert "B7" in page.locator(".cl-drop").inner_text()
        assert page.evaluate("document.documentElement.scrollWidth <= window.innerWidth")
        page.locator(".cl-refresh").click()
        assert "B3" in page.locator("#modal").inner_text()
        page.evaluate("() => { state.refreshMode=''; state.generation='missing'; return refresh(); }")
        assert page.locator(".cl-refresh").is_disabled()
        page.locator("#modal .important").click()
        assert page.evaluate("sent") == ["refresh", "degraded"]
        page.evaluate("() => { state.refreshMode='band'; state.generation='degraded'; return refresh(); }")
        page.locator("#cell-auto-refresh").click()
        assert page.evaluate("sent") == ["autorefresh", "degraded", True]
        page.evaluate("() => { state.autoRefresh=true; return refresh(); }")
        assert page.locator("#cell-auto-refresh").is_checked()
        page.evaluate("""() => {
            state.extraBand=0; state.generation='different-profile'; state.refreshMode='reconnect';
            state.bandPlan[1].saved=true; state.bandPlan[3].saved=false;
            state.droppedBands=[]; state.peakCarriers=3;
            return refresh();
        }""")
        assert page.locator("#cell-extra").input_value() == "0"
        assert page.locator("#cell-extra option").all_text_contents()[1:] == ["B28"]
        page.locator(".cl-refresh").click()
        assert "minute" in page.locator("#modal").inner_text().lower()
        page.locator("#modal .important").click()
        assert page.evaluate("sent") == ["refresh", "different-profile"]
        page.evaluate("() => { state.bandPlan[3].saved=true; return refresh(); }")
        assert not page.locator("#cell-extra").is_visible()
        page.evaluate("() => { state.reason='legacy'; state.phase='blocked'; return refresh(); }")
        assert not page.locator(".cl-fields:not(.cl-selection):not(.cl-saved)").is_visible()
        assert not page.locator(".cl-nearby").is_visible()
        assert page.locator(".cl-band").first.is_disabled()
        # Any modem firmware works without an opt-in or warning.
        page.evaluate("""() => {
            state.reason=''; state.phase='ready'; state.firmware='OTHER_B06'; state.generation='other';
            return refresh();
        }""")
        assert "OTHER_B06" in page.locator(".cl-connection").evaluate("el => el.textContent")
        assert page.locator("#cell-earfcn").is_visible()
        assert not page.locator(".cl-note").is_visible()
        page.evaluate("() => { state.phase='blocked'; return refresh(); }")
        page.evaluate("""() => {
            state.reason='multiple_qmi'; state.generation='choose';
            state.interface=''; state.l3Device=''; state.netDevice=''; state.qmi=''; state.atPort='';
            state.atPorts=[]; state.interfaces=['mobile_WAN','LTE2'];
            state.lock=null; state.firmware=''; return refresh();
        }""")
        assert page.locator('.cl-connection').evaluate('el => el.open')
        assert page.locator('.cl-metrics strong').nth(1).inner_text() == '—'
        assert page.locator('#cell-port').is_disabled()
        page.locator('#cell-interface').select_option('LTE2')
        page.evaluate("refresh()")
        assert page.locator('#cell-interface').input_value() == 'LTE2'
        page.locator('.cl-selection button').click()
        assert page.evaluate('sent') == ['configure','choose','LTE2','-']
        page.evaluate("""() => {
            state.reason=''; state.phase='ready'; state.generation='pin';
            state.interface=state.preferredInterface='LTE2';
            state.l3Device='rmnet4'; state.qmi='/dev/cdc-wdm3'; state.atPort='/dev/ttyUSB7';
            state.atPorts=['/dev/ttyUSB7','/dev/ttyUSB8']; return refresh();
        }""")
        assert 'rmnet4' in page.locator('.cl-connection').inner_text()
        assert '/dev/ttyUSB7' in page.locator('.cl-connection').inner_text()
        assert page.locator('.cl-selection button').is_disabled()
        page.locator('#cell-port').select_option('/dev/ttyUSB8')
        page.locator('.cl-selection button').click()
        assert page.evaluate('sent') == ['configure','pin','LTE2','/dev/ttyUSB8']
        page.locator('#cell-interface').select_option('-')
        page.locator('.cl-selection button').click()
        assert page.evaluate('sent') == ['configure','pin','-','-']
        page.evaluate("() => { state.phase='blocked'; return refresh(); }")
        for reason in ("unsupported", "unidentified", "unreadable", "storage", "no_qmi", "no_control",
                       "wrong_modem", "multiple_qmi", "missing_interface", "modem_changed", "no_netdev",
                       "no_at", "missing_port", "invalid_selection", "network_unavailable", "network_pending",
                       "wrong_link", "shared_modem", "at_busy", "at_timeout"):
            assert page.evaluate("document.documentElement.scrollWidth <= window.innerWidth")
            page.evaluate("reason => { state.reason=reason; return refresh(); }", reason)
            assert not page.locator(".cl-note button").count()
        page.evaluate("""source => {
            state.reason='unreadable'; L.hasViewPermission=() => false;
            document.body.replaceChildren(new Function(source)().render());
            return refresh();
        }""", js)
        assert not page.locator(".cl-selection").is_visible()
        assert not page.locator(".cl-saved").is_visible()
        page.locator(".cl-log summary").click()
        page.locator(".cl-diagnostics").click()
        assert page.locator(".cl-report").is_visible()
        assert not errors, errors
        print("PASS", locale, "view, theme rules at desktop, tablet and phone widths, B3, log, confirmation, nearby and saved cells, any firmware and read-only mode")
        page.close()
    browser.close()
