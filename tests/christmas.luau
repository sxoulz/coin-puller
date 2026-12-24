-- Run with lune run tests/christmas.luau. No network or player account.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local source = fs.readFile("coins.luau")
local buyer = assert(source:match("%-%- CHRISTMAS BUYER START(.-)%-%- CHRISTMAS BUYER END"))

local function object(class)
	local o = {}
	function o:FindFirstChild(name)
		return self[name]
	end
	function o:IsA(name)
		return name == class
	end
	return o
end
local storage = object()
storage.Modules = object()
storage.Modules.ProfileData = object("ModuleScript")
storage.SharedServices = object()
storage.SharedServices.EventInfoService = object("ModuleScript")
local remotes = object()
remotes.Events = object()
local actions = object()
remotes.Events.Christmas2026Remotes = actions
local calls = {}
local now = 0
for _, name in { "BuyBattlePassTiers", "BuyBattlePassFinalReward", "ClaimBattlePassReward", "ClaimGiftReward" } do
	local remote = object("RemoteEvent")
	actions[name] = remote
	function remote:FireServer(arg)
		table.insert(calls, { name, arg })
	end
end

local pass = { TierCost = 600, TotalTiers = 5, FinalRewardCost = 2000, Rewards = {} }
local event = { Title = "Christmas2026", EventStartInfo = { CurrencyName = "Snowflakes", BattlePass = pass } }
local profile = { CurrentTier = 1, ClaimedRewards = {} }
local wallet = { Snowflakes = 0 }
local profiles = { Materials = { Owned = wallet }, Christmas2026 = profile }
local info = {}
function info:WaitForInitializedAsync()
	return self
end
function info:GetMainEvent()
	return event
end
local run, reset = luau.load(
	buyer
		.. [[
return function(tiers, final, reserve, claims)
	autoBuyTiers,autoBuyFinal,keepTokens,autoChristmas=tiers,final,reserve,claims
	return checkChristmas()
end, function()
	pendingPurchase, refused = nil, 0
	table.clear(boughtTier)
	finalBought = ""
end]],
	{
		environment = {
			running = true,
			os = { clock = function()
				return now
			end },
			ReplicatedStorage = storage,
			remotes = remotes,
			log = { emit = function() end },
			finalBought = "",
			savePrefs = function() end,
			dashboard = { on = false, event = function() end },
			require = function(module)
				return if module == storage.Modules.ProfileData then profiles else info
			end,
		},
	}
)()

wallet.Snowflakes = 1799
run(false, false, 0, true)
run(false, true, 0, false)
run(true, true, 1200, false)
pass.TierCost = 601
run(true, true, 0, false)
pass.TierCost = nil
run(true, true, 0, false)
pass.TierCost = 600
event.EventStartInfo.CurrencyName = "Robux"
wallet.Robux = 5000
run(true, true, 0, false)
event.EventStartInfo.CurrencyName = "Snowflakes"
assert(#calls == 0, "spent while disabled, short, or invalid")
wallet.Snowflakes = 1800
run(true, true, 600, false)
assert(#calls == 1 and calls[1][1] == "BuyBattlePassTiers" and calls[1][2] == 2)
assert(profile.CurrentTier == 1 and wallet.Snowflakes == 1800, "modified server data")
run(true, true, 600, false)
profile.CurrentTier = 3
run(true, true, 600, false)
assert(#calls == 1, "trusted stale wallet")
wallet.Snowflakes = 600
pass.Rewards[3] = true
run(true, true, 600, false)
assert(#calls == 2 and calls[2][1] == "ClaimBattlePassReward" and calls[2][2] == 3)
wallet.Snowflakes = 7000
run(true, true, 600, false)
assert(#calls == 3 and calls[3][2] == 2, "bought more than remaining tiers")
wallet.Snowflakes = 5800
run(true, true, 600, false)
assert(#calls == 3, "trusted stale tier")
profile.CurrentTier = 5
run(true, true, 600, false)
run(false, false, 600, false)
run(true, true, 4000, false)
assert(#calls == 3, "ignored final switch or reserve")
run(true, true, 600, false)
run(true, true, 600, false)
assert(#calls == 4 and calls[4][1] == "BuyBattlePassFinalReward" and calls[4][2] == nil)
wallet.Snowflakes = 3800
run(true, true, 600, false)
run(true, true, 600, false)
assert(#calls == 5 and calls[5][1] == "BuyBattlePassFinalReward", "didn't repeat confirmed final")
wallet.Snowflakes = 1800
run(true, true, 600, false)
run(true, true, 600, false)
assert(#calls == 5, "overspent")

-- Tokens leave the wallet but the profile never shows the new tier.
reset()
calls, pass.Rewards = {}, { [3] = true }
profile.CurrentTier, profile.ClaimedRewards = 1, {}
wallet.Snowflakes = 1200
now += 100
run(true, false, 0, false)
assert(#calls == 1 and calls[1][2] == 2)
wallet.Snowflakes = 40
now += 2
run(true, false, 0, false)
wallet.Snowflakes = 650 -- farmed more while waiting
now += 2
run(true, false, 0, false)
assert(#calls == 1, "bought before the tier was settled")
now += 8
run(true, false, 0, false)
now += 2
run(true, false, 0, false)
assert(profile.CurrentTier == 1, "modified server data")
local claimedThree, boughtOne = false, false
for i = 2, #calls do
	claimedThree = claimedThree or (calls[i][1] == "ClaimBattlePassReward" and calls[i][2] == 3)
	boughtOne = boughtOne or (calls[i][1] == "BuyBattlePassTiers" and calls[i][2] == 1)
end
assert(claimedThree and boughtOne and #calls == 3, "stuck after a paid tier that wasn't shown")

-- The game refuses every purchase: try three times, then stop.
reset()
calls, pass.Rewards = {}, {}
wallet.Snowflakes = 600
for _ = 1, 200 do
	now += 2
	run(true, false, 0, false)
end
assert(#calls == 3, "kept sending refused purchases")

-- Auto-buy alone: save up, buy the final reward once, then stop.
reset()
calls, profile.CurrentTier = {}, 5
wallet.Snowflakes = 1900
now += 100
assert(run(true, false, 0, false):find("Need 100 more for the final reward", 1, true))
assert(#calls == 0)
wallet.Snowflakes = 2100
run(true, false, 0, false)
assert(#calls == 1 and calls[1][1] == "BuyBattlePassFinalReward")
wallet.Snowflakes = 100
now += 2
run(true, false, 0, false)
wallet.Snowflakes = 9000
for _ = 1, 30 do
	now += 2
	run(true, false, 0, false)
end
assert(#calls == 1, "bought the final reward again without the repeat switch")
print("Christmas pass limits, claims, stale data and final reward repeat checks passed")
