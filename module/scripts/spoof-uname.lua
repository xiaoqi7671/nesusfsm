-- NeSuSFSM bundled script: spoof uname
--
-- Rebuilds a kernel release string that matches the running kernel but looks
-- like a stock build, and pushes it with set_uname. Nothing is written to the
-- config dir: the value is derived from the device at every boot.

meta{
	name = "Spoof uname",
	stage = "early",
	needs = "kernel",
	core = ">=1.0.0.0",
	desc = "Spoofs kernel version and build info from uname",
}

require_core(">=1.0.0.0")

local function main()
	local proc_version = read("/proc/version")
	if not proc_version then
		warn("cannot read /proc/version, uname left alone")
		return
	end

	local base = proc_version:match("^%S+%s+%S+%s+([0-9]+%.[0-9]+%.[0-9]+)")
	if not base then
		warn("cannot parse the kernel version out of /proc/version")
		return
	end

	local build_date = prop("ro.build.date", "")
	build_date = build_date:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
	local version = "#1 SMP PREEMPT " .. build_date

	local boot_id = (read("/proc/sys/kernel/random/boot_id") or ""):gsub("[^%w]", "")
	local release

	local kmi = kmi()
	if kmi then
		local tag = kmi:match("^[^%-]+") or kmi
		release = string.format("%s-%s-11-g%s", base, tag, boot_id:sub(1, 12))
	else
		release = string.format("%s-g%s", base, boot_id:sub(1, 8))
	end

	if release == "" or version == "" then
		warn("computed an empty uname, nothing applied")
		return
	end

	set_uname(release, version)
	log("uname -> %s | %s", release, version)
end

main()
