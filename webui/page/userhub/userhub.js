import { exec, spawn } from 'kernelsu-alt';
import { showPrompt, basePath, moduleDirectory, runNesusfsm, updateUIVisibility, formatBracketLine, backupAfterWrite } from '../../utils/util.js';
import { getString } from '../../utils/language.js';
import { openEditor } from '../../utils/lazyEditor.js';
import { FileSelector } from '../../utils/file_selector.js';

const scriptsDir = `${basePath}/scripts`;

const pencilIcon = `<svg xmlns="http://www.w3.org/2000/svg" height="20px" viewBox="0 -960 960 960" width="20px"><path d="M200-200h57l391-391-57-57-391 391v57Zm-80 80v-170l528-527q12-11 26.5-17t30.5-6q16 0 31 6t26 18l55 56q12 11 17.5 26t5.5 30q0 16-5.5 30.5T817-647L290-120H120Z"/></svg>`;
const playIcon = `<svg xmlns="http://www.w3.org/2000/svg" height="20px" viewBox="0 -960 960 960" width="20px"><path d="M320-200v-560l440 280-440 280Z"/></svg>`;
const trashIcon = `<svg xmlns="http://www.w3.org/2000/svg" height="20px" viewBox="0 -960 960 960" width="20px"><path d="M280-120q-33 0-56.5-23.5T200-200v-520h-40v-80h200v-40h240v40h200v80h-40v520q0 33-23.5 56.5T680-120H280Zm400-600H280v520h400v-520ZM360-280h80v-360h-80v360Zm160 0h80v-360h-80v360ZM280-720v520-520Z"/></svg>`;
const infoIcon = `<svg xmlns="http://www.w3.org/2000/svg" height="20px" viewBox="0 -960 960 960" width="20px"><path d="M370-80l-16-128q-13-5-24.5-12T307-235l-119 50L78-375l103-78q-1-7-1-13.5v-27q0-6.5 1-13.5L78-585l110-190 119 50q11-8 23-15t24-12l16-128h220l16 128q13 5 24.5 12t22.5 15l119-50 110 190-103 78q1 7 1 13.5v27q0 6.5-2 13.5l103 78-110 190-118-50q-11 8-23 15t-24 12L590-80H370Zm112-260q58 0 99-41t41-99q0-58-41-99t-99-41q-59 0-99.5 41T342-480q0 58 40.5 99t99.5 41Z"/></svg>`
const logIcon = `<svg xmlns="http://www.w3.org/2000/svg" height="20px" viewBox="0 -960 960 960" width="20px"><path d="M280-280h280v-80H280v80Zm0-160h400v-80H280v80Zm0-160h400v-80H280v80Zm-80 480q-33 0-56.5-23.5T120-200v-560q0-33 23.5-56.5T200-840h560q33 0 56.5 23.5T840-760v560q0 33-23.5 56.5T760-120H200Zm0-80h560v-560H200v560Zm0-560v560-560Z"/></svg>`;

let scriptCache = [];
let visibleScripts = [];
let postfsStateCache = {};
let bootcompletedStateCache = {};
let cronStateCache = {};
let cronLastRunCache = {};
let scriptObserver = null;
let scriptsDirty = true;
let searchQuery = '';
let activeTag = null;
let searchDebounceTimer = null;

/**
 * Persistent map of script name -> its DOM element (placeholder or the
 * fully built interactive box). Never torn down by filtering/sorting,
 * only cleared when refreshList() genuinely re-fetches from disk. This
 * is what makes search/tag filtering free instead of rebuilding every
 * visible row's heavy custom elements on every keystroke.
 * @type {Map<string, HTMLElement>}
 */
const boxElements = new Map();

const SORT_KEY = 'resusfs_userhub_sort';

/**
 * Read the persisted sort preference, defaulting to name ascending.
 * @returns {'name_asc'|'name_desc'|'enabled_first'|'modified_desc'|'modified_asc'}
 */
function getSortMode() {
    return localStorage.getItem(SORT_KEY) || 'name_asc';
}

/**
 * Order the list. Everything arrives unsorted from --scripts-json, so name and
 * mtime ordering happen here; "enabled first" keeps that order inside each
 * half, which is why it is applied last.
 * @param {object[]} scripts
 * @param {string} mode
 * @param {Record<string,string>} postfsStates
 * @param {Record<string,string>} bootcompletedStates
 * @returns {object[]}
 */
function sortScripts(scripts, mode, postfsStates, bootcompletedStates) {
    const out = [...scripts];

    switch (mode) {
        case 'name_desc':
            out.sort((a, b) => b.name.localeCompare(a.name));
            break;
        case 'modified_desc':
            out.sort((a, b) => (b.mtime || 0) - (a.mtime || 0) || a.name.localeCompare(b.name));
            break;
        case 'modified_asc':
            out.sort((a, b) => (a.mtime || 0) - (b.mtime || 0) || a.name.localeCompare(b.name));
            break;
        case 'name_asc':
        default:
            out.sort((a, b) => a.name.localeCompare(b.name));
            break;
    }

    if (mode !== 'enabled_first') return out;

    out.sort((a, b) => a.name.localeCompare(b.name));
    const isEnabled = (s) => (postfsStates[s.name] === 'on') || (bootcompletedStates[s.name] === 'on');
    return [...out.filter(isEnabled), ...out.filter(s => !isEnabled(s))];
}

/**
 * Script inventory comes from the module itself: --scripts-json returns every
 * .lua under scripts/user and the bundled dir, with its meta block and whether
 * this exact content has been approved. No header parsing in JS, one shell
 * call per refresh.
 * @returns {Promise<{scripts: object[], postfsStates: object, bootcompletedStates: object}>}
 */
async function listScripts() {
    const empty = { scripts: [], postfsStates: {}, bootcompletedStates: {} };
    const result = await exec(`sh ${moduleDirectory}/nesusfsm.sh --scripts-json`);
    if (result.errno !== 0 || !result.stdout.trim()) return empty;

    let raw;
    try { raw = JSON.parse(result.stdout); } catch { return empty; }
    if (!Array.isArray(raw)) return empty;

    const scripts = raw.map(s => ({
        name: s.file,
        path: s.path,
        scope: s.scope,
        approved: !!s.approved,
        title: (s.meta && s.meta.name) || '',
        author: (s.meta && s.meta.author) || '',
        desc: (s.meta && s.meta.desc) || '',
        scratch: (s.meta && s.meta.scratch) || 'run',
        tags: ((s.meta && s.meta.tags) || '').split(',').map(t => t.trim()).filter(Boolean),
        mtime: Number(s.mtime) || 0,
        caps: s.caps || '',
        capsStale: !!s.caps_stale,
        needs: (s.meta && s.meta.needs) || '',
    }));

    const statesFor = (flag) => {
        const m = {};
        raw.forEach(s => { if (s[flag]) m[s.file] = 'on'; });
        return m;
    };

    return {
        scripts,
        postfsStates: statesFor('postfs'),
        bootcompletedStates: statesFor('boot'),
    };
}

const postfsFile = `${basePath}/scripts_postfs.txt`;
const bootcompletedFile = `${basePath}/scripts_bootcompleted.txt`;
const cronFile = `${basePath}/scripts_cron.txt`;
const cronLogFile = `${basePath}/cron.log`;

/**
 * Read the most recent END line for every script that has ever run via
 * cron, giving last-run timestamp and exit code without parsing the
 * whole log in JS (grep + tail does the heavy lifting in the shell).
 * @returns {Promise<Record<string, {time: string, exitCode: number}>>}
 */
async function getCronLastRuns() {
    const result = await exec(`
        [ -f "${cronLogFile}" ] || exit 0
        awk '/^\\[.*\\] END /{ print }' "${cronLogFile}"
    `);
    const lastRuns = {};
    if (result.errno !== 0 || !result.stdout.trim()) return lastRuns;

    result.stdout.split('\n').forEach(line => {
        const match = line.match(/^\[(.+?)\] END (.+?) exit=(-?\d+)$/);
        if (!match) return;
        const [, time, name, exitCode] = match;
        // keep the LAST match per name (file is in append order, so later
        // lines overwrite earlier ones for the same script)
        lastRuns[name] = { time, exitCode: parseInt(exitCode, 10) };
    });
    return lastRuns;
}

/**
 * Open the shared logs terminal, filtered to just this script's
 * START/END cron entries.
 * @param {string} name
 * @returns {Promise<void>}
 */
async function viewCronLog(name) {
    const terminal = document.getElementById('logs-terminal');
    const terminalContent = document.getElementById('logs-terminal-content');
    const backButton = document.querySelector('.back-button');

    terminalContent.innerHTML = '';
    const escaped = escapeForRegex(name);
    const result = await exec(`
        awk -v name="${escaped}" '
            $0 ~ ("\\\\] START " name "$") { printing=1 }
            printing { print }
            $0 ~ ("\\\\] END " name " exit=") { printing=0 }
        ' "${cronLogFile}" 2>/dev/null
    `);
    const lines = result.errno === 0 ? result.stdout.split('\n').filter(Boolean) : [];

    renderCronLogLines(terminalContent, lines);

    terminal.open();
    backButton.onclick = () => terminal.close();

    const clearBtn = document.getElementById('clear-logs-btn');
    if (clearBtn) {
        clearBtn.onclick = async () => {
            await exec(`: > "${cronLogFile}"`);
            viewCronLog(name);
        };
    }
}

/**
 * Render cron.log lines with logcat-style coloring: timestamp dimmed,
 * START in blue, END in green/red based on exit code.
 * @param {HTMLElement} container
 * @param {string[]} lines
 * @returns {void}
 */
function renderCronLogLines(container, lines) {
    if (lines.length === 0) {
        const p = document.createElement('p');
        p.className = 'action-terminal-output';
        p.textContent = getString('userhub_no_cron_log');
        container.appendChild(p);
        return;
    }

    lines.forEach(line => {
        const p = document.createElement('p');
        p.className = 'action-terminal-output';

        const match = line.match(/^\[(.+?)\] (START|END) (\S+)(.*)$/);
        if (!match) {
            p.innerHTML = formatBracketLine(line);
            container.appendChild(p);
            return;
        }

        const [, time, kind, name, rest] = match;
        const exitMatch = rest.match(/exit=(-?\d+)/);
        const isFailed = exitMatch && parseInt(exitMatch[1], 10) !== 0;
        const kindClass = kind === 'START' ? 'cron-log-start' : (isFailed ? 'cron-log-end-fail' : 'cron-log-end-ok');

        p.innerHTML = `
            <span class="log-time">[${time}]</span>
            <span class="${kindClass}">${kind}</span>
            <span class="cron-log-script-name">${name}</span>
            <span>${rest}</span>
        `;
        container.appendChild(p);
    });
}

/**
 * Open the shared logs terminal showing the entire cron.log, every
 * script's runs, unfiltered.
 * @returns {Promise<void>}
 */
async function viewFullCronLog() {
    const terminal = document.getElementById('logs-terminal');
    const terminalContent = document.getElementById('logs-terminal-content');
    const backButton = document.querySelector('.back-button');

    terminalContent.innerHTML = '';
    const result = await exec(`cat "${cronLogFile}" 2>/dev/null`);
    const lines = result.errno === 0 ? result.stdout.split('\n').filter(Boolean) : [];

    renderCronLogLines(terminalContent, lines);

    terminal.open();
    backButton.onclick = () => terminal.close();

    const clearBtn = document.getElementById('clear-logs-btn');
    if (clearBtn) {
        clearBtn.onclick = async () => {
            await exec(`: > "${cronLogFile}"`);
            viewFullCronLog();
        };
    }
}

/**
 * Read every script's current cron schedule, if any. Presence in the
 * file means scheduled, absence means not scheduled.
 * @returns {Promise<Record<string, string>>} name -> cron expression
 */
async function getCronStates() {
    const result = await exec(`cat "${cronFile}" 2>/dev/null`);
    const states = {};
    if (result.errno !== 0) return states;
    result.stdout.split('\n').forEach(rawLine => {
        const line = rawLine.trim();
        if (!line) return;
        const parts = line.split(' ');
        if (parts.length < 6) return;
        states[parts.slice(5).join(' ')] = parts.slice(0, 5).join(' ');
    });
    return states;
}

/**
 * Set or clear a script's cron schedule. Empty expr removes it.
 * @param {string} name
 * @param {string} expr
 * @returns {Promise<void>}
 */
async function setCronEntry(name, expr) {
    const escaped = escapeForRegex(name);
    const command = expr
        ? `touch "${cronFile}"; sed -i "/ ${escaped}$/d" "${cronFile}" 2>/dev/null; echo "${expr} ${name}" >> "${cronFile}"`
        : `sed -i "/ ${escaped}$/d" "${cronFile}" 2>/dev/null`;
    await exec(command);
    await exec(`sh ${moduleDirectory}/nesusfsm.sh --sync-cron-scripts`);
}

/**
 * Turn a friendly interval choice + value into a real cron expression.
 * @param {'off'|'minutes'|'hours'|'daily'} type
 * @param {string} value - number for minutes/hours, "HH:MM" for daily
 * @returns {string} cron expression, or '' if type is 'off'
 */
function buildCronExpr(type, value) {
    if (type === 'minutes') {
        const n = Math.min(59, Math.max(1, parseInt(value, 10) || 1));
        return `*/${n} * * * *`;
    }
    if (type === 'hours') {
        const n = Math.min(23, Math.max(1, parseInt(value, 10) || 1));
        return `0 */${n} * * *`;
    }
    if (type === 'daily') {
        const [h, m] = (value || '03:00').split(':');
        return `${parseInt(m, 10) || 0} ${parseInt(h, 10) || 0} * * *`;
    }
    return '';
}

/**
 * Parse a cron expression back into a friendly type + value, for
 * populating the controls when a row is rendered. Falls back to
 * "minutes" mode showing the raw expression if it doesn't match any
 * known simple pattern (e.g. hand-edited complex cron).
 * @param {string} expr
 * @returns {{type: 'off'|'minutes'|'hours'|'daily', value: string}}
 */
function parseCronExpr(expr) {
    if (!expr) return { type: 'off', value: '' };
    const everyMin = expr.match(/^\*\/(\d+) \* \* \* \*$/);
    if (everyMin) return { type: 'minutes', value: everyMin[1] };
    const everyHour = expr.match(/^0 \*\/(\d+) \* \* \*$/);
    if (everyHour) return { type: 'hours', value: everyHour[1] };
    const daily = expr.match(/^(\d+) (\d+) \* \* \*$/);
    if (daily) return { type: 'daily', value: `${daily[2].padStart(2, '0')}:${daily[1].padStart(2, '0')}` };
    return { type: 'minutes', value: expr };
}

function escapeForRegex(str) {
    return str.replace(/[.*[\]^$\\]/g, '\\$&');
}

/**
 * Rewrite one field of a script's meta{} block through the shell, which owns
 * the string-aware parser and the atomic write. The value travels as its own
 * argv entry, so spaces, quotes and commas are never re-parsed by a shell.
 * @param {string} name
 * @param {string} key
 * @param {string} value
 * @returns {Promise<boolean>}
 */
function setScriptMeta(name, key, value) {
    return new Promise((resolve) => {
        const child = spawn("sh", [`${moduleDirectory}/nesusfsm.sh`, "--set-script-meta", `${scriptsDir}/user/${name}`, key, value]);
        child.on('exit', (code) => resolve(code === 0));
        child.on('error', () => resolve(false));
    });
}

/**
 * Toggle a script's state for a stage. Rewrites its existing line in
 * place (bare <-> "!"-prefixed) to preserve file position; only appends
 * a new line if the script has never appeared in this stage file before.
 * @param {string} name
 * @param {string} stageFile
 * @param {boolean} enabled
 * @returns {Promise<void>}
 */
async function setScriptStage(name, stageFile, enabled) {
    const escaped = escapeForRegex(name);
        const command = `
touch "${stageFile}"
if grep -qE "^!?${escaped}$" "${stageFile}" 2>/dev/null; then
    if ${enabled}; then
        sed -i "s/^!\\{0,1\\}${escaped}$/${name}/" "${stageFile}"
    else
        sed -i "/^!\\{0,1\\}${escaped}$/d" "${stageFile}"
    fi
elif ${enabled}; then
    echo "${name}" >> "${stageFile}"
fi
    `;
    await exec(command);
}

/**
 * Apply an already-known stage state to its switch: grays out and
 * disables the switch entirely when the stage file has it "!"-prefixed,
 * otherwise wires the switch normally.
 * @param {HTMLElement} switchEl
 * @param {HTMLElement} itemEl
 * @param {string} name
 * @param {string} stageFile
 * @param {'on'|'off'|'disabled'} state
 * @returns {Promise<void>}
 */
async function applyStageState(switchEl, itemEl, name, stageFile, state) {
    if (state === 'disabled') {
        switchEl.selected = false;
        switchEl.disabled = true;
        itemEl?.classList.add('stage-disabled');
        return;
    }

    switchEl.disabled = false;
    itemEl?.classList.remove('stage-disabled');

    let suppressNext = true;

    switchEl.addEventListener('change', () => {
        if (suppressNext) {
            suppressNext = false;
            return;
        }
        setScriptStage(name, stageFile, switchEl.selected);
    });

    switchEl.selected = state === 'on';

    await Promise.resolve();
    await Promise.resolve();
    suppressNext = false;
}

/**
 * Run a script. A user script only runs once this exact content was approved,
 * and after the groups it declares were ticked: the first attempt (or the first
 * one after the file changed) shows the static review plus one switch per
 * group, with the lines that would use it.
 * @param {object} script
 */
async function runScriptCard(script) {
    if (script.scope !== 'bundled' && (!script.approved || script.capsStale || missingCaps(script).length)) {
        const ok = await reviewAndConsent(script, { approve: !script.approved });
        if (!ok) return;
    }
    return runNesusfsm('--run-script', script.path);
}

/**
 * One dialog for "may I look at this and let it run": the static report, the
 * capability groups that matter for it, and one switch per group. Approving and
 * granting happen together because the user is looking at one screen, but
 * nothing is granted that was not ticked, and cancelling changes nothing at all.
 * @param {object} script
 * @param {{approve?: boolean}} opts
 * @returns {Promise<boolean>}
 */
async function reviewAndConsent(script, opts = {}) {
    const { text, data } = await reviewScript(script);
    const granted = capsOf(script);
    return new Promise((resolve) => {
        showReviewDialog(script, text, { data, granted, choose: true }, async (selected) => {
            let ok = true;
            if (opts.approve && !script.approved) {
                const res = await exec(`sh ${moduleDirectory}/nesusfsm.sh --approve "${script.path}"`);
                if (res.errno !== 0) {
                    showPrompt(getString('userhub_approve_failed'), false);
                    resolve(false);
                    return;
                }
                script.approved = true;
            }
            const wanted = ['read'].concat(CAP_KEYS.filter(k => selected.includes(k)));
            const before = ['read'].concat(granted.filter(c => CAP_KEYS.includes(c)));
            if (wanted.join(',') !== before.join(',')) {
                if (!(await setScriptCaps(script.path, wanted))) ok = false;
                script.caps = wanted.join(',');
                script.capsStale = false;
            }
            markScriptsDirty();
            resolve(ok);
        }, () => resolve(false));
    });
}

/**
 * The static report, twice: as text for the reader, as JSON so the dialog can
 * build one row per capability group instead of asking one blanket question.
 * @param {object} script
 * @returns {Promise<{text: string, data: object|null}>}
 */
async function reviewScript(script) {
    const [plain, json] = await Promise.all([
        exec(`sh ${moduleDirectory}/nesusfsm.sh --review "${script.path}"`),
        exec(`sh ${moduleDirectory}/nesusfsm.sh --review "${script.path}" --json`),
    ]);
    let data = null;
    try {
        data = JSON.parse(json.stdout || 'null');
    } catch (err) {
        console.warn('review json unreadable:', err);
    }
    return { text: (plain.stdout || '') + (plain.stderr || ''), data };
}

/**
 * The groups worth a row in the consent dialog: what the script declared, what
 * it actually uses, and what the user already allowed. Unknown names get a row
 * too - a script asking for a group this core does not have must not fail
 * silently on the first boot.
 * @param {object|null} data review json
 * @param {string[]} granted
 * @returns {Array<object>}
 */
function consentRows(data, granted) {
    const used = new Map();
    ((data && data.groups) || []).forEach(g => {
        if (g.group && g.group !== 'read') used.set(g.group, g);
    });
    const declared = String((data && data.needs) || '').split(',').filter(Boolean);
    const order = [];
    [...CAP_KEYS, ...declared, ...used.keys()].forEach(k => {
        if (!order.includes(k)) order.push(k);
    });
    return order.map(key => {
        const info = used.get(key) || null;
        return {
            key,
            known: CAP_KEYS.includes(key),
            used: !!info,
            declared: declared.includes(key),
            granted: granted.includes(key),
            risk: (info && info.risk) || CAP_RISK[key] || 'high',
            lines: (info && info.lines) || [],
            calls: (info && info.calls) || '',
            name: (info && info.name) || key,
        };
    }).filter(r => (r.known && (r.declared || r.used || r.granted)) || (!r.known && r.declared));
}

/**
 * Modal with the review report. A row per capability group, each with its
 * weight and the lines that use it; the confirm button hands back the groups
 * that are still switched on.
 * @param {object} script
 * @param {string} report
 * @param {{data?: object|null, granted?: string[], choose?: boolean}} opts
 * @param {Function} onConfirm receives the ticked group names
 * @param {Function} [onCancel]
 */
function showReviewDialog(script, report, opts, onConfirm, onCancel) {
    const data = opts && opts.data;
    const granted = (opts && opts.granted) || [];
    const rows = (opts && opts.choose) ? consentRows(data, granted) : [];
    const risk = (data && data.risk) || 'none';

    const overlay = document.createElement('div');
    overlay.className = 'review-overlay';
    overlay.innerHTML = `
        <div class="review-dialog">
            <h2>${getString('userhub_review_title', script.name)}</h2>
            <p class="review-hint">${getString('userhub_review_hint')}</p>
            ${data ? `<p class="review-risk">${getString('caps_review_risk', getString(RISK_KEY[risk] || 'caps_risk_low'))}</p>` : ''}
            ${rows.length ? `
            <div class="review-caps">
                <p class="review-caps-title">${getString('caps_consent_title')}</p>
                ${rows.map(r => consentRowHtml(r)).join('')}
                <p class="review-caps-hint">${getString('caps_choose_hint')}</p>
            </div>` : ''}
            <pre class="review-body"></pre>
            <div class="review-actions">
                <md-outlined-button class="review-cancel">${getString('global_cancel')}</md-outlined-button>
                <md-filled-button class="review-ok">${getString('userhub_review_confirm')}</md-filled-button>
            </div>
        </div>`;
    overlay.querySelector('.review-body').textContent = report;
    overlay.querySelector('.review-cancel').onclick = () => {
        overlay.remove();
        if (onCancel) onCancel();
    };
    overlay.querySelector('.review-ok').onclick = () => {
        const picked = [...overlay.querySelectorAll('input.cap-consent:checked')].map(i => i.dataset.group);
        overlay.remove();
        onConfirm(picked);
    };
    document.body.appendChild(overlay);
}

/** One capability row inside the consent dialog. */
function consentRowHtml(row) {
    const riskText = getString('caps_risk', getString(RISK_KEY[row.risk] || 'caps_risk_high'));
    const evidence = row.lines.length
        ? getString('caps_evidence', row.lines.slice(0, 6).join(', ')) + (row.calls ? ` · ${row.calls}()` : '')
        : '';
    if (!row.known) {
        return `<div class="cap-consent-row unknown">
            <span class="cap-consent-name">${row.key}</span>
            <span class="cap-consent-note warn">${getString('caps_unknown_group', row.key)}</span>
        </div>`;
    }
    // "declared but no call found" is worth saying: a script can declare a group
    // and use it through a helper this scanner cannot see, and a user who reads
    // "no matching call" stops expecting the report to be exhaustive
    const note = row.declared
        ? (row.lines.length ? evidence : getString('caps_declared_no_call'))
        : (row.granted ? getString('caps_granted') : [getString('caps_undeclared'), evidence].filter(Boolean).join(' · '));
    // nothing is pre-ticked except what the author declared or the user already
    // allowed: a group used without being declared stays off, so the run fails
    // where it would have used it instead of quietly writing the config
    const checked = row.declared || row.granted ? 'checked' : '';
    return `<label class="cap-consent-row${row.declared ? '' : ' undeclared'}">
        <input type="checkbox" class="cap-consent" data-group="${row.key}" ${checked}>
        <span class="cap-consent-body">
            <span class="cap-consent-name">${row.name} <code>${row.key}</code>
                <span class="cap-risk risk-${row.risk}">${riskText}</span></span>
            <span class="cap-consent-note${row.declared ? '' : ' warn'}">${note}</span>
        </span>
    </label>`;
}

/**
 * Build the DOM for a single script row.
 * @param {{name: string, title: string, author: string, desc: string}} script
 * @param {'on'|'off'|'disabled'} postfsState
 * @param {'on'|'off'|'disabled'} bootcompletedState
 * @returns {HTMLElement}
 */
function buildScriptBox(script, postfsState, bootcompletedState, cronExpr, lastRun) {
    const { name, title, author, desc, tags } = script;
    const regName = script.scope === 'bundled' ? `bundled:${name}` : name;
    const displayTitle = title || name;

    const el = document.createElement('div');
    el.className = 'box translucent script-box';
    el.innerHTML = `
        <div class="box-header">
            <div class="script-heading">
                <h2>${displayTitle}</h2>
                ${title ? `<span class="script-filename">${name}</span>` : ''}
                ${(script.scope !== 'bundled' && !script.approved) ? `<span class="script-untrusted">${getString('userhub_unapproved')}</span>` : ''}
                ${script.capsStale ? `<span class="script-untrusted">${getString('userhub_caps_stale')}</span>` : ''}
                ${missingCaps(script).length ? `<span class="script-untrusted">${getString('userhub_missing_caps', missingCaps(script).join(', '))}</span>` : ''}
            </div>
        </div>
        ${(author || desc) ? `
        <p class="script-meta">
            ${author ? `<span class="script-author">${getString('userhub_by_author', author)}</span>` : ''}
            ${author && desc ? ' &middot; ' : ''}
            ${desc ? `<span class="script-desc">${desc}</span>` : ''}
        </p>` : ''}
        ${(tags && tags.length) ? `
        <div class="script-tags">
            ${tags.map(t => `<span class="script-tag-chip">${t}</span>`).join('')}
        </div>` : ''}
        <div class="stage-toggle-row">
            <div class="stage-toggle-item">
                <span>${getString('userhub_stage_postfs')}</span>
                <md-switch icons class="toggle-postfs"></md-switch>
            </div>
            <div class="stage-toggle-item">
                <span>${getString('userhub_stage_bootcompleted')}</span>
                <md-switch icons class="toggle-bootcompleted"></md-switch>
            </div>
        </div>
        <div class="cron-row">
            <span>${getString('userhub_cron_label')}</span>
            <select class="cron-type-select">
                <option value="off">${getString('userhub_cron_off')}</option>
                <option value="minutes">${getString('userhub_cron_every_minutes')}</option>
                <option value="hours">${getString('userhub_cron_every_hours')}</option>
                <option value="daily">${getString('userhub_cron_daily')}</option>
            </select>
            <input type="number" class="cron-value-number" min="1" style="display:none;">
            <input type="time" class="cron-value-time" style="display:none;">
        </div>
        ${lastRun ? `
        <p class="cron-last-run ${lastRun.exitCode === 0 ? 'cron-last-run-ok' : 'cron-last-run-fail'}">
            ${getString('userhub_last_run', lastRun.time, String(lastRun.exitCode))}
        </p>` : ''}
        <div class="box-actions">
            <md-outlined-icon-button class="script-tags-btn" title="${getString('userhub_script_info')}">
                <md-icon>${infoIcon}</md-icon>
            </md-outlined-icon-button>
            <md-outlined-icon-button class="script-edit-btn" title="${getString('box_edit')}">
                <md-icon>${pencilIcon}</md-icon>
            </md-outlined-icon-button>
            <md-outlined-icon-button class="script-log-btn" title="${getString('userhub_view_log')}">
                <md-icon>${logIcon}</md-icon>
            </md-outlined-icon-button>
            ${script.scope === 'bundled' ? '' : `
            <md-outlined-icon-button class="script-delete-btn" title="${getString('userhub_delete')}">
                <md-icon>${trashIcon}</md-icon>
            </md-outlined-icon-button>`}
            <md-filled-button class="script-run-btn">
                <md-icon slot="icon">${playIcon}</md-icon>
                ${getString('userhub_run')}
            </md-filled-button>
        </div>
    `;

    const editBtn = el.querySelector('.script-edit-btn');
    if (editBtn) editBtn.onclick = () => openScriptEditor(name);
    el.querySelector('.script-log-btn').onclick = () => viewCronLog(name);
    // every card gets the settings entry, shipped ones included: that is where
    // the capability switches live, and on a shipped script they are shown
    // read-only instead of hidden
    el.querySelector('.script-tags-btn').onclick = () => openScriptInfo(script);
    el.querySelector('.script-run-btn').onclick = () => runScriptCard(script);
    const delBtn = el.querySelector('.script-delete-btn');
    if (delBtn) delBtn.onclick = () => deleteScript(name);

    const cronTypeSelect = el.querySelector('.cron-type-select');
    const cronNumberInput = el.querySelector('.cron-value-number');
    const cronTimeInput = el.querySelector('.cron-value-time');
    const parsed = parseCronExpr(cronExpr);

    cronTypeSelect.value = parsed.type;
    if (parsed.type === 'minutes' || parsed.type === 'hours') cronNumberInput.value = parsed.value;
    if (parsed.type === 'daily') cronTimeInput.value = parsed.value;

    /**
     * Show whichever value input matches the selected type, hide the other.
     */
    const updateVisibleInput = () => {
        const type = cronTypeSelect.value;
        cronNumberInput.style.display = (type === 'minutes' || type === 'hours') ? '' : 'none';
        cronTimeInput.style.display = (type === 'daily') ? '' : 'none';
        cronNumberInput.placeholder = type === 'hours' ? getString('userhub_cron_hours_placeholder') : getString('userhub_cron_minutes_placeholder');
    };
    updateVisibleInput();

    const saveCron = () => {
        const type = cronTypeSelect.value;
        const value = type === 'daily' ? cronTimeInput.value : cronNumberInput.value;
        const expr = buildCronExpr(type, value);
        setCronEntry(regName, expr);
    };

    cronTypeSelect.addEventListener('change', () => {
        updateVisibleInput();
        saveCron();
    });
    cronNumberInput.addEventListener('change', saveCron);
    cronTimeInput.addEventListener('change', saveCron);

    const postfsSwitch = el.querySelector('.toggle-postfs');
    const bootcompletedSwitch = el.querySelector('.toggle-bootcompleted');
    const postfsItem = postfsSwitch.closest('.stage-toggle-item');
    const bootcompletedItem = bootcompletedSwitch.closest('.stage-toggle-item');

    applyStageState(postfsSwitch, postfsItem, regName, postfsFile, postfsState);
    applyStageState(bootcompletedSwitch, bootcompletedItem, regName, bootcompletedFile, bootcompletedState);

    return el;
}

/**
 * Mark the script list as needing a real refresh next time it's shown.
 * Call this after anything that actually changes scripts on disk.
 * @returns {void}
 */
function markScriptsDirty() {
    scriptsDirty = true;
}

async function refreshList() {
    const mode = getSortMode();
    const { scripts, postfsStates, bootcompletedStates } = await listScripts();
    const cronStates = await getCronStates();
    const cronLastRuns = await getCronLastRuns();

    scriptCache = sortScripts(scripts, mode, postfsStates, bootcompletedStates);
    postfsStateCache = postfsStates;
    bootcompletedStateCache = bootcompletedStates;
    cronStateCache = cronStates;
    cronLastRunCache = cronLastRuns;

    scriptObserver?.disconnect();
    scriptObserver = null;
    boxElements.clear();
    document.getElementById('userhub-list').innerHTML = '';

    renderTagFilterBar();
    renderVisibleScripts();
}

/**
 * Check whether a script matches the current search query, matching
 * its filename, title, author, and description — never its on-disk
 * content.
 * @param {{name:string,title:string,author:string,desc:string}} script
 * @param {string} query
 * @returns {boolean}
 */
function matchesSearch(script, query) {
    const q = (query || '').trim().toLowerCase();
    if (!q) return true;
    return [script.name, script.title, script.author, script.desc, ...(script.tags || [])]
        .some(field => (field || '').toLowerCase().includes(q));
}

/**
 * Rebuild the tag filter chip row from every tag currently in
 * scriptCache (the full set, not the filtered visible subset, so
 * the bar doesn't collapse to one chip once a filter is active).
 * @returns {void}
 */
function renderTagFilterBar() {
    const bar = document.getElementById('tag-filter-bar');
    if (!bar) return;

    const allTags = new Set();
    scriptCache.forEach(s => (s.tags || []).forEach(t => allTags.add(t)));

    if (allTags.size === 0) {
        bar.style.display = 'none';
        bar.innerHTML = '';
        return;
    }
    bar.style.display = 'flex';
    bar.innerHTML = [...allTags].sort().map(tag => `
        <button class="tag-filter-chip${tag === activeTag ? ' active' : ''}" data-tag="${tag}">${tag}</button>
    `).join('');

    bar.querySelectorAll('.tag-filter-chip').forEach(chip => {
        chip.onclick = () => {
            activeTag = (activeTag === chip.dataset.tag) ? null : chip.dataset.tag;
            renderTagFilterBar();
            renderVisibleScripts();
        };
    });
}

/**
 * Re-render the list from scriptCache, filtered by the current search
 * query and tag. Never destroys already-built elements: reuses them via
 * show/hide, and reorders via appendChild (which moves an existing DOM
 * node instead of recreating it). Only genuinely new script names get a
 * new placeholder. This makes typing in search, or clicking a tag chip,
 * essentially free regardless of how many scripts are already mounted.
 * @returns {void}
 */
function renderVisibleScripts() {
    const list = document.getElementById('userhub-list');
    const empty = document.getElementById('userhub-empty');
    const emptyText = empty.querySelector('.userhub-empty-text');

    visibleScripts = scriptCache.filter(s =>
        matchesSearch(s, searchQuery) && (!activeTag || (s.tags || []).includes(activeTag))
    );

    if (visibleScripts.length === 0) {
        if (emptyText) {
            emptyText.textContent = searchQuery.trim()
                ? getString('userhub_search_empty')
                : getString('userhub_empty');
        }
        empty.style.display = 'block';
        boxElements.forEach(el => el.style.display = 'none');
        return;
    }
    empty.style.display = 'none';

    const visibleNames = new Set(visibleScripts.map(s => s.name));

    boxElements.forEach((el, name) => {
        if (!visibleNames.has(name)) el.style.display = 'none';
    });

    if (!scriptObserver) {
        scriptObserver = new IntersectionObserver((entries) => {
            entries.forEach(entry => {
                if (entry.isIntersecting) {
                    mountScriptBoxByName(entry.target.dataset.scriptName);
                    scriptObserver.unobserve(entry.target);
                }
            });
        }, { root: null, rootMargin: '150px 0px', threshold: 0 });
    }

    visibleScripts.forEach(script => {
        let el = boxElements.get(script.name);
        if (!el) {
            el = document.createElement('div');
            el.className = 'box translucent script-box script-placeholder';
            el.dataset.scriptName = script.name;
            el.innerHTML = `<h2 class="script-placeholder-title">${script.title || script.name}</h2>`;
            boxElements.set(script.name, el);
            scriptObserver.observe(el);
        }
        el.style.display = '';
        list.appendChild(el);
    });
}

/**
 * Replace a placeholder row with the real interactive box, using data
 * already cached from the last refreshList() batch fetch, no exec()
 * round-trip needed. Updates the persistent map to point at the real
 * box afterward, so future filter passes reuse it directly.
 * @param {string} name
 * @returns {void}
 */
function mountScriptBoxByName(name) {
    const el = boxElements.get(name);
    if (!el || !el.classList.contains('script-placeholder')) return;
    const script = scriptCache.find(s => s.name === name);
    if (!script) return;

    const postfsState = postfsStateCache[name] || 'off';
    const bootcompletedState = bootcompletedStateCache[name] || 'off';
    const cronExpr = cronStateCache[script.scope === 'bundled' ? `bundled:${name}` : name] || '';
    const lastRun = cronLastRunCache[name] || null;
    const box = buildScriptBox(script, postfsState, bootcompletedState, cronExpr, lastRun);
    box.dataset.scriptName = name;
    el.replaceWith(box);
    boxElements.set(name, box);
}

/**
 * Edit the meta{} block of a script: name, author, description, tags and the
 * lifetime of its private scratch area. Only the fields that changed are
 * written, so one dialog does not cost five rewrites.
 * @param {{name:string, title:string, author:string, desc:string, tags:string[], scratch:string}} script
 * @returns {void}
 */
function openScriptInfo(script) {
    const dialog = document.getElementById('script-info-dialog');
    const nameEl = document.getElementById('meta-name');
    const authorEl = document.getElementById('meta-author');
    const descEl = document.getElementById('meta-desc');
    const tagsEl = document.getElementById('meta-tags');
    const scratchEl = document.getElementById('meta-scratch');

    nameEl.value = script.title || '';
    authorEl.value = script.author || '';
    descEl.value = script.desc || '';
    tagsEl.value = (script.tags || []).join(', ');
    scratchEl.value = script.scratch || 'run';

    const haveCaps = capsOf(script);
    const capSwitches = renderCapRows(script);

    // what the author declared, and what that means right now
    const needs = String(script.needs || '').split(',').filter(Boolean);
    const needsHint = document.getElementById('caps-needs-hint');
    needsHint.textContent = needs.length
        ? getString('caps_needs', needs.join(', '))
        : getString('caps_no_needs');

    // a grant belongs to one version of the file: once it changed, the switches
    // are back on the defaults and the dialog says why, instead of looking like
    // the user's own choice
    const staleHint = document.getElementById('caps-stale-hint');
    staleHint.hidden = !script.capsStale;
    staleHint.textContent = script.capsStale ? getString('caps_stale') : '';

    // a shipped script's capabilities are part of the module: shown, not editable
    const bundled = script.scope === 'bundled';
    document.getElementById('caps-fixed-hint').hidden = !bundled;
    if (bundled) {
        Object.values(capSwitches).forEach(sw => { sw.disabled = true; });
        // and the meta block: the next update replaces the file anyway, so the
        // form is a viewer here, not an editor
        [nameEl, authorEl, descEl, tagsEl, scratchEl].forEach(field => { field.disabled = true; });
        document.getElementById('script-info-save').hidden = true;
    } else {
        [nameEl, authorEl, descEl, tagsEl, scratchEl].forEach(field => { field.disabled = false; });
        document.getElementById('script-info-save').hidden = false;
    }

    dialog.show();

    document.getElementById('script-info-cancel').onclick = () => dialog.close();

    document.getElementById('script-info-save').onclick = async () => {
        const wanted = {
            name: nameEl.value.trim(),
            author: authorEl.value.trim(),
            desc: descEl.value.trim(),
            tags: tagsEl.value.split(',').map(t => t.trim()).filter(Boolean).join(','),
            scratch: scratchEl.value,
        };
        const current = {
            name: script.title || '',
            author: script.author || '',
            desc: script.desc || '',
            tags: (script.tags || []).join(','),
            scratch: script.scratch || 'run',
        };

        const capsWanted = ['read'].concat(CAP_KEYS.filter(k => capSwitches[k].selected));
        const capsChanged = script.scope !== 'bundled'
            && capsWanted.join(',') !== ['read'].concat(haveCaps.filter(c => CAP_KEYS.includes(c))).join(',');

        dialog.close();
        let ok = true;
        for (const key of Object.keys(wanted)) {
            if (String(current[key]) === String(wanted[key])) continue;
            if (!(await setScriptMeta(script.name, key, wanted[key]))) ok = false;
        }
        if (capsChanged && !(await setScriptCaps(script.path, capsWanted))) ok = false;
        if (ok) {
            showPrompt(getString('global_saved', script.name));
        } else {
            showPrompt(getString('global_save_fail'), false);
        }
        deferredRefresh();
    };
}

/**
 * Fill the capability section of the info dialog: one switch per group, with a
 * note saying whether the author asked for it. A group the author did not ask
 * for can still be switched on, it is just labelled as the user's own decision.
 * @param {object} script
 * @returns {Record<string, Element>} switches by group name
 */
function renderCapRows(script) {
    const host = document.getElementById('caps-rows');
    const have = capsOf(script);
    const needs = String(script.needs || '').split(',').filter(Boolean);
    host.innerHTML = '';
    const switches = {};
    CAP_KEYS.forEach(key => {
        const wanted = needs.includes(key);
        const row = document.createElement('div');
        row.className = 'caps-row';
        row.innerHTML = `
            <span class="caps-label">${getString(CAP_LABEL[key])}
                <span class="caps-note${wanted ? '' : ' muted'}">${getString(wanted ? 'caps_author_wants' : 'caps_author_unwanted')}</span>
            </span>
            <md-switch icons id="cap-${key}"></md-switch>`;
        host.appendChild(row);
        const sw = row.querySelector('md-switch');
        sw.selected = have.includes(key);
        switches[key] = sw;
    });
    return switches;
}

async function openScriptEditor(name) {
    // the path comes from --scripts-json. Rebuilding `${scriptsDir}/user/${name}`
    // is how a card whose file lives somewhere else opened an empty editor: the
    // cat failed, the fallback template was shown, and it looked like the script
    // was blank.
    const cached = scriptCache.find(s => s.name === name);
    const path = cached && cached.path ? cached.path : `${scriptsDir}/user/${name}`;
    const wasApproved = !!(cached && cached.approved);
    const result = await exec(`cat "${path}" 2>/dev/null`);
    if (result.errno !== 0) {
        showPrompt(`No file at ${path}`, false);
        return;
    }
    const content = result.stdout || '';

    const fallback = [
        `-- ${name}`,
        `meta{ name = "${luaEsc(name.replace(/\.lua$/, ''))}", scratch = "run", core = ">=1.1.0.0" }`,
        'require_core(">=1.1.0.0")',
        '',
        'local function main()',
        'end',
        '',
        'main()',
        '',
    ].join('\n');

    openEditor(name, content, async (newContent) => {
        // temp file + rename, same reason as the config editor
        const command = `
            cat << 'nesusfsmScriptEOF' > ${path}.tmp
${newContent.trim() || fallback}
nesusfsmScriptEOF
            chmod 644 ${path}.tmp && mv -f ${path}.tmp ${path}`;
        const saveResult = await exec(command);
        if (saveResult.errno === 0) {
            backupAfterWrite(name);
            markScriptsDirty();
            const shipped = cached && cached.scope === 'bundled';
            if (shipped) {
                showPrompt(getString('userhub_shipped_saved', path));
            } else {
                showPrompt(wasApproved ? getString('userhub_approval_revoked') : getString('global_saved', path));
            }
        } else {
            showPrompt(getString('global_save_fail'), false);
            console.error('Failed to save script:', saveResult.stderr);
        }
        deferredRefresh();
    });
}

async function deleteScript(name) {
    if (!confirm(getString('userhub_confirm_delete', name))) return;
    const result = await exec(`rm -f "${scriptsDir}/user/${name}"`);
    if (result.errno === 0) {
        showPrompt(getString('userhub_deleted', name));
    } else {
        showPrompt(getString('global_save_fail'), false);
    }
    deferredRefresh();
}

/** Escape a value for a Lua double-quoted string (the template is code). */
function luaEsc(value) {
    return String(value).replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/[\r\n\t]+/g, ' ');
}

/**
 * Allow or revoke capability groups for one script. The path is passed, not the
 * name: the shell side decides whether a path may be changed at all (a shipped
 * script may not), and the record it writes is bound to the file's md5.
 * @param {string} path
 * @param {string[]} caps
 * @returns {Promise<boolean>}
 */
function setScriptCaps(path, caps) {
    return new Promise((resolve) => {
        const child = spawn("sh", [`${moduleDirectory}/nesusfsm.sh`, "--set-script-caps", path, caps.join(',')]);
        child.on('exit', (code) => resolve(code === 0));
        child.on('error', () => resolve(false));
    });
}

/** Capability groups the user can switch, in display order. */
const CAP_KEYS = ['kernel', 'config', 'files'];

/** Which i18n string labels each group. */
const CAP_LABEL = { kernel: 'cap_kernel', config: 'cap_config', files: 'cap_files' };

/**
 * How bad each group is, mirroring the review: kernel is what the module is for,
 * config outlives the run, files deletes what the user cannot get back.
 * @type {Record<string, string>}
 */
const CAP_RISK = { kernel: 'low', config: 'medium', files: 'high' };

/** review risk word -> i18n key */
const RISK_KEY = { low: 'caps_risk_low', medium: 'caps_risk_medium', high: 'caps_risk_high' };

/**
 * @param {object} script
 * @returns {string[]} capabilities this script is allowed to use right now
 */
function capsOf(script) {
    return String(script.caps || '').split(',').filter(Boolean);
}

/**
 * Capabilities the script says it cannot work without but that are switched
 * off. A non-empty result means it will refuse to run.
 * @param {object} script
 * @returns {string[]}
 */
function missingCaps(script) {
    const have = capsOf(script);
    return String(script.needs || '').split(',').filter(Boolean).filter(c => !have.includes(c));
}

async function createScript() {
    const dialog = document.getElementById('new-script-dialog');
    const input = document.getElementById('new-script-name');
    const descInput = document.getElementById('new-script-desc');
    const scratchSelect = document.getElementById('new-script-scratch');
    input.value = '';
    descInput.value = '';
    scratchSelect.value = 'run';
    input.setAttribute('label', getString('userhub_script_name'));
    dialog.show();

    const createBtn = document.getElementById('new-script-create');
    const cancelBtn = document.getElementById('new-script-cancel');

    createBtn.onclick = async () => {
        let name = input.value.trim();
        if (!name) return;
        if (!name.endsWith('.lua')) name += '.lua';
        if (!/^[a-zA-Z0-9_.-]+$/.test(name)) {
            showPrompt(getString('userhub_invalid_name'), false);
            return;
        }

        const path = `${scriptsDir}/user/${name}`;
        const exists = await exec(`[ -f "${path}" ]`);
        if (exists.errno === 0) {
            showPrompt(getString('userhub_already_exists', name), false);
            return;
        }

        const label = name.replace(/\.lua$/, '');
        const desc = descInput.value.trim();
        const scratch = scratchSelect.value;
        const template = [
            '-- core 提供 get/read/apply/add/hide_* 等函数，没有 io/os/require',
            `meta{ name = "${luaEsc(label)}", desc = "${luaEsc(desc)}", scratch = "${luaEsc(scratch)}", core = ">=1.1.0.0" }`,
            'require_core(">=1.1.0.0")',
            '',
            'local function main()',
            '    -- 例：apply("add_sus_path", "/data/recovery")',
            '    log("hello from " .. core.id)',
            'end',
            '',
            'main()',
            '',
        ].join('\n');
        await exec(`cat > "${path}" <<'NESU_EOF'\n${template}NESU_EOF\nchmod 644 "${path}"`);
        markScriptsDirty();
        dialog.close();
        refreshList();
        openScriptEditor(name);
    };
    cancelBtn.onclick = () => dialog.close();
}

async function importScript() {
    const path = await FileSelector.getFilePath('lua');
    if (!path) return;
    const name = path.split('/').pop();
    if (!name.toLowerCase().endsWith('.lua')) {
        showPrompt(getString('userhub_import_lua_only'), false);
        return;
    }
    const dest = `${scriptsDir}/user/${name}`;
    const result = await exec(`cp "${path}" "${dest}" && chmod 644 "${dest}"`);
    if (result.errno !== 0) {
        showPrompt(getString('global_save_fail'), false);
        return;
    }
    showPrompt(getString('userhub_imported', name));
    deferredRefresh();

    // importing is not trusting: show what the file can do, which groups it asks
    // for, and how bad each of those is - then let the user tick them. cancelling
    // keeps the file, it just never runs.
    const list = await exec(`sh ${moduleDirectory}/nesusfsm.sh --scripts-json`);
    let imported = { name, path: dest, scope: 'user', approved: false, caps: 'read,kernel', capsStale: false, needs: '' };
    try {
        const found = JSON.parse(list.stdout || '[]').find(x => x.file === name);
        if (found) {
            imported = {
                name,
                path: found.path || dest,
                scope: 'user',
                approved: false,
                caps: found.caps || 'read,kernel',
                capsStale: !!found.caps_stale,
                needs: (found.meta && found.meta.needs) || '',
            };
        }
    } catch (err) {
        console.warn('could not read the imported script metadata:', err);
    }
    await reviewAndConsent(imported, { approve: true });
    deferredRefresh();
}

export function mount() {
    const sortBtn = document.getElementById('sort-btn');
    const sortDialog = document.getElementById('sort-dialog');
    const closeBtn = sortDialog.querySelector('.close-btn');
    const radios = sortDialog.querySelectorAll('md-radio');

    sortBtn.onclick = () => {
        radios.forEach(r => r.checked = r.value === getSortMode());
        sortDialog.show();
    };
    closeBtn.onclick = () => sortDialog.close();

    radios.forEach(radio => {
        radio.addEventListener('change', () => {
            if (!radio.checked) return;
            localStorage.setItem(SORT_KEY, radio.value);
            deferredRefresh();
        });
    });

    const header = document.querySelector('.header');
    const searchBtn = document.getElementById('search-btn');
    const searchBackBtn = document.getElementById('search-back-btn');
    const searchClearBtn = document.getElementById('search-clear-btn');
    const searchInput = document.getElementById('search-input');
    searchInput.placeholder = getString('userhub_search_placeholder');

    searchBtn.onclick = () => {
        header.classList.add('search-active');
        searchInput.focus();
    };
    searchBackBtn.onclick = () => {
        header.classList.remove('search-active');
        searchInput.value = '';
        searchQuery = '';
        renderVisibleScripts();
    };
    searchClearBtn.onclick = () => {
        searchInput.value = '';
        searchQuery = '';
        renderVisibleScripts();
        searchInput.focus();
    };
    searchInput.oninput = () => {
        searchQuery = searchInput.value;
        clearTimeout(searchDebounceTimer);
        searchDebounceTimer = setTimeout(() => renderVisibleScripts(), 120);
    };

    const list = document.getElementById('userhub-list');
    if (!document.getElementById('tag-filter-bar')) {
        const bar = document.createElement('div');
        bar.id = 'tag-filter-bar';
        bar.className = 'tag-filter-bar';
        list.parentNode.insertBefore(bar, list);
    }
}

function deferredRefresh() {
    const loading = document.getElementById('userhub-loading');
    if (loading) loading.style.display = 'flex';

    requestAnimationFrame(() => {
        setTimeout(async () => {
            await refreshList();
            if (loading) loading.style.display = 'none';
        }, 0);
    });
}

const plusIcon = `<svg xmlns="http://www.w3.org/2000/svg" height="34px" viewBox="0 -960 960 960" width="34px"><path d="M440-440H200v-80h240v-240h80v240h240v80H520v240h-80v-240Z"/></svg>`;
const importIcon = `<svg xmlns="http://www.w3.org/2000/svg" height="24px" viewBox="0 -960 960 960" width="24px"><path d="M480-337 287-530l43-43 120 120v-307h60v307l120-120 43 43-193 193ZM220-160q-24 0-42-18t-18-42v-143h60v143h520v-143h60v143q0 24-18 42t-42 18H220Z"/></svg>`;

/**
 * The two FABs on this page are shared with the other tabs, so their glyph and
 * title are set here: plus = new script, import = pick a file.
 * @returns {void}
 */
function setFabIcons() {
    const actionIcon = document.querySelector('#action-btn md-icon');
    const forceUpdateIcon = document.querySelector('#force-update-btn md-icon');
    if (actionIcon) actionIcon.innerHTML = plusIcon;
    if (forceUpdateIcon) forceUpdateIcon.innerHTML = importIcon;
    document.getElementById('action-btn')?.setAttribute('title', getString('userhub_new_script'));
    document.getElementById('force-update-btn')?.setAttribute('title', getString('userhub_import_script'));
}

export function onShow() {
    updateUIVisibility();
    setFabIcons();
    const actionBtn = document.getElementById('action-btn');
    const forceUpdateButton = document.getElementById('force-update-btn');
    actionBtn.onclick = () => createScript();
    forceUpdateButton.onclick = () => importScript();

    const logFab = document.getElementById('userhub-log-fab');
    if (logFab) logFab.onclick = () => viewFullCronLog();

    if (!scriptsDirty) return;
    scriptsDirty = false;
    deferredRefresh();
}

export function onHide() {
    document.querySelectorAll('.fab-container').forEach(c => c.classList.remove('show', 'inTerminal'));
    document.getElementById('save-btn')?.classList.remove('show');
    document.getElementById('line-wrap-btn')?.classList.remove('show');

    document.querySelector('.header')?.classList.remove('search-active');
    const searchInput = document.getElementById('search-input');
    if (searchInput) searchInput.value = '';
    searchQuery = '';
}
