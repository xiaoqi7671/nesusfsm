# NeSuSFSM — Translation guide

The interface ships with **English** (baseline) and **Simplified Chinese**. Other locales are placeholders that fall back to English, and there is no Crowdin project any more — everything is edited in this repository.

## Where strings live

```
webui/public/locales/strings/en.xml      # baseline, every key must exist here
webui/public/locales/strings/zh-CN.xml   # Simplified Chinese
webui/public/locales/strings/template.xml
webui/public/locales/languages.json      # locale code -> display name, shown in More > Language
```

The XML is flat:

```xml
<resources>
    <string name="footer_home">Home</string>
    <string name="userhub_run_count">%d runs</string>
</resources>
```

Placeholders are positional-friendly: `%s`, `%d`, `%f`, `%x`, and `%1$s` / `%2$d` when you need to reorder them. Keep the placeholder count and type identical to English, or the string will render literally.

## Adding or fixing a string

1. Add the key to `en.xml` first — this is the baseline, a key that only exists in `zh-CN.xml` is dead weight.
2. Add the same key to `zh-CN.xml`. A key that is missing there silently falls back to English at runtime, so nothing breaks and nothing gets noticed — check `zh-CN.xml` key count equals `en.xml` key count.
3. Keep markup (the small subset of inline tags), trailing punctuation and link labels consistent.
4. Do not translate: file names, CLI flags, paths, `KernelSU`, `SUSFS`, `ksu_susfs`, `NeSuSFSM`.
5. Rebuild the WebUI so the new strings reach `module/webroot`.

A quick integrity check, no build required:

```sh
python3 - <<'PY'
import xml.etree.ElementTree as ET
def keys(p):
    return {e.get('name') for e in ET.parse(p).getroot().iter('string')}
en = keys('webui/public/locales/strings/en.xml')
zh = keys('webui/public/locales/strings/zh-CN.xml')
print('missing in zh:', sorted(en - zh))
print('extra in zh  :', sorted(zh - en))
PY
```

## Adding a whole new locale

Create `xx-YY.xml` next to the others, copy `en.xml` into it (yes, in English), translate what you can, and add the code to `languages.json`. Partial files are fine — untranslated keys fall back to English because translations are merged over the baseline at load time. Then delete the placeholder file if one exists with the same name; a file containing only `<resources></resources>` still counts as "available" and shows up in the language picker without translating anything.

## Documentation

The in-app documents are Markdown files in `webui/docs/`:

```
usage.md, usage_zh-CN.md
hiding.md, hiding_zh-CN.md
backup.md, backup_zh-CN.md
faq.md, faq_zh-CN.md
localize.md, localize_zh-CN.md
```

They are imported at build time and bundled into the WebUI bundle, so opening a document is instant and works with no network at all. The language is chosen from the UI language: anything starting with `zh` gets the `_zh-CN` file, everything else the English one. If you add a language, add `<name>_<lang>.md` alongside and extend the resolver in `webui/utils/docs.js`.

When you change a feature, update the English document first, then the Chinese one — a translated document describing an old UI is worse than no document.

## Style

- Match the register of the existing strings: short, imperative, no exclamation marks.
- UI space is tight: button labels should not grow much beyond the English length.
- Prefer the term the code uses (`snapshot`, not `backup copy`; `early stage`, not `boot phase 1`).
