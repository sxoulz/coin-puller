-- Run with lune run tests/settings.luau. Checks how chosen settings reach the script and back.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local serde = require("@lune/serde")
local block = assert(fs.readFile("coins.luau"):match("%-%- SETTINGS SYNC START(.-)%-%- SETTINGS SYNC END"))
local file, saves, power = nil, 0, nil
local env = {
	speed = 20, economy = true, antiAfk = true, enabled = true, avoidRivals = true, earlyGrab = true, under = true, radius = 8,
	autoBuyTiers = true, autoBuyFinal = false, keepTokens = 0, autoChristmas = true, autoClose = true, autoPrestige = true,
	diskEnabled = true,
	clampSpeed = function(value) return math.clamp(math.round(value), 10, 40) end,
	applyPower = function(value) power = value end,
	release = function() end,
	savePrefs = function() saves += 1 end,
	http = { JSONDecode = function(_, text) return serde.decode("json", text) end },
	env = { isfile = function() return file ~= nil end, readfile = function() return file end },
}
local read = luau.load(block .. "\nreturn synced, function() return speed, economy, radius, keepTokens end", { environment = env })
local synced, now = read()
local function put(rev, values)
	file = serde.encode("json", { rev = rev, values = values })
	synced.read()
end
synced.read()
assert(synced.rev == 0 and not synced.changed(), "did something without a file")
file = "broken {"
synced.read()
assert(saves == 0)

put(1, { Speed = 24, LowPower = false, MurdererDistance = 0, Unknown = 5, AvoidRivals = "yes" })
local speed, economy, radius = now()
assert(speed == 24 and economy == false and radius == 0 and power == false and saves == 1)
assert(synced.values().AvoidRivals == true, "accepted a wrong type")
put(2, { Speed = 900, KeepTokens = 1e9 })
speed = now()
assert(speed == 40 and select(4, now()) == 10000, "limits were skipped")

-- The menu changes something the dashboard hasn't seen: it is reported, and an older file doesn't undo it.
synced.sent, synced.fresh = synced.values(), false
assert(not synced.changed())
env.speed = 25
local moved = luau.load(block .. "\nreturn synced", { environment = env })
local other = moved()
other.sent = other.values()
other.sent.Speed = 40
assert(other.changed())
file = serde.encode("json", { rev = 3, values = { Speed = 40, KeepTokens = 100 } })
other.read()
assert(other.values().Speed == 25 and other.values().KeepTokens == 100 and other.changed())
print("Shared settings checks passed")
