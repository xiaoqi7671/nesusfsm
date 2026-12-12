# NeSuSFSM — 常见问题

**这个模块带内核模块吗？**
不带，这是设计。没有 `.ko`，不下载，不 `insmod`，开机不加载任何东西。它只调用你内核提供的 `ksu_susfs`。

**提示 `ksu_susfs not found`。**
自己弄一个放到 `/data/adb/ksu/bin/ksu_susfs`，然后 `chmod 755`。它一般随支持 SUSFS 的内核构建或发布包提供。NeSuSFSM 不替你下载是故意的：管理器和内核 ABI 猜错，代价就是开机循环。

**模块显示没有名字或简介。**
`module.prop` 缺失、为空或被截断。`post-fs-data` 阶段会自动走自愈，用 `module.prop.keep` / `module.prop.baseline` 重建。管理器里还是不对，就 `su -c 'nesusfsm --self-heal'` 再刷新。根因是开机期间写 `module.prop` 太频繁，现在这条写路径被运行时间、间隔和内容变化三重闸门限住了。

**刚开机状态行是空的或者旧的。**
正常。早期阶段和运行时间未到 `STATUS_MIN_UPTIME`（默认 120 秒）之前不允许写状态，之后还被 `STATUS_UPDATE_INTERVAL`（默认 600 秒）限流，内容不变则不写。想更新快点就把这两个值调小，代价是更多磁盘写入。

**改了配置没反应。**
编辑只是写文件并打快照。要生效得 `su -c 'nesusfsm --reload'`（后期阶段，不用重启）或重启。界面里那些确实需要立即生效的编辑动作会自己调 `--reload`。

**每次改都要重启吗？**
不用，除非改的是早期阶段的东西：`uname`、`cmdline_or_bootconfig`、`kstat` 暂存和早期开关都在 `post-fs-data` 读取，而它只在开机时跑。其余后期阶段的内容都能用 `--reload` 重放。

**路径藏住了，过一会儿又出现了。**
`sus_paths.txt` 是一次性标记，路径被删掉重建就丢了。用 `sus_paths_loop.txt`，它会在 zygote 拉起应用时重新标记。

**藏 `/sdcard/Android/media/<pkg>` 没效果。**
这棵树属于媒体提供者的 uid。如果那个进程在你的管理器里没被 umount，`sus_path` 在那儿就不起作用。而且内核层的隐藏是无条件的，可能连带让另一个应用读不到自己的媒体文件。只有接受这个影响，才去关掉相关 uid 的 umount。

**cron 从来不触发。**
`--sync-cron-scripts` 需要 `busybox`（`busybox crond`），没有就返回 "scheduling unavailable"。另外确认 `scripts_cron.txt` 里的脚本名和 `/data/adb/nesusfsm/scripts` 下的文件对得上——缺失的脚本会被跳过，不会被创建。cron 输出追加到 `/data/adb/nesusfsm/cron.log`。

**快照在哪？**
`/data/adb/nesusfsm_backups`，故意放在配置目录之外。用 `--restore latest` 或备份页恢复，保留策略见「备份」文档。

**刷完开不了机。**
先用管理器的安全模式 / 音量键方案禁用模块，然后检查 `/data/adb/nesusfsm/config.txt` 和各列表文件——格式坏掉的 `open_redirect.txt` 或 `cmdline_or_bootconfig.txt` 是最常见的原因。本模块不往内核里加载任何代码，所以开不了机只可能是 `ksu_susfs` 收到了错误参数，不是内核镜像坏了。

**能在 Magisk 上用吗？**
为 KernelSU 及其分支设计：依赖 `/data/adb/ksu/bin`、KSU WebUI 和支持 SUSFS 的内核，Magisk 三样都没有。

**支持哪些语言？**
英文和简体中文。其他语言是占位文件，回退英文。界面文案在 `webui/public/locales/strings/`，文档在 `webui/docs/`，详见翻译文档。

**为什么文档是内置的，不是联网拉的？**
界面的 Markdown 直接从模块里的文件读，所以打开文档是离线的、瞬时的，也不依赖手机上能不能连上 GitHub。

**怎么反馈 bug？**
带上：内核和 SUSFS 版本（`nesusfsm --status`）、root 管理器、具体命令或界面操作、以及 `/data/adb/nesusfsm/cron.log` 或界面输出的相关部分。涉及配置的话，给出快照名（`--backups`）比只贴文件内容有用。
