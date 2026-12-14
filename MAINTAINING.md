# 维护手册

给以后回来改这个模块的人（大概率是你自己）看的东西：架构为什么长这样、东西都存在哪、出问题先看什么、哪些方案已经试过并否决了。

不是功能介绍——那个看 `README.md`。这是"我半年后回来还能不能接手"的说明书。

- 当前版本：`v2.5.1`（`versionCode 20501`）
- 最近提交：`8ee1ea0`
- 改完记得读 `CHANGELOG.md` 顶部，那里是按版本记的意图

---

## 1. 三层数据模型

这是最容易搞错的地方，也是历史上踩坑最多的地方。必须先分清三块东西存在哪。

| 层 | 路径 | 谁写 | 升级时 |
|---|---|---|---|
| **payload（模块本体）** | `/data/adb/modules/nesusfsm` | 只有安装器 | **整体替换**，旧内容全丢 |
| **配置（用户数据）** | `/data/adb/nesusfsm` | 只有 CLI 和安装器 | 保留，原地升级 |
| **备份（快照）** | `/data/adb/nesusfsm_backups` | 只有 CLI | 保留 |

关键在于第一行：`/data/adb/modules/<id>` 是安装时整体替换的挂载点。**任何用户会改的东西都不能放在那里**——包括脚本、runtime、配置。2.3.0 之前我把脚本播种在模块目录里，然后打了一堆"编辑不被覆盖"的补丁，那是给错误的位置打补丁，不是解决问题。搬迁之后那些补丁全删了。

配置目录长这样：

```
/data/adb/nesusfsm/
├── runtime/            # lua-aarch64 + core/*.lua，安装时播种，--seed-runtime 刷新
├── scripts/
│   ├── bundled/        # 5 个内置 .lua，可编辑，编辑后不被覆盖
│   ├── user/           # 你自己的脚本
│   ├── legacy/         # 旧 .sh 归档，永不执行
│   └── scratch/        # {priv,shared} 临时区
├── meta/               # 每个脚本的注释/说明，和 #id 分离
├── crontabs/root
├── .webui_config/custom.css
├── .state/             # 运行时状态，见下表
└── 11 个配置文件        # 见第 5 节
```

`.state/` 里每个文件的作用：

| 文件 | 是什么 |
|---|---|
| `boot_stage` | `early` / `late`，决定 status 行是否被抑制 |
| `last_status` | 上一次的状态行，About 对话框读它 |
| `last_backup_hash` / `last_backup_time` | 自动备份的防重与最小间隔 |
| `payload_check` | 上次校验 payload 的结果 |
| `seed_md5` | 播种指纹，决定 `--seed-runtime` 要不要动文件 |
| `script_caps` / `script_trust` | **能力授权，md5 绑定**。进快照 |
| `snapshot_reasons` | 快照原因缓存，见第 3 节 |
| `config_prev/<版本>/` | 改写配置前的原件，出过事就靠它 |
| `install.log` | 安装六段式输出 |

---

## 2. 快照子系统

这是整套东西里唯一有"外部二进制"的部分，也是最容易坏的部分。

### 为什么要 7z

不是为了压缩率——LZMA 比 gzip **慢** 3–10 倍，压缩慢、解压也慢。真正的理由是两条：

1. **7z 把条目索引放在文件尾部**，所以"这个快照是什么"可以从尾部读出来，不用解包整个文件；
2. **`-ms=off`（非固实）** 让每个文件独立成块，恢复单个文件不用解压其余部分。

一个快照就是一个文件，`snap-YYYYMMDD-HHMMSS.7z`：

```
snap-20261212-195347.7z
├── MANIFEST                     # 权威来源：reason / hash / time / format / version / files
├── META_reason=webui:manual     # 零字节条目，名字里带原因
├── config.txt
└── ...
```

**原因放在包内一个零字节条目的名字里**，这条设计有几个刻意的取舍：

- 不往宿主文件名里编码——长期拷贝、跨文件系统、平台名字长度限制都会坏索引；
- 不放 `.meta` 侧车文件——侧车一丢，快照就变成孤儿，"一快照一文件"被破坏；
- `/` 换成 `_`，其余原样（中文可以）。

### 列表怎么读（这里出过一次真 bug）

`--backup-json` 是整页唯一的数据来源：

| 字段 | 来源 | 开销 |
|---|---|---|
| 名字、大小、时间 | `ls -l` 目录清单 | 1 次 |
| 原因 | 归档尾部条目索引，**一次一个归档** | 每个新快照 1 次，之后 0 次 |

**踩过的坑，别再踩：`7z l` 只接受一个归档，后面的每个参数都被当成"条目名过滤条件"。**

v2.5.0 写的是 `7zr l -slt "$BACKUP_ROOT"/*.7z`，目录里 12 个快照，`7z` 只打开第一个，其余 11 个变成过滤器，所以页面上永远只有一条。修复方式是逐个归档读，并且把读到的原因记进 `.state/snapshot_reasons`——归档写定后不再改变，所以这个缓存**不会过期**，只有没见过的快照才需要读一次。

现在时间/大小根本不从 7z 输出里 parse，全部来自 `ls`。这条要守住：`ls` 看得见的文件不会说谎。

### 兜底与 legacy

- `_snap_backend()` 用 `7zr i` 探活，缓存结果。跑不起来就整套回落到 `tar.gz`，备份不会因此停摆。
- 2.4.0 及更早的 `tar.gz` 快照**不读回**，但**仍然列出**，标记 `restorable: false`，恢复按钮置灰。以前是直接不显示，用户看到的是"我的备份没了"。
- `--drop-legacy-snapshots` 才真删。

### 交付的二进制

`module/bin/7zr`：7-Zip 26.06 aarch64，取自 Termux 官方包，1,145,136 字节，sha256 `6078b8059a9666b3bf5ddad955bf1d254125b8c49b1543f4c3659a32bfd86bd6`。LGPL，作为独立程序调用，不链接。来源与许可见 `bin/7zr.NOTICE`。

**它在这台 Linux 上跑不起来**（bionic ELF，找不到 `/system/bin/linker64`），所以本地只能测到"调用逻辑对不对"，测不到"这个二进制在真机上能不能用"。后者只有 `--snapshot-doctor` 能答。

---

## 3. 配置文件

11 个，全在 `/data/adb/nesusfsm/` 下：

```
config.txt                cmdline_or_bootconfig.txt   kstat_paths.txt
open_redirect.txt         uname.txt                   sus_paths.txt
sus_paths_loop.txt        sus_maps.txt                scripts_postfs.txt
scripts_bootcompleted.txt scripts_cron.txt
```

分成两类，**合并策略不同**，这是 2.4.0 修复致命 bug 的地方：

- **kv 文件**（`config.txt`）：按 key 合并。新版本的注释随版本刷新，**值一律保留**。改写前先备份到 `.state/config_prev/<版本>/`。
- **列表文件**（其余十个）：**不动**。旧实现把它们当 kv 处理，结果是把整个文件清空只留下新版本的键——用户配置直接没了。

合并逻辑只有一份实现：`module/merge.sh` 的 `is_kv_file()` / `merge_kv()`，`customize.sh` source 它，不自己写第二份。

---

## 4. CLI

`/data/adb/ksu/bin/nesusfsm` 是软链。按用途分组：

**状态与诊断**

```sh
nesusfsm --status            # 内核/版本/features/备份/脚本/payload，一眼看全
nesusfsm --diagnose [topic]  # 深挖某一层
nesusfsm --snapshot-doctor   # 7zr 探活：i / write / list / extract 四步
nesusfsm --verify            # payload.md5 校验
nesusfsm --meta <script>     # 看某个脚本的 meta
```

**备份**

```sh
nesusfsm --backup [reason]   # 手动快照
nesusfsm --backup-json       # 备份页整页 JSON（WebUI 唯一入口）
nesusfsm --restore [name]    # 默认 latest，恢复前自动打 pre-restore 快照
nesusfsm --drop-legacy-snapshots
```

**脚本与运行时**

```sh
nesusfsm --run-script <id>
nesusfsm --seed-runtime [--force]   # 把 runtime/bundled 刷成模块自带的
nesusfsm --sync-module              # 校验模块 payload 与当前构建是否一致
nesusfsm --purge-legacy             # 旧 .sh 进 legacy，不执行
nesusfsm --apply-staged             # 应用 modules_update 里的新版本
```

**SUSFS 应用层**：`--apply-sus-paths` / `--apply-sus-maps` / `--apply-kstat-*` / `--apply-uname` / `--apply-open-redirect` / `--apply-toggles` 等，见 `README.md` 的完整表。

---

## 5. 构建

```sh
export PATH=/opt/nodejs/22/bin:/opt/vm/preinstall/npm-global/bin:$PATH
./local-build.sh
```

产物 `build/nesusfsm_v<ver>.zip`。WebUI 是**原地构建**（`webui/` → `module/webroot`），`node_modules` 留在 `webui/` 复用，webui 没改就不跑 vite。

构建前有四道闸门，顺序固定，任何一道不过就不出包：

1. `tools/check-config-writes.sh` — 静态检查：只有 CLI 和安装器能写配置目录
2. `tools/test-config-merge.sh` — 6 个合并用例（kv 保值、列表文件不改、空文件、未知键、带空格值、模板识别）
3. `tools/test-backup-json.sh` — 喂真实 `7z l -slt` 样例给 awk，验 count/reason/time/size/used
4. `tools/check-core-version.sh` — core 版本与 API level 一致

构建还会生成 `module/scripts.manifest`（5 行）和 `module/payload.md5`（95 个文件，含 `bin/7zr`）。

**版本号规则**：`versionCode = MAJOR*10000 + MINOR*100 + PATCH`，必须和 `module.prop` 的 `version` 对上，否则闸门拦。

---

## 6. 本地怎么测

没有安卓机、也不想刷机时：

```sh
# 1. 造一个假 root，把包装进去，路径全部改写到 ROOT 下
tools/sim-install.sh /tmp/s1

# 2. 它会自动把 tools/stub-7zr.sh 装成 module/bin/7zr
cd /tmp/s1/modules/nesusfsm
sh ./nesusfsm.sh --status
sh ./nesusfsm.sh --snapshot-doctor
sh ./nesusfsm.sh --backup test
sh ./nesusfsm.sh --backup-json
sh ./nesusfsm.sh --restore latest
```

`tools/stub-7zr.sh` 是实现快照逻辑的**唯一可信替身**：它刻意复现"`7z l` 只认一个归档"这个真实行为，因为那个 bug 就是被一个"来多少列多少"的假桩藏住的。**不要为了让它好写就放宽这一点。**

Lua 那半在 x86 上跑不了（`bin/lua-aarch64` 是 aarch64）。要跑的话给 `sim-install.sh` 传 `QEMU_AARCH64=/path/to/qemu-aarch64-static`，它会改写 `LUA_BIN`。

---

## 7. 排障 playbook

**备份页空了 / 只有一条 / 时间是 `?`**

```sh
su -c 'nesusfsm --status'          # 看 archiver: 是 7z 还是 tar
su -c 'nesusfsm --snapshot-doctor' # 7zr 四步探活
ls -l /data/adb/nesusfsm_backups   # 实际有哪些文件
cat /data/adb/nesusfsm/.state/snapshot_reasons
```

判断顺序：`archiver: tar` → 是二进制跑不起来（回落正常，不是 bug）；`archiver: 7z` 但列表不对 → 是解析层，看 `backup_page_json` 的 awk 与 `ls` 两段。

**升级后脚本不见了**

先确认看的是哪个目录：`/data/adb/modules/nesusfsm/scripts` 是**旧位置**，2.3.0 起脚本在 `/data/adb/nesusfsm/scripts/`。历史上这个混淆浪费了很多轮对话。

```sh
su -c 'nesusfsm --status' | grep -E "bundled|runtime"
su -c 'nesusfsm --seed-runtime --force'
```

**配置被改坏了**

```sh
ls /data/adb/nesusfsm/.state/config_prev/   # 改写前的原件，按版本存
su -c 'nesusfsm --restore latest'
```

**payload 校验不过**

```sh
su -c 'nesusfsm --verify'
su -c 'nesusfsm --sync-module'   # 应打印 "module payload matches this build: N script(s)"
su -c 'nesusfsm --apply-staged'  # 有 modules_update 时应用新版本
```

---

## 8. 已知限制

诚实列出来，别当成 bug 重新查一遍：

1. **`bin/7zr` 的真实行为只在真机上成立**。本地验证的是调用逻辑，不是二进制。`--snapshot-doctor` 是唯一判据。
2. **旧 `tar.gz` 快照不能恢复**。列出但置灰，`--drop-legacy-snapshots` 清理。
3. **只有 arm64**。arm32 明确不支持。
4. **`.sh` 一律不执行**，只归档进 `legacy/`。迁移后的脚本体系是 Lua，沙箱是 L1 白名单（`core/host.lua`）。
5. **WebUI 文档按需 fetch**，不预加载；About 对话框的 status 读 `.state/last_status`，可能滞后一个周期。
6. **没有冒烟命令**。见下一节。

---

## 9. 想做但没做

按价值排序：

1. **`--smoke`**：一条命令跑完 `--snapshot-doctor` → `--backup` → `--backup-json` → `--restore latest` → 跑一个脚本，全绿给结论。历史上"改完发出去、真机上发现不对、再回来"的循环，本质都是缺这道闸。**这是重启开发时该做的第一件事。**
2. **`--diagnose` 覆盖快照子系统**：现在没有 `7zr i` 原始输出、没有 `l -slt` 前 40 行、没有备份目录清单。定位"列表不对"时缺一份自证材料。
3. **更多页 / 备份页的加载优化**：加载更多分页、备份页首屏。
4. **文档按文档粒度懒加载**（现在已经是按需 fetch，但对话框打开时仍会拉整篇）。

---

## 10. 已否决的方案

写在这里是为了防止未来的自己（或者别的模型）重新提一遍：

| 方案 | 为什么不要 |
|---|---|
| 在文件名里编码元信息（base64） | 长期拷贝会坏索引；平台有名字长度限制 |
| `.meta` 侧车文件 | 破坏"一快照一文件"，侧车丢了快照变孤儿 |
| sh 子集解释器 | 自己写一个 shell 比 Lua 沙箱更不可靠 |
| seccomp / user-notif 内核沙箱 | 自用工具上加一层说不清的失败模式 |
| L3 降权执行脚本 | 同上，出了问题会更难查 |
| 全盘 `find` 类脚本 | 慢且不可预期 |
| 用 LZMA 换取"更快" | 事实相反：LZMA 比 gzip 慢，7z 的价值是尾部索引可随机读 |
| 把用户内容放在 `/data/adb/modules/<id>` | 升级整体替换，逻辑上活不过一次升级 |

---

## 11. 改动时守的规矩

- **谁能写配置目录**：只有 `nesusfsm.sh`（CLI）和 `customize.sh`（安装器）。`tools/check-config-writes.sh` 会拦，别绕过。
- **改 `module/core/` 或脚本 API**：同步改 `CORE_VERSION` 与 `API_LEVEL`，`check-core-version.sh` 会拦。
- **改快照逻辑**：先跑 `tools/test-backup-json.sh`，再跑一遍 `sim-install.sh` 的完整流程。桩不要放宽单归档语义。
- **发版**：patch 位只修 bug，功能走第二位，结构大改走第一位。一次发布的改动尽量单一——2.4.0 那次把路径迁移、配置合并、样式调整塞进一个版本，出问题没法二分。
- **出包与 tag 同批**，不要"没验完就标版本"。
- **改完更新 `CHANGELOG.md` 顶部**，写清"为什么"，不只是"改了什么"。

---

## 12. 每次发版前的手工验收

自动闸门管不到的，靠这几条：

```sh
su -c 'nesusfsm --status'
su -c 'nesusfsm --snapshot-doctor'
su -c 'nesusfsm --backup webui:manual'
su -c 'nesusfsm --backup-json' | head -c 400
su -c 'nesusfsm --restore latest'
```

外加：WebUI 打开一次备份页、跑一个内置脚本、重启一次看 status 行是否正常。

五条全绿再发。**"没验完就出包"是这个项目历史上返工的最大来源。**