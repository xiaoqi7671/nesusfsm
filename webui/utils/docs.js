import { toast } from 'kernelsu-alt';
import { linkRedirect } from './util.js';
import { getString, lang } from './language.js';
import { registerManagedPanel } from './history.js';

// Documentation is served from the module's own webroot: the markdown files sit
// in public/docs and are copied as-is, so opening the docs menu costs nothing and
// only the document that is actually opened is fetched. Inlining all of them into
// the bundle made every page load parse twelve documents nobody had asked for.

// marked is only needed once a document is actually opened: load it on demand
// instead of shipping the parser in the first paint
let markedModule = null;

async function getMarked() {
    if (!markedModule) markedModule = (await import('marked')).marked;
    return markedModule;
}

const DOC_FILES = {
    translate: 'localize',
    usage: 'usage',
    hiding: 'hiding',
    scripts: 'scripts',
    backup: 'backup',
    faq: 'faq',
};

// one fetch per document per session; the language switch reloads the page, so
// the cache never has to survive a locale change
const docCache = new Map();

/**
 * Fetch one bundled document, by language, on first use.
 * @param {string} type Document type key
 * @returns {Promise<string>} Markdown source, or '' when it cannot be read
 */
async function getDocMarkdown(type) {
    const base = DOC_FILES[type];
    if (!base) return '';
    const zh = docLanguage() === 'zh';
    const name = zh ? `${base}_zh-CN.md` : `${base}.md`;
    if (docCache.has(name)) return docCache.get(name);
    try {
        const res = await fetch(`./docs/${name}`, { cache: 'no-cache' });
        if (!res.ok) throw new Error(String(res.status));
        const text = await res.text();
        docCache.set(name, text);
        return text;
    } catch (e) {
        console.error('doc fetch failed:', name, e);
        return '';
    }
}


/**
 * Pick the document language: anything starting with 'zh' gets the Chinese
 * edition, every other locale falls back to English.
 * @returns {string} 'zh' or 'en'
 */
function docLanguage() {
    return String(lang || 'en').toLowerCase().startsWith('zh') ? 'zh' : 'en';
}

/**
 * Render a bundled document into the specified element
 * @param {string} element ID of the element to display the document content
 * @param {string} type Document type key (usage, hiding, backup, faq, translate)
 * @returns {void}
 */
async function getDocuments(element, type) {
    const docsContent = document.getElementById(element);
    if (!docsContent) return;

    const data = await getDocMarkdown(type);
    if (!data) {
        docsContent.textContent = 'Documentation not available';
        return;
    }

    const marked = await getMarked();

    window.linkRedirect = linkRedirect;
    marked.setOptions({
        sanitize: true,
        walkTokens(token) {
            if (token.type === 'link') {
                const href = token.href;
                const text = token.text;
                if (text === href) {
                    token.type = "html";
                    token.text = `<div class="copy-link">${text}<md-ripple></md-ripple></div>`;
                } else {
                    token.href = "javascript:void(0);";
                    token.type = "html";
                    token.text = `<a href="javascript:void(0);" onclick="linkRedirect('${href}')">${text}</a>`;
                }
            }
        }
    });

    docsContent.removeAttribute('dir');
    docsContent.innerHTML = marked.parse(data);

    addCopyToClipboardListeners();
}

/**
 * Add event listeners to copy link text to clipboard
 * @returns {void}
 */
export function addCopyToClipboardListeners() {
    const sourceLinks = document.querySelectorAll(".copy-link");
    sourceLinks.forEach((element) => {
        if (element.dataset.copyListener !== "true") {
            element.onclick = () => {
                // Try the modern Clipboard API first
                if (navigator.clipboard && navigator.clipboard.writeText) {
                    navigator.clipboard.writeText(element.innerText)
                        .then(() => {
                            toast("Text copied to clipboard: " + element.innerText);
                        })
                        .catch(() => fallbackCopyToClipboard(element));
                } else {
                    fallbackCopyToClipboard(element);
                }
            };
            element.dataset.copyListener = "true";
        }
    });
}

/**
 * Fallback method to copy text to clipboard using document.execCommand
 * Used when the Clipboard API is not supported or fails
 * @param {HTMLElement} element The element containing the text to copy
 * @returns {void}
 */
function fallbackCopyToClipboard(element) {
    try {
        // Create a temporary textarea element
        const textarea = document.createElement('textarea');
        textarea.value = element.innerText;
        textarea.style.position = 'absolute';
        textarea.style.left = '-9999px';
        textarea.style.top = '0';
        document.body.appendChild(textarea);
        textarea.select();
        const successful = document.execCommand('copy');
        // Remove the temporary element
        document.body.removeChild(textarea);
        if (successful) toast("Text copied to clipboard: " + element.innerText);
    } catch (err) {
        console.error("Failed to copy text: ", err);
    }
}

/**
 * Setup documents menu event listeners to open and close document overlays
 * @returns {Promise<void>}
 */
export async function setupDocsMenu() {
    const docsData = {
        translate: {
            element: 'translate-content',
        },
        usage: {
            element: 'usage-content',
        },
        hiding: {
            element: 'hiding-content',
        },
        scripts: {
            element: 'scripts-content',
        },
        backup: {
            element: 'backup-content',
        },
        faq: {
            element: 'faq-content',
        },
    };

    // For document overlay
    const docsButtons = document.querySelectorAll(".docs-btn");
    const docsOverlay = document.querySelectorAll(".docs");

    if (docsButtons) {
        docsButtons.forEach(button => {
            button.onclick = () => {
                const type = button.dataset.type;
                const overlay = document.getElementById(`${type}-docs`);

                openOverlay(overlay);
                const { element } = docsData[type] || {};
                getDocuments(element, type);
            };
        });
    }

    if (docsOverlay) {
        docsOverlay.forEach(overlay => {
            const closeButton = overlay.querySelector(".close-btn");
            if (closeButton) {
                closeButton.onclick = () => closeOverlay(overlay);
            }
        });
    }

    // For about content
    const aboutContent = document.querySelector('.document-content');
    const backButton = document.querySelector('.back-button');

    if (aboutContent) {
        // the page the panel was opened from, remembered rather than looked up
        // again on close: by then the router may already have made another page
        // active, and clearing .menu-open from that one leaves this one shifted
        // off-screen for good
        let hostBody = null;
        registerManagedPanel(aboutContent, {
            open: () => {
                hostBody = document.querySelector('.body-content[data-active="true"]');
                aboutContent.classList.add('animation');
                hostBody?.classList.add('animation');
                aboutContent.classList.add('open');
                hostBody?.classList.add('menu-open');
                backButton?.classList.add('show');
            },
            close: () => {
                aboutContent.classList.add('animation');
                hostBody?.classList.add('animation');
                aboutContent.classList.remove('open');
                hostBody?.classList.remove('menu-open');
                backButton?.classList.remove('show');
                document.getElementById('title').textContent = getString('footer_more');
                hostBody = null;
            },
            isOpen: () => aboutContent.classList.contains('open'),
        });

        // Attach click event to all about docs buttons
        document.querySelectorAll('.about-docs').forEach(element => {
            element.onclick = () => {
                document.getElementById('about-document-content').innerHTML = '';
                const type = element.dataset.type;
                getDocuments('about-document-content', type);
                aboutContent.open();
                const titleText = element.querySelector('.list-item-content').textContent;
                document.getElementById('title').textContent = titleText;

                backButton.onclick = () => {
                    aboutContent.close();
                };
            };
        });
    }
}

/**
 * Open a document overlay
 * @param {HTMLElement} overlay Overlay element to open
 * @returns {void}
 */
function openOverlay(overlay) {
    const closeBtn = overlay.querySelector('.close-btn');
    if (closeBtn) {
        closeBtn.onclick = () => closeOverlay(overlay);
    }
    overlay.show();
}

/**
 * Close a document overlay
 * @param {HTMLElement} overlay Overlay element to close
 * @returns {void}
 */
function closeOverlay(overlay) {
    overlay.close();
}
