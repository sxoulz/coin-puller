-- Run with lune run tests/safety.luau. Murderer checks and saved round history.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local serde = require("@lune/serde")
local Vector3 = require("@lune/roblox").Vector3
local source = fs.readFile("coins.luau")
local routes = assert(source:match("(local function safeRoute.-)local function available"))
local safeRoute, safeAhead = luau.load(routes .. "\nreturn safeRoute, safeAhead", {
	environment = { Vector3 = Vector3, radius = 8 },
})()
local start, far = Vector3.new(0, 0, 0), Vector3.new(85, 0, 0)
assert(not safeRoute(start, far, Vector3.new(60, 0, 0)), "new targets still need a clear route")
assert(safeAhead(start, far, Vector3.new(60, 0, 0)), "dropped a target over a distant murderer")
assert(not safeAhead(start, far, Vector3.new(20, 0, 0)), "walked into a murderer close ahead")
assert(not safeAhead(start, Vector3.new(20, 0, 0), Vector3.new(20, 0, 0)), "went to a coin next to the murderer")

local file: string? = nil
local block = assert(source:match("%-%- HISTORY START(.-)%-%- HISTORY END"))
local function open()
	return luau.load(
		"type Report = any\nlocal roundOn, stats = false, { coins = 0, seconds = 0, losses = 0, dropped = 0, rivalSeconds = 0 }\n"
			.. block
			.. "\nreturn remember, overview, overall, function(name) mapName = name end, history, longTerm",
		{
			environment = {
				player = { UserId = 1 },
				Players = { GetPlayers = function()
					return { 1, 2, 3 }
				end },
				diskEnabled = true,
				dashboard = { on = false },
				speed = 22,
				under = true,
				avoidRivals = true,
				earlyGrab = true,
				http = {
					JSONEncode = function(_, data)
						return serde.encode("json", data)
					end,
					JSONDecode = function(_, text)
						return serde.decode("json", text)
					end,
				},
				env = {
					isfile = function()
						return file ~= nil
					end,
					readfile = function()
						return file
					end,
					writefile = function(_, text)
						file = text
					end,
				},
			},
		}
	)()
end
local remember, overview, overall, setMap = open()
assert(overview() == "Finish a round to start your history.")
setMap("Bank")
remember({ coins = 40, seconds = 60, losses = 1, dropped = 2, rivalSeconds = 0 })
remember({ coins = 0, seconds = 4, losses = 0, dropped = 0, rivalSeconds = 0 })
setMap("Mansion")
remember({ coins = 20, seconds = 60, losses = 0, dropped = 0, rivalSeconds = 0 })
local again
remember, overview, again, setMap = open()
assert(overview():find("2 rounds   ·   60 coins   ·   30.0/min", 1, true), overview())
assert(again():find("Bank: 1 rounds, 40.0/min", 1, true) and again():find("Mansion: 1 rounds, 20.0/min", 1, true))
for _ = 1, 600 do
	remember({ coins = 30, seconds = 60, losses = 0, dropped = 0, rivalSeconds = 0 })
end
local _, _, _, _, history = open()
assert(#history == 500, "history grew past its limit")
file = "broken {"
_, overview = open()
assert(overview() == "Finish a round to start your history.", "a damaged file should not stop the script")

file = nil
local play, _, _, _, _, longTerm = open()
play({ coins = 40, seconds = 60, losses = 0, dropped = 0, rivalSeconds = 0 })
play({ coins = 20, seconds = 120, losses = 0, dropped = 0, rivalSeconds = 360 })
assert(longTerm() == "20.0", "the average should weigh rounds by their time")
local _, _, totals = open()
assert(totals():find("Version ", 1, true) and totals():find("2 rounds, 20.0/min, 2.0 rivals on average", 1, true), totals())
assert(totals():find("3+ rivals: 1 rounds, 10.0/min", 1, true) and totals():find("0-1 rivals: 1 rounds, 40.0/min", 1, true))
print("Murderer checks and round history passed")
