# Versioning

Two numbers are versioned here, and both follow the same rule: **a change bumps
the part that matches what it does, never the nearest part that looks free.**

## Module version — `MAJOR.MINOR.PATCH`

| Part | Only for | Example |
| --- | --- | --- |
| `MAJOR` | something old stops working, or the shape of the module changes | switching the script runtime from shell to Lua: `.sh` no longer runs, script format changed, config comments moved |
| `MINOR` | new features, new options, new pages — nothing breaks | a new tab, a new config key, a new CLI subcommand |
| `PATCH` | fixes only. If it also adds something, it is not a patch | a crash, a wrong path, a truncated file |

A bump clears everything to its right: `2.1.3` → `3.0.0`, never `2.2.0`.

`versionCode` is derived, never chosen: `MAJOR*10000 + MINOR*100 + PATCH`. The
build refuses to package when the two disagree (`local-build.sh`).

## Core API version — `X.X.X.X`

The sandbox API that scripts call has four parts, so a script author can tell a
fix from a break at a glance. Compared left to right, missing parts count as 0.

| Part | Only for |
| --- | --- |
| 1 | breaking change: a script written for the old core stops working |
| 2 | addition: new functions or fields, nothing breaks |
| 3 | breaking fix: a fix that still changes what a script sees |
| 4 | fix: a bug fix, or nothing a script can observe |

`1.1.0.0` means "nothing broke since 1.0, one thing was added". A script asks for
a minimum with `require_core(">=1.1.0.0")` and gets a clear error instead of a
call to a function that does not exist.

`tools/check-core-version.sh` runs on every build and fails when the exported
surface of `module/core/host.lua` changed without a bump, when a shipped script
demands a newer core than the one being shipped, or when the version is
malformed.

## Releases that were renumbered

The `1.6.x` packages were numbered as patch releases although they replaced the
whole script runtime. They were also unusable: the bundled scripts lived in
`configs/`, which the installer deletes, so the module shipped with no scripts at
all. Both were withdrawn and are kept only as history:

| Old tag | Now | Why |
| --- | --- | --- |
| `v1.6.0` | `v2.0.0-rc1` | breaking: Lua runtime, `.sh` no longer executed |
| `v1.6.1` | `v2.0.0-rc2` | breaking: `#id` + `meta/` comment split; package was broken |
| — | `v2.0.0` | the first release of the 2.0 script system |

`v1.5.2` and everything before it keep their numbers: those really were patches.
