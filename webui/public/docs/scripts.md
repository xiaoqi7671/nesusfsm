# NeSuSFSM — Scripts

A script is a `.lua` file in `/data/adb/nesusfsm/scripts/user`. It is **not** run
by the system shell: the bundled Lua 5.4.9 starts a host that hands the script a
small whitelist of functions and nothing else. No `io`, no `os.execute`, no
`require`, no `load`, no `debug` — a script that asks for them fails at once
instead of doing something clever.

Shell scripts are not executed at all. A `.sh` left over from an older version is
either removed (the five that shipped with 1.5.x) or parked in
`scripts/legacy/` (yours). It is kept, it is never run.

## The file

```lua
-- a comment, like always
meta{ name = "Hide my tools", author = "me", desc = "what it does",
      tags = "hiding, tools", scratch = "persist", core = ">=1.1.0.0" }

require_core(">=1.1.0.0")

local function main()
    hide_path_loop("/data/local/tmp/tools")
end

main()
```

| Field | Meaning |
| --- | --- |
| `name` | title shown in the UserHub list; the file name is used when empty |
| `author` | shown under the title |
| `desc` | one line: what the script does. It is what you read before approving |
| `tags` | comma separated, used by the tag filter in the UserHub |
| `scratch` | `"persist"` keeps this script's private scratch area across runs; anything else wipes it every run |
| `needs` | capability groups this script cannot work without: `kernel`, `config`, `files`. A request, never a grant — the user allows them |
| `backup` | `"off"` keeps this script out of the snapshots. Say it only if the file must not be protected; the review screen shows it |
| `core` | the oldest core this script works with, same form as `require_core` |
| `stage` | free-form hint, informational only: the stage comes from the registry, not from the script |

The WebUI edits these fields for you (the gear button on a script). Nothing else
in the file is touched, and editing only this block does **not** cancel an
approval you already gave.

## What a script gets

| Call | What it does | Touches |
| --- | --- | --- |
| `get(key[, default])` | read a `config.txt` value | nothing |
| `set(key, value)` | write one `config.txt` value | config dir |
| `add(list, value)` | append to one of the five config lists, deduped | config dir |
| `add_many(list, {...})` | append several, deduped | config dir |
| `apply(cmd, ...)` | raw `ksu_susfs` call | kernel only |
| `hide_path` / `hide_path_loop` / `hide_map` / `kstat` / `kstat_static` / `open_redirect` / `set_uname` / `hide_mnts` / `enable_log` / `avc_spoof` | named wrappers for the calls above | kernel only |
| `set_cmdline_text(text)` | stage text, then hand it to `set_cmdline_or_bootconfig` | kernel only |
| `read` / `exists` / `list` / `find` / `prop` / `kmi` | read-only lookups | nothing |
| `remove(path)` | delete, **only** under `/storage`, `/sdcard`, `/data/media`, `/data/local/tmp` | shared storage |
| `save` / `recall` / `files` | this script's private scratch | `scripts/scratch/priv/...` |
| `publish` / `fetch` / `shared_files` | scratch shared by the whole run | `scripts/scratch/shared` |
| `util.*` | `trim`, `split`, `join`, `read_lines`, `write_lines`, … | nothing |
| `log` / `warn` | write a line to the run log | log only |
| `core.id` / `core.dir` / `core.version` | identity of the running script | nothing |
| `core.caps` / `core.needs` | groups this run was allowed / groups the script declared | nothing |

The writable lists are exactly `sus_paths`, `sus_paths_loop`, `sus_maps`,
`kstat_paths` and `open_redirect`. Anything else — including the script registry
files and any name with a `/` or `..` in it — is refused with an error, so a
script cannot walk out of the config dir or grant itself a boot stage.

`apply` pushes **to the kernel only**. It never writes a config file: that is how
the bundled scripts work, so a reboot reapplies exactly what your config files
say and nothing else. `add` and `set` are the only door into the config dir, and
they are what the approval screen warns you about.

Kernel and config calls are **queued and flushed only when the script finished
cleanly**. A script that dies halfway changes nothing: you cannot end up with
half a list applied.

## Language notes

This is Lua, so `if … then … end`, `for i = 1, n do … end`, and `local` are your
friends; `..` joins strings, `%s` is a format specifier for `string.format`.
Everything you know from shell is *almost* here, but not quite:

| shell | here |
| --- | --- |
| `if [ -f "$p" ]; then` | `if exists(p) then` |
| `for p in ${list[@]}` | `for _, p in ipairs(list("sus_paths.txt")) do` |
| `$(cat file)` | `read("file")` |
| `echo x >> file` | `add("sus_paths.txt", x)` |
| `ksu_susfs add_sus_path /x` | `hide_path("/x")` or `apply("add_sus_path", "/x")` |
| `$1 $2` | function arguments |

There is no shell pipeline, no `|`, no backticks, no globbing. If you need to
parse something, read it and use `string.gmatch`.

## What a script is allowed to do

Four capability groups. Read-only calls are always allowed; the other three are
switches the **user** owns, per script, behind the gear button in the UserHub:

| Group | Covers | Default |
| --- | --- | --- |
| read | `read`, `exists`, `list`, `find`, `prop`, `kmi`, `get`, `util.*`, `log` | always on, not a switch |
| kernel | `apply`, `hide_*`, `kstat`, `set_uname`, `hide_mnts`, `enable_log`, `avc_spoof`, `set_cmdline_text` | on |
| config | `set`, `add`, `add_many` (writes that survive a reboot) | **off** |
| files | `remove` | **off** |

`meta{ needs = "kernel,config" }` is the author saying "I cannot work without
these". It does not hand anything over: the user allows it, and the same
allowance is what the sandbox enforces. A script that declares a need the user
has not allowed is refused **before** its first line runs — half a script is
worse than none — and the error names the missing group.

Declaring a need is also reviewed, and every group carries a weight: kernel is
low (it is what the module is for), config is medium (it outlives the run), files
is high (a deleted file does not come back). Importing or first running a script
shows its groups with the function names and line numbers that use them, and you
tick the ones to allow — not one "confirm" that hands over everything the author
declared. A group the script uses but never declared is called out and stays
unticked: let it fail where it would have reached, rather than write the config
quietly.

A script can see what it got: `core.caps` is the list of allowed groups, and
`core.needs` is its own declaration. A good script skips the write and logs why
when config is switched off, instead of dying half way.

A grant belongs to the content it was given for: the switch record is bound to
the file's md5, so replacing the file puts the script back on `read,kernel` and
marks its card "permissions to confirm". A new release does not inherit what an
older one was allowed.

The five shipped scripts have fixed capabilities, part of the module: the gear
button shows them read-only. The lever for one you do not want is its stage.

## Approval

A user script does not run until you approve that exact file. The UserHub shows
the static review first — every call it can make, with line numbers and literal
arguments, plus the scratch policy it declares — and the approval is stored with
the file's md5.

Edit one line of code and the approval is gone; the script goes back to "needs
approval". Edit only its `meta{}` block (name, tags, scratch) and the approval is
kept, because the code is byte for byte the same.

Shipped scripts (the five bundled ones) are reviewed in the repository and need
no approval.

## Scratch areas

| Area | Path | Lifetime |
| --- | --- | --- |
| Private | `scripts/scratch/priv/<scope>/<script id>/` | wiped at the start of every run unless the script declares `scratch = "persist"` |
| Public | `scripts/scratch/shared/` | always one run: empty at the start, removed at the end |

The directory name comes from the script id, never from the script itself, and
nothing outside `scripts/` is writable. The lifetime is the **author's** decision:
the person writing the script is the only one who knows what it stores there.
There is no user-facing switch for it, and the review screen shows what the
script declared before you approve it.

## Snapshots

A snapshot holds the config files, `meta/`, your scripts and both scratch areas
— everything this module keeps on the device. Two documented ways out: rename a
data file to `*.nobak`, or declare `backup = "off"` in a script's `meta{}`. The
second one is shown in the review report, because a script that is not protected
is a decision the user should see before approving it, not a surprise after a
restore.

The approval list (`script_trust`) and the capability switches
(`script_caps`) are inside it as well, with their change log: both are your
decisions, and redoing them means re-reading code. Both are bound to an md5, so a
restored entry can only ever match the code that came out of the same archive.

Restoring puts those same files back. Approvals come back with them — correct,
since both are from the same moment — but nobody expects it, so the restore names
the scripts it revived and says their approvals came along.

A snapshot is one `.tar.gz`; the description lives inside it as `MANIFEST`, so
there is no sidecar `.meta` to lose and a copied archive still says when and why
it was taken.

## Stages and budgets

| Stage | Where | Budget |
| --- | --- | --- |
| post-fs-data (early) | `scripts_postfs.txt` | 10 s |
| boot-completed | `scripts_bootcompleted.txt` | 60 s |
| cron / manual | `scripts_cron.txt`, *Run* button | 120 s |

Memory is capped at 24 MB per run. Hitting either limit aborts the script with
nothing applied. A script registered for both early and boot runs twice; keep
early scripts short and do not touch files there, the kernel is still coming up.

## From a terminal

```sh
su -c 'nesusfsm --scripts-json'                  # inventory, as JSON
su -c 'nesusfsm --review /data/adb/nesusfsm/scripts/user/x.lua'
su -c 'nesusfsm --approve /data/adb/nesusfsm/scripts/user/x.lua'
su -c 'nesusfsm --revoke  /data/adb/nesusfsm/scripts/user/x.lua'
su -c 'nesusfsm --set-script-meta <file> name "New title"'
su -c 'nesusfsm --script-caps /data/adb/nesusfsm/scripts/user/x.lua'
su -c 'nesusfsm --set-script-caps /data/adb/nesusfsm/scripts/user/x.lua read,kernel,config'
su -c 'nesusfsm --caps-log 20'                   # who changed what, and when
su -c 'nesusfsm --run-script /data/adb/nesusfsm/scripts/user/x.lua'
su -c 'nesusfsm --purge-legacy'                  # sweep old .sh files
```

`--run-script` only accepts `.lua` and only inside the script directories.

## Core version

The core API has a four-part version: breaking change, addition, breaking fix,
fix — compared left to right, missing parts count as 0. A script can demand a
minimum with `require_core(">=1.1.0.0")` and fails with a clear message instead
of calling a function that does not exist on an older core.
