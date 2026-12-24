-- Test the detector without a live character or a server change.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local Vector3 = require("@lune/roblox").Vector3
local block = assert(fs.readFile("coins.luau"):match("%-%- SERVER TROUBLE START(.-)%-%- SERVER TROUBLE END"))
local calls, pending, watch = {}, {}, {}
local monitor, nextRound, pause = luau.load(
	"local enabled, running, roundOn, roundId = true, true, true, 1\n"
		.. block
		.. "\nreturn trouble, function() roundId += 1 end, function() enabled = false end",
	{
		environment = {
			task = {
				delay = function(_, fn)
					table.insert(pending, fn)
				end,
				defer = function(fn, value)
					fn(value)
				end,
			},
			log = { emit = function() end },
			config = {
				CollectionWatch = watch,
				OnServerTrouble = function(reason)
					table.insert(calls, reason)
				end,
			},
		},
	}
)()
local root =
	{ Position = Vector3.new(10, 0, 0), AssemblyLinearVelocity = Vector3.zero, AssemblyAngularVelocity = Vector3.zero }
local function sample(at, x, y)
	root.AssemblyLinearVelocity = Vector3.new(x, y, 0)
	monitor.play(at, root, Vector3.zero)
end
sample(0, 500, 0)
sample(4, 0, 0)
sample(5, 40, 0)
sample(6, 0, -300)
sample(7, -200, 0)
assert(#calls == 0, "spawn, correction, normal movement or fall")
sample(8, 220, 0)
sample(9, 300, 0)
assert(#calls == 1 and calls[1] == "fling")
local function finish()
	for _, fn in pending do
		fn()
	end
	table.clear(pending)
end
local function die(seconds, cleanup)
	nextRound()
	sample(0, 0, 0)
	sample(seconds, 0, 0)
	monitor.death(seconds)
	monitor.death(seconds)
	if cleanup then
		nextRound()
	end
	finish()
end
die(10)
die(10)
die(12, true)
die(12)
die(45)
die(10)
die(30)
assert(#calls == 1, "cleanup or a healthy round must break the streak")
die(21)
assert(#calls == 2 and calls[2] == "early_deaths")
die(4)
die(6)
pause()
die(7)
assert(#calls == 2, "paused during confirmation")
print("Fling direction, falls, duplicate deaths, round cleanup, streak reset and pause passed")

for _ = 1, 200 do
	monitor.activity(0.5, true)
end
monitor.activity(100, false)
assert(watch.seconds == 100 and not watch.active)
nextRound()
for _ = 1, 160 do
	monitor.activity(0.5, true)
end
assert(watch.seconds == 180 and watch.active)
monitor.pickup()
assert(watch.seconds == 0)
print("Playable time across rounds, inactive periods and confirmed pickup reset passed")

-- Poor rounds and empty servers.
local function heard()
	local list = table.concat(calls, " ")
	table.clear(calls)
	return list
end
local again = luau.load("local enabled, running, roundOn, roundId = true, true, true, 1\n" .. block .. "\nreturn trouble", {
	environment = {
		log = { emit = function() end },
		task = { defer = function(fn, value) fn(value) end },
		config = { OnServerTrouble = function(reason) table.insert(calls, reason) end },
	},
})()
heard()
for _, coins in { 5, 12, 50, 3, 14, 25, 0 } do
	again.finished(coins, 40)
end
again.finished(0, 1)
again.finished(9, 40)
assert(heard() == "", "a good round must break the streak and a blink doesn't count")
again.finished(2, 40)
assert(heard() == "few_coins")
for at = 0, 299 do
	again.waiting(at, true)
end
again.waiting(300, false)
for at = 301, 600 do
	again.waiting(at, true)
end
assert(heard() == "", "normal waiting between rounds")
again.waiting(601, true)
assert(heard() == "no_rounds")
print("Poor rounds and empty server checks passed")
