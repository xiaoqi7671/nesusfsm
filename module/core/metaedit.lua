-- NeSuSFSM core: edit one field of a script's meta{} block.
--
--   lua metaedit.lua set  <file> <key> <value>   rewrite/insert one field
--   lua metaedit.lua body <file>                 print the file without meta{}
--
-- The WebUI never does this with sed: a value can contain spaces, commas,
-- quotes or braces, and a "sed -i" that fails halfway leaves a script that no
-- longer parses. Everything outside the block is preserved byte for byte, the
-- block is scanned with string awareness (a "}" inside a value is not the end
-- of the block), and the write is temp file + rename like every other write.

local function read_file(path)
	local f = io.open(path, "rb")
	if not f then return nil end
	local data = f:read("*a")
	f:close()
	return data
end

local function write_atomic(path, data)
	local tmp = path .. ".tmp"
	local f = io.open(tmp, "wb")
	if not f then return false end
	local ok = f:write(data)
	f:close()
	if not ok then os.remove(tmp); return false end
	if not os.rename(tmp, path) then os.remove(tmp); return false end
	return true
end

-- index of the "}" that really closes the block opened at `from`
local function close_brace(body, from)
	local i = from
	local in_str = false
	while i <= #body do
		local c = body:sub(i, i)
		if in_str then
			if c == "\\" then i = i + 1
			elseif c == '"' then in_str = false end
		elseif c == '"' then
			in_str = true
		elseif c == "}" then
			return i
		end
		i = i + 1
	end
	return nil
end

-- index of the closing quote of the string that starts at `from`
local function close_quote(body, from)
	local i = from + 1
	while i <= #body do
		local c = body:sub(i, i)
		if c == "\\" then i = i + 1
		elseif c == '"' then return i end
		i = i + 1
	end
	return nil
end

-- start/end of `key = "..."` inside a block body, nil when absent
local function find_field(content, key)
	local init = 1
	while true do
		local ks, ke, name = content:find("([%a_][%w_]*)%s*=%s*", init)
		if not ks then return nil end
		if name == key then
			local qs = content:find('"', ke, true)
			if qs then
				local qe = close_quote(content, qs)
				if qe then return ks, qe end
			end
		end
		init = ke + 1
	end
end

local function locate(body)
	local ms, me = body:find("meta%s*{")
	if not ms then return nil end
	local close = close_brace(body, me + 1)
	if not close then return nil end
	return ms, me, close
end

local function strip_meta(body)
	local ms, _, close = locate(body)
	if not ms then return body end
	return body:sub(1, ms - 1) .. body:sub(close + 1)
end

local function escape(v)
	return (v:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("[\r\n\t]", " "))
end

local function set_field(body, key, value)
	local rep = key .. ' = "' .. escape(value) .. '"'
	local ms, me, close = locate(body)

	if not ms then
		-- no block yet: put it after the leading comments, before the code
		local pos = 1
		while true do
			local e = body:find("\n", pos, true)
			if not e then break end
			local line = body:sub(pos, e - 1)
			if line:match("^#!") or line:match("^%s*%-%-") then
				pos = e + 1
			else
				break
			end
		end
		return body:sub(1, pos - 1) .. "meta{ " .. rep .. " }\n" .. body:sub(pos)
	end

	local content = body:sub(me + 1, close - 1)
	local fs, fe = find_field(content, key)

	if fs then
		content = content:sub(1, fs - 1) .. rep .. content:sub(fe + 1)
	else
		local trimmed = content:gsub("%s+$", "")
		local tail = content:sub(#trimmed + 1)
		if trimmed == "" then
			content = " " .. rep .. " "
		else
			content = trimmed .. ", " .. rep .. tail
		end
	end

	return body:sub(1, me) .. content .. body:sub(close)
end

local mode = arg[1] or ""
local path = arg[2] or ""
if path == "" then
	io.stderr:write("usage: metaedit.lua set <file> <key> <value> | body <file>\n")
	os.exit(2)
end

local body = read_file(path)
if not body then
	io.stderr:write("[x] cannot read " .. path .. "\n")
	os.exit(3)
end

if mode == "body" then
	io.write(strip_meta(body))
elseif mode == "set" then
	local key = arg[3] or ""
	local value = arg[4] or ""
	if not key:match("^[%a_][%w_]*$") then
		io.stderr:write("[x] bad key: " .. key .. "\n")
		os.exit(4)
	end
	if #value > 200 then
		io.stderr:write("[x] value too long\n")
		os.exit(4)
	end
	if not write_atomic(path, set_field(body, key, value)) then
		io.stderr:write("[x] write failed: " .. path .. "\n")
		os.exit(5)
	end
else
	io.stderr:write("[x] unknown mode: " .. mode .. "\n")
	os.exit(2)
end
