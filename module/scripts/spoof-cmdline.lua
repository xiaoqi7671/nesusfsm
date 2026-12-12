-- NeSuSFSM bundled script: spoof cmdline / bootconfig
--
-- Reads the live boot config (or cmdline), flips the unlock markers and hands
-- the text to set_cmdline_or_bootconfig. The temp file the tool needs is owned
-- by the core host, so this script never touches the disk itself.

meta{
	name = "Spoof cmdline",
	stage = "early",
	needs = "kernel",
	core = ">=1.0.0.0",
	desc = "Hides bootloader unlock state from kernel cmdline/bootconfig",
}

require_core(">=1.0.0.0")

local BOOTCONFIG = {
	{ 'androidboot.warranty_bit = "1"', 'androidboot.warranty_bit = "0"' },
	{ 'androidboot.verifiedbootstate = "orange"', 'androidboot.verifiedbootstate = "green"' },
	{ 'androidboot.vbmeta.device_state = "unlocked"', 'androidboot.vbmeta.device_state = "locked"' },
}

local CMDLINE = {
	{ "androidboot.warranty_bit=1", "androidboot.warranty_bit=0" },
	{ "androidboot.verifiedbootstate=orange", "androidboot.verifiedbootstate=green" },
	{ "androidboot.vbmeta.device_state=unlocked", "androidboot.vbmeta.device_state=locked" },
}

local function main()
	local src = exists("/proc/bootconfig") and "/proc/bootconfig" or "/proc/cmdline"
	local body = read(src)
	if not body or body == "" then
		warn("cannot read " .. src .. ", nothing applied")
		return
	end

	local rules = (src == "/proc/bootconfig") and BOOTCONFIG or CMDLINE
	local changed = 0
	for _, rule in ipairs(rules) do
		local before = body
		body = body:gsub(rule[1]:gsub("(%W)", "%%%1"), (rule[2]:gsub("%%", "%%%%")))
		if body ~= before then changed = changed + 1 end
	end

	if changed == 0 then
		log("no unlock markers found in " .. src .. ", nothing to change")
		return
	end

	set_cmdline_text(body)
	log("%s: %d marker(s) rewritten from %s", "cmdline/bootconfig", changed, src)
end

main()
