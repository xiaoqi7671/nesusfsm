/**
 * Lazy entry point for the CodeMirror editor.
 *
 * The editor pulls in @codemirror/*, @lezer/* and two legacy highlight modes —
 * roughly a third of the bundle — but most sessions never open it. Importing
 * this shim instead of editor.js directly lets the bundler emit the editor as
 * a separate chunk that is fetched the first time a file is actually edited.
 */

let editorModule = null;

/**
 * Open the full-screen editor, loading CodeMirror on first use.
 * @param {string} displayName file name shown in the header
 * @param {string} content initial content
 * @param {(newContent: string) => Promise<void>} onSave save handler
 * @returns {Promise<void>}
 */
export async function openEditor(displayName, content, onSave) {
    if (!editorModule) editorModule = await import('./editor.js');
    return editorModule.openEditor(displayName, content, onSave);
}

/**
 * Close the editor if it was ever opened. When CodeMirror has not been loaded
 * yet there is nothing on screen to close, so this is a no-op.
 * @returns {void}
 */
export function closeEditor() {
    if (editorModule && editorModule.closeEditor) editorModule.closeEditor();
}
