import { exec } from 'kernelsu-alt';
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
        document.getElementById(`edit-${box.key}`).onclick = () => openConfigEditor(box.key);
        document.getElementById(`apply-${box.key}`).onclick = () => runNesusfsm(applyFlags[box.key]);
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
    const path = await FileSelector.getFilePath('txt');
    if (!path) return;
    runNesusfsm(applyFlags[key], path);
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
    CONFIG_BOXES.forEach(box => container.insertBefore(buildBox(box), togglesBox));

    setupBoxActions();
    setupToggles();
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
    document.querySelectorAll('.fab-container').forEach(c => c.classList.remove('show', 'inTerminal'));
    document.getElementById('save-btn')?.classList.remove('show');
    document.getElementById('line-wrap-btn')?.classList.remove('show');
}
