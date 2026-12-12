# NeSuSFSM — 翻译指南

界面自带**英文**（基线）和**简体中文**。其余语言只是占位文件、回退英文，而且已经没有 Crowdin 项目了——全部在本仓库里改。

## 文案在哪

```
webui/public/locales/strings/en.xml      # 基线，所有键都必须在这里
webui/public/locales/strings/zh-CN.xml   # 简体中文
webui/public/locales/strings/template.xml
webui/public/locales/languages.json      # 语言代码 -> 显示名，「更多 > 语言」用
```

XML 是平的：

```xml
<resources>
    <string name="footer_home">首页</string>
    <string name="userhub_run_count">已运行 %d 次</string>
</resources>
```

占位符支持 `%s`、`%d`、`%f`、`%x`，需要调换顺序时用 `%1$s` / `%2$d`。占位符的数量和类型必须和英文一致，否则会原样输出。

## 新增或修正一条文案

1. 先加到 `en.xml`——这是基线，只存在于 `zh-CN.xml` 的键是死键。
2. 再给 `zh-CN.xml` 加同一个键。那边缺失会静默回退英文，既不报错也没人发现——所以要核对两边的键数一致。
3. 保持行内标记、行尾标点和链接文字一致。
4. 不要翻译：文件名、CLI 参数、路径、`KernelSU`、`SUSFS`、`ksu_susfs`、`NeSuSFSM`。
5. 重新构建 WebUI，新文案才会进 `module/webroot`。

不用构建就能做的完整性检查：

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

## 新增一整个语言

在其他文件旁边建 `xx-YY.xml`，把 `en.xml` 复制进去（是的，先放英文），能翻多少翻多少，然后把代码加进 `languages.json`。残缺文件没问题——加载时翻译会合并到基线之上，没翻的键自动用英文。如果同名占位文件已经存在，记得替换掉：只有 `<resources></resources>` 的文件也算"语言可用"，会在语言选择器里出现却什么都没翻译。

## 文档

应用内文档是 `webui/docs/` 下的 Markdown：

```
usage.md, usage_zh-CN.md
hiding.md, hiding_zh-CN.md
backup.md, backup_zh-CN.md
faq.md, faq_zh-CN.md
localize.md, localize_zh-CN.md
```

它们在构建时被内联进 WebUI 的包，所以打开文档不联网、瞬开。语言跟着界面语言走：以 `zh` 开头的取 `_zh-CN` 文件，其余取英文。要加新语言，就加 `<name>_<lang>.md` 并扩展 `webui/utils/docs.js` 里的选择逻辑。

改功能时先改英文文档，再改中文——一份描述旧界面的译文比没有文档更糟。

## 文风

- 和现有文案保持同一语域：短句、祈使句、不加感叹号。
- 界面空间紧张，按钮文案别比英文长太多。
- 用代码里的术语（是「快照」不是「备份副本」，是「早期阶段」不是「启动第一阶段」）。
