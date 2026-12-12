-- NeSuSFSM bundled script: clean markers
--
-- susfs leaves a "..5.u.S" marker next to anything it had to hide on shared
-- storage. They are harmless but they are also a very loud fingerprint, so
-- they get swept on every boot completed pass.

meta{
	name = "Clean markers",
	stage = "boot",
	needs = "kernel,files",
	core = ">=1.0.0.0",
	desc = "Removes susfs leftover markers from shared storage",
}

require_core(">=1.0.0.0")

local MARKER = "..5.u.S"
local ROOT = "/storage/emulated/0"
local SUBDIRS = { "", "Android/data", "Android/media", "Android/obb" }

local function main()
	local removed = 0
	for _, sub in ipairs(SUBDIRS) do
		local target = (sub == "") and (ROOT .. "/" .. MARKER) or (ROOT .. "/" .. sub .. "/" .. MARKER)
		if exists(target) then
			if remove(target) then removed = removed + 1 end
		end
	end

	if removed > 0 then
		log("%d marker(s) removed", removed)
	else
		log("no markers found, nothing to remove")
	end
end

main()
