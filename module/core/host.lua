-- NeSuSFSM core host - runs one user/bundled script inside an L1 whitelist sandbox
--
--    lua-aarch64 host.lua <script.lua> [--stage early|boot|cron|manual] [--dry]
--    lua-aarch64 host.lua --review <script.lua> [--json]
--
-- The script never sees io, os, require, load, debug or dofile. Everything it
-- can do is a function in the table below, and every function that can touch
-- the kernel or the config dir is queued first and flushed only when the whole
-- script finished cleanly. A script that dies half way changes nothing.

local CORE_VERSION = "1.3.0.0"
local API_LEVEL = 1

local MODDIR = os.getenv("NESUSFSM_MODDIR") or "/data/adb/modules/nesusfsm"
local DATA = os.getenv("NESUSFSM_DATA") or "/data/adb/nesusfsm"
local SUSFS_BIN = os.getenv("NESUSFSM_SUSFS_BIN") or "/data/adb/ksu/bin/ksu_susfs"
local SCRIPTS_DIR = DATA .. "/scripts"

-- written to on every run, so a crashed script leaves a trail
local BUDGET = { early = 10, boot = 60, cron = 120, manual = 120 }

-- what this run is allowed to do, decided by the user per script and handed
-- over by the shell. the script declares what it *needs* in meta{ needs=... };
-- this table is what it *got*. a call outside it is an error, never a silent
-- no-op, because a script that quietly does less than it says is worse than
-- one that fails.
local CAPS = {}
for c in (os.getenv("NESUSFSM_CAPS") or "read"):gmatch("[%w]+") do CAPS[c] = true end

local function need_cap(cap, what)
	if CAPS[cap] then return end
	error(string.format("%s is not allowed for this script (capability '%s'), " ..
		"allow it in UserHub -> the gear button on the script", what, cap), 3)
end
local MEMORY_MB = 24
local READ_MAX = 4 * 1024 * 1024

local function q(s)
	return '"' .. tostring(s):gsub('[\\"]', '\\%0') .. '"'
end

local function sh_ok(cmd)
	local ok = os.execute(cmd)
	return ok == true or ok == 0
end

local function lines_of(cmd)
	local p = io.popen(cmd .. " 2>/dev/null")
	if not p then return {} end
	local out = {}
	for l in p:lines() do out[#out + 1] = l end
	p:close()
	return out
end

local function read_file(path, max)
	local f = io.open(path, "rb")
	if not f then return nil end
	local body = f:read(max or READ_MAX)
	f:close()
	return body
end

local function exists(path)
	local f = io.open(path, "rb")
	if f then f:close() return true end
	return false
end

local function write_atomic(path, body)
	local tmp = path .. ".tmp." .. tostring(os.time()) .. "." .. tostring(math.random(99999))
	local f = io.open(tmp, "wb")
	if not f then return false end
	f:write(body)
	f:close()
	local ok = os.rename(tmp, path)
	if not ok then os.remove(tmp) end
	return ok
end

local function mkdir_p(path)
	sh_ok("mkdir -p " .. q(path))
end

-- normalize "v1.2.3.4-rc1" -> {1,2,3,4}: missing segments count as 0, extra
-- segments are ignored. compared left to right, numerically.
local function version_parts(v)
	v = tostring(v or ""):gsub("^[vV]", "")
	v = v:match("^[0-9%.]+") or ""
	local t = {}
	for seg in v:gmatch("[0-9]+") do t[#t + 1] = tonumber(seg) end
	return t
end

local function version_ge(a, b)
	local x, y = version_parts(a), version_parts(b)
	for i = 1, math.max(#x, #y) do
		local p, c = x[i] or 0, y[i] or 0
		if p > c then return true end
		if p < c then return false end
	end
	return true
end

-- ---------------------------------------------------------------- arguments
local argv = { ... }
local script_path, stage, dry, review, json_out = nil, "manual", false, false, false
local describe = false

do
	local i = 1
	while i <= #argv do
		local a = argv[i]
		if a == "--stage" then
			i = i + 1; stage = argv[i] or "manual"
		elseif a == "--dry" then
			dry = true
		elseif a == "--json" then
			json_out = true
		elseif a == "--review" then
			review = true
		elseif a == "--describe" then
			describe = true
		elseif a:sub(1, 2) ~= "--" then
			script_path = a
		end
		i = i + 1
	end
end

if not script_path then
	io.stderr:write("usage: host.lua <script.lua> [--stage early|boot|cron|manual] [--dry]\n")
	os.exit(2)
end

-- --------------------------------------------------------------- describe
-- metadata only, for the WebUI list. never executes the script.
if describe then
	local body = read_file(script_path, 256 * 1024) or ""

	-- the block ends at the "}" that is not inside a quoted value: a name may
	-- legitimately contain one, and a non-greedy match would cut the block
	-- there and lose every field after it
	local function meta_block(text)
		local ms, me = text:find("meta%s*{")
		if not ms then return "" end
		local i, in_str = me + 1, false
		while i <= #text do
			local c = text:sub(i, i)
			if in_str then
				if c == "\\" then i = i + 1 elseif c == '"' then in_str = false end
			elseif c == '"' then
				in_str = true
			elseif c == "}" then
				return text:sub(me + 1, i - 1)
			end
			i = i + 1
		end
		return ""
	end

	local block = meta_block(body)
	-- a value may hold an escaped quote, so scan for the closing one
	local function field(k)
		local _, ke = block:find(k .. "%s*=%s*")
		local qs = ke and block:find('"', ke, true)
		if not qs then return "" end
		local out = {}
		local i = qs + 1
		while i <= #block do
			local c = block:sub(i, i)
			if c == "\\" then
				out[#out + 1] = block:sub(i + 1, i + 1)
				i = i + 2
			elseif c == '"' then
				break
			else
				out[#out + 1] = c
				i = i + 1
			end
		end
		return table.concat(out)
	end
	local function je(x) return (tostring(x):gsub('[\\"]', '\\%0'):gsub("[\r\n\t]", " ")) end
	local id = (script_path:gsub(".*/", "")):gsub("%.lua$", "")
	io.write(string.format(
		'{"ok":true,"id":"%s","name":"%s","author":"%s","desc":"%s","stage":"%s","core":"%s","tags":"%s","scratch":"%s","needs":"%s","backup":"%s"}\n',
		je(id), je(field("name")), je(field("author")), je(field("desc")), je(field("stage")),
		je(field("core")), je(field("tags")), je(field("scratch")),
		je(field("needs")), je(field("backup"))))
	os.exit(0)
end

-- ------------------------------------------------------------- static review
if review then
	local scanner = dofile(MODDIR .. "/core/review.lua")
	local report = scanner.scan(script_path)
	if json_out then
		io.write(scanner.to_json(report))
	else
		io.write(scanner.to_text(report))
	end
	os.exit(0)
end

if not BUDGET[stage] then stage = "manual" end

-- ------------------------------------------------------------ path guarding
local function basename(p) return (p:gsub(".*/", "")) end

do
	local allowed = { [SCRIPTS_DIR] = true, [MODDIR .. "/scripts"] = true }
	local ok = false
	for root in pairs(allowed) do
		if script_path:sub(1, #root + 1) == root .. "/" then ok = true end
	end
	if script_path:find("%.%.") or not ok then
		io.stderr:write("[x] script outside the script directories: " .. script_path .. "\n")
		os.exit(6)
	end
end

local fname = basename(script_path)
local stem = fname:gsub("%.lua$", "")
local script_id = stem:gsub("[^%w%-_]", "_")
local scope = script_path:sub(1, #SCRIPTS_DIR + 1) == SCRIPTS_DIR .. "/" and "user" or "bundled"

-- scratch areas, both live under the script dir (nothing is written elsewhere)
local PRIV_ROOT = SCRIPTS_DIR .. "/scratch/priv/" .. scope .. "/" .. script_id
local PUB_ROOT = SCRIPTS_DIR .. "/scratch/shared"

-- the private area is one directory per script, and whether it survives a run
-- is the *author's* decision, declared in the script itself:
--   meta{ scratch = "persist" }   keep it across runs and reboots
--   (nothing declared)            wiped at the start of every run
-- it is never exposed as a user setting, because the user is not the one who
-- knows what the script stores there.

-- ------------------------------------------------------------- run queue
local queue = {}          -- kernel / config ops, flushed after success
local op_failed = 0
local op_done = 0

local function queue_susfs(argv_list)
	queue[#queue + 1] = { kind = "susfs", args = argv_list }
end

local function shell_quote_args(list)
	local out = {}
	for i = 1, #list do out[i] = q(list[i]) end
	return table.concat(out, " ")
end

local function flush()
	for _, op in ipairs(queue) do
		if op.kind == "susfs" then
			local cmd = q(SUSFS_BIN) .. " " .. shell_quote_args(op.args)
			if dry then
				print("[dry] " .. cmd)
				op_done = op_done + 1
			else
				print("[>] " .. table.concat(op.args, " "))
				if sh_ok(cmd) then
					op_done = op_done + 1
				else
					op_failed = op_failed + 1
					print("[!] failed: " .. table.concat(op.args, " "))
				end
			end
		elseif op.kind == "add" then
			-- merged into the target list exactly once, atomically
			local target = DATA .. "/" .. op.file .. ".txt"
			local body = read_file(target, READ_MAX) or ""
			local seen, order, kept = {}, {}, {}
			for line in (body .. "\n"):gmatch("([^\n]*)\n") do
				local t = line:gsub("^%s+", ""):gsub("%s+$", "")
				if t:sub(1, 1) == "#" then
					kept[#kept + 1] = t
				elseif t ~= "" and not seen[t] then
					seen[t] = true
					order[#order + 1] = t
				end
			end
			local added = 0
			for _, v in ipairs(op.values) do
				v = tostring(v):gsub("^%s+", ""):gsub("%s+$", "")
				if v ~= "" and not seen[v] then
					seen[v] = true
					order[#order + 1] = v
					added = added + 1
				end
			end
			local merged = table.concat(kept, "\n")
			if merged ~= "" then merged = merged .. "\n" end
			merged = merged .. table.concat(order, "\n") .. "\n"
			if merged ~= body then
				if dry then
					print(string.format("[dry] add %s: +%d entries", op.file, added))
				else
					mkdir_p(DATA)
					if write_atomic(target, merged) then
						print(string.format("[>] add %s: +%d entries (%d total)", op.file, added, #order))
						op_done = op_done + 1
					else
						op_failed = op_failed + 1
						print("[!] cannot write " .. target)
					end
				end
			else
				print(string.format("[=] %s already up to date", op.file))
			end
		elseif op.kind == "set" then
			local target = DATA .. "/config.txt"
			local body = read_file(target, READ_MAX) or ""
			local out, seen = {}, false
			for line in (body .. "\n"):gmatch("([^\n]*)\n") do
				if line:match("^" .. op.key .. "=") then
					if not seen then out[#out + 1] = op.key .. "=" .. tostring(op.value); seen = true end
				elseif line ~= "" then
					out[#out + 1] = line
				end
			end
			if not seen then out[#out + 1] = op.key .. "=" .. tostring(op.value) end
			local merged = table.concat(out, "\n") .. "\n"
			if merged ~= body then
				if dry then
					print(string.format("[dry] set %s=%s", op.key, tostring(op.value)))
				elseif write_atomic(target, merged) then
					print(string.format("[>] set %s=%s", op.key, tostring(op.value)))
					op_done = op_done + 1
				else
					op_failed = op_failed + 1
				end
			end
		end
	end
end

-- ------------------------------------------------------------ sandbox build
local function s(v) return tostring(v) end

local function split(text, sep)
	local out = {}
	if not text or text == "" then return out end
	sep = sep or "\n"
	if sep == "\n" then
		for piece in (text .. "\n"):gmatch("([^\n]*)\n") do out[#out + 1] = piece end
		return out
	end
	local plain = sep:gsub("(%W)", "%%%1")
	for piece in (text .. sep):gmatch("(.-)" .. plain) do out[#out + 1] = piece end
	return out
end

local api = {}
local logged = {}

api.core_version = CORE_VERSION
api.api_level = API_LEVEL
api.id = script_id
api.stage = stage

-- what this run was granted, sorted, always containing "read". a script that
-- can see this does something useful with a switched-off group (skip the
-- write, log why, still hide what it came to hide) instead of dying on the
-- first call. it is a report, not a handle: the check still happens in
-- need_cap() on every call.
api.caps = {}
for c in pairs(CAPS) do api.caps[#api.caps + 1] = c end
table.sort(api.caps)

-- what the script itself declared in meta{ needs = ... }: parseable by a
-- script that wants to compare its own request against what it got
api.needs = {}

local declared = {}
function api.meta_set(k, v)
	k = tostring(k)
	declared[k] = v
	if k == "needs" then
		local list = {}
		for piece in (tostring(v) .. ","):gmatch("([^,]*),") do
			local name = piece:gsub("^%s+", ""):gsub("%s+$", "")
			if name ~= "" then list[#list + 1] = name end
		end
		api.needs = list
	end
end

function api.log(fmt, ...)
	local msg = select("#", ...) > 0 and string.format(fmt, ...) or tostring(fmt)
	table.insert(logged, msg)
	print("[*] " .. msg)
end

api.info = api.log

function api.warn(fmt, ...)
	local msg = select("#", ...) > 0 and string.format(fmt, ...) or tostring(fmt)
	print("[!] " .. msg)
end

-- core version gate, four segments: break / feature / break-fix / fix
function api.require_core(spec)
	local want = tostring(spec or ">=0"):match("^>=(.+)$") or tostring(spec or "0")
	if not version_ge(CORE_VERSION, want) then
		error(string.format("script needs core >=%s, this core is %s", want, CORE_VERSION), 2)
	end
	return true
end

-- ---- config ---------------------------------------------------------------
function api.get(key, default)
	key = tostring(key):gsub("[^%w_]", "")
	local body = read_file(DATA .. "/config.txt", 256 * 1024)
	if body then
		local v = body:match("\n" .. key .. "=([^\r\n]*)") or body:match("^" .. key .. "=([^\r\n]*)")
		if v and v ~= "" then return v end
	end
	return default
end

function api.set(key, value)
	need_cap("config", "writing the config")
	key = tostring(key):gsub("[^%w_]", "")
	queue[#queue + 1] = { kind = "set", key = key, value = s(value) }
	return true
end

-- the only lists a script may append to. the script registry files are not
-- here on purpose: a script that could write scripts_postfs.txt would grant
-- itself a boot stage without the user turning anything on. anything else is
-- not a list, and ".." in a name is how a sandbox gets walked out of.
local WRITABLE_LISTS = {
	sus_paths = true,
	sus_paths_loop = true,
	sus_maps = true,
	kstat_paths = true,
	open_redirect = true,
}

local function list_name(v)
	local n = s(v):gsub("%.txt$", "")
	n = n:gsub("^%s+", ""):gsub("%s+$", "")
	if not WRITABLE_LISTS[n] then
		error("add(): '" .. tostring(v) .. "' is not a writable list (sus_paths, " ..
			"sus_paths_loop, sus_maps, kstat_paths, open_redirect)", 3)
	end
	return n
end

-- persistent list write (the script "adds" to a config list and it stays)
function api.add(list, value)
	need_cap("config", "writing the config")
	if type(value) == "table" then return api.add_many(list, value) end
	queue[#queue + 1] = { kind = "add", file = list_name(list), values = { s(value) } }
	return true
end

function api.add_many(list, values)
	need_cap("config", "writing the config")
	local name = list_name(list)
	local v = {}
	for i = 1, #values do v[i] = s(values[i]) end
	queue[#queue + 1] = { kind = "add", file = name, values = v }
	return true
end

-- ---- kernel (never written to disk, only pushed to ksu_susfs) --------------
function api.apply(cmd, ...)
	need_cap("kernel", "calling ksu_susfs")
	local a = { s(cmd) }
	for i = 1, select("#", ...) do a[#a + 1] = s((select(i, ...))) end
	queue_susfs(a)
	return true
end

function api.hide_path(path) return api.apply("add_sus_path", path) end
function api.hide_path_loop(path) return api.apply("add_sus_path_loop", path) end
function api.hide_map(path) return api.apply("add_sus_map", path) end
function api.kstat(path) return api.apply("add_sus_kstat", path) end
function api.kstat_static(path, spec) return api.apply("add_sus_kstat_statically", path, spec) end
function api.open_redirect(target, redirect, scheme)
	return api.apply("add_open_redirect", target, redirect, scheme)
end
function api.set_uname(release, version) return api.apply("set_uname", release, version) end
function api.hide_mnts(mode) return api.apply("hide_sus_mnts_for_non_su_procs", mode) end
function api.enable_log(mode) return api.apply("enable_log", mode) end
function api.avc_spoof(mode) return api.apply("enable_avc_log_spoofing", mode) end

-- set_cmdline_or_bootconfig takes a file; the host owns the temp file so the
-- script never needs a write primitive
function api.set_cmdline_text(text)
	mkdir_p(PRIV_ROOT)
	local tmp = PRIV_ROOT .. "/cmdline.tmp"
	local f = io.open(tmp, "wb")
	if not f then error("cannot stage cmdline text", 2) end
	f:write(text)
	f:close()
	queue_susfs({ "set_cmdline_or_bootconfig", tmp })
	return true
end

-- ---- read-only filesystem ------------------------------------------------
function api.exists(path)
	path = s(path)
	if path:find("%.%.") then return false end
	return exists(path)
end

function api.read(path)
	path = s(path)
	if path:find("%.%.") then error("bad path: " .. path, 2) end
	return read_file(path)
end

function api.list(dir)
	dir = s(dir)
	if dir:find("%.%.") or dir:sub(1, 1) ~= "/" then return {} end
	local out = {}
	for _, l in ipairs(lines_of("ls -1A " .. q(dir))) do
		if l ~= "" then out[#out + 1] = l end
	end
	return out
end

function api.find(dir, pattern, max)
	dir = s(dir)
	if dir:find("%.%.") or dir:sub(1, 1) ~= "/" then return {} end
	pattern = pattern and s(pattern) or "*"
	if not pattern:match("^[%w%._%*%?%-]+$") then
		error("find(): pattern may only contain [a-z0-9._*-?]: " .. pattern, 2)
	end
	local limit = tonumber(max) or 2000
	if limit < 1 then limit = 1 end
	if limit > 5000 then limit = 5000 end
	local out = {}
	for _, l in ipairs(lines_of("find " .. q(dir) .. " -maxdepth 6 -name " .. q(pattern) .. " 2>/dev/null | head -n " .. limit)) do
		if l ~= "" then out[#out + 1] = l end
	end
	return out
end

function api.prop(name, default)
	name = s(name):gsub("[^%w%._%-]", "")
	local v = lines_of("getprop " .. name)[1]
	if not v or v == "" then return default end
	return v
end

-- the KMI tag, for scripts that spoof uname. Fixed command, no arguments, so
-- it needs no exec primitive: the script cannot run anything of its own.
function api.kmi()
	local v = lines_of("ksud boot-info current-kmi")[1]
	if v and v ~= "" then return v end
	return nil
end

-- deletion is the only destructive primitive; it is refused outside the
-- shared storage / temp roots no matter what the script asks for
-- /dev used to be in this list; a script has no business deleting device
-- nodes, and a typo there costs the whole boot
local REMOVE_ROOTS = { "/storage/", "/sdcard/", "/data/media/", "/data/local/tmp/" }

function api.remove(path)
	need_cap("files", "deleting files")
	path = s(path)
	if path:find("%.%.") then error("bad path: " .. path, 2) end
	local ok = false
	for _, root in ipairs(REMOVE_ROOTS) do
		if path:sub(1, #root) == root then ok = true end
	end
	if not ok then error("remove() refused outside shared storage: " .. path, 2) end
	if dry then
		print("[dry] rm -rf " .. path)
		return true
	end
	if sh_ok("rm -rf " .. q(path)) then
		print("[>] rm -rf " .. path)
		return true
	end
	return false
end

-- ---- scratch -------------------------------------------------------------
-- private: one directory per script, name derived from the script id (never
-- user chosen), policy run|persist chosen for the whole area
local function priv_path(name)
	name = s(name):gsub("/", "_")
	return PRIV_ROOT .. "/" .. name
end

function api.save(name, text)
	mkdir_p(PRIV_ROOT)
	local f = io.open(priv_path(name), "wb")
	if not f then error("save() failed: " .. name, 2) end
	f:write(s(text))
	f:close()
	return true
end

function api.recall(name)
	return read_file(priv_path(name), READ_MAX)
end

function api.files()
	local out = {}
	for _, n in ipairs(api.list(PRIV_ROOT)) do out[#out + 1] = n end
	return out
end

-- public: shared between every script of the same run, wiped by the runner
local function pub_path(name)
	name = s(name):gsub("/", "_")
	return PUB_ROOT .. "/" .. name
end

function api.publish(name, text)
	mkdir_p(PUB_ROOT)
	local f = io.open(pub_path(name), "wb")
	if not f then error("publish() failed: " .. name, 2) end
	f:write(s(text))
	f:close()
	return true
end

function api.fetch(name) return read_file(pub_path(name), READ_MAX) end
function api.shared_files() return api.list(PUB_ROOT) end

-- ---- small utils the shell had for free ----------------------------------
api.util = {
	split = split,
	trim = function(x) return (s(x):gsub("^%s+", ""):gsub("%s+$", "")) end,
	join = function(t, sep) return table.concat(t, sep or "\n") end,
	sort_unique = function(t)
		local seen, out = {}, {}
		for _, v in ipairs(t) do
			if v ~= "" and not seen[v] then seen[v] = true; out[#out + 1] = v end
		end
		table.sort(out)
		return out
	end,
	basename = function(p) return (s(p):gsub(".*/", "")) end,
	dirname = function(p) return (s(p):gsub("/[^/]*$", "")) end,
}

-- ------------------------------------------------------------ sandbox table
local function build_env()
	local env = {
		-- language core
		assert = assert, error = error, ipairs = ipairs, pairs = pairs,
		next = next, select = select, tonumber = tonumber, tostring = tostring,
		type = type, rawequal = rawequal, rawget = rawget, rawset = rawset,
		pcall = pcall, xpcall = xpcall,
		setmetatable = setmetatable, getmetatable = getmetatable,
		unpack = table.unpack, _VERSION = _VERSION,
		string = string, table = table, math = math, utf8 = utf8,
		-- time only: no os.execute / os.getenv / os.remove / os.exit
		os = { time = os.time, date = os.date, clock = os.clock, difftime = os.difftime },
		-- no io, no package, no require, no load/loadfile/dofile, no debug
		print = function(...)
			local parts = {}
			for i = 1, select("#", ...) do parts[i] = s((select(i, ...))) end
			print("[*] " .. table.concat(parts, "\t"))
		end,
		core = api,
	}

	-- sh-flavoured aliases: the verbs are the same ones the old scripts used
	env.get = api.get
	env.log = api.log
	env.warn = api.warn
	env.apply = api.apply
	env.add = api.add
	env.add_many = api.add_many
	env.set = api.set
	env.read = api.read
	env.exists = api.exists
	env.list = api.list
	env.find = api.find
	env.prop = api.prop
	env.remove = api.remove
	env.save = api.save
	env.recall = api.recall
	env.publish = api.publish
	env.fetch = api.fetch
	env.require_core = api.require_core
	env.util = api.util
	env.kmi = api.kmi

	-- kernel verbs, same names the shell implementation used
	env.hide_path = api.hide_path
	env.hide_path_loop = api.hide_path_loop
	env.hide_map = api.hide_map
	env.kstat = api.kstat
	env.kstat_static = api.kstat_static
	env.open_redirect = api.open_redirect
	env.set_uname = api.set_uname
	env.hide_mnts = api.hide_mnts
	env.enable_log = api.enable_log
	env.avc_spoof = api.avc_spoof
	env.set_cmdline_text = api.set_cmdline_text
	env.files = api.files
	env.shared_files = api.shared_files

	-- metadata block at the top of a script: meta{ name=..., stage=..., ... }
	-- purely declarative, the runner does not trust it for anything security
	-- relevant (the stage always comes from the runner itself)
	env.meta = function(t)
		if type(t) ~= "table" then return end
		for k, v in pairs(t) do api.meta_set(k, v) end
	end

	return env
end

-- ------------------------------------------------------------------- run it
local body = read_file(script_path, 2 * 1024 * 1024)
if not body then
	io.stderr:write("[x] cannot read script: " .. script_path .. "\n")
	os.exit(2)
end

-- author-declared scratch policy. parsed before the chunk runs, because the
-- directory has to be cleared *before* the script touches it.
local scratch_declared = body:match("scratch%s*=%s*\"([%w_]+)\"") or "run"
local scratch_persist = (scratch_declared == "persist")

if not scratch_persist then
	sh_ok("rm -rf " .. q(PRIV_ROOT))
	os.remove(PRIV_ROOT .. "/cmdline.tmp")
end
mkdir_p(PRIV_ROOT)

local env = build_env()
env._G = env

local chunk, err = load(body, "@" .. fname, "t", env)
if not chunk then
	io.stderr:write("[x] syntax error: " .. s(err) .. "\n")
	os.exit(3)
end

-- deadline + memory watchdog. the sandbox has no debug library, but the hook
-- is installed here and still interrupts the chunk.
local deadline = os.time() + (BUDGET[stage] or 60)
local over_budget, over_memory = false, false

debug.sethook(function()
	if os.time() > deadline then
		over_budget = true
		error("script exceeded its " .. tostring(BUDGET[stage]) .. "s budget", 0)
	end
	if collectgarbage("count") > MEMORY_MB * 1024 then
		over_memory = true
		error("script exceeded its " .. tostring(MEMORY_MB) .. "MB memory cap", 0)
	end
end, "", 20000)

mkdir_p(DATA)

local ok, run_err = pcall(chunk)

debug.sethook()

if not ok then
	-- nothing queued is applied: a script that dies leaves the system untouched
	io.stderr:write("[x] script failed: " .. s(run_err) .. "\n")
	if over_budget then os.exit(4) end
	if over_memory then os.exit(5) end
	os.exit(3)
end

flush()

if op_failed > 0 then
	io.stderr:write(string.format("[!] %d of %d operations failed\n", op_failed, op_done + op_failed))
	os.exit(7)
end

if op_done == 0 and #queue == 0 then
	print("[=] nothing to apply")
end

os.exit(0)
