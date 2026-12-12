-- NeSuSFSM core review - static scanner for a script, no execution at all
--
--    lua-aarch64 host.lua --review <script.lua> [--json]
--
-- It tokenizes the source (comments and long strings handled properly), then
-- lists every call that can reach the kernel, the config dir or the shared
-- storage, with its line number and literal arguments where the script used
-- them. The point is that the user can read a script they did not write and
-- see what it is going to do before approving it.

local M = {}

local HIGH = {
	apply = true, set_uname = true, set_cmdline_text = true,
	remove = true, set = true,
}

local MED = {
	hide_path = true, hide_path_loop = true, hide_map = true,
	kstat = true, kstat_static = true, open_redirect = true,
	hide_mnts = true, enable_log = true, avc_spoof = true,
	add = true, add_many = true,
}

-- reading is not dangerous by itself but it is what a fingerprinting script
-- does, so it is still worth showing; pure logging is not
local LOW = {
	read = true, list = true, find = true,
}

-- names that exist in stock Lua but are deliberately absent here
local BLOCKED = {
	io = "文件读写", os = "系统调用", require = "加载外部模块",
	load = "动态执行代码", loadfile = "加载文件", dofile = "执行文件",
	debug = "调试库（可绕过沙箱）", package = "模块系统",
}

local DESC = {
	apply = "直接调用 ksu_susfs",
	set_uname = "改写内核 uname",
	set_cmdline_text = "改写 cmdline/bootconfig 内容",
	remove = "删除文件（限共享存储）",
	set = "写 config.txt 配置项",
	add = "写入配置列表（持久）",
	add_many = "批量写入配置列表（持久）",
	hide_path = "隐藏 sus 路径",
	hide_path_loop = "按进程重复隐藏路径",
	hide_map = "隐藏内存映射",
	kstat = "伪造 kstat 信息",
	kstat_static = "以固定规格伪造 kstat",
	open_redirect = "重定向文件打开",
	hide_mnts = "隐藏非 root 进程挂载",
	enable_log = "开关 susfs 日志",
	avc_spoof = "伪造 AVC 日志",
	read = "读取系统文件",
	list = "列目录",
	find = "遍历查找文件",
}

-- --------------------------------------------------------------- tokenizer
local function lex(src)
	local toks = {}
	local i, line, n = 1, 1, #src

	local function push(kind, text, ln)
		toks[#toks + 1] = { kind = kind, text = text, line = ln }
	end

	while i <= n do
		local c = src:sub(i, i)
		if c == "\n" then
			line = line + 1
			i = i + 1
		elseif c:match("%s") then
			i = i + 1
		elseif src:sub(i, i + 1) == "--" then
			local s, e, eq = src:find("^%-%-%[(=*)%[", i)
			if s then
				local close = "]" .. eq .. "]"
				local cs, ce = src:find(close, e + 1, true)
				if cs then
					line = line + select(2, src:sub(i, ce):gsub("\n", ""))
					i = ce + 1
				else
					i = n + 1
				end
			else
				local nl = src:find("\n", i, true)
				i = nl and nl or n + 1
			end
		elseif src:find("^%[(=*)%[", i) then
			local _, e, eq = src:find("^%[(=*)%[", i)
			local close = "]" .. eq .. "]"
			local cs, ce = src:find(close, e + 1, true)
			local stop = ce or n
			line = line + select(2, src:sub(i, stop):gsub("\n", ""))
			push("string", src:sub(i, stop), line)
			i = stop + 1
		elseif c == '"' or c == "'" then
			local j = i + 1
			local buf = c
			while j <= n do
				local d = src:sub(j, j)
				buf = buf .. d
				if d == "\\" then
					buf = buf .. src:sub(j + 1, j + 1)
					j = j + 2
				elseif d == c then
					j = j + 1
					break
				else
					if d == "\n" then line = line + 1 end
					j = j + 1
				end
			end
			push("string", buf, line)
			i = j
		elseif c:match("[%a_]") then
			local word = src:match("^[%a_][%w_]*", i)
			push("name", word, line)
			i = i + #word
		elseif c:match("%d") then
			local num = src:match("^[%d%.]+[xX]?[%d%a]*", i)
			push("number", num, line)
			i = i + #num
		else
			push("sym", c, line)
			i = i + 1
		end
	end

	return toks
end

-- collect the argument tokens of a call, returns text, literal, inside_loop
local function collect_args(toks, open_index)
	local depth = 0
	local parts = {}
	local literal = true
	local i = open_index
	while i <= #toks do
		local t = toks[i]
		if t.kind == "sym" and t.text == "(" then
			depth = depth + 1
			if depth > 1 then parts[#parts + 1] = "(" end
		elseif t.kind == "sym" and t.text == ")" then
			depth = depth - 1
			if depth == 0 then break end
			parts[#parts + 1] = ")"
		elseif t.kind == "sym" and t.text == "," then
			parts[#parts + 1] = ", "
		else
			if t.kind == "name" and not (t.text == "true" or t.text == "false" or t.text == "nil") then
				literal = false
			end
			parts[#parts + 1] = t.text
		end
		i = i + 1
	end
	local txt = table.concat(parts)
	if #txt > 90 then txt = txt:sub(1, 87) .. "..." end
	return txt, literal
end

function M.scan(path)
	local f = io.open(path, "rb")
	if not f then
		return { ok = false, error = "cannot read " .. tostring(path), findings = {} }
	end
	local src = f:read(2 * 1024 * 1024) or ""
	f:close()

	local toks = lex(src)
	local findings = {}
	local blocked = {}
	local require_core = nil
	local scratch = src:match("scratch%s*=%s*\"([%w_]+)\"") or "run"
	-- what the author says it cannot work without, and whether it asked to be
	-- left out of the snapshots; both are shown before anyone approves it
	local needs = src:match("needs%s*=%s*\"([%w_,]-)\"") or ""
	local backup = src:match("backup%s*=%s*\"([%w_]+)\"") or "on"
	local nlines = 1
	for _ in src:gmatch("\n") do nlines = nlines + 1 end

	local loop_depth = 0
	for idx, t in ipairs(toks) do
		if t.kind == "name" then
			if t.text == "for" or t.text == "while" or t.text == "repeat" then
				loop_depth = loop_depth + 1
			elseif t.text == "end" or t.text == "until" then
				if loop_depth > 0 then loop_depth = loop_depth - 1 end
			end

			local nxt = toks[idx + 1]
			local prev = toks[idx - 1]

			-- a call is "name (" and not a table field access "a.name("
			local is_call = nxt and nxt.kind == "sym" and nxt.text == "("
				and not (prev and prev.kind == "sym" and prev.text == "." or prev and prev.kind == "sym" and prev.text == ":")

			if is_call then
				local args, literal = collect_args(toks, idx + 1)

				if t.text == "require_core" then
					require_core = args:gsub('"', ""):gsub("'", ""):gsub("^%s*>=?", "")
				else
					local risk = nil
					if HIGH[t.text] then risk = "high"
					elseif MED[t.text] then risk = "medium"
					elseif LOW[t.text] then risk = "low" end

					if risk then
						findings[#findings + 1] = {
							line = t.line,
							call = t.text,
							risk = risk,
							args = args,
							literal = literal,
							in_loop = loop_depth > 0,
							desc = DESC[t.text] or "",
						}
					end
				end
			elseif BLOCKED[t.text] and not (prev and (prev.text == "." or prev.text == ":")) then
				local allow = false
				if t.text == "os" then
					local a, b = toks[idx + 1], toks[idx + 2]
					-- os.time/date/clock/difftime are the only members left in place
					if a and a.text == "." and b and not (b.text == "execute" or b.text == "getenv"
						or b.text == "remove" or b.text == "rename" or b.text == "exit" or b.text == "tmpname") then
						allow = true
					end
				end
				if not allow then
					blocked[#blocked + 1] = { name = t.text, line = t.line, why = BLOCKED[t.text] }
				end
			end
		end
	end

	local worst = "none"
	for _, fd in ipairs(findings) do
		if fd.risk == "high" then worst = "high"
		elseif fd.risk == "medium" and worst ~= "high" then worst = "medium"
		elseif fd.risk == "low" and worst == "none" then worst = "low" end
	end

	return {
		ok = true,
		script = (path:gsub(".*/", "")),
		path = path,
		lines = nlines,
		require_core = require_core,
		scratch = scratch,
		needs = needs,
		backup = backup,
		findings = findings,
		blocked = blocked,
		risk = worst,
	}
end

local RISK_TAG = { high = "[高]", medium = "[中]", low = "[低]", none = "[—]" }
local RISK_ZH = { high = "高", medium = "中", low = "低", none = "无" }

function M.to_text(r)
	local out = {}
	if not r.ok then
		return "[x] " .. tostring(r.error) .. "\n"
	end
	out[#out + 1] = string.format("script : %s  (%d 行)", r.script, r.lines)
	if r.require_core then
		out[#out + 1] = string.format("core   : 要求 >= %s", r.require_core)
	end
	out[#out + 1] = string.format("风险   : %s", RISK_ZH[r.risk] or "?")
	out[#out + 1] = string.format("私有草稿: %s", r.scratch == "persist" and "跨重启保留（脚本自己声明）" or "每轮清空")
	out[#out + 1] = string.format("声明需要: %s", r.needs ~= "" and r.needs or "无（只读即可）")
	if r.backup == "off" then
		out[#out + 1] = "快照保护: 关闭（作者声明，这个脚本不进快照）"
	end
	out[#out + 1] = ""

	if #r.findings == 0 then
		out[#out + 1] = "  没有发现任何特权调用。"
	else
		for _, fd in ipairs(r.findings) do
			local extra = ""
			if fd.in_loop then extra = extra .. "  ← 在循环内" end
			if not fd.literal then extra = extra .. "  ← 参数含变量" end
			out[#out + 1] = string.format("  第 %-4d 行  %-18s %s%s",
				fd.line, fd.call .. "()", fd.desc, extra)
			if fd.args ~= "" then
				out[#out + 1] = string.format("                  %s", fd.args)
			end
		end
	end

	if #r.blocked > 0 then
		out[#out + 1] = ""
		out[#out + 1] = "  用到了被沙箱禁止的东西（运行时会直接报错）："
		for _, b in ipairs(r.blocked) do
			out[#out + 1] = string.format("  第 %-4d 行  %s  (%s)", b.line, b.name, b.why)
		end
	end

	out[#out + 1] = ""
	return table.concat(out, "\n")
end

local function esc(s) return (tostring(s):gsub('[\\"]', '\\%0'):gsub("[\r\n\t]", " ")) end

function M.to_json(r)
	local out = {}
	out[#out + 1] = string.format('{"ok":%s,"script":"%s","lines":%d,"risk":"%s"',
		r.ok and "true" or "false", esc(r.script or ""), r.lines or 0, r.risk or "none")
	if r.require_core then
		out[#out + 1] = string.format(',"require_core":"%s"', esc(r.require_core))
	end
	out[#out + 1] = string.format(',"scratch":"%s"', esc(r.scratch or "run"))
	out[#out + 1] = string.format(',"needs":"%s"', esc(r.needs or ""))
	out[#out + 1] = string.format(',"backup":"%s"', esc(r.backup or "on"))
	out[#out + 1] = ',"findings":['
	for i, fd in ipairs(r.findings or {}) do
		if i > 1 then out[#out + 1] = "," end
		out[#out + 1] = string.format(
			'{"line":%d,"call":"%s","risk":"%s","args":"%s","literal":%s,"in_loop":%s,"desc":"%s"}',
			fd.line, esc(fd.call), fd.risk, esc(fd.args),
			fd.literal and "true" or "false", fd.in_loop and "true" or "false", esc(fd.desc))
	end
	out[#out + 1] = '],"blocked":['
	for i, b in ipairs(r.blocked or {}) do
		if i > 1 then out[#out + 1] = "," end
		out[#out + 1] = string.format('{"line":%d,"name":"%s","why":"%s"}', b.line, esc(b.name), esc(b.why))
	end
	out[#out + 1] = "]}\n"
	return table.concat(out)
end

return M
