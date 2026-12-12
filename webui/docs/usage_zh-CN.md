# NeSuSFSM — 使用说明

**NeSuSFSM**（*NewSuSFSManager*）是一个 **SUSFS 配置管理器**。它不编译、不下载、不内置、也不加载任何内核模块：没有 `.ko`，没有 `insmod`，没有开机加载步骤。它只做三件事：读你的配置文件、调用内核已经提供的 `ksu_susfs` 用户态程序、防止这些配置文件被一次崩溃毁掉。

## 环境要求

- **内核支持 SUSFS。** 否则 `ksu_susfs` 什么也做不了。
- **KernelSU** 或兼容分支（KernelSU-Next、SukiSU 等）——模块安装到 `/data/adb/modules/nesusfsm`，界面依赖 KSU 的 WebUI。
- **`ksu_susfs` 放在 `/data/adb/ksu/bin/ksu_susfs`**，并且可执行（`chmod 755`）。本模块**不会**替你下载：从你的内核构建、SUSFS 发布包或随内核发布的管理器里取出来，自己放上去。
- `busybox`（cron 定时用），或者系统自带的 toybox `awk`/`tar`。列表合并和快照两者都行；
  但 `--sync-cron-scripts` 明确需要 busybox。

在 root 管理器里刷入 zip，重启一次，然后从管理器打开模块的 WebUI。

**更新不需要这次重启**：只要你的 KernelSU 支持热安装，新文件会直接生效，
安装脚本会停掉旧的维护循环、拉起新的，你的配置原封不动。只有**首次安装**和
**大版本（MAJOR）升级**才会照旧要求重启。如果这次更新改动了应用配置的方式，
按一下 Action 重新应用一次即可。

## 目录结构

| 路径 | 说明 |
| --- | --- |
| `/data/adb/modules/nesusfsm` | 模块本体（脚本 + 构建好的 `webroot/` 界面） |
| `/data/adb/nesusfsm` | **你的配置目录**，唯一需要手动编辑的地方 |
| `/data/adb/nesusfsm/scripts` | UserHub 脚本（你自己的 + 内置包装脚本） |
| `/data/adb/nesusfsm/crontabs` | 生成的 crontab，仅在用 cron 时存在 |
| `/data/adb/nesusfsm_backups` | 快照与 `module.prop` 冷备，故意放在配置目录**之外** |
| `/data/adb/ksu/bin/nesusfsm` | CLI 的软链，root shell 里可以直接敲 `nesusfsm …` |

## 启动阶段

| 脚本 | 阶段 | 内容 |
| --- | --- | --- |
| `post-fs-data.sh` | 早期 | 写入 `boot_stage=early`。应用 `cmdline_or_bootconfig`、暂存 `kstat_paths`、应用 `uname`、KSU 设置、早期开关。**此阶段禁止写状态、禁止自动快照。** |
| `boot-completed.sh` | 后期 | 写入 `boot_stage=late`。挂载隐藏、`sus_paths`、`sus_paths_loop`、`sus_maps`、`kstat` 提交、settings、props。 |
| `service.sh` | 后台 | 定时快照、刷新 `module.prop` 状态行、兜底把 `boot_stage` 设为 `late`。 |
| `action.sh` | 手动 | 等价于 `--reload`：立刻重放后期阶段。 |

早期/后期不是为了好看。必须看到挂载前状态的东西（kstat 暂存、uname、cmdline）只能在早期跑；必须看到挂载后状态的东西（sus 路径、sus map、挂载隐藏）只能在后期跑。

## 配置文件

全部位于 `/data/adb/nesusfsm`，纯文本，一行一条，`#` 为注释。

| 文件 | 作用 | 生效阶段 |
| --- | --- | --- |
| `config.txt` | `KEY=VALUE` 开关：挂载隐藏、日志、AVC 伪装、备份与状态调优 | 早期 + 后期 |
| `sus_paths.txt` | 用 `add_sus_path` 隐藏的路径（静态路径） | 后期 |
| `sus_paths_loop.txt` | 每次应用进程启动时用 `add_sus_path_loop` 重新标记的路径（会被重建的路径） | 后期 |
| `sus_maps.txt` | 用 `add_sus_map` 从 `/proc/<pid>/maps` 隐藏的库路径 | 后期 |
| `kstat_paths.txt` | 伪装 `stat` 的路径：早期 `add_sus_kstat` 暂存，后期 `update_sus_kstat` 提交 | 早期 + 后期 |
| `uname.txt` | 对全部进程伪装 `release=` / `version=`（`default` 表示保留真值） | 早期 |
| `open_redirect.txt` | `目标 重定向 uid方案` 形式的 `add_open_redirect` 条目 | 后期 |
| `cmdline_or_bootconfig.txt` | 替换 `/proc/cmdline` 或 `/proc/bootconfig` 输出 | 早期 |
| `scripts_postfs.txt` | 早期阶段要运行的脚本名 | 早期 |
| `scripts_bootcompleted.txt` | 后期阶段要运行的脚本名 | 后期 |
| `scripts_cron.txt` | `分 时 日 月 周 脚本名` 定时行 | cron |

## 命令行

WebUI 调用的就是这套 CLI，界面里能做的事都能脚本化：

```sh
su -c 'nesusfsm --reload'          # 立刻重放全部配置，不用重启
su -c 'nesusfsm --status'          # susfs 版本 / 变体 / 已启用特性
su -c 'nesusfsm --backup manual'   # 立刻打一份快照
su -c 'nesusfsm --backups'         # 列出快照
su -c 'nesusfsm --self-heal'       # 补回缺失或被截断的配置
```

其他子命令：`--action`（完整应用）、`--stage-early`、`--stage-late`、`--apply-sus-paths [file]`、`--apply-sus-paths-loop [file]`、`--apply-sus-maps [file]`、`--apply-kstat-add [file]`、`--apply-kstat-update [file]`、`--apply-open-redirect [file]`、`--apply-uname [file]`、`--apply-cmdline-bootconfig [file]`、`--apply-toggles <early|late> [file]`、`--run-script <file>`、`--run-postfs-scripts`、`--run-bootcompleted-scripts`、`--sync-cron-scripts`、`--restore [snap|latest]`、`--backups-json`、`--backup-status-json`、`--help`。

给 `--apply-*` 传一个文件时，它会被去重追加到默认列表之后再生效，适合在不碰配置目录的情况下试一组路径。

## 界面

五个页签：

- **首页** —— 状态行、susfs/内核信息、快捷操作（重载、备份）。
- **SUSFS** —— 上面所有配置文件的编辑器，以及开关。
- **UserHub** —— 你的脚本：新建、编辑、导入、运行，以及设置开机/cron 标记。
- **备份** —— 快照、恢复、自愈、保留策略，详见「备份」文档。
- **更多** —— 语言、文档、关于。

所有编辑器都是原子写入（先写 `file.tmp` 再 `mv`），保存后自动打一份快照，写到一半断电也能回滚。

## 常见操作

**隐藏一个会被重建的路径**（TWRP 目录、某个工具目录）：写进 `sus_paths_loop.txt`，不要写 `sus_paths.txt`——`add_sus_path` 是一次性标记，路径被删掉再建就失效了。

**伪装内核版本**：编辑 `uname.txt`，然后 `su -c 'nesusfsm --reload'`。只用 `release=`/`version=` 两个字段；真值在官方系统上跑 `uname -r` / `uname -v` 拿。

**开机跑点东西**：把 `.sh` 放进 `/data/adb/nesusfsm/scripts`，再把文件名加到 `scripts_postfs.txt` 或 `scripts_bootcompleted.txt`。脚本可以带 `#title=`、`#author=`、`#desc=` 头，UserHub 列表会显示。

**定时任务**：在 `scripts_cron.txt` 里加一行 `*/30 * * * * my-job.sh`，然后 `su -c 'nesusfsm --sync-cron-scripts'`。需要 busybox；输出写到 `/data/adb/nesusfsm/cron.log`。

## 需要知道的限制

- 按设计不处理任何内核模块。内核没有 SUSFS，这个模块帮不上忙。
- 从不下载或替换 `ksu_susfs`，二进制过旧是你自己的事。
- `module.prop` 的状态行是限流的（运行时间闸门 + 间隔 + 内容不变不写）。刚开机看到空行或旧内容属于正常，不是 bug。
- 文档和界面文案只维护英文和简体中文，其他语言回退英文。
