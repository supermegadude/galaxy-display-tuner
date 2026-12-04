/* Galaxy Display Tuner WebUI.
 * Runs inside the KernelSU / APatch module WebView (also MMRL / WebUI X).
 * No network access, no external dependencies.
 */
'use strict';

const MODULE_ID = 'galaxy_display_tuner';
const PROFILE_ORDER = ['efficiency', 'balanced', 'fast', 'ultra', 'stock'];
const PROFILE_COPY = {
  efficiency: { name: 'Efficiency', desc: 'Firmware frame timing. Low-frame-rate content (video, 30 fps games) no longer holds the panel at its top refresh rate.', wake: 'Screen wake and AOD: firmware behaviour. Best standby battery.' },
  balanced: { name: 'Balanced', desc: 'AOSP/Pixel reference frame timing. A safe default.', wake: 'Screen wake and AOD: firmware behaviour, so AOD battery is unchanged.' },
  fast: { name: 'Fast', desc: 'Shorter frame budget for lower touch-to-display latency. SurfaceFlinger\'s touch boost is kept on, so a scroll starts at the top rate. Small risk of dropped frames in heavy apps.', wake: 'Screen wake: the panel runs at its top rate while the screen turns on and for 1 s after, so the lock screen and unlock are smooth from the first frame. May use a little more power during AOD on some panels.' },
  ultra: { name: 'Ultra', desc: 'Tightest timing, touch boost kept on, and the panel held at its top refresh rate. Most responsive and most battery use. Heavy apps and games may stutter.', wake: 'Screen wake: same boost as Fast, then the floor keeps the top rate. Highest AOD and standby cost.', experimental: true },
  stock: { name: 'Stock', desc: 'Module off. Firmware values everywhere.', wake: 'Screen wake and AOD: untouched.' },
};
const HISTORY_KEY = 'gdt.history.v1';

/* ------------------------------------------------------------------ */
/* Root bridge: same contract as the `kernelsu` npm package exec().     */
/* ------------------------------------------------------------------ */
const Bridge = (() => {
  const ksu = window.ksu;
  const native = !!ksu && typeof ksu.exec === 'function';
  let seq = 0;

  function exec(command, timeoutMs = 30000) {
    return new Promise((resolve) => {
      if (!native) {
        resolve({ errno: -1, stdout: '', stderr: 'Root bridge not available' });
        return;
      }
      const cb = `gdt_exec_cb_${Date.now()}_${seq++}`;
      const timer = setTimeout(() => {
        delete window[cb];
        resolve({ errno: -2, stdout: '', stderr: 'Timed out' });
      }, timeoutMs);
      window[cb] = (errno, stdout, stderr) => {
        clearTimeout(timer);
        delete window[cb];
        resolve({ errno: Number(errno), stdout: String(stdout || ''), stderr: String(stderr || '') });
      };
      try {
        ksu.exec(command, JSON.stringify({}), cb);
      } catch (err) {
        clearTimeout(timer);
        delete window[cb];
        resolve({ errno: -3, stdout: '', stderr: String(err) });
      }
    });
  }

  function moduleDir() {
    try {
      const info = JSON.parse(ksu.moduleInfo());
      if (info && typeof info.moduleDir === 'string' && /^\/[\w./-]+$/.test(info.moduleDir)) return info.moduleDir;
    } catch (_) { /* fall through */ }
    return `/data/adb/modules/${MODULE_ID}`;
  }

  function toast(msg) {
    if (native && typeof ksu.toast === 'function') {
      try { ksu.toast(msg); return; } catch (_) { /* fall through */ }
    }
    UI.toast(msg);
  }

  return { native, exec, toast, moduleDir: native ? moduleDir() : `/data/adb/modules/${MODULE_ID}` };
})();

/* ------------------------------------------------------------------ */
/* Small helpers                                                        */
/* ------------------------------------------------------------------ */
const $ = (id) => document.getElementById(id);
function el(tag, props = {}, ...children) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (k === 'class') node.className = v;
    else if (k === 'text') node.textContent = v;
    else if (k.startsWith('on')) node.addEventListener(k.slice(2), v);
    else node.setAttribute(k, v);
  }
  for (const c of children) if (c != null) node.append(c);
  return node;
}
const fmt = (n, d = 1) => (Number.isFinite(n) ? n.toFixed(d) : '–');
const ms = (ns) => Number(ns) / 1e6;

const UI = {
  toast(msg) {
    const t = $('toast');
    t.textContent = msg;
    t.hidden = false;
    clearTimeout(UI._t);
    UI._t = setTimeout(() => { t.hidden = true; }, 2600);
  },
  confirm(title, text, okLabel = 'OK') {
    return new Promise((resolve) => {
      $('modal-title').textContent = title;
      $('modal-text').textContent = text;
      $('modal-ok').textContent = okLabel;
      $('modal').hidden = false;
      const done = (v) => {
        $('modal').hidden = true;
        $('modal-ok').onclick = null;
        $('modal-cancel').onclick = null;
        resolve(v);
      };
      $('modal-ok').onclick = () => done(true);
      $('modal-cancel').onclick = () => done(false);
    });
  },
};

/* ------------------------------------------------------------------ */
/* Module state (from status.sh)                                        */
/* ------------------------------------------------------------------ */
const State = { meta: {}, profiles: {}, checks: [], log: [], busy: false };

function parseStatus(text) {
  const meta = {}; const profiles = {}; const checks = []; const log = [];
  for (const line of text.split('\n')) {
    const f = line.split('|');
    switch (f[0]) {
      case 'meta': meta[f[1]] = f.slice(2).join('|'); break;
      case 'prof': {
        const [, name, lateSf, lateApp, earlySf, earlyApp, glSf, glApp, minHz, threshold, requiredHz, fits, wakeMs, touchMs = ''] = f;
        profiles[name] = { lateSf, lateApp, earlySf, earlyApp, glSf, glApp, minHz, threshold, requiredHz, fits: fits !== '0', wakeMs, touchMs };
        break;
      }
      case 'check': {
        const [, id, group, label, expected, actual, state, note] = f;
        checks.push({ id, group, label, expected, actual, state, note });
        break;
      }
      case 'log': log.push(f.slice(1).join('|')); break;
      default: break;
    }
  }
  return { meta, profiles, checks, log };
}

function sfSignature(p) {
  const d = State.profiles[p];
  if (!d) return '';
  return [d.lateSf, d.lateApp, d.earlySf, d.earlyApp, d.glSf, d.glApp, d.threshold, d.wakeMs, d.touchMs].join(',');
}

async function loadStatus() {
  if (!Bridge.native) {
    renderNoBridge();
    return;
  }
  $('audit-btn').disabled = true;
  const r = await Bridge.exec(`sh ${Bridge.moduleDir}/status.sh`);
  $('audit-btn').disabled = false;
  if (r.errno !== 0 && !r.stdout) {
    $('audit-summary').replaceChildren(el('span', { class: 'chip bad', text: `status.sh failed (${r.errno}): ${r.stderr.trim()}` }));
    return;
  }
  Object.assign(State, parseStatus(r.stdout));
  renderAll();
}

/* ------------------------------------------------------------------ */
/* Rendering                                                            */
/* ------------------------------------------------------------------ */
/* Panel top refresh rate as detected on the device (status.sh), or NaN. */
function panelPeak() {
  const n = Number(State.meta.panel_peak);
  return Number.isFinite(n) && n > 0 ? n : NaN;
}

function panelText() {
  const m = State.meta;
  if (!m.panel_peak) return 'panel rates unknown';
  return m.panel_min && m.panel_min !== m.panel_peak ? `${m.panel_min}–${m.panel_peak} Hz panel` : `${m.panel_peak} Hz panel`;
}

function renderAll() {
  const m = State.meta;
  $('device-line').textContent = [
    m.model && `${m.model}${m.verified === '1' ? ' (verified hardware)' : ''}`,
    m.soc_label || m.platform, panelText(),
    m.android && `Android ${m.android} (API ${m.api})`, m.oneui && `One UI ${formatOneUi(m.oneui)}`, m.version,
  ].filter(Boolean).join(' · ');
  renderLegend();
  renderBanner();
  renderPsm();
  renderProfiles();
  renderAudit();
  $('log').textContent = State.log.join('\n') || '(empty)';
  renderCompare();
}

function formatOneUi(v) {
  const n = Number(v);
  if (!Number.isFinite(n) || n < 10000) return v;
  return `${Math.floor(n / 10000)}.${Math.floor((n % 10000) / 100)}`;
}

function renderNoBridge() {
  $('bridge-chip').textContent = 'No root bridge';
  $('bridge-chip').className = 'chip bad';
  $('device-line').textContent = 'Open this page from the KernelSU or APatch module list to manage the module.';
  $('profile-note').textContent = '';
  $('profiles').replaceChildren(el('p', { class: 'muted small', text: 'Profile switching needs the root manager WebUI (window.ksu.exec). Speed tests below still work.' }));
  $('audit-summary').replaceChildren(el('span', { class: 'chip bad', text: 'Audit unavailable: no live device state' }));
  $('audit-list').replaceChildren();
  $('audit-btn').disabled = true;
  renderCompare();
}

function renderBanner() {
  const m = State.meta;
  const b = $('banner');
  b.classList.remove('danger');
  if (m.disabled === '1') {
    b.hidden = false;
    b.classList.add('danger');
    $('banner-title').textContent = 'Module disabled by its safety guard';
    $('banner-text').textContent = 'The bootloop guard or crash-loop watcher stood the module down. Check the audit and log, then re-enable it in your root manager.';
    $('reboot-btn').hidden = true;
  } else if (m.reboot_needed === '1') {
    b.hidden = false;
    $('banner-title').textContent = 'Reboot to apply SurfaceFlinger timing';
    $('banner-text').textContent = `SurfaceFlinger is running "${m.boot_profile}" timing; "${m.profile}" is selected. The refresh-rate part is already live.`;
    $('reboot-btn').hidden = false;
  } else {
    b.hidden = true;
  }
}

/* Power Saving Mode caps rendering at 60 Hz (DisplayModeDirector), so the
 * tests would measure the cap. Shown as its own banner; never overridden. */
function psmOn() { return State.meta.psm === '1'; }
function renderPsm() { $('psm-banner').hidden = !psmOn(); }

/* Re-read Power Saving Mode just before a test: it can change while the
 * WebUI is open, and every result is tagged with it. */
async function refreshPsm() {
  if (!Bridge.native) return;
  const r = await Bridge.exec('settings get global low_power', 5000);
  if (r.errno === 0) {
    State.meta.psm = r.stdout.trim() === '1' ? '1' : '0';
    renderPsm();
  }
}

function renderProfiles() {
  const m = State.meta;
  $('bridge-chip').textContent = 'Root bridge OK';
  $('bridge-chip').className = 'chip ok';
  $('profile-note').textContent = m.skip_reason ? 'Safety standby active' : '';
  const list = PROFILE_ORDER.filter((p) => State.profiles[p]).map((p) => {
    const d = State.profiles[p];
    const copy = PROFILE_COPY[p];
    const selected = m.profile === p;
    const tags = [];
    const peak = panelPeak();
    if (d.lateSf !== '-') {
      const budget = ms(d.lateSf) + ms(d.lateApp);
      const frames = Number.isFinite(peak) ? ` · ${fmt(budget / (1000 / peak))} frames @${peak} Hz` : '';
      tags.push(el('span', { class: 'tag', text: `${fmt(budget)} ms budget${frames}` }));
    } else {
      tags.push(el('span', { class: 'tag', text: p === 'stock' ? 'untouched' : 'firmware timing' }));
    }
    if (!d.fits) {
      tags.push(el('span', { class: 'tag exp', text: `needs a ${d.requiredHz} Hz+ panel` }));
    } else {
      tags.push(el('span', { class: 'tag', text: d.minHz ? `${d.minHz} Hz floor` : 'adaptive refresh' }));
    }
    if (d.threshold) tags.push(el('span', { class: 'tag', text: `content under ${Number(d.threshold) / 2} fps can leave ${d.threshold} Hz` }));
    else if (p === 'efficiency') tags.push(el('span', { class: 'tag', text: 'no high-rate modes: same as Stock here' }));
    tags.push(el('span', { class: 'tag', text: d.wakeMs ? `wake boost ${d.wakeMs} ms` : 'firmware wake' }));
    tags.push(el('span', { class: 'tag', text: d.touchMs ? `touch boost ≥ ${d.touchMs} ms` : 'firmware touch boost' }));
    if (copy.experimental) tags.push(el('span', { class: 'tag exp', text: 'experimental' }));
    if (m.boot_profile && sfSignature(p) === sfSignature(m.boot_profile)) {
      tags.push(el('span', { class: 'tag run', text: 'SF running this timing' }));
    }
    const attrs = {
      class: 'profile', type: 'button', role: 'radio', 'aria-checked': String(selected),
      onclick: () => switchProfile(p),
    };
    if (!d.fits && !selected) {
      attrs.disabled = '';
      attrs['aria-disabled'] = 'true';
      attrs.title = `This panel tops out at ${State.meta.panel_peak || 'an unknown rate'} Hz`;
    }
    return el('button', attrs,
    el('div', { class: 'p-top' },
      el('span', { class: 'p-name', text: copy.name }),
      selected ? el('span', { class: 'tag active', text: 'selected' }) : null),
    el('div', { class: 'p-desc', text: copy.desc }),
    el('div', { class: 'p-desc', text: copy.wake }),
    el('div', { class: 'p-stats' }, ...tags));
  });
  $('profiles').replaceChildren(...list);
}

function renderAudit() {
  const counts = { pass: 0, fail: 0, pending: 0, warn: 0, info: 0 };
  for (const c of State.checks) counts[c.state] = (counts[c.state] || 0) + 1;
  const sum = Object.entries(counts).filter(([, n]) => n).map(([s, n]) => el('span', { class: `pill ${s}`, text: `${n} ${s}` }));
  $('audit-summary').replaceChildren(...sum, el('span', { class: 'muted small', text: ` checked ${new Date().toLocaleTimeString()}` }));

  const groups = { device: 'Device & panel', power: 'Power Saving Mode', wake: 'Screen wake & lock screen', touch: 'Touch response', safety: 'Safety', props: 'Live SurfaceFlinger properties', running: 'What SurfaceFlinger is running', refresh: 'Refresh rate' };
  const out = [];
  for (const [g, title] of Object.entries(groups)) {
    const rows = State.checks.filter((c) => c.group === g);
    if (!rows.length) continue;
    out.push(el('div', { class: 'audit-group', text: title }));
    for (const c of rows) {
      out.push(el('div', { class: 'check' },
        el('span', { class: `pill ${c.state}`, text: c.state }),
        el('span', { class: 'c-label', text: c.label }),
        el('span', { class: 'c-vals' }, 'expected ', el('b', { text: c.expected || '–' }), ' · actual ', el('b', { text: c.actual || '–' })),
        c.note ? el('span', { class: 'c-note', text: c.note }) : el('span')));
    }
  }
  $('audit-list').replaceChildren(...out);
}

/* ------------------------------------------------------------------ */
/* Actions                                                              */
/* ------------------------------------------------------------------ */
async function switchProfile(p) {
  if (State.busy || !PROFILE_ORDER.includes(p) || p === State.meta.profile) return;
  const d = State.profiles[p];
  if (d && !d.fits) {
    Bridge.toast(`${PROFILE_COPY[p].name} needs a ${d.requiredHz} Hz+ panel`);
    return;
  }
  if (PROFILE_COPY[p].experimental) {
    const hold = d && d.minHz ? `holds the panel at ${d.minHz} Hz` : 'holds the panel at its top refresh rate';
    const ok = await UI.confirm('Switch to Ultra?',
      `Ultra uses the tightest SurfaceFlinger timing and ${hold}. Heavy apps may drop frames and battery use goes up. The module stands down on its own if SurfaceFlinger fails to start.`,
      'Switch');
    if (!ok) return;
  }
  State.busy = true;
  document.querySelectorAll('.profile').forEach((b) => { b.disabled = true; });
  const r = await Bridge.exec(`sh ${Bridge.moduleDir}/apply_profile.sh ${p}`);
  State.busy = false;
  const res = {};
  for (const line of r.stdout.split('\n')) {
    const [k, ...v] = line.split('|');
    if (k) res[k] = v.join('|');
  }
  if (res.ok === p) {
    if (res.sf && res.sf.startsWith('standby')) Bridge.toast(`${PROFILE_COPY[p].name}: SF timing left stock for safety`);
    else if (res.reboot === '1') Bridge.toast(`${PROFILE_COPY[p].name} saved. Reboot to apply SF timing`);
    else Bridge.toast(`${PROFILE_COPY[p].name} applied`);
  } else {
    Bridge.toast(`Switch failed: ${(res.error || r.stderr || `errno ${r.errno}`).trim()}`);
  }
  await loadStatus();
}

async function reboot() {
  const ok = await UI.confirm('Reboot now?', 'SurfaceFlinger picks up the new frame timing on start. Save your work in other apps first.', 'Reboot');
  if (!ok) return;
  await Bridge.exec('/system/bin/svc power reboot || /system/bin/reboot');
}

/* ------------------------------------------------------------------ */
/* Statistics                                                           */
/* ------------------------------------------------------------------ */
function quantile(sorted, q) {
  if (!sorted.length) return NaN;
  const pos = (sorted.length - 1) * q;
  const lo = Math.floor(pos); const hi = Math.ceil(pos);
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - lo);
}

/* Frame intervals (ms) -> pacing metrics. A frame counts as dropped when an
 * interval spans more than one refresh period (rounded to whole periods). */
function frameStats(intervals) {
  if (intervals.length < 2) {
    return { fps: NaN, hz: NaN, median: NaN, mean: NaN, jitter: NaN, p95: NaN, p99: NaN, max: NaN, dropped: 0, smooth: NaN, frames: intervals.length };
  }
  const s = [...intervals].sort((a, b) => a - b);
  const total = intervals.reduce((a, b) => a + b, 0);
  const median = quantile(s, 0.5);
  const mean = total / intervals.length;
  const sd = Math.sqrt(intervals.reduce((a, b) => a + (b - mean) ** 2, 0) / intervals.length);
  let dropped = 0;
  for (const i of intervals) dropped += Math.max(0, Math.round(i / median) - 1);
  const expected = total / median;
  return {
    fps: (intervals.length / total) * 1000,
    hz: 1000 / median,
    median, mean, jitter: sd,
    p95: quantile(s, 0.95), p99: quantile(s, 0.99), max: s[s.length - 1],
    dropped,
    smooth: Math.max(0, 100 * (1 - dropped / expected)),
    frames: intervals.length,
  };
}

function metricTiles(target, items) {
  $(target).replaceChildren(...items.map(([k, v]) => el('div', { class: 'metric' }, el('div', { class: 'v', text: v }), el('div', { class: 'k', text: k }))));
}

/* ------------------------------------------------------------------ */
/* Result history (before / after)                                      */
/* ------------------------------------------------------------------ */
function runningLabel() {
  if (!Bridge.native) return 'no bridge';
  return State.meta.boot_profile || 'unknown';
}
/* Results taken in Power Saving Mode are kept apart: they show the 60 Hz cap. */
function runKey(r) { return r.psm ? `${r.running}+psm` : r.running; }
function runName(key) {
  const psm = key.endsWith('+psm');
  const base = psm ? key.slice(0, -4) : key;
  const name = PROFILE_COPY[base] ? PROFILE_COPY[base].name : base;
  return psm ? `${name} (power saving)` : name;
}
function loadHistory() {
  try { return JSON.parse(localStorage.getItem(HISTORY_KEY)) || []; } catch (_) { return []; }
}
function saveResult(test, metrics) {
  const h = loadHistory();
  h.push({ test, running: runningLabel(), selected: State.meta.profile || '', psm: psmOn(), at: Date.now(), metrics });
  try { localStorage.setItem(HISTORY_KEY, JSON.stringify(h.slice(-60))); } catch (_) { /* storage full or blocked */ }
  renderCompare();
}
function renderCompare() {
  const h = loadHistory();
  const latest = {};
  for (const r of h) {
    const k = runKey(r);
    latest[k] = latest[k] || {};
    latest[k][r.test] = r.metrics;
  }
  const rows = Object.entries(latest);
  if (!rows.length) {
    $('compare').replaceChildren(el('tr', {}, el('td', { class: 'muted', text: 'No results yet.' })));
    return;
  }
  const head = el('tr', {}, ...['SF timing', 'Hz', 'Jitter ms', 'Smooth %', 'Touch→frame ms', 'Touch Hz', 'Touch→top Hz ms', 'Scroll smooth %', 'Wake→top Hz ms'].map((t) => el('th', { text: t })));
  const body = rows.map(([run, t]) => el('tr', {},
    el('td', { text: runName(run) }),
    el('td', { text: t.frame ? fmt(t.frame.hz, 0) : '–' }),
    el('td', { text: t.frame ? fmt(t.frame.jitter, 2) : '–' }),
    el('td', { text: t.frame ? fmt(t.frame.smooth, 1) : '–' }),
    el('td', { text: t.touch ? fmt(t.touch.toFrame, 1) : '–' }),
    el('td', { text: t.touchrate ? fmt(t.touchrate.hz, 0) : '–' }),
    el('td', { text: t.touchramp ? (Number.isFinite(t.touchramp.toTop) ? fmt(t.touchramp.toTop, 0) : 'not reached') : '–' }),
    el('td', { text: t.scroll ? fmt(t.scroll.smooth, 1) : '–' }),
    el('td', { text: t.wake ? (Number.isFinite(t.wake.toTop) ? fmt(t.wake.toTop, 0) : 'not reached') : '–' })));
  $('compare').replaceChildren(head, ...body);
}

/* ------------------------------------------------------------------ */
/* Test 1: frame pacing                                                 */
/* ------------------------------------------------------------------ */
const FrameTest = {
  running: false,
  async run() {
    if (this.running) return;
    this.running = true;
    $('frame-btn').disabled = true;
    await refreshPsm();
    const ball = $('ball');
    const stage = $('frame-stage');
    const canvas = $('frame-graph');
    const intervals = [];
    const DURATION = 5000;
    let last = null; let start = null;
    await new Promise((resolve) => {
      const tick = (ts) => {
        if (start === null) start = ts;
        if (last !== null) intervals.push(ts - last);
        last = ts;
        const span = stage.clientWidth - ball.clientWidth;
        const phase = ((ts - start) / 1200) % 2;
        ball.style.transform = `translateX(${(phase < 1 ? phase : 2 - phase) * span}px)`;
        drawGraph(canvas, intervals);
        if (ts - start < DURATION) requestAnimationFrame(tick);
        else resolve();
      };
      requestAnimationFrame(tick);
    });
    const st = frameStats(intervals.slice(3)); // skip warm-up frames
    const peak = panelPeak();
    const tiles = [
      ['refresh (median)', `${fmt(st.hz, 0)} Hz`], ['average fps', fmt(st.fps, 1)],
      ['frame time', `${fmt(st.median, 2)} ms`], ['jitter (σ)', `${fmt(st.jitter, 2)} ms`],
      ['p99 frame', `${fmt(st.p99, 1)} ms`], ['worst frame', `${fmt(st.max, 1)} ms`],
      ['dropped', String(st.dropped)], ['smoothness', `${fmt(st.smooth, 1)} %`],
    ];
    if (Number.isFinite(peak)) {
      tiles.push(['panel top rate', `${peak} Hz`]);
      tiles.push(['of top rate', `${fmt((100 * st.hz) / peak, 0)} %`]);
    }
    metricTiles('frame-metrics', tiles);
    if (psmOn() && Number.isFinite(st.hz) && st.hz < 65) {
      $('frame-note').textContent = `Power Saving Mode is on, so Android caps rendering at 60 Hz. This result shows the cap, not the profile. Turn Power Saving Mode off and run it again.`;
    } else if (Number.isFinite(peak) && st.hz < peak * 0.9) {
      const ultra = State.profiles.ultra;
      const hint = ultra && ultra.fits ? ' Ultra holds the top rate.' : '';
      $('frame-note').textContent = `This WebView ran at about ${fmt(st.hz, 0)} Hz on a ${peak} Hz panel. One UI adaptive refresh or Motion smoothness set to Standard can cap it.${hint}`;
    } else {
      $('frame-note').textContent = '';
    }
    saveResult('frame', st);
    this.running = false;
    $('frame-btn').disabled = false;
  },
};

/* Reference lines: the panel's top rate (if detected and above 60) and 60 Hz.
 * Without a detected panel, 120 Hz and 60 Hz. */
function refRates() {
  const peak = panelPeak();
  const top = Number.isFinite(peak) ? peak : 120;
  const list = [];
  if (top > 60) list.push({ hz: top, color: '--g120' });
  list.push({ hz: 60, color: '--g60' });
  return list;
}

function renderLegend() {
  const parts = [];
  for (const r of refRates()) {
    parts.push(el('span', { class: `lg ${r.color === '--g120' ? 'lg-120' : 'lg-60'}` }));
    parts.push(` ${fmt(1000 / r.hz, 1)} ms (${r.hz} Hz) `);
  }
  $('frame-legend').replaceChildren(...parts);
}

function drawGraph(canvas, intervals) {
  const dpr = window.devicePixelRatio || 1;
  const w = canvas.clientWidth; const h = canvas.clientHeight;
  if (canvas.width !== Math.round(w * dpr)) { canvas.width = Math.round(w * dpr); canvas.height = Math.round(h * dpr); }
  const ctx = canvas.getContext('2d');
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, w, h);
  const css = getComputedStyle(document.documentElement);
  const maxMs = 40;
  const y = (v) => h - 6 - (Math.min(v, maxMs) / maxMs) * (h - 12);
  const ref = (v, color) => {
    ctx.strokeStyle = color; ctx.lineWidth = 1; ctx.setLineDash([4, 4]);
    ctx.beginPath(); ctx.moveTo(0, y(v)); ctx.lineTo(w, y(v)); ctx.stroke(); ctx.setLineDash([]);
  };
  for (const r of refRates()) ref(1000 / r.hz, css.getPropertyValue(r.color).trim());
  const n = Math.min(intervals.length, Math.floor(w / 2));
  const data = intervals.slice(-n);
  ctx.strokeStyle = css.getPropertyValue('--accent').trim();
  ctx.lineWidth = 1.5;
  ctx.beginPath();
  data.forEach((v, i) => {
    const x = (i / Math.max(1, n - 1)) * w;
    if (i === 0) ctx.moveTo(x, y(v)); else ctx.lineTo(x, y(v));
  });
  ctx.stroke();
}

/* ------------------------------------------------------------------ */
/* Test 2: touch latency and touch report rate                          */
/* ------------------------------------------------------------------ */
/* event.timeStamp on Android Chromium/WebView is the MotionEvent time from the
 * kernel input event, on the performance.now() clock. Touch-controller time
 * before the kernel event and scan-out after the compositor are not visible
 * to a web page; a high-speed camera is needed for full touch-to-photon. */
const TouchTest = {
  TAPS: 15,
  taps: [],
  drag: null,
  init() {
    const pad = $('touch-pad');
    pad.addEventListener('pointerdown', (e) => this.down(e));
    pad.addEventListener('pointermove', (e) => this.move(e));
    pad.addEventListener('pointerup', () => this.up());
    pad.addEventListener('pointercancel', () => this.up());
    $('touch-reset').addEventListener('click', () => this.reset());
  },
  eventTime(e) {
    const now = performance.now();
    const t = e.timeStamp;
    // Older WebViews used epoch ms; fall back to handler time if not comparable.
    if (!(t > 0) || t > now + 5 || now - t > 1000) return { t: now, approx: true };
    return { t, approx: false };
  },
  down(e) {
    e.preventDefault();
    const pad = $('touch-pad');
    try { pad.setPointerCapture(e.pointerId); } catch (_) { /* not supported */ }
    const { t, approx } = this.eventTime(e);
    const handler = performance.now() - t;
    this.drag = { first: t, last: t, count: 1, moved: 0 };
    requestAnimationFrame(() => {
      const toFrame = performance.now() - t;
      pad.classList.toggle('hit');
      requestAnimationFrame(() => {
        const toNext = performance.now() - t;
        if (this.taps.length < this.TAPS) {
          this.taps.push({ handler, toFrame, toNext, approx });
          this.render();
        }
      });
    });
  },
  move(e) {
    if (!this.drag) return;
    const evs = typeof e.getCoalescedEvents === 'function' ? e.getCoalescedEvents() : [];
    const list = evs.length ? evs : [e];
    for (const ev of list) {
      const { t } = this.eventTime(ev);
      if (t > this.drag.last) { this.drag.last = t; this.drag.count += 1; this.drag.moved += 1; }
    }
  },
  up() {
    const d = this.drag;
    this.drag = null;
    if (d && d.moved >= 20 && d.last > d.first) {
      const hz = ((d.count - 1) / (d.last - d.first)) * 1000;
      this.rate = { hz, samples: d.count };
      saveResult('touchrate', this.rate);
      this.render();
    }
  },
  reset() {
    this.taps = []; this.rate = null;
    $('touch-pad').classList.remove('hit');
    this.render();
  },
  render() {
    const n = this.taps.length;
    $('touch-pad-label').textContent = n < this.TAPS ? `Tap here (${n}/${this.TAPS}) or drag` : 'Done: Reset to repeat';
    const med = (k) => quantile(this.taps.map((x) => x[k]).sort((a, b) => a - b), 0.5);
    const items = [];
    if (n) {
      items.push(['touch → handler', `${fmt(med('handler'), 1)} ms`]);
      items.push(['touch → next frame', `${fmt(med('toFrame'), 1)} ms`]);
      items.push(['touch → frame after paint', `${fmt(med('toNext'), 1)} ms`]);
      const tf = this.taps.map((x) => x.toFrame);
      items.push(['range (next frame)', `${fmt(Math.min(...tf), 1)}–${fmt(Math.max(...tf), 1)}`]);
      items.push(['taps', `${n}/${this.TAPS}${this.taps.some((x) => x.approx) ? ' ≈' : ''}`]);
    }
    if (this.rate) items.push(['touch report rate', `${fmt(this.rate.hz, 0)} Hz`]);
    metricTiles('touch-metrics', items);
    if (n === this.TAPS && !this.saved) {
      this.saved = true;
      saveResult('touch', { handler: med('handler'), toFrame: med('toFrame'), toNext: med('toNext') });
    }
    if (n === 0) this.saved = false;
  },
};

/* ------------------------------------------------------------------ */
/* Test 2b: touch -> top refresh rate (SurfaceFlinger touch boost)       */
/* ------------------------------------------------------------------ */
/* With nothing on screen changing, adaptive and LTPO panels drop below their
 * top rate. A touch resets SurfaceFlinger's TouchTimer, which ranks the top
 * rate first for set_touch_timer_ms (Scheduler::touchTimerCallback). This
 * test waits for the page to be idle, then on a tap animates a bar every
 * frame for 0.5 s and times, from the kernel touch timestamp, how soon three
 * frame intervals in a row are within 20 % of a top-rate frame. The
 * animation itself also votes for a high rate after a few frames, so a fast
 * result shows the boost; a slow one shows it missing. */
const RampTest = {
  RUNS: 5,
  IDLE_MS: 1500,
  WINDOW_MS: 500,
  runs: [],
  busy: false,
  lastActivity: 0,
  prevActivity: 0,
  init() {
    const pad = $('ramp-pad');
    // Any touch or scroll anywhere restarts the touch timer: track it. This
    // capture listener runs before the pad's own handler, so the activity
    // before the current tap is kept in prevActivity.
    const mark = () => {
      if (this.busy) return;
      this.prevActivity = this.lastActivity;
      this.lastActivity = performance.now();
    };
    document.addEventListener('pointerdown', mark, true);
    document.addEventListener('scroll', mark, { capture: true, passive: true });
    pad.addEventListener('pointerdown', (e) => this.down(e));
    $('ramp-reset').addEventListener('click', () => this.reset());
    this.lastActivity = performance.now();
    this.prevActivity = this.lastActivity;
    this.tickIdle();
  },
  status(text) { $('ramp-status').textContent = text; },
  othersAnimating() { return FrameTest.running || ScrollTest.auto || !!ScrollTest.manual || WakeTest.collecting; },
  /* Label the pad while it waits for the panel to settle. The DOM is
   * touched only when the label changes: a repaint every tick would itself
   * keep the panel from dropping to a lower rate. */
  tickIdle() {
    const pad = $('ramp-pad');
    const label = $('ramp-label');
    const left = this.IDLE_MS - (performance.now() - this.lastActivity);
    const done = this.runs.length >= this.RUNS;
    if (!this.busy && !done) {
      const text = left > 0 ? 'Hands off…' : `Tap now (${this.runs.length}/${this.RUNS})`;
      if (label.textContent !== text) label.textContent = text;
      if (pad.classList.contains('wait') !== left > 0) pad.classList.toggle('wait', left > 0);
    }
    setTimeout(() => this.tickIdle(), 250);
  },
  down(e) {
    e.preventDefault();
    if (this.busy || this.runs.length >= this.RUNS) return;
    const { t } = TouchTest.eventTime(e);
    // The capture listener already stamped this tap: judge idle time from
    // the activity before it, kept in prevActivity.
    const idle = t - this.prevActivity;
    if (idle < this.IDLE_MS || this.othersAnimating()) {
      this.status('Too soon: the panel had no time to drop to a lower rate. Keep your fingers off the screen for 1.5 s, then tap.');
      return;
    }
    this.busy = true;
    this.status('Recording 0.5 s…');
    $('ramp-label').textContent = 'Recording…';
    const bar = $('ramp-bar');
    const span = Math.max(0, $('ramp-pad').clientWidth - bar.clientWidth);
    const stamps = [];
    const tick = (ts) => {
      stamps.push(ts);
      bar.style.transform = `translateX(${((stamps.length * 7) % 100) / 100 * span}px)`;
      if (ts - t < this.WINDOW_MS) requestAnimationFrame(tick);
      else this.finish(t, stamps, idle);
    };
    requestAnimationFrame(tick);
  },
  finish(t, stamps, idle) {
    const intervals = [];
    for (let i = 1; i < stamps.length; i++) intervals.push(stamps[i] - stamps[i - 1]);
    const peak = panelPeak();
    const target = Number.isFinite(peak) ? 1000 / peak : quantile([...intervals].sort((a, b) => a - b), 0.25);
    let toTop = NaN;
    for (let i = 0; i + 3 <= intervals.length; i++) {
      if (intervals.slice(i, i + 3).every((v) => v <= target * 1.2)) { toTop = Math.max(0, stamps[i] - t); break; }
    }
    const first = intervals.slice(0, 3).sort((a, b) => a - b);
    const firstHz = first.length ? 1000 / quantile(first, 0.5) : NaN;
    this.runs.push({ toTop, firstHz, idle });
    this.busy = false;
    this.lastActivity = performance.now();
    this.render();
  },
  reset() {
    this.runs = []; this.saved = false; this.busy = false;
    this.lastActivity = performance.now();
    $('ramp-metrics').replaceChildren();
    this.status('');
  },
  render() {
    const n = this.runs.length;
    const reached = this.runs.filter((r) => Number.isFinite(r.toTop));
    const medOf = (arr) => quantile(arr.sort((a, b) => a - b), 0.5);
    const toTop = reached.length * 2 > n ? medOf(reached.map((r) => r.toTop)) : NaN;
    const firstHz = medOf(this.runs.map((r) => r.firstHz).filter(Number.isFinite));
    const peak = panelPeak();
    metricTiles('ramp-metrics', [
      ['touch → top rate (median)', Number.isFinite(toTop) ? `${fmt(toTop, 0)} ms` : 'not reached'],
      ['first frames after touch', `${fmt(firstHz, 0)} Hz`],
      ['reached top rate', `${reached.length}/${n}`],
      ['runs', `${n}/${this.RUNS}`],
      ...(Number.isFinite(peak) ? [['panel top rate', `${peak} Hz`]] : []),
    ]);
    const prof = State.profiles[State.meta.boot_profile];
    const boosted = prof && prof.touchMs;
    let note;
    if (psmOn()) note = 'Power Saving Mode is on: Android caps rendering at 60 Hz, so the top rate cannot be reached.';
    else if (Number.isFinite(peak) && peak <= 60) note = 'This panel has no rate above 60 Hz, so there is nothing for the touch boost to raise.';
    else if (!Number.isFinite(toTop)) note = `Frames did not reach the panel's top rate within 0.5 s.${boosted ? ' Check the Touch response rows in the audit.' : ' Fast and Ultra make sure the touch boost runs.'}`;
    else if (toTop <= 50) note = 'The panel was at, or reached, its top rate within a few frames of the touch.';
    else note = `The panel took ${fmt(toTop, 0)} ms to reach its top rate after the touch.`;
    this.status(n < this.RUNS ? `${note} Wait 1.5 s, then tap again.` : `${note} Done: Reset to repeat, or switch profile, reboot and compare.`);
    if (n === this.RUNS && !this.saved) {
      this.saved = true;
      $('ramp-label').textContent = 'Done: Reset to repeat';
      $('ramp-pad').classList.remove('wait');
      saveResult('touchramp', { toTop, firstHz, reached: reached.length, runs: n });
    }
  },
};

/* ------------------------------------------------------------------ */
/* Test 3: scroll smoothness                                            */
/* ------------------------------------------------------------------ */
const ScrollTest = {
  auto: false,
  manual: null,
  init() {
    const sc = $('scroller');
    const frag = document.createDocumentFragment();
    for (let i = 0; i < 400; i++) {
      const hue = (i * 37) % 360;
      frag.append(el('div', { class: 'srow' },
        el('i', { style: `background: linear-gradient(135deg, hsl(${hue} 70% 55%), hsl(${(hue + 60) % 360} 70% 45%))` }),
        el('span', { text: `Row ${i + 1} · ${['Messages', 'Photos', 'Settings', 'Music', 'Maps'][i % 5]}` })));
    }
    sc.append(frag);
    sc.addEventListener('scroll', () => this.onUserScroll(), { passive: true });
    $('scroll-btn').addEventListener('click', () => this.runAuto());
  },
  async runAuto() {
    if (this.auto) return;
    this.auto = true;
    $('scroll-btn').disabled = true;
    const sc = $('scroller');
    sc.scrollTop = 0;
    const intervals = [];
    const SPEED = 1.6; // px per ms, about a medium fling
    let dir = 1; let last = null; let start = null;
    await new Promise((resolve) => {
      const tick = (ts) => {
        if (start === null) start = ts;
        if (last !== null) {
          const dt = ts - last;
          intervals.push(dt);
          sc.scrollTop += dir * SPEED * dt;
          if (sc.scrollTop + sc.clientHeight >= sc.scrollHeight - 1) dir = -1;
          if (sc.scrollTop <= 0) dir = 1;
        }
        last = ts;
        if (ts - start < 4000) requestAnimationFrame(tick); else resolve();
      };
      requestAnimationFrame(tick);
    });
    this.report(intervals.slice(3), 'auto-scroll');
    this.auto = false;
    $('scroll-btn').disabled = false;
  },
  onUserScroll() {
    if (this.auto) return;
    const now = performance.now();
    if (!this.manual) {
      this.manual = { intervals: [], last: null, lastScroll: now };
      const tick = (ts) => {
        const m = this.manual;
        if (!m) return;
        if (m.last !== null) m.intervals.push(ts - m.last);
        m.last = ts;
        if (performance.now() - m.lastScroll < 150) requestAnimationFrame(tick);
        else {
          this.manual = null;
          if (m.intervals.length >= 30) this.report(m.intervals.slice(1), 'manual fling');
        }
      };
      requestAnimationFrame(tick);
    }
    this.manual.lastScroll = now;
  },
  report(intervals, mode) {
    const st = frameStats(intervals);
    metricTiles('scroll-metrics', [
      ['mode', mode], ['refresh (median)', `${fmt(st.hz, 0)} Hz`],
      ['jitter (σ)', `${fmt(st.jitter, 2)} ms`], ['worst frame', `${fmt(st.max, 1)} ms`],
      ['dropped', String(st.dropped)], ['smoothness', `${fmt(st.smooth, 1)} %`],
    ]);
    saveResult('scroll', st);
  },
};

/* ------------------------------------------------------------------ */
/* Test 4: screen wake / unlock resume                                  */
/* ------------------------------------------------------------------ */
/* No app can draw on the lock screen, so this measures the end of the wake
 * path: the moment this page becomes visible again after the screen was off
 * and the phone was unlocked. It records how soon frames resume and how fast
 * they reach the panel's top refresh rate. Fast and Ultra's wake boost keeps
 * SurfaceFlinger at the top rate for 1 s after screen-on, which covers this. */
const WakeTest = {
  armed: false,
  hiddenAt: null,
  collecting: false,
  init() {
    $('wake-btn').addEventListener('click', () => (this.armed ? this.cancel() : this.arm()));
    document.addEventListener('visibilitychange', () => this.onVisibility());
  },
  status(text) { $('wake-status').textContent = text; },
  arm() {
    this.armed = true; this.hiddenAt = null;
    $('wake-btn').textContent = 'Cancel';
    this.status('Armed. Press the power button to turn the screen off, wait at least 5 s, then wake and unlock. Results appear here.');
  },
  cancel() {
    this.armed = false; this.hiddenAt = null;
    $('wake-btn').textContent = 'Arm wake test';
    this.status('');
  },
  onVisibility() {
    if (!this.armed) return;
    if (document.visibilityState === 'hidden') {
      this.hiddenAt = performance.now();
      return;
    }
    if (this.hiddenAt === null) return;
    // performance.now() for both ends: event timeStamps can come from another clock.
    const t0 = performance.now();
    const offMs = t0 - this.hiddenAt;
    this.armed = false;
    this.collecting = true;
    $('wake-btn').textContent = 'Arm wake test';
    this.status('Measuring the first 1.5 s…');
    const stamps = [];
    let firstMs = NaN;
    const tick = (ts) => {
      // rAF's timestamp is the frame's start, which can precede the resume:
      // time the first callback itself instead.
      if (!stamps.length) firstMs = performance.now() - t0;
      stamps.push(ts);
      if (ts - t0 < 1500) requestAnimationFrame(tick);
      else this.report(t0, stamps, offMs, firstMs);
    };
    requestAnimationFrame(tick);
  },
  report(t0, stamps, offMs, firstMs) {
    this.collecting = false;
    const intervals = [];
    for (let i = 1; i < stamps.length; i++) intervals.push(stamps[i] - stamps[i - 1]);
    const peak = panelPeak();
    const st = frameStats(intervals);
    const target = Number.isFinite(peak) ? 1000 / peak : st.median;
    // Top rate reached: six intervals in a row within 20 % of one top-rate frame.
    let toTop = NaN;
    for (let i = 0; i + 6 <= intervals.length; i++) {
      if (intervals.slice(i, i + 6).every((v) => v <= target * 1.2)) { toTop = stamps[i] - t0; break; }
    }
    const rate = (from, to) => {
      const n = stamps.filter((s) => s - t0 >= from && s - t0 < to).length;
      return (n / (to - from)) * 1000;
    };
    const res = { firstFrame: firstMs, toTop, hzEarly: rate(0, 250), hzLate: rate(500, 1500), dropped: st.dropped, offMs };
    metricTiles('wake-metrics', [
      ['resume → first frame', `${fmt(res.firstFrame, 1)} ms`],
      ['to top rate', Number.isFinite(toTop) ? `${fmt(toTop, 0)} ms` : 'not reached'],
      ['rate, first 250 ms', `${fmt(res.hzEarly, 0)} Hz`],
      ['rate, 0.5–1.5 s', `${fmt(res.hzLate, 0)} Hz`],
      ['dropped', String(res.dropped)],
      ['screen off for', `${fmt(offMs / 1000, 1)} s`],
    ]);
    const notes = [];
    if (offMs < 2000) notes.push('The page was hidden for under 2 s, which is probably an app switch, not a screen-off. Lock the screen for 5 s or more.');
    if (psmOn()) notes.push('Power Saving Mode is on: Android caps rendering at 60 Hz, so the top rate cannot be reached.');
    else if (Number.isFinite(peak) && res.hzEarly < peak * 0.8) notes.push(`Frames started below the panel's ${peak} Hz top rate. Fast and Ultra's wake boost targets this.`);
    this.status(notes.join(' ') || 'Done. Arm again to repeat, or switch profile, reboot and compare.');
    saveResult('wake', res);
    if (Bridge.native) loadStatus();
  },
};

/* ------------------------------------------------------------------ */
/* Wiring                                                               */
/* ------------------------------------------------------------------ */
function initTabs() {
  document.querySelectorAll('.seg-btn').forEach((btn) => {
    btn.addEventListener('click', () => {
      document.querySelectorAll('.seg-btn').forEach((b) => b.setAttribute('aria-selected', String(b === btn)));
      for (const t of ['frame', 'touch', 'scroll', 'wake']) $(`tab-${t}`).hidden = t !== btn.dataset.tab;
    });
  });
}

function init() {
  initTabs();
  renderLegend();
  TouchTest.init();
  TouchTest.render();
  RampTest.init();
  ScrollTest.init();
  WakeTest.init();
  $('frame-btn').addEventListener('click', () => FrameTest.run());
  $('audit-btn').addEventListener('click', () => loadStatus());
  $('reboot-btn').addEventListener('click', () => reboot());
  $('history-clear').addEventListener('click', () => {
    localStorage.removeItem(HISTORY_KEY);
    renderCompare();
  });
  document.addEventListener('visibilitychange', () => {
    // Not while the wake test measures: running status.sh would skew it.
    if (document.visibilityState === 'visible' && Bridge.native && !WakeTest.armed && !WakeTest.collecting) loadStatus();
  });
  loadStatus();
}

if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
else init();
