local fs = require("@lune/fs")
local luau = require("@lune/luau")
local block = assert(fs.readFile("coins.luau"):match("%-%- POWER BEGIN(.-)%-%- POWER END"))
local make = luau.load("local RunService, env = ...\n" .. block .. "\nreturn powerControl()")
for _, initial in { 0, 20, 30, 60, 144 } do
	local rendered, cap = true, initial
	local apply = make({
		Set3dRenderingEnabled = function(_, value)
			rendered = value
		end,
	}, {
		getfpscap = function()
			return cap
		end,
		setfpscap = function(value)
			cap = value
		end,
	})
	apply(true)
	apply(true)
	assert(not rendered and cap == (if initial == 20 then 20 else 30))
	apply(false)
	assert(rendered and cap == initial)
end
local changed = false
local unsupported = make({}, { setfpscap = function() changed = true end })
unsupported(true)
unsupported(false)
assert(not changed)
print("Power controls passed")
