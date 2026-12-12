import { exec } from 'kernelsu-alt';
import { moduleDirectory, showPrompt, updateUIVisibility } from '../../utils/util.js';
import { getString } from '../../utils/language.js';
import { exportConfig, restoreConfig } from '../../utils/backup.js';

/**
 * Run a nesusfsm.sh flag and return its raw stdout, or '' on failure.
 * @param {string[]} args
 * @returns {Promise<string>}
 */
async function runCli(args) {
    const quoted = args.map(a => `"${a}"`).join(' ');
    const result = await exec(`sh ${moduleDirectory}/nesusfsm.sh ${quoted} 2>&1`);
    return result.errno === 0 ? (result.stdout || '') : '';
}

/**
 * The whole page in one call. Every exec() is a process spawn across the WebUI
 * bridge, so asking twice for one screen doubled the wait for no reason.
 * @returns {Promise<{status: any, snapshots: any[]}>}
 */
async function fetchData() {
    const empty = { status: null, snapshots: [] };
    const raw = (await runCli(['--backup-json'])).trim();
    if (!raw.startsWith('{')) return empty;
    try {
        const parsed = JSON.parse(raw);
        return {
            status: parsed.status || null,
            snapshots: Array.isArray(parsed.snapshots) ? parsed.snapshots : [],
        };
    } catch (e) {
        console.error('bad json from --backup-json', e, raw);
        return empty;
    }
}

function statTile(labelKey, value, state = '') {
    const tile = document.createElement('div');
    tile.className = 'bk-stat';

    const label = document.createElement('span');
    label.className = 'bk-stat-label';
    label.textContent = getString(labelKey);

    const val = document.createElement('span');
    val.className = 'bk-stat-value' + (state ? ` ${state}` : '');
    val.textContent = value;

    tile.append(label, val);
    return tile;
}

/**
 * Fill the six tiles from status data.
 * @param {any|null} status
 * @returns {void}
 */
function renderStatus(status) {
    const box = document.getElementById('bk-stats');
    if (!box) return;
    box.innerHTML = '';

    if (!status) {
        box.appendChild(statTile('backup_stat_count', '—', 'warn'));
        return;
    }

    const retention = `${status.keep} · ${status.max_age}d · ${status.max_mb}MB`;
    const auto = status.auto === 1
        ? `${getString('backup_on')} · ${status.interval}s`
        : getString('backup_off');
    const stage = status.boot_stage === 'early'
        ? getString('backup_boot_early')
        : getString('backup_boot_late');
    const prop = status.prop_keep === 'intact'
        ? getString('backup_prop_ok')
        : getString('backup_prop_missing');

    box.appendChild(statTile('backup_stat_count', String(status.count)));
    box.appendChild(statTile('backup_stat_used', status.used || '0'));
    box.appendChild(statTile('backup_stat_retention', retention));
    box.appendChild(statTile('backup_stat_auto', auto, status.auto === 1 ? 'ok' : 'warn'));
    box.appendChild(statTile('backup_stat_boot', stage, status.boot_stage === 'early' ? 'warn' : ''));
    box.appendChild(statTile('backup_stat_prop', prop, status.prop_keep === 'intact' ? 'ok' : 'warn'));
}

/**
 * Fill the snapshot list from snapshot data.
 * @param {any[]} list
 * @returns {void}
 */
function renderList(list) {
    const box = document.getElementById('bk-list');
    if (!box) return;
    box.innerHTML = '';

    if (!Array.isArray(list) || list.length === 0) {
        const empty = document.createElement('p');
        empty.className = 'bk-empty';
        empty.textContent = getString('backup_empty');
        box.appendChild(empty);
        return;
    }

    // newest first
    const latest = list[list.length - 1] && list[list.length - 1].name;

    [...list].reverse().forEach(snap => {
        const row = document.createElement('div');
        row.className = 'bk-row';

        const main = document.createElement('div');
        main.className = 'bk-row-main';

        const name = document.createElement('div');
        name.className = 'bk-row-name';
        name.textContent = snap.name;
        if (snap.name === latest) {
            const badge = document.createElement('span');
            badge.className = 'bk-badge';
            badge.textContent = getString('backup_latest');
            name.appendChild(badge);
        }

        const meta = document.createElement('div');
        meta.className = 'bk-row-meta';
        meta.textContent = `${snap.reason || '?'} · ${snap.time || '?'} · ${snap.size || '?'}`;

        main.append(name, meta);

        // a tar.gz from 2.4.0 or older is listed so nothing looks lost, but this
        // build cannot read it back: say that instead of offering a button that
        // always fails
        if (snap.restorable === false) {
            const badge = document.createElement('span');
            badge.className = 'bk-badge bk-badge-old';
            badge.textContent = getString('backup_legacy_tag');
            name.appendChild(badge);
        }

        const btn = document.createElement('md-text-button');
        btn.textContent = snap.restorable === false
            ? getString('backup_legacy')
            : getString('backup_restore');
        btn.disabled = snap.restorable === false;
        btn.onclick = () => restoreSnapshot(snap.name);

        row.append(main, btn);
        box.appendChild(row);
    });
}

/**
 * Fetch once and render both halves.
 * @returns {Promise<void>}
 */
async function renderAll() {
    const data = await fetchData();
    renderStatus(data.status);
    renderList(data.snapshots);
}

async function restoreSnapshot(name) {
    if (!confirm(getString('backup_restore_confirm', name))) return;
    const out = await runCli(['--restore', name]);
    showPrompt(getString('backup_restored'), !out.includes('[x]'));
    await renderAll();
}

async function backupNow() {
    const out = await runCli(['--backup', 'webui:manual']);
    showPrompt(getString('backup_done'), !!out);
    await renderAll();
}

async function selfHeal() {
    const out = await runCli(['--self-heal']);
    const restored = /self-heal restored:/.test(out);
    showPrompt(getString(restored ? 'backup_healed' : 'backup_nothing_to_heal'), true);
    await renderAll();
}

export function mount() {
    document.getElementById('bk-now-btn').onclick = backupNow;
    document.getElementById('bk-heal-btn').onclick = selfHeal;
    document.getElementById('bk-refresh-btn').onclick = () => renderAll();
    // one file in /storage/emulated/0/Download, and the way back in: the same
    // buttons that used to sit on the home page, now inside the backup page so
    // there is one place for "get my config out / put it back"
    document.getElementById('bk-export-btn').onclick = async () => {
        await exportConfig();
        await renderAll();
    };
    document.getElementById('bk-import-btn').onclick = async () => {
        await restoreConfig();
        await renderAll();
    };
}

export function onShow() {
    updateUIVisibility();
    renderAll();
}
