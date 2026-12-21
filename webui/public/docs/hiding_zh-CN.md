# NeSuSFSM — 隐藏功能参考

SUSFS 能做的每件事，本质都是一次 `ksu_susfs` 调用。这篇文档说明每个配置文件对应哪条调用、必须在什么阶段跑、以及它到底隐藏了什么、没隐藏什么。NeSuSFSM 没有自己的黑魔法——路径没藏住，原因基本都在下面的备注里。

## `sus_paths.txt` → `add_sus_path`

- 一行一个路径。在**后期**（`boot-completed`）应用。
- 只对**已 umount 且 uid ≥ 10000** 的进程有效。
- 一次性标记：路径被删掉重建之后就失效。这类路径请用 `sus_paths_loop.txt`。
- 如果路径上还压着上层挂载，要加正确的层，否则目标进程仍然看得见。
- 适合静态、只读的路径：`/system/addon.d`、`/vendor/bin/install-recovery.sh`、`/sys/block/loop0`。

## `sus_paths_loop.txt` → `add_sus_path_loop`

- **每次 zygote 拉起应用进程**时都把该路径重新标记为 `SUS_PATH`，并归入已 umount。
- 不做存在性检查，只检查字符串非空。写错路径不会报错，只会静默无效。
- 工具会反复重建的路径就该放这里：`/sdcard/TWRP`、`/sdcard/MT2`、`/sdcard/AppManager`、`/data/local/tmp/*.jar`。
- **`/sdcard` 的坑：** 隐藏发生在内核层，不管是谁在问。如果属主进程没有被 umount（管理器里关了该 uid 的 umount），标记就不起作用。另外 `/sdcard/Android/media/<pkg>` 整棵树都属于媒体提供者的 uid，藏掉其中一个路径可能让另一个无关应用读不到自己的外部媒体。只有当你确实关掉了相关 uid 的 umount、并接受这个波及范围时才这么做。
- 没开 HMA 的 vold 应用数据支持时，`/sdcard` 路径还能通过 `/data/media/0` 这个别名访问到，两种写法都要加。

## `sus_paths_wait.txt` → `add_sus_path_loop` 后台监听

- 底层仍是 `add_sus_path_loop`，但用于启动完成时可能还没创建的路径（例如应用尚未创建自己的 `Android/data/<pkg>`）。
- NeSuSFSM 在后台检测：不存在时先不管并继续等；创建后调用 `add_sus_path_loop`；删除并重建后会重新添加（用 dev:inode 指纹捕获两次轮询之间的快速重建）。
- `app_hide.txt` 里勾选应用的沙盒目录也走同一套监听，同时覆盖 `/data/media/0/Android/...` 与 `/sdcard/Android/...`。

## `sus_maps.txt` → `add_sus_map`

- 一行一个库路径，从 `/proc/self/{maps,smaps,smaps_rollup,map_files,mem,pagemap}` 里隐藏。
- **不**隐藏匿名内存，也**不**隐藏库自身造成的 inline/PLT hook。注入检测做得好的应用仍然能发现。
- 最好在后期应用，此时目标可能已经挂载完成。路径的 dev 号必须和全局挂载命名空间一致，否则 umount 后的进程看不到这个标记。排查方法：`cat /proc/<pid>/maps | grep <路径>` 对比 `cat /proc/1/mountinfo | grep <路径>`；dev 号不同说明路径在别的挂载命名空间里，需要用 `nsenter` 进去执行。

## `kstat_paths.txt` → `add_sus_kstat` / `update_sus_kstat`

- **故意分两阶段。** `add_sus_kstat` 在**早期**暂存，此时路径还没被 bind mount / overlay 覆盖；`update_sus_kstat` 在**后期**提交，挂载完成之后修正变化的 `ino`/`dev`，同时保持 `size`/`blocks` 与挂载前一致。
- 典型用途：你 bind mount 覆盖上去的那个文件，例如伪装 `/system/etc/hosts`。
- 需要克隆完整 stat 而不只是挂载相关字段时，用脚本里的 `update_sus_kstat_full_clone`。

## `uname.txt` → `set_uname`

- 只用 `release=` 和 `version=`，其他字段内核接口已经不用了。
- `default` 表示保留真值。
- 在**早期**应用，因为有些守护进程在 `boot-completed` 之前就读了 `uname`。
- 真值在官方系统上取：`uname -r`、`uname -v`。

## `open_redirect.txt` → `add_open_redirect`

- 格式：`目标路径 重定向路径 uid方案`。
- 方案：`0` 非应用进程（uid < 10000）、`1` uid 为 0 的非 su 进程、`2` 非 su 进程、`3` 已 umount 且 uid ≥ 10000 的进程、`4` 已 umount 的进程（含大部分 init 拉起的进程）。`2`、`3`、`4` 范围很大，慎用。
- 两个路径在添加前都必须已经存在，SELinux 权限也**由你负责**：先把目标的上下文克隆到重定向目标上。
- 示例：`/system/etc/hosts /data/local/tmp/my_hosts 0`。

## `cmdline_or_bootconfig.txt` → `set_cmdline_or_bootconfig`

- 文件内容整体替换 `/proc/cmdline`（非 GKI）或 `/proc/bootconfig`（GKI）的输出。
- 用法是先 dump 真文件（`cat /proc/bootconfig`），再改你想伪装的字段，例如 `androidboot.verifiedbootstate = "green"`、`androidboot.vbmeta.device_state = "locked"`，并删掉 `androidboot.verifiedbooterror` / `androidboot.verifyerrorpart`。
- 在**早期**应用。实话实说：目前主流检测都不读这些，实际价值很低，机制留着备用。

## `config.txt` 开关

| 键 | 取值 | 生效阶段 |
| --- | --- | --- |
| `HIDE_SUS_MNTS_NON_SU` | `0`/`1` —— 对非 su 进程隐藏所有 sus 挂载 | 早期，后期再应用一次 |
| `ENABLE_LOG` | `0`/`1` —— SUSFS 内核日志 | 早期 |
| `ENABLE_AVC_LOG_SPOOFING` | `0`/`1` —— 在 AVC 日志里把 su 的 tcontext 报成 `u:r:priv_app:s0:c512,c768`，让通过 `/proc/<pid>` 枚举的 su 域检测失效 | 早期 |

早期把 `HIDE_SUS_MNTS_NON_SU` 设为 `1`，对"用 ReZygisk 但没开 TreatWheel"的场景有用：能阻止 zygote 把 sus 挂载缓存进内存。后期再改回 `0`（或者就让它开着）。

## 执行顺序与挂载隐藏脚本

模块内 `scripts/` 下的内置脚本是 `.lua`，顶部带 `meta{}` 块。它们直接从模块目录读取，
升级时换掉，配置目录里不会留旧副本：

- 早期：`apply-cmdline-bootconfig`、`apply-kstat-add`、`apply-ksu-settings`、`apply-uname`
- 后期：`apply-mount-hiding`、`apply-props`、`apply-ksu-settings`、`apply-settings`、`apply-sus-maps`、`apply-sus-paths-loop`、`apply-sus-paths`、`cleanup-markers`

`apply-mount-hiding` 会扫 `/proc/mounts`，把所有挂在 `/data/adb/modules/*` 下的挂载点收集起来交给 `add_sus_path_loop`——模块 overlay 之所以在挂载表里消失，靠的就是它。因为它依赖挂载已经存在，所以只能在后期跑。

## 快速排查

- **什么都没藏住。** 先 `su -c 'nesusfsm --status'` 看 susfs 版本和已启用特性，再确认目标进程已 umount（`uid ≥ 10000`，且没关掉该 uid 的 umount）。
- **路径过一会儿又出现了。** 你把一个会被重建的路径写进了 `sus_paths.txt`——移到 `sus_paths_loop.txt`。
- **藏完之后某个应用坏了。** 大概率是你藏了它真正在读的 `/sdcard/Android/media/<pkg>` 路径，删掉即可。
