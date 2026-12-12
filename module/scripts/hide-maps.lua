-- NeSuSFSM bundled script: hide maps
--
-- Every shared object and every module font file under /data/adb/modules is a
-- fingerprint of a rooted device once it is mapped into a process. This pushes
-- each one with add_sus_map, kernel side only: no list file is written.

meta{
	name = "Hide maps",
	stage = "boot",
	needs = "kernel",
	core = ">=1.0.0.0",
	desc = "Hides zygisk libraries and module font files from memory maps",
}

require_core(">=1.0.0.0")

local ROOT = "/data/adb/modules"
local PATTERNS = { "*.so", "*.ttf", "*.otf", "*.ttc" }

local function main()
	local found = {}
	for _, pattern in ipairs(PATTERNS) do
		for _, path in ipairs(find(ROOT, pattern, 2000)) do
			found[#found + 1] = path
		end
	end

	found = util.sort_unique(found)
	if #found == 0 then
		log("no map paths found under %s, nothing applied", ROOT)
		return
	end

	for _, path in ipairs(found) do
		hide_map(path)
	end
	log("%d map path(s) queued for hiding", #found)
end

main()
