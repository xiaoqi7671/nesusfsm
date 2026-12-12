# NeSuSFSM — 脚本

脚本是 `/data/adb/nesusfsm/scripts/user` 里的 `.lua` 文件。它**不**由系统 shell 执行：
模块自带的 Lua 5.4.9 会启动一个宿主，只交给脚本一张白名单函数表，别的什么都没有。
没有 `io`、没有 `os.execute`、没有 `require`、没有 `load`、没有 `debug`——想用它们，
脚本会当场失败，而不是想办法绕过去。

`.sh` 一律不执行。旧版本留下的 `.sh` 要么被删（1.5.x 自带的那五个），
要么挪进 `scripts/legacy/`（你自己的）。文件留着，但永远不会被运行。

## 文件长什么样

```lua
-- 注释照旧
meta{ name = "隐藏我的工具", author = "me", desc = "一句话说明它做什么",
      tags = "hiding, tools", scratch = "persist", core = ">=1.1.0.0" }

require_core(">=1.1.0.0")

local function main()
    hide_path_loop("/data/local/tmp/tools")
end

main()
```

| 字段 | 含义 |
| --- | --- |
| `name` | UserHub 列表里的标题，留空就用文件名 |
| `author` | 显示在标题下面 |
| `desc` | 一行说明。**这就是你授权前要看的东西** |
| `tags` | 逗号分隔，供 UserHub 的标签筛选使用 |
| `scratch` | `"persist"` 表示这个脚本的私有草稿区跨次保留；不写就是每轮清空 |
| `needs` | 这个脚本“没有就没法工作”的能力组：`kernel`、`config`、`files`。只是请求，不是授权，放不放是用户的决定 |
| `backup` | 写 `"off"` 表示这个脚本不进快照。只有确实不该被保护时才写；审查界面会显示这一点 |
| `core` | 这个脚本能接受的最老 core，写法与 `require_core` 相同 |
| `stage` | 自由文本提示，仅供阅读：真正在哪个阶段运行由注册表决定，不由脚本决定 |

这几个字段可以在 WebUI 里用表单改（脚本卡片上的齿轮按钮）。它只动 `meta{}` 块，
文件其它部分一个字节都不碰；而且**只改这个块不会作废你已经给的授权**。

## 脚本能拿到什么

| 调用 | 作用 | 动到什么 |
| --- | --- | --- |
| `get(key[, default])` | 读 `config.txt` 的一个值 | 什么都不动 |
| `set(key, value)` | 写 `config.txt` 的一个值 | 配置目录 |
| `add(list, value)` | 往五个配置列表之一追加，自动去重 | 配置目录 |
| `add_many(list, {...})` | 一次追加多条，去重 | 配置目录 |
| `apply(cmd, ...)` | 原样调用 `ksu_susfs` | 只动内核 |
| `hide_path` / `hide_path_loop` / `hide_map` / `kstat` / `kstat_static` / `open_redirect` / `set_uname` / `hide_mnts` / `enable_log` / `avc_spoof` | 上面那些调用的具名包装 | 只动内核 |
| `set_cmdline_text(text)` | 暂存文本，再交给 `set_cmdline_or_bootconfig` | 只动内核 |
| `read` / `exists` / `list` / `find` / `prop` / `kmi` | 只读查询 | 什么都不动 |
| `remove(path)` | 删文件，**只允许** `/storage`、`/sdcard`、`/data/media`、`/data/local/tmp` | 共享存储 |
| `save` / `recall` / `files` | 这个脚本的私有草稿区 | `scripts/scratch/priv/...` |
| `publish` / `fetch` / `shared_files` | 整轮共享的草稿区 | `scripts/scratch/shared` |
| `util.*` | `trim`、`split`、`join`、`read_lines`、`write_lines` 等 | 什么都不动 |
| `log` / `warn` | 往运行日志写一行 | 只写日志 |
| `core.id` / `core.dir` / `core.version` | 当前脚本的身份信息 | 什么都不动 |
| `core.caps` / `core.needs` | 这一轮被允许的组 / 脚本自己声明的组 | 什么都不动 |

可写的列表只有 `sus_paths`、`sus_paths_loop`、`sus_maps`、`kstat_paths`、
`open_redirect` 五个。别的名字——包括脚本注册表文件、以及任何带 `/` 或 `..`
的名字——直接报错。脚本因此既走不出配置目录，也没法给自己加一个开机阶段。

`apply` **只推内核**，绝不写配置文件——内置脚本就是这么做的，所以重启后按配置
重新应用一遍，结果和上次一模一样。`add` 和 `set` 是通往配置目录的唯一入口，
也是授权界面上会重点提示你的那几条。

内核调用和配置写入都是**先排队，脚本干净跑完才一起生效**。跑到一半死掉的脚本
什么都不会改：不会出现"列表写了一半"的状态。

## 语法差异

这就是 Lua：`if … then … end`、`for i = 1, n do … end`、`local` 是你常用的；
`..` 拼字符串，`%s` 是 `string.format` 的占位符。shell 里的写法**几乎**都在，
但不完全一样：

| shell | 这里的写法 |
| --- | --- |
| `if [ -f "$p" ]; then` | `if exists(p) then` |
| `for p in ${list[@]}` | `for _, p in ipairs(list("sus_paths.txt")) do` |
| `$(cat file)` | `read("file")` |
| `echo x >> file` | `add("sus_paths.txt", x)` |
| `ksu_susfs add_sus_path /x` | `hide_path("/x")` 或 `apply("add_sus_path", "/x")` |
| `$1 $2` | 函数的参数 |

没有管道、没有 `|`、没有反引号、没有通配符展开。要解析文本就 `read` 回来
再用 `string.gmatch`。

## 允许这个脚本做什么

四组能力。只读那组永远允许；另外三组是**用户**的开关，逐脚本，位置在 UserHub 的齿轮里：

| 组 | 覆盖 | 默认 |
| --- | --- | --- |
| 只读 | `read`、`exists`、`list`、`find`、`prop`、`kmi`、`get`、`util.*`、`log` | 永远开，不是开关 |
| 内核 | `apply`、`hide_*`、`kstat`、`set_uname`、`hide_mnts`、`enable_log`、`avc_spoof`、`set_cmdline_text` | 开 |
| 配置 | `set`、`add`、`add_many`（重启后仍然生效的写入） | **关** |
| 文件 | `remove` | **关** |

`meta{ needs = "kernel,config" }` 是作者在说“我没有这些跑不了”。它不授权任何东西：
放不放是用户点的，沙箱执行的也正是用户点的那个结果。脚本声明了需要、但用户没允许，
就在**第一行之前**被拒绝——跑一半比不跑更糟——错误信息会指名缺哪一组。

needs 也要过审核，而且带着危险度：内核那组是低（模块本身就是干这个的），
写入配置是中（重启还活着），删除文件是高（删了拿不回来）。导入或首次运行时会逐组
列出它要用到的函数名和行号，你勾哪组才给哪组，不勾就是不给——不是“点一下确认”就
把所有声明一起放行。脚本用了某一组却没在 needs 里声明，审查会标出来，那一组也默认
不勾：让它在真正用到的地方失败，而不是悄悄改掉你的配置。

脚本自己能看见被允许了什么：`core.caps` 是当前允许的组名数组，`core.needs` 是它自己
声明的那些。用户关掉配置那组时，好脚本会跳过写入、打一行日志继续干活，而不是整段崩掉。

能力开关和文件的 md5 绑定：脚本内容一变，记录作废，回落到默认的 `read,kernel`，
卡片上标“权限待确认”。作者发个新版本不该继承旧版本的用户授权。

自带的五个脚本，能力属于模块本身，界面上只读、不可改。不想让它跑就关掉它的执行时机。

## 授权

用户脚本在你授权这个文件之前不会运行。UserHub 会先给你静态审查结果——
它能调用的每一个函数、行号、字面参数，加上它自己声明的草稿区策略——
授权和文件的 md5 绑定。

改一行代码，授权就没了，脚本回到"待授权"。只改 `meta{}` 里的名字、标签、
scratch，授权保留，因为代码一个字节都没变。

自带的那五个脚本在仓库里审过，不需要你授权。

## 草稿区

| 区域 | 路径 | 生命周期 |
| --- | --- | --- |
| 私有 | `scripts/scratch/priv/<scope>/<脚本 ID>/` | 每轮开始清空，除非脚本自己声明 `scratch = "persist"` |
| 公共 | `scripts/scratch/shared/` | 永远只有一轮：开始时空的，结束时删掉 |

目录名取自脚本 ID，不取自脚本内容；`scripts/` 以外没有任何地方可写。
生命周期是**作者**的决定：只有写脚本的人知道它往那里存什么。没有用户开关，
审查界面会告诉你作者声明了什么。

## 快照

一份快照包含配置文件、`meta/`、你的脚本和两块草稿区——这个模块在设备上留下的东西
全在里面。两个写明的例外：把数据文件改名成 `*.nobak`，或者在脚本的 `meta{}` 里
声明 `backup = "off"`。后者会出现在审查报告里，因为“这个脚本不受保护”是用户该在
授权前就看到的事，而不是恢复之后才发现。

授权表（`script_trust`）和能力开关（`script_caps`）也在里面，连同它们的变更日志：
这两样是你的决定，重做一遍要重新审一遍代码。两者都绑 md5，所以恢复出来的记录只可能
匹配同一份压缩包里出来的代码，不会张冠李戴。

恢复会把同一批文件放回去。授权跟着回来，这是对的（两边来自同一时刻），但没人会想到，
所以恢复的输出会点名列出来：“这些脚本是从这份快照回来的，它们的授权也回来了”。

一份快照就是一个 `.tar.gz`，说明文件 `MANIFEST` 在里面，不再有并排的 `.meta`；
拷走一个文件也不会丢“这是什么时候、为什么打的”。

## 阶段与预算

| 阶段 | 在哪注册 | 预算 |
| --- | --- | --- |
| post-fs-data（早期） | `scripts_postfs.txt` | 10 秒 |
| boot-completed | `scripts_bootcompleted.txt` | 60 秒 |
| cron / 手动 | `scripts_cron.txt`、"运行"按钮 | 120 秒 |

每次运行内存上限 24 MB。撞到任一限制就整个中止，什么都不生效。同一个脚本在
早期和晚期都注册就会跑两次；早期那段写短一点，也别在那里碰文件，内核还没起来。

## 命令行

```sh
su -c 'nesusfsm --scripts-json'                  # 脚本清单，JSON
su -c 'nesusfsm --review /data/adb/nesusfsm/scripts/user/x.lua'
su -c 'nesusfsm --approve /data/adb/nesusfsm/scripts/user/x.lua'
su -c 'nesusfsm --revoke  /data/adb/nesusfsm/scripts/user/x.lua'
su -c 'nesusfsm --set-script-meta <file> name "新标题"'
su -c 'nesusfsm --script-caps /data/adb/nesusfsm/scripts/user/x.lua'
su -c 'nesusfsm --set-script-caps /data/adb/nesusfsm/scripts/user/x.lua read,kernel,config'
su -c 'nesusfsm --caps-log 20'                   # 谁在什么时候改过权限
su -c 'nesusfsm --run-script /data/adb/nesusfsm/scripts/user/x.lua'
su -c 'nesusfsm --purge-legacy'                  # 清掉旧的 .sh
```

`--run-script` 只收 `.lua`，而且只认脚本目录里的文件。

## core 版本

core 的 API 版本是四段：破坏性变更、新增、破坏性修复、修复——从左往右比，
缺的段按 0 算。脚本可以用 `require_core(">=1.1.0.0")` 声明最低要求，
版本不够时直接报错，而不是去调用一个不存在的函数。
