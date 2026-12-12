-- NeSuSFSM bundled script: hide paths loop
--
-- Recovery traces, root tools and suspicious pty nodes, hidden with
-- add_sus_path_loop so the flag is re-applied every time the app process is
-- spawned and the path is recreated. Kernel side only.

meta{
	name = "Hide paths loop",
	stage = "boot",
	needs = "kernel",
	core = ">=1.0.0.0",
	desc = "Hides recovery traces, root tools, and suspicious pty nodes",
}

require_core(">=1.0.0.0")

local PATHS = {
	"/storage/emulated/0/Fox",
	"/storage/emulated/0/TWRP",
	"/data/recovery",
	"/vendor/bin/install-recovery.sh",
	"/system/bin/install-recovery.sh",
	"/sdcard/TWRP",
	"/sdcard/MT2",
	"/sdcard/APKTool",
	"/sdcard/Apktool_M",
	"/sdcard/AppManager",
	"/sdcard/Android/data/io.github.muntashirakon.AppManager",
	"/sdcard/Android/media/io.github.muntashirakon.AppManager",
	"/data/media/0/TWRP",
	"/data/media/0/MT2",
	"/data/media/0/AppManager",
	"/data/media/0/Android/data/io.github.muntashirakon.AppManager",
	"/data/media/0/Android/media/io.github.muntashirakon.AppManager",
	"/data/media/0/Android/data/com.termux",
	"/data/media/0/Android/media/com.termux",
	"/data/media/0/Android/data/ru.maximoff.apktool",
	"/data/media/0/Android/media/ru.maximoff.apktool",
	"/data/media/0/Android/data/top.hookvip.pro",
	"/data/media/0/Android/media/top.hookvip.pro",
	"/data/local/tmp/main.jar",
}

local function main()
	local all = {}
	for _, path in ipairs(PATHS) do
		all[#all + 1] = path
	end

	-- pty nodes come and go with every terminal session
	for _, name in ipairs(list("/dev/pts")) do
		if name ~= "." and name ~= ".." and name ~= "ptmx" then
			all[#all + 1] = "/dev/pts/" .. name
		end
	end

	all = util.sort_unique(all)
	for _, path in ipairs(all) do
		hide_path_loop(path)
	end
	log("%d path(s) queued for loop hiding", #all)
end

main()
