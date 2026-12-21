import { exec, listPackages, getPackagesInfo } from 'kernelsu-alt';
import { showPrompt, basePath, moduleDirectory, filePaths, applyFlags, runNesusfsm, fetchText, updateUIVisibility, backupAfterWrite } from '../../utils/util.js';
import { getString } from '../../utils/language.js';
import { openEditor } from '../../utils/lazyEditor.js';
import { FileSelector } from '../../utils/file_selector.js';

/**
 * One organized box per config file nesusfsm.sh reads. Each box is fully
 * self-contained: edit the default file, apply it, or apply a custom file
 * picked from storage without touching the default at all.
 */
const CONFIG_BOXES = [
    {
        key: 'sus_paths',
        title: 'susfs_sus_paths_title',
        description: 'susfs_sus_paths_desc',
        applyLabel: 'box_apply',
    },
    {
        key: 'sus_paths_loop',
        title: 'susfs_sus_paths_loop_title',
        description: 'susfs_sus_paths_loop_desc',
        applyLabel: 'box_apply',
    },
    {
        key: 'sus_paths_wait',
        title: 'susfs_sus_paths_wait_title',
        description: 'susfs_sus_paths_wait_desc',
        applyLabel: 'box_apply',
    },
    {
        key: 'sus_maps',
        title: 'susfs_sus_maps_title',
        description: 'susfs_sus_maps_desc',
        applyLabel: 'box_apply',
    },
    {
        key: 'kstat_paths',
        title: 'susfs_kstat_paths_title',
        description: 'susfs_kstat_paths_desc',
        applyLabel: 'box_stage',
    },
    {
        key: 'open_redirect',
        title: 'susfs_open_redirect_title',
        description: 'susfs_open_redirect_desc',
        applyLabel: 'box_apply',
    },
    {
        key: 'uname',
        title: 'susfs_uname_title',
        description: 'susfs_uname_desc',
        applyLabel: 'box_apply',
    },
    {
        key: 'cmdline_bootconfig',
        title: 'susfs_cmdline_title',
        description: 'susfs_cmdline_desc',
        applyLabel: 'box_apply',
    },
    {
        key: 'app_hide',
        title: 'app_hide_title',
        description: 'app_hide_card_desc',
        applyLabel: 'box_apply',
    },
];

const pencilIcon = `<svg xmlns="http://www.w3.org/2000/svg" height="20px" viewBox="0 -960 960 960" width="20px"><path d="M200-200h57l391-391-57-57-391 391v57Zm-80 80v-170l528-527q12-11 26.5-17t30.5-6q16 0 31 6t26 18l55 56q12 11 17.5 26t5.5 30q0 16-5.5 30.5T817-647L290-120H120Z"/></svg>`;
const playIcon = `<svg xmlns="http://www.w3.org/2000/svg" height="20px" viewBox="0 -960 960 960" width="20px"><path d="M320-200v-560l440 280-440 280Z"/></svg>`;
const folderIcon = `<svg xmlns="http://www.w3.org/2000/svg" height="20px" viewBox="0 -960 960 960" width="20px"><path d="M160-160q-33 0-56.5-23.5T80-240v-480q0-33 23.5-56.5T160-800h240l80 80h320q33 0 56.5 23.5T880-640H447l-80-80H160v480l96-320h684L837-217q-8 26-29.5 41.5T760-160H160Z"/></svg>`;

/**
 * Count non-comment, non-blank lines in a config file under PERSISTENT_DIR.
 * @param {string} fileName
 * @returns {Promise<number>}
 */
async function countEntries(fileName) {
    const result = await exec(`sed 's/#.*//' "${basePath}/${fileName}" 2>/dev/null | grep -c '[^[:space:]]'`);
    if (result.errno !== 0) return 0;
    const n = parseInt(result.stdout.trim(), 10);
    return Number.isFinite(n) ? n : 0;
}

/**
 * Build the DOM for a single config box.
 * @param {object} box entry from CONFIG_BOXES
 * @returns {HTMLElement}
 */
function buildBox(box) {
    const el = document.createElement('div');
    el.className = 'box translucent config-box';
    el.id = `box-${box.key}`;
    el.innerHTML = `
        <div class="box-header">
            <h2>${getString(box.title)}</h2>
            <span class="entry-badge" id="badge-${box.key}">-</span>
        </div>
        <p class="box-description">${getString(box.description)}</p>
        <details class="config-notes">
            <summary>${getString('config_notes')}</summary>
            <pre class="config-notes-body" id="notes-${box.key}"></pre>
        </details>
        <div class="box-actions">
            <md-outlined-icon-button class="box-edit-btn" id="edit-${box.key}" title="${getString('box_edit')}">
                <md-icon>${pencilIcon}</md-icon>
            </md-outlined-icon-button>
            <md-outlined-icon-button class="box-custom-btn" id="custom-${box.key}" title="${getString('box_custom_file')}">
                <md-icon>${folderIcon}</md-icon>
            </md-outlined-icon-button>
            <md-filled-button class="box-apply-btn" id="apply-${box.key}">
                <md-icon slot="icon">${playIcon}</md-icon>
                ${getString(box.applyLabel)}
            </md-filled-button>
        </div>
    `;
    return el;
}

/**
 * Refresh the entry-count badge for every box.
 * @returns {Promise<void>}
 */
async function refreshBadges() {
    for (const box of CONFIG_BOXES) {
        const count = await countEntries(filePaths[box.key]);
        const badge = document.getElementById(`badge-${box.key}`);
        if (badge) badge.textContent = getString('box_entry_count', count);
    }
}

/**
 * The notes that used to be comments inside the file now live in meta/<file>,
 * so the editor stays pure data and the explanation is still one tap away.
 * @returns {Promise<void>}
 */
async function refreshNotes() {
    for (const box of CONFIG_BOXES) {
        const el = document.getElementById(`notes-${box.key}`);
        if (!el) continue;
        const res = await exec(`sh ${moduleDirectory}/nesusfsm.sh --meta ${filePaths[box.key]}`);
        el.textContent = ((res.stdout || '') + (res.stderr || '')).trim() || '-';
    }
}

/**
 * Wire up the three buttons of every box.
 * @returns {void}
 */
function setupBoxActions() {
    CONFIG_BOXES.forEach(box => {
        document.getElementById(`edit-${box.key}`).onclick = () => {
            if (box.key === 'app_hide') openAppHidePage();
            else openConfigEditor(box.key);
        };
        document.getElementById(`apply-${box.key}`).onclick = async () => {
            if (box.key === 'app_hide') {
                const ok = await flushAppHideSave();
                if (!ok) return;
                appHideLoaded = false;
            }
            runNesusfsm(applyFlags[box.key]);
        };
        document.getElementById(`custom-${box.key}`).onclick = () => applyCustomFile(box.key);
    });
}

/**
 * Let the user pick an arbitrary file and apply it directly, without
 * touching the box's default persistent file.
 * @param {string} key
 * @returns {Promise<void>}
 */
async function applyCustomFile(key) {
    if (key === 'app_hide') {
        const ok = await flushAppHideSave();
        if (!ok) return;
        appHideLoaded = false;
    }
    const path = await FileSelector.getFilePath('txt');
    if (!path) return;
    const finished = await runNesusfsm(applyFlags[key], path);
    if (finished && key === 'app_hide') {
        appHideLoaded = false;
        await refreshBadges();
    }
}


// Root-app external sandbox hiding (app_hide.txt, kept separate from the path
// list files so editing sus_paths_loop.txt cannot delete these selections).

const APP_HIDE_FILE = `${basePath}/${filePaths.app_hide}`;
let appHideApps = [];
let appHideSelected = new Set();
let appHideLoaded = false;
let appHideLoading = false;

function appHideBadge() {
    const badge = document.getElementById('badge-app_hide');
    if (badge) badge.textContent = getString('box_entry_count', appHideSelected.size);
}

async function openAppHidePage() {
    const panel = document.getElementById('app-hide-panel');
    if (!panel) return;
    await flushAppHideSave();
    const backButton = document.querySelector('.back-button');
    if (backButton) backButton.onclick = () => panel.close();
    panel.open();
    loadAppHide(true);
}

async function loadAppHide(force = false) {
    if (appHideLoading || (appHideLoaded && !force)) return;
    appHideLoading = true;
    const listEl = document.getElementById('app-hide-list');
    if (listEl) listEl.innerHTML = `<div class="app-hide-empty">${getString('app_hide_scanning')}</div>`;
    try {
        const sel = await exec(`cat "${APP_HIDE_FILE}" 2>/dev/null`);
        const selected = new Set();
        String(sel.stdout || '').split('\n').forEach(line => {
            const s = line.trim();
            if (!s || s.startsWith('#')) return;
            selected.add(s);
        });
        appHideSelected = selected;
        appHideDirty = false;

        const dirRes = await exec('for d in /data/media/0/Android/data/* /data/media/0/Android/obb/*; do [ -d "$d" ] || continue; echo "$d"; done 2>/dev/null');
        const dirs = new Map();
        String(dirRes.stdout || '').split('\n').forEach(line => {
            const m = line.trim().match(/^\/data\/media\/0\/Android\/(data|obb)\/([^/]+)$/);
            if (!m) return;
            const entry = dirs.get(m[2]) || {};
            entry[m[1]] = true;
            dirs.set(m[2], entry);
        });

        let pkgs = [];
        try {
            pkgs = await listPackages('user');
        } catch (e) {
            console.warn('listPackages failed, falling back to pm:', e);
        }
        if (!Array.isArray(pkgs) || pkgs.length === 0) {
            const r = await exec('pm list packages -3 2>/dev/null');
            pkgs = String(r.stdout || '').split('\n')
                .map(l => l.trim().replace(/^package:/, ''))
                .filter(Boolean);
        }
        pkgs = Array.from(new Set(pkgs.concat(Array.from(appHideSelected))));

        let infos = [];
        if (pkgs.length > 0) {
            try {
                const raw = await getPackagesInfo(pkgs);
                infos = Array.isArray(raw) ? raw : (raw ? [raw] : []);
            } catch (e) {
                console.warn('getPackagesInfo failed:', e);
            }
        }
        const infoMap = new Map();
        infos.forEach(it => {
            const name = it && (it.packageName || it.package);
            if (name) infoMap.set(name, it);
        });

        appHideApps = pkgs.map(pkg => {
            const info = infoMap.get(pkg);
            const d = dirs.get(pkg) || {};
            return {
                pkg,
                label: (info && info.appLabel) || pkg,
                uid: info ? info.uid : null,
                hasData: !!d.data,
                hasObb: !!d.obb,
            };
        }).sort((a, b) => {
            const ad = a.hasData || a.hasObb ? 0 : 1;
            const bd = b.hasData || b.hasObb ? 0 : 1;
            if (ad !== bd) return ad - bd;
            return String(a.label).localeCompare(String(b.label), 'zh');
        });

        appHideLoaded = true;
        renderAppHide();
    } catch (e) {
        console.error('loadAppHide failed:', e);
        if (listEl) listEl.innerHTML = `<div class="app-hide-empty">${getString('app_hide_scan_fail')}</div>`;
    } finally {
        appHideLoading = false;
    }
}

function renderAppHide() {
    const box = document.getElementById('app-hide-list');
    if (!box) return;
    const q = (document.getElementById('app-hide-search')?.value || '').trim().toLowerCase();
    const shown = appHideApps.filter(a =>
        !q || a.pkg.toLowerCase().includes(q) || String(a.label).toLowerCase().includes(q));
    box.innerHTML = '';
    if (shown.length === 0) {
        const empty = document.createElement('div');
        empty.className = 'app-hide-empty';
        empty.textContent = getString('app_hide_empty');
        box.appendChild(empty);
        appHideBadge();
        return;
    }
    const frag = document.createDocumentFragment();
    shown.forEach(app => {
        const row = document.createElement('label');
        row.className = 'app-hide-item';

        const cb = document.createElement('input');
        cb.type = 'checkbox';
        cb.checked = appHideSelected.has(app.pkg);
        cb.onchange = () => {
            if (cb.checked) appHideSelected.add(app.pkg);
            else appHideSelected.delete(app.pkg);
            appHideBadge();
            queueAppHideSave();
        };

        const txt = document.createElement('div');
        txt.className = 'app-text';
        const label = document.createElement('div');
        label.className = 'app-label';
        label.textContent = app.label;
        const pkg = document.createElement('div');
        pkg.className = 'app-pkg';
        pkg.textContent = app.pkg + (app.uid === null || app.uid === undefined ? '' : ` · ${app.uid}`);
        txt.appendChild(label);
        txt.appendChild(pkg);

        const tags = document.createElement('div');
        tags.className = 'app-hide-tags';
        if (app.hasData) {
            const t = document.createElement('span');
            t.className = 'app-hide-tag';
            t.textContent = 'data';
            tags.appendChild(t);
        }
        if (app.hasObb) {
            const t = document.createElement('span');
            t.className = 'app-hide-tag';
            t.textContent = 'obb';
            tags.appendChild(t);
        }
        if (!app.hasData && !app.hasObb) {
            const t = document.createElement('span');
            t.className = 'app-hide-tag none';
            t.textContent = getString('app_hide_no_dir');
            tags.appendChild(t);
        }
        txt.appendChild(tags);

        row.appendChild(cb);
        row.appendChild(txt);
        frag.appendChild(row);
    });
    box.appendChild(frag);
    appHideBadge();
}

let appHideSaveTimer = null;
let appHideSaveChain = Promise.resolve(true);
let appHideDirty = false;

async function writeAppHideFile() {
    try {
        const pkgs = Array.from(appHideSelected).sort();
        const body = `#id app_hide.txt` + (pkgs.length ? '\n' + pkgs.join('\n') : '') + '\n';
        const command = `
            cat << 'nesusfsmAppHideEOF' > "${APP_HIDE_FILE}.tmp"
${body}nesusfsmAppHideEOF
            chmod 644 "${APP_HIDE_FILE}.tmp" && mv -f "${APP_HIDE_FILE}.tmp" "${APP_HIDE_FILE}"`;
        const result = await exec(command);
        if (result.errno !== 0) {
            showPrompt(getString('global_save_fail'), false);
            console.error('Failed to save app_hide.txt:', result.stderr);
            return false;
        }
        backupAfterWrite(filePaths.app_hide);
        return true;
    } catch (e) {
        console.error('Failed to save app_hide.txt:', e);
        showPrompt(getString('global_save_fail'), false);
        return false;
    }
}

// Checkbox changes are saved to app_hide.txt automatically, debounced so a
// quick series of taps produces one atomic write. The Apply button flushes any
// pending write first and then only applies this file (--apply-app-hide).
function queueAppHideSave() {
    appHideDirty = true;
    clearTimeout(appHideSaveTimer);
    appHideSaveTimer = setTimeout(() => {
        appHideSaveTimer = null;
        appHideSaveChain = appHideSaveChain.then(async () => {
            if (!appHideDirty) return true;
            appHideDirty = false;
            const ok = await writeAppHideFile();
            if (!ok) appHideDirty = true;
            return ok;
        });
    }, 250);
}

async function flushAppHideSave() {
    if (!appHideDirty && !appHideSaveTimer) return appHideSaveChain;
    clearTimeout(appHideSaveTimer);
    appHideSaveTimer = null;
    appHideSaveChain = appHideSaveChain.then(async () => {
        if (!appHideDirty) return true;
        appHideDirty = false;
        const ok = await writeAppHideFile();
        if (!ok) appHideDirty = true;
        return ok;
    });
    return appHideSaveChain;
}

async function applyAppHide() {
    const btn = document.getElementById('app-hide-apply');
    if (btn) btn.disabled = true;
    try {
        const ok = await flushAppHideSave();
        if (!ok) return;
        const panel = document.getElementById('app-hide-panel');
        if (panel?.classList.contains('open')) panel.close();
        await runNesusfsm('--apply-app-hide');
        appHideBadge();
    } finally {
        if (btn) btn.disabled = false;
    }
}

function setupAppHide() {
    const search = document.getElementById('app-hide-search');
    if (search) {
        search.placeholder = getString('app_hide_search_placeholder');
        search.addEventListener('input', renderAppHide);
    }
    document.getElementById('app-hide-rescan')?.addEventListener('click', async () => {
        await flushAppHideSave();
        await loadAppHide(true);
    });
    document.getElementById('app-hide-apply')?.addEventListener('click', applyAppHide);
    appHideBadge();
}

// Toggles box

const TOGGLE_ROWS = [
    { id: 'toggle-hide-mnts', key: 'HIDE_SUS_MNTS_NON_SU' },
    { id: 'toggle-enable-log', key: 'ENABLE_LOG' },
    { id: 'toggle-avc-spoof', key: 'ENABLE_AVC_LOG_SPOOFING' },
];

async function loadToggles() {
    const result = await exec(`cat "${basePath}/${filePaths.config}" 2>/dev/null`);
    const content = result.errno === 0 ? result.stdout : '';
    TOGGLE_ROWS.forEach(({ id, key }) => {
        const match = content.match(new RegExp(`^${key}=(.*)$`, 'm'));
        const value = match ? match[1].trim() : '0';
        const row = document.getElementById(id);
        row.querySelector('md-switch').selected = value === '1';
    });
}

async function saveToggles() {
    const values = {};
    TOGGLE_ROWS.forEach(({ id, key }) => {
        const row = document.getElementById(id);
        values[key] = row.querySelector('md-switch').selected ? '1' : '0';
    });

    // one atomic write per key: sed -i can leave a truncated config if the
    // process dies mid-write, and this file is rewritten at every boot
    for (const [key, val] of Object.entries(values)) {
        const result = await exec(`sh ${moduleDirectory}/nesusfsm.sh --set-config ${key} ${val}`);
        if (result.errno !== 0) {
            showPrompt(getString('global_save_fail'), false);
            console.error('Failed to save toggle:', key, result.stderr);
            return;
        }
    }
    backupAfterWrite(filePaths.config);
}

function setupToggles() {
    TOGGLE_ROWS.forEach(({ id }) => {
        document.getElementById(id).querySelector('md-switch').addEventListener('change', saveToggles);
    });
    document.getElementById('apply-toggles').onclick = async () => {
        await saveToggles();
        runNesusfsm('--apply-toggles', 'early');
    };
}

async function openConfigEditor(key) {
    const fileName = filePaths[key];
    const content = await fetchText('link/PERSISTENT_DIR/' + fileName, `${basePath}/${fileName}`).catch(() => '');

    openEditor(fileName, content, async (newContent) => {
        // write to a temp file and rename: a crash mid-write must not leave a
        // truncated config behind
        const target = `${basePath}/${fileName}`;
        // a zero-byte file is indistinguishable from a crash-truncated one, so
        // --self-heal would keep restoring the old version over it
        // a config file always keeps its sentinel as the first line: that is the
        // only comment left in it, everything else moved to meta/<file>
        const name = fileName.split('/').pop();
        let body = newContent.trim();
        if (body.startsWith('#id ')) {
            body = body.split('\n').filter(l => !/^#id /.test(l)).join('\n').trim();
        }
        body = `#id ${name}` + (body ? '\n' + body : '');
        const command = `
            cat << 'nesusfsmEditorEOF' > ${target}.tmp
${body}
nesusfsmEditorEOF
            chmod 644 ${target}.tmp && mv -f ${target}.tmp ${target}`;
        const result = await exec(command);
        if (result.errno === 0) {
            backupAfterWrite(fileName);
            showPrompt(getString('global_saved', `${basePath}/${fileName}`));
        } else {
            showPrompt(getString('global_save_fail'), false);
            console.error('Failed to save file:', result.stderr);
        }
        refreshBadges();
    });
}

export function mount() {
    const container = document.getElementById('susfs-boxes');
    const togglesBox = document.getElementById('toggles-box');
    // every config file (including root-app hiding) is one small card; toggles stay last
    CONFIG_BOXES.forEach(box => container.insertBefore(buildBox(box), togglesBox));

    setupBoxActions();
    setupToggles();
    setupAppHide();
    refreshNotes();
}

const playIcon2 = `<svg xmlns="http://www.w3.org/2000/svg" height="34px" viewBox="0 -960 960 960" width="34px"><path d="M320-200v-560l440 280-440 280Z"/></svg>`;
const backupIcon2 = `<svg xmlns="http://www.w3.org/2000/svg" height="24px" viewBox="0 -960 960 960" width="24px"><path d="M440-320v-326L336-542l-56-58 200-200 200 200-56 58-104-104v326h-80ZM240-160q-33 0-56.5-23.5T160-240v-120h80v120h480v-120h80v120q0 33-23.5 56.5T720-160H240Z"/></svg>`;

function restoreFabIcons() {
    const actionIcon = document.querySelector('#action-btn md-icon');
    const backupIcon = document.querySelector('#force-update-btn md-icon');
    if (actionIcon) actionIcon.innerHTML = playIcon2;
    if (backupIcon) backupIcon.innerHTML = backupIcon2;
}

export function onShow() {
    const logFab = document.getElementById('userhub-log-fab');
    logFab?.classList.remove('show');
    updateUIVisibility();
    restoreFabIcons();
    const actionBtn = document.getElementById('action-btn');
    const forceUpdateButton = document.getElementById('force-update-btn');
    actionBtn.onclick = () => runNesusfsm('--reload');
    forceUpdateButton.onclick = () => runNesusfsm('--backup', 'webui:fab');
    refreshBadges();
    loadToggles();
}

export function onHide() {
    if (appHideSaveTimer) flushAppHideSave();
    const panel = document.getElementById('app-hide-panel');
    if (panel?.classList.contains('open')) panel.close();
    document.querySelectorAll('.fab-container').forEach(c => c.classList.remove('show', 'inTerminal'));
    document.getElementById('save-btn')?.classList.remove('show');
    document.getElementById('line-wrap-btn')?.classList.remove('show');
}
