-- Exercise the live heartbeat through the reset decision, before route planning.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local source = fs.readFile("coins.luau")
local function section(first, after)
	local start = assert(source:find(first, 1, true))
	return source:sub(start, assert(source:find(after, start, true)) - 1)
end
local run = luau.load([[
local roles, bags, enabled, roundOn = ...
local died, resets = false, 0
local humanoid = { Health = 100 }
local player = { Name = "Me", UserId = 1, Character = { FindFirstChildOfClass = function() return humanoid end } }
local function noop() end
local trouble = { activity = noop, waiting = noop }
local log = { emit = function(event)
	assert(event == "murderer_bag_reset" and died)
	resets += 1
end }
local resetRoute, show = noop, noop
local function rootOf() return true end
]] .. section("local function roleOf(", "local function inRound(")
	.. section("local function bagsFull(", "local function available(")
	.. section("local function update(step:", "trouble.play(now, root,") .. [[
end
update(0.03)
assert((humanoid.Health == 0) == (resets == 1))
humanoid.Health = 100
update(0.03)
return resets
]])
local murderer = { Me = { Role = "Murderer" } }
local full = { count = 50, max = 50 }
assert(run(murderer, { full }, true, true) == 1)
assert(run(murderer, { full }, false, true) == 0)
assert(run(murderer, { full }, true, false) == 0)
assert(run(murderer, {}, true, true) == 0)
assert(run(murderer, { { count = 0, max = 0 } }, true, true) == 0)
assert(run(murderer, { full, { count = 39, max = 40 } }, true, true) == 0)
assert(run({ Me = { Role = "Murderer", Dead = true } }, { full }, true, true) == 0)
for _, role in { "Sheriff", "Innocent", "Hero" } do
	assert(run({ Me = { Role = role }, Other = murderer.Me }, { full }, true, true) == 0)
end
print("Full bag reset checks passed")
