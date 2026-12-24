-- Run with lune run tests/start.luau. Checks how soon the round counts as playable.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local task = require("@lune/task")
local source = fs.readFile("coins.luau")
local block = assert(source:match("%-%- ROUND START BEGIN(.-)%-%- ROUND START END"))

local function world(readyAfter)
	local started = os.clock()
	local me = { Name = "Me", UserId = 1 }
	local remote = { InvokeServer = function() end }
	function remote:IsA()
		return true
	end
	local asked = 0
	function remote.InvokeServer()
		asked += 1
		task.wait(0.05)
		return if os.clock() - started >= readyAfter then { Me = { Role = "Innocent" } } else {}
	end
	local gameplay = {}
	function gameplay:FindFirstChild(name)
		return if name == "GetCurrentPlayerData" then remote else nil
	end
	local storage = {}
	function storage:WaitForChild()
		return { WaitForChild = function()
			return gameplay
		end }
	end
	local signal = { Connect = function() end }
	local begin, state, finish = luau.load(
		[[local roles, roundOn, died, roundId, bagVersion = {}, false, false, 0, 0
local previousRound, stats = nil, { seconds = 0, coins = 0 }
local function newStats() return { seconds = 0, coins = 0 } end
local function rootOf() return nil end
local function inRound(who) local r = roles[who.Name] return type(r) == "table" and not r.Dead end
]] .. block .. "\nreturn beginRound, function() return roundOn and inRound(player) end, endRound",
		{
			environment = {
				running = true,
				player = { Name = me.Name, UserId = 1, CharacterRemoving = signal, CharacterAdded = signal },
				ReplicatedStorage = storage,
				connect = function() end,
				notify = error,
				task = task,
				skipUntil = {},
				retry = {},
				earlyTouch = {},
				earlyWorks = 0,
				earlyFails = 0,
				bags = {},
				log = { emit = function() end, start = function() end, snapshot = function() end },
			},
		}
	)()
	return begin, state, finish, function()
		return asked
	end
end
local function waitFor(state, limit)
	local start = os.clock()
	while not state() and os.clock() - start < limit do
		task.wait(0.01)
	end
	return os.clock() - start
end

local begin, state = world(0)
begin("RoundStart", "map", { Me = { Role = "Innocent" } })
assert(state(), "roles in the event should start at once")

begin, state = world(0)
begin("RoundStart", { Me = { Role = "Sheriff" } })
assert(state(), "roles in the first argument should work too")

begin, state = world(0)
begin("RoundStart")
local quick = waitFor(state, 3)
assert(quick < 0.3, `missing roles took {quick}s`)

begin, state = world(1)
begin("RoundStart", "map", {})
local late = waitFor(state, 5)
assert(late < 1.5, `late roles took {late}s`)

local finish, asked
begin, state, finish, asked = world(99)
begin("RoundStart")
task.wait(0.3)
finish()
task.wait(0.3)
local count = asked()
task.wait(0.6)
assert(asked() == count and not state(), "kept asking after the round ended")
print(string.format("Round start checks passed: %.2fs with missing roles, %.2fs with roles ready after 1s", quick, late))
