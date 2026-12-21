# NeSuSFSM — 备份与恢复

配置目录在 `/data/adb` 下，而 `/data/adb` 恰好是一次崩溃、一个写满的分区或者一句手滑的 `sed -i` 就能毁掉的地方。备份子系统针对的是一个很具体的故障：**开机早期写入被打断，留下一个被截断或 0 字节的文件**——通常正是 `module.prop`，于是管理器里就出现一个没有名字的灰色模块。

## 快照放在哪

`/data/adb/nesusfsm_backups`，故意放在 `/data/adb/nesusfsm` **之外**。配置目录被清空，快照还在。

- `snap-YYYYMMDD-HHMMSS.7z` —— 每份快照一个压缩包，用自带的 `bin/7zr` 写
- 包内第一个条目是 `MANIFEST`（时间、原因、版本、文件数），另有一个零字节条目 `META_reason=<原因>`：7z 把条目索引放在文件尾部，所以列表页读原因只需读文件尾，不解压内容
- `snap-YYYYMMDD-HHMMSS.meta` —— 原因、时间、文件数
- `module.prop.keep` —— 已知良好的 `module.prop` 冷备，只在 `versionCode` 变化时重写
- `/data/adb/modules/nesusfsm/module.prop.baseline` —— 随模块发布的原件，最后一道恢复来源

## 备份哪些文件

13 个配置文件：`config.txt`、`sus_paths.txt`、`sus_paths_loop.txt`、`sus_paths_wait.txt`、`app_hide.txt`、`sus_maps.txt`、`kstat_paths.txt`、`open_redirect.txt`、`uname.txt`、`cmdline_or_bootconfig.txt`、`scripts_postfs.txt`、`scripts_bootcompleted.txt`、`scripts_cron.txt`。`scripts/` 里的脚本不在备份范围——那是你的代码，请用 git 管。

## 保留策略

在 `config.txt` 里设置，默认全部开启：

| 键 | 默认 | 含义 |
| --- | --- | --- |
| `ENABLE_AUTO_BACKUP` | `1` | 定时快照开关 |
| `AUTO_BACKUP_INTERVAL` | `1800` | 两次定时快照的间隔（秒），内容没变就跳过 |
| `BACKUP_MIN_INTERVAL` | `300` | 两次**自动**快照的最小间隔（秒）；手动 `--backup` 不受限 |
| `KEEP_BACKUPS` | `12` | 最多保留几份，从最旧的开始删 |
| `BACKUP_MAX_AGE_DAYS` | `7` | 超过这个天数的快照删除 |
| `BACKUP_MAX_MB` | `20` | 整个备份目录的硬上限 |

压缩用模块自带的 `bin/7zr`（aarch64，来自 7-Zip 26.06，LGPL，见 `bin/7zr.NOTICE`）。它跑不起来时自动退回旧版 `tar.gz` 路径，备份不会因为归档工具坏掉而停止：`nesusfsm --snapshot-doctor` 会当场验一遍写、列、解。

2.4.0 及更早写的是 `tar.gz`，本版不再读回。它们留在原地，`nesusfsm --status` 会报数量，`nesusfsm --drop-legacy-snapshots` 才会删。

## 启动阶段保护

`boot_stage=early`（也就是 `post-fs-data` 期间）不允许打快照、不允许写状态。这既是写 `/data/adb` 最容易被中断的窗口，也是快照只会拍到"只应用了一半"状态的窗口。阶段由 `post-fs-data.sh` 置为 `early`，由 `boot-completed.sh` 置为 `late`，`service.sh` 兜底。非开机时 CLI 以 `late` 运行，不受限制。

## 手动操作

```sh
su -c 'nesusfsm --backup before-editing'   # 立刻快照，原因随便写
su -c 'nesusfsm --backups'                 # 列表：名称、原因、时间、大小
su -c 'nesusfsm --backups-json'            # 同样的内容，机器可读
su -c 'nesusfsm --restore latest'          # 恢复最新一份
su -c 'nesusfsm --restore snap-20261211-194825'
su -c 'nesusfsm --self-heal'               # 只补缺失或 0 字节的文件
```

`--restore` 会先覆盖配置目录，并且**先把当前状态打一份快照**，名字是 `pre-restore:<快照名>`——恢复本身也能撤销，恢复那一份就行。快照、恢复、自愈共用一把锁目录（`/data/adb/nesusfsm_backups/.lock`），所以界面保存和 service 定时快照不会互相删掉对方刚写的东西；进程被杀留下的锁会在 5 秒后被接管。它**不会**把配置重新应用到内核——恢复完想立刻生效，再跑 `su -c 'nesusfsm --reload'`。

`--self-heal` 只碰**缺失或 0 字节**的文件，有内容的文件一律不动。在磁盘上"故意删掉"和"崩溃丢了"长得完全一样，所以如果你确实想要一个空配置，请在里面留一行注释，而不是留 0 字节。

## 界面里的备份页

第五个页签，一屏看完：

**概览块** —— 快照数量、占用体积、保留策略（`12 · 7d · 20MB`）、自动备份状态与间隔、当前启动阶段（为 `early` 时标红提示，因为此时不允许写入）、`module.prop` 冷备是否完好，以及最新一份快照及其原因。

**快照列表** —— 最新的排最前，顶部带 `latest` 徽章，每行显示原因、时间、体积，右侧一个**恢复**按钮。恢复会先确认，完成后刷新页面状态。

**动作按钮** —— *立即备份*、*自愈恢复*、*刷新*。立即备份的原因记为 `webui:manual`，这样手动快照和定时快照（`auto:*`）在列表里能区分开。

被杀的快照/恢复留下的 `.stage.*` / `.restore.*` / `.heal.*` 目录，会在每次快照前清掉——它们不会出现在快照列表里，但会被 `BACKUP_MAX_MB` 的 `du` 算进去，不清就会挤掉真快照。

页面通过 `--backup-status-json` 和 `--backups-json` 与 CLI 通信，不去解析日志文本，所以 CLI 改文案不会把界面弄坏。这两条命令保证 stdout 上只有 JSON——这两个模式下 ASCII banner 会被强制关闭。

## 模块"简介丢了"怎么救

症状：管理器里模块没有名字/简介，或者 `module.prop` 是空的。

1. 模块自己的 `post-fs-data.sh` 已经会走自愈流程——只要 `module.prop` 缺失、0 字节，或者 `id/name/version/versionCode/author/description` 任一键不完整，就会从 `module.prop.keep` 或 `module.prop.baseline` 重建。
2. 管理器里还是坏的，就 `su -c 'nesusfsm --self-heal'` 然后刷新管理器。
3. 最坏情况连配置目录也没了：重新刷一次 zip（它会重装模块文件，但除非你手动清空，不会动 `/data/adb/nesusfsm`），然后 `--restore latest`。
