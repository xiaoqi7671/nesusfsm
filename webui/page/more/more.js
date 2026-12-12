import { exec } from 'kernelsu-alt';
import { showPrompt, linkRedirect, updateUIVisibility, moduleDirectory, basePath, escapeHtml } from '../../utils/util.js';
import { getString } from '../../utils/language.js';
import { setupDocsMenu } from '../../utils/docs.js';
import { formatCapturedLogs, capturedLogs, clearCapturedLogs } from '../../utils/log_catcher.js';

let languageMenuListener = false;
/**
 * Open language menu overlay
 * @returns {void}
 * @see controlPanelEventlistener
 */
function openLanguageMenu() {
    const languageOverlay = document.getElementById('language-overlay');

    // Open menu
    languageOverlay.show();

    if (!languageMenuListener) {
        languageMenuListener = true;
        const closeBtn = languageOverlay.querySelector('.close-btn');
        closeBtn.onclick = () => languageOverlay.close();
    }
}

let aboutDialogListener = false;
function openAboutDialog() {
    const aboutDialog = document.getElementById('about-dialog');
    aboutDialog.show();

    if (!aboutDialogListener) {
        aboutDialogListener = true;
        const closeBtn = aboutDialog.querySelector('.close-btn');
        if (closeBtn) closeBtn.onclick = () => aboutDialog.close();
    }

    const licenseLink = document.getElementById('about-license-link');
    if (licenseLink) licenseLink.onclick = (e) => { e.preventDefault(); linkRedirect('https://www.gnu.org/licenses/gpl-3.0.html'); };

    exec(`cat ${moduleDirectory}/module.prop`)
        .then(({ errno, stdout }) => {
            const versionEl = document.getElementById('about-version-text');
            if (!versionEl || errno !== 0) return;
            const m = stdout.match(/version=(.+)/);
            versionEl.textContent = m ? m[1].trim() : '';
        })
        .catch(err => console.warn('version lookup failed:', err));

    // detail belongs here, not in the one-line introduction the manager shows
    exec(`cat ${basePath}/.state/last_status 2>/dev/null`)
        .then(({ errno, stdout }) => {
            const statusEl = document.getElementById('about-status-text');
            if (!statusEl || errno !== 0) return;
            statusEl.textContent = (stdout || '').trim();
        })
        .catch(err => console.warn('status lookup failed:', err));
}

/**
 * Open the log viewer terminal.
 * @returns {void}
 */
function openLogViewer() {
    const terminal = document.getElementById('logs-terminal');
    const backButton = document.querySelector('.back-button');
    const saveButton = document.getElementById('save-btn');

    refreshLogTerminal();

    terminal.open();
    saveButton.onclick = () => saveLogsToFile();

    const clearBtn = document.getElementById('clear-logs-btn');
    if (clearBtn) {
        clearBtn.onclick = () => {
            clearCapturedLogs();
            refreshLogTerminal();
        };
    }

    const closeLogViewer = () => {
        terminal.close();
    };

    backButton.onclick = closeLogViewer;
}

/**
 * Save captured logs to Download folder.
 * @returns {Promise<void>}
 */
async function saveLogsToFile() {
    const logs = formatCapturedLogs();
    const fileName = `/storage/emulated/0/Download/nesusfsm_logs_${new Date().toISOString().replace(/[:.]/g, '-')}.txt`;
    const result = await exec(`
cat << 'LOG_EOF' > "${fileName}"
${logs}
LOG_EOF
`);

    if (result.errno === 0) {
        showPrompt(getString('global_saved', fileName));
    } else {
        showPrompt(getString('global_save_fail'), false);
        console.error("Failed to save logs:", result.stderr);
    }
}

/**
 * Refresh the log terminal UI.
 * @returns {void}
 */
function refreshLogTerminal() {
    const terminalContent = document.getElementById('logs-terminal-content');
    if (!terminalContent) return;

    terminalContent.innerHTML = '';
    capturedLogs.forEach(entry => {
        const time = new Date(entry.timestamp).toLocaleTimeString();
        const p = document.createElement('p');
        p.className = 'action-terminal-output';
        // log text contains user paths and script names: never as markup
        p.innerHTML = `<span class="log-time">[${escapeHtml(time)}]</span> <span class="log-level level-${escapeHtml(entry.level.toLowerCase())}">[${escapeHtml(entry.level)}]</span> <span class="log-message">${escapeHtml(entry.message)}</span>${entry.detail ? ' <span class="log-detail">| ' + escapeHtml(entry.detail) + '</span>' : ''}`;
        terminalContent.appendChild(p);
    });

    const terminal = document.getElementById('logs-terminal');
    if (terminal) {
        terminal.scrollTo({ top: terminal.scrollHeight, behavior: 'smooth' });
    }
}

/**
 * Attach event listeners to control panel items
 * @returns {void}
 */
function controlPanelEventlistener() {
    const controlPanel = {
        "language-container": openLanguageMenu,
        "view-webui-log": openLogViewer,
        "about-container": openAboutDialog,
        "credits-susfs": () => linkRedirect('https://gitlab.com/simonpunk/susfs4ksu'),
        "credits-bindhosts": () => linkRedirect('https://github.com/bindhosts/bindhosts'),
    };

    Object.entries(controlPanel).forEach(([element, functionName]) => {
        const el = document.getElementById(element);
        if (el) {
            el.onclick = () => functionName();
        }
    });
}

export function mount() {
    controlPanelEventlistener();
    setupDocsMenu();
}

export function onShow() {
    updateUIVisibility();
}

export function onHide() {
    document.querySelectorAll('.fab-container').forEach(c => c.classList.remove('show', 'inTerminal'));
    document.getElementById('save-btn')?.classList.remove('show');
}
