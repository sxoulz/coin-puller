--!strict
-- Coin puller for Murder Mystery 2.
-- Plans around the other players so several people can run it without chasing the same coin.
-- Optional, before loading: getgenv().CoinPullerConfig = { Speed = 22 }

-- PLANNER START (pure logic, no Roblox API, so it can be tested offline)
type Point = { X: number, Y: number, Z: number }
type Runner = { id: number, pos: Point, speed: number, dir: Point? }
type Coin<K> = { key: K, pos: Point }

local PICKUP_RADIUS = 3.25
local CLOSE_RADIUS = 6
local MAX_FORECAST = 32
local HORIZON = 6 -- seconds of future coins to plan for
local DISCOUNT = 5 -- lower values care more about the next coin than later ones
local CANDIDATES = 6 -- how many first coins to compare

local function distance(a: Point, b: Point): number
	local x, y, z = a.X - b.X, a.Y - b.Y, a.Z - b.Z
	return math.sqrt(x * x + y * y + z * z)
end

-- Plays the next seconds forward. Every runner takes whichever coin they reach first.
-- Returns how good that future is for runner 1 when they start with coin `first`.
local function rollout<K>(runners: { Runner }, coins: { Coin<K> }, first: number): number
	local count = #runners
	local taken: { [number]: boolean } = {}
	local pos: { Point }, time: { number } = table.create(count), table.create(count, 0)
	local best: { number }, arrival: { number } = table.create(count, 0), table.create(count, math.huge)

	local function aim(r: number)
		local origin = pos[r]
		local nearest, squared = 0, math.huge
		for c, coin in coins do
			if not taken[c] then
				local x, y, z = origin.X - coin.pos.X, origin.Y - coin.pos.Y, origin.Z - coin.pos.Z
				local d = x * x + y * y + z * z
				if d < squared then
					nearest, squared = c, d
				end
			end
		end
		best[r], arrival[r] = nearest, time[r] + math.sqrt(squared) / runners[r].speed
	end

	pos[1] = runners[1].pos
	best[1], arrival[1] = first, distance(pos[1], coins[first].pos) / runners[1].speed
	for r = 2, count do
		pos[r] = runners[r].pos
		aim(r)
	end

	local score = 0
	while true do
		local r = 1
		for other = 2, count do
			-- Equal arrival times go to the lower id, so every client agrees on who gets it.
			if arrival[other] < arrival[r] or (arrival[other] == arrival[r] and runners[other].id < runners[r].id) then
				r = other
			end
		end
		local c, t = best[r], arrival[r]
		if c == 0 or t > HORIZON then
			return score
		end
		taken[c] = true
		if r == 1 then
			score += math.exp(-t / DISCOUNT)
		end
		pos[r], time[r] = coins[c].pos, t
		for other = 1, count do
			if best[other] == c then
				if other ~= r then
					-- They walked toward a coin that is gone, so they lose that time.
					local total = arrival[other] - time[other]
					local wasted = math.min(t - time[other], total)
					if wasted > 0 and total > 0 then
						local a, b, k = pos[other], coins[c].pos, wasted / total
						pos[other] = { X = a.X + (b.X - a.X) * k, Y = a.Y + (b.Y - a.Y) * k, Z = a.Z + (b.Z - a.Z) * k }
					end
					time[other] = math.max(time[other], t)
				end
				aim(other)
			end
		end
	end
end

-- Only give up a target if the other runner is actually closing on it.
-- Direction is optional for simulations that only have position samples.
local function beatsMe(rival: Runner, goal: Point, mine: number, committed: boolean, myId: number): boolean
	local d = distance(rival.pos, goal)
	local eta = d / rival.speed
	if eta > mine then
		return false
	end
	if rival.dir and d > 0 then
		local dx, dy, dz = goal.X - rival.pos.X, goal.Y - rival.pos.Y, goal.Z - rival.pos.Z
		local heading = (dx * rival.dir.X + dy * rival.dir.Y + dz * rival.dir.Z) / d
		if heading < (if committed then 0.8 else 0.45) then
			return false
		end
	end
	if committed then
		return eta + 0.12 < mine
	end
	return eta < mine or rival.id < myId
end

-- Keep the current route unless it disappears, becomes unsafe or is a losing race.
local function choose<K>(runners: { Runner }, coins: { Coin<K> }, current: K?): K?
	local me = runners[1]
	type Option = { index: number, eta: number }
	local free: { Option }, contested: { Option } = {}, {}
	local order: { Option } = {}
	local keepDistance, closestFree = math.huge, math.huge
	local close: K? = nil
	local closest = math.huge
	for c, coin in coins do
		local d = distance(me.pos, coin.pos)
		local mine = d / me.speed
		local choices = free
		for r = 2, #runners do
			if beatsMe(runners[r], coin.pos, mine, coin.key == current, me.id) then
				choices = contested
				break
			end
		end
		if choices == free then
			if coin.key == current then
				keepDistance = d
			end
			closestFree = math.min(closestFree, d)
		end
		if d < closest then
			close, closest = coin.key, d
		end
		local option = { index = c, eta = mine }
		table.insert(choices, option)
		if #coins > MAX_FORECAST then
			table.insert(order, option)
		end
	end
	-- A close pickup is worth trying even if another runner looks a fraction faster.
	if closest <= PICKUP_RADIUS then
		return close
	end
	if keepDistance < math.huge and (closestFree > CLOSE_RADIUS or keepDistance <= 1.75 * closestFree) then
		return current
	end

	-- When boxed in, exclude each rival's most likely first stop, not every coin near them.
	if #free == 0 and #contested > 1 then
		local claimed: { [number]: boolean } = {}
		for r = 2, #runners do
			local nearest, best = 0, math.huge
			for c, coin in coins do
				local d = distance(runners[r].pos, coin.pos)
				if d < best then
					nearest, best = c, d
				end
			end
			claimed[nearest] = true
		end
		for _, option in contested do
			if not claimed[option.index] then
				table.insert(free, option)
			end
		end
	end
	local options = if #free > 0 then free else contested
	if #options == 0 then
		return nil
	end
	table.sort(options, function(a: Option, b: Option)
		return a.eta < b.eta
	end)
	if #options == 1 or options[1].eta * me.speed <= CLOSE_RADIUS then
		return coins[options[1].index].key
	end

	-- Bound the forecast to local pickups. Keep the contested ones in the
	-- simulation so the time rivals spend collecting them is represented.
	local forecast = coins
	local indices: { [number]: number } = {}
	if #coins > MAX_FORECAST then
		forecast = {}
		local function include(index: number)
			if not indices[index] and #forecast < MAX_FORECAST then
				table.insert(forecast, coins[index])
				indices[index] = #forecast
			end
		end
		for i = 1, math.min(CANDIDATES, #options) do
			include(options[i].index)
		end
		table.sort(order, function(a: Option, b: Option)
			return a.eta < b.eta
		end)
		for i = 1, MAX_FORECAST do
			include(order[i].index)
		end
	end

	-- Let nearby clusters break a close race. Don't cross the map for a future pickup.
	local bestKey, bestScore = coins[options[1].index].key, -math.huge
	for i = 1, math.min(CANDIDATES, #options) do
		local option = options[i]
		local delay = option.eta - options[1].eta
		if delay > 0.55 then
			break
		end
		local score = rollout(runners, forecast, indices[option.index] or option.index) - delay * 0.7
		if score > bestScore then
			bestKey, bestScore = coins[option.index].key, score
		end
	end
	return bestKey
end
-- PLANNER END

local GAME_ID = 66654135
local REPLAN_EVERY = 0.25
local SCAN_DISTANCE = 1.25
local FIRST_ATTEMPT = 0.10
local CONFIRM_WINDOW = 0.5
local TOUCH_TIME = 0.6
local SKIP_TIME = 2 -- seconds to ignore a coin that didn't count

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")

local player = Players.LocalPlayer
-- Executor functions are not Roblox API, so they have no types here.
local env = getfenv() :: any
local shared_ = (if env.getgenv then env.getgenv() else _G) :: any
local touch = env.firetouchinterest

local function notify(text: string)
	pcall(function()
		StarterGui:SetCore("SendNotification", { Title = "Coin puller", Text = text, Duration = 6 })
	end)
end

if type(shared_.CoinPullerStop) == "function" then
	pcall(shared_.CoinPullerStop)
end
if game.GameId ~= GAME_ID then
	notify("This only works in Murder Mystery 2.")
	return
end
if type(touch) ~= "function" then
	notify("Your executor doesn't support firetouchinterest.")
	return
end

local config = if type(shared_.CoinPullerConfig) == "table" then shared_.CoinPullerConfig else {}
local function clampSpeed(value: number): number
	return if value ~= value then 22 else math.clamp(math.round(value), 10, 40)
end
local speed = clampSpeed(tonumber(config.Speed) or 22)
local avoidRivals = config.AvoidRivals ~= false
local under = config.Under == true
local configuredRadius = tonumber(config.MurdererDistance) or 8
if configuredRadius ~= configuredRadius then
	configuredRadius = 8
end
local radius = if configuredRadius == 0 then 0 else math.clamp(math.round(configuredRadius), 5, 10)

local running, enabled = true, config.AutoStart ~= false
local connections: { RBXScriptConnection } = {}
local coins: { [BasePart]: true } = {}
local skipUntil: { [BasePart]: number } = {}
local retry: { [BasePart]: boolean } = {}
local scanOrigin: Vector3? = nil
local bags: { [string]: { count: number, max: number } } = {}
local roles: { [any]: any } = {}
local roundOn, died = false, false
local roundId = 0
local bagVersion = 0

local function connect(signal: RBXScriptSignal, callback: (...any) -> ())
	table.insert(connections, signal:Connect(callback))
end

local function rootOf(who: Player): BasePart?
	local character = who.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if humanoid and humanoid.Health > 0 and root and root:IsA("BasePart") then
		return root
	end
	return nil
end

local function roleOf(who: Player)
	local role = roles[who.Name] or roles[who.UserId] or roles[tostring(who.UserId)]
	return if type(role) == "table" and not role.Dead then role else nil
end

local function inRound(who: Player): boolean
	return roleOf(who) ~= nil
end

local function murdererPosition(): Vector3?
	if radius == 0 then
		return nil
	end
	for _, other in Players:GetPlayers() do
		local role = roleOf(other)
		if other ~= player and role and role.Role == "Murderer" then
			local root = rootOf(other)
			if root then
				return root.Position
			end
		end
	end
	return nil
end

local function safeRoute(start: Vector3, goal: Vector3, threat: Vector3): boolean
	local path = goal - start
	local offset = threat - start
	local t = math.clamp(offset:Dot(path) / math.max(path:Dot(path), 0.001), 0, 1)
	-- If already close, allow a route that leads directly out of danger.
	return (goal - threat).Magnitude >= radius and (t == 0 or (offset - path * t).Magnitude >= radius)
end

local function available(coin: BasePart): boolean
	if not coin:IsDescendantOf(workspace) or coin:GetAttribute("Collected") == true then
		return false
	end
	if os.clock() < (skipUntil[coin] or 0) then
		return false
	end
	local bag = bags[tostring(coin:GetAttribute("CoinID") or "")]
	return not (bag and bag.max > 0 and bag.count >= bag.max)
end

-- Coins
local function addCoin(item: Instance)
	if item:IsA("BasePart") then
		coins[item] = true
		scanOrigin = nil
	end
end
for _, tag in { "ServerCoin", "ServerCoinPart" } do
	for _, item in CollectionService:GetTagged(tag) do
		addCoin(item)
	end
	connect(CollectionService:GetInstanceAddedSignal(tag), addCoin)
end
connect(workspace.DescendantAdded, function(item)
	if item.Name == "Coin_Server" then
		addCoin(item)
	end
end)
connect(workspace.DescendantRemoving, function(item)
	if item:IsA("BasePart") then
		coins[item] = nil
		skipUntil[item] = nil
		retry[item] = nil
	end
end)
for _, item in workspace:GetDescendants() do
	if item.Name == "Coin_Server" then
		addCoin(item)
	end
end

-- Round state
local function setRoles(data: any)
	if type(data) == "table" then
		roles = data
	end
end
local function clearRound()
	roundId += 1
	bagVersion += 1
	table.clear(skipUntil)
	table.clear(retry)
	table.clear(bags)
end
local function newRound()
	clearRound()
	roundOn, died = true, false
end
local function endRound()
	clearRound()
	roundOn, roles = false, {}
end

local deathConnection: RBXScriptConnection?
local function clearCharacter()
	if deathConnection then
		deathConnection:Disconnect()
		deathConnection = nil
	end
end
local function watchCharacter(character: Model)
	clearCharacter()
	local humanoid = character:WaitForChild("Humanoid", 10)
	if running and character == player.Character and humanoid and humanoid:IsA("Humanoid") then
		deathConnection = humanoid.Died:Connect(function()
			died = roundOn
		end)
	end
end
connect(player.CharacterRemoving, clearCharacter)
connect(player.CharacterAdded, watchCharacter)
if player.Character then
	task.spawn(watchCharacter, player.Character)
end

local remotes = ReplicatedStorage:WaitForChild("Remotes", 15)
local gameplay = remotes and remotes:WaitForChild("Gameplay", 15)
if not gameplay then
	running = false
	clearCharacter()
	for _, connection in connections do
		connection:Disconnect()
	end
	notify("Couldn't find the round events. The game may have updated.")
	return
end

local function onRemote(name: string, callback: (...any) -> ())
	local remote = gameplay:FindFirstChild(name)
	if remote and remote:IsA("RemoteEvent") then
		connect(remote.OnClientEvent, callback)
	end
end
local function refreshRoles()
	local remote = gameplay:FindFirstChild("GetCurrentPlayerData")
	if remote and remote:IsA("RemoteFunction") then
		local requestedRound = roundId
		local ok, data = pcall(remote.InvokeServer, remote)
		if ok and running and roundId == requestedRound then
			setRoles(data)
		end
	end
end
onRemote("PlayerDataChanged", setRoles)
onRemote("RoundStart", function(_, data)
	newRound()
	setRoles(data)
end)
onRemote("CoinsStarted", function()
	newRound()
	refreshRoles()
end)
onRemote("CoinCollected", function(kind, count, max)
	bagVersion += 1
	bags[tostring(kind)] = { count = tonumber(count) or 0, max = tonumber(max) or 0 }
end)
for _, name in { "VictoryScreen", "GameOver", "RoundEndFade", "LoadingMap" } do
	onRemote(name, endRound)
end

task.spawn(function()
	-- Loaded in the middle of a round: coins on the map mean it is still going.
	refreshRoles()
	if running and roundId == 0 and next(coins) and inRound(player) then
		roundOn = true
	end
	while running do
		task.wait(8)
		if running and roundOn then
			refreshRoles()
		end
	end
end)

-- Other players: only the ones who are moving count as rivals, at the speed they really move.
type Track = { pos: Vector3, speed: number, movedAt: number, dir: Vector3? }
local tracks: { [Player]: Track } = {}
task.spawn(function()
	local last = os.clock()
	while running do
		task.wait(0.15)
		if not running then
			break
		end
		local now = os.clock()
		local step = now - last
		last = now
		for _, other in Players:GetPlayers() do
			if other == player then
				continue
			end
			local root = rootOf(other)
			if not root then
				tracks[other] = nil
				continue
			end
			local track = tracks[other]
			if not track then
				tracks[other] = { pos = root.Position, speed = 22, movedAt = 0 }
				continue
			end
			local delta = root.Position - track.pos
			local moved = delta.Magnitude
			track.pos = root.Position
			if moved > 0.65 and moved / step < 60 then
				track.movedAt, track.dir = now, delta.Unit
				track.speed += (math.clamp(moved / step, 12, 40) - track.speed) * 0.45
			end
		end
	end
end)
connect(Players.PlayerRemoving, function(other)
	tracks[other] = nil
end)

local function point(v: Vector3): Point
	return { X = v.X, Y = v.Y, Z = v.Z }
end

local function pickupOrigin(root: BasePart): Vector3
	return if under then root.Position + Vector3.new(0, 2.5, 0) else root.Position
end

-- Check for a pickup between full route decisions, including newly spawned coins.
-- Only inspect attributes and the murderer route for coins within reach.
local function nearby(root: BasePart, origin: Vector3): BasePart?
	local nearest: BasePart? = nil
	local best = PICKUP_RADIUS
	local threat = murdererPosition()
	for coin in coins do
		local d = (origin - coin.Position).Magnitude
		if d <= best and available(coin) and (not threat or safeRoute(root.Position, coin.Position, threat)) then
			best, nearest = d, coin
		end
	end
	return nearest
end

local function plan(root: BasePart, current: BasePart?): (BasePart?, string)
	local list: { Coin<BasePart> } = {}
	local threat = murdererPosition()
	local unsafe = false
	for coin in coins do
		if available(coin) then
			if threat and not safeRoute(root.Position, coin.Position, threat) then
				unsafe = true
			else
				table.insert(list, { key = coin, pos = point(coin.Position) })
			end
		end
	end
	if #list == 0 then
		if unsafe then
			return nil, "Murderer nearby"
		end
		local full = next(bags) ~= nil
		for _, bag in bags do
			if bag.max <= 0 or bag.count < bag.max then
				full = false
			end
		end
		return nil, if full then "Bag full" else "Waiting for coins"
	end
	local origin = pickupOrigin(root)
	local runners: { Runner } = { { id = player.UserId, pos = point(origin), speed = speed } }
	if not avoidRivals then
		return choose(runners, list, current), "Collecting"
	end
	for other, track in tracks do
		local otherRoot = rootOf(other)
		if otherRoot and inRound(other) and track.dir and os.clock() - track.movedAt < 0.45 then
			table.insert(
				runners,
				{ id = other.UserId, pos = point(otherRoot.Position), speed = track.speed, dir = point(track.dir) }
			)
		end
	end
	return choose(runners, list, current), "Collecting"
end

-- Only request earned rewards. Server updates are the source of truth.
local autoPrestige, autoChristmas = false, false
local prestigeAfter = 0
local function checkPrestige(): string
	local gui = player:FindFirstChildOfClass("PlayerGui")
	local main = gui and gui:FindFirstChild("MainGUI")
	local hud = main and main:FindFirstChild("Game")
	local inventory = remotes and remotes:FindFirstChild("Inventory")
	local event = inventory and inventory:FindFirstChild("Prestige")
	if not hud or not event or not event:IsA("RemoteEvent") then
		return "Prestige unavailable"
	end
	for _, name in { "Level", "TabletLevel" } do
		local level = hud:FindFirstChild(name)
		local prompt = level and level:FindFirstChild("Prestige")
		if prompt and prompt:IsA("GuiObject") and prompt.Visible then
			if os.clock() >= prestigeAfter then
				prestigeAfter = os.clock() + 60
				event:FireServer()
			end
			return "Prestige requested"
		end
	end
	return "Waiting for eligibility"
end

local claimAfter: { [string]: number } = {}
local function checkChristmas(): string
	local services = ReplicatedStorage:FindFirstChild("SharedServices")
	local modules = ReplicatedStorage:FindFirstChild("Modules")
	local info = services and services:FindFirstChild("EventInfoService")
	local data = modules and modules:FindFirstChild("ProfileData")
	if not info or not data or not info:IsA("ModuleScript") or not data:IsA("ModuleScript") then
		return "Event data unavailable"
	end
	local service = require(info):WaitForInitializedAsync()
	local event = service and service:GetMainEvent()
	local title = event and event.Title
	if
		type(title) ~= "string"
		or not (string.find(title:lower(), "christmas", 1, true) or string.find(title:lower(), "xmas", 1, true))
	then
		return "No Christmas event"
	end
	local profile = require(data)[title]
	local rules = event.EventStartInfo
	local events = remotes and remotes:FindFirstChild("Events")
	local actions = events and events:FindFirstChild(title .. "Remotes")
	if not actions or not rules or type(profile) ~= "table" then
		return "Waiting for event data"
	end
	if not running or not autoChristmas then
		return "Off"
	end
	local pass = rules.BattlePass
	local tier = tonumber(profile.CurrentTier) or 0
	local claimed = profile.ClaimedRewards
	local claim = actions:FindFirstChild("ClaimBattlePassReward")
	local nextTier: number? = nil
	local rewardKey: (number | string)? = nil
	local now = os.clock()
	if pass and type(pass.Rewards) == "table" and claim and claim:IsA("RemoteEvent") then
		for key in pass.Rewards do
			local n = tonumber(key)
			if not n or n < 1 or n > tier or n >= (tonumber(pass.TotalTiers) or 0) then
				continue
			end
			if type(claimed) == "table" and (claimed[n] or claimed[tostring(n)]) then
				continue
			end
			if now < (claimAfter[title .. "/" .. n] or 0) then
				continue
			end
			if not nextTier or n < nextTier then
				nextTier, rewardKey = n, key
			end
		end
		if nextTier and rewardKey then
			claimAfter[title .. "/" .. nextTier] = now + 60
			claim:FireServer(rewardKey)
			return `Requested tier {nextTier}`
		end
	end
	local required = rules.Gifting and tonumber(rules.Gifting.RewardRequiredAmount)
	local given = tonumber(profile.GiftsGiven) or 0
	local redeemed = tonumber(profile.GiftRewardClaimedAmount) or 0
	local gift = actions:FindFirstChild("ClaimGiftReward")
	local giftKey = title .. "/gift/" .. redeemed
	if
		required
		and required > 0
		and given >= (redeemed + 1) * required
		and player:GetAttribute("Authenticated") == true
		and gift
		and gift:IsA("RemoteEvent")
		and now >= (claimAfter[giftKey] or 0)
	then
		claimAfter[giftKey] = now + 60
		gift:FireServer()
		return "Gift reward requested"
	end
	return `Checking earned rewards  ·  Tier {tier}`
end

-- Only change collisions during an active glide. Remember each part's own flag.
local movingRoot: BasePart? = nil
local original: { [BasePart]: boolean } = {}
local travelRotation = CFrame.identity
local below = false
local function release()
	local root = movingRoot
	if root and root.Parent and root.Parent == player.Character and below then
		root.CFrame = travelRotation + root.Position + Vector3.new(0, 2.5, 0)
	end
	for part, flag in original do
		if part.Parent then
			part.CanCollide = flag
		end
	end
	table.clear(original)
	movingRoot, below = nil, false
end

local function glide(root: BasePart, position: Vector3)
	if movingRoot ~= root then
		release()
		movingRoot = root
		travelRotation = root.CFrame.Rotation
		local character = root.Parent
		if not character then
			return
		end
		for _, part in character:GetChildren() do
			if part:IsA("BasePart") then
				original[part] = part.CanCollide
			end
		end
	end
	below = under
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
	local rotation = if below then travelRotation * CFrame.Angles(math.pi / 2, 0, 0) else travelRotation
	root.CFrame = rotation + position
end
connect(RunService.PreSimulation, function()
	if movingRoot then
		for part in original do
			if part.Parent and part.CanCollide then
				part.CanCollide = false
			end
		end
	end
end)

type Menu = { Destroy: (Menu) -> () }
local window: Menu? = nil
local status
local rewardStatus
local lastState, lastBag = "", -1
local function show(state: string)
	if not status or (lastState == state and lastBag == bagVersion) then
		return
	end
	lastState, lastBag = state, bagVersion
	local counts = {}
	for kind, bag in bags do
		local value = if bag.max > 0 then `{bag.count}/{bag.max}` else tostring(bag.count)
		table.insert(counts, `{kind}  {value}`)
	end
	table.sort(counts)
	status:SetTitle(state)
	status:SetDesc(if #counts > 0 then table.concat(counts, "    ·    ") else "Bag updates after your first pickup")
end

local function stop()
	if not running then
		return
	end
	running = false
	release()
	clearCharacter()
	for _, connection in connections do
		connection:Disconnect()
	end
	if shared_.CoinPullerStop == stop then
		shared_.CoinPullerStop = nil
	end
	if window then
		window:Destroy()
	end
end

local function buildMenu()
	local url = "https://raw.githubusercontent.com/sxoulz/coin-puller/refs/heads/main/vendor/WindUI.lua"
	local source = env.game:HttpGet(url, true)
	local loadUI, reason = loadstring(source, "WindUI")
	if not loadUI then
		error(reason)
	end
	if not running then
		return
	end
	local wind = loadUI()
	local theme = table.clone(wind:GetThemes().Dark)
	theme.Name = "Coin puller"
	theme.Background = Color3.fromHex("#101318")
	theme.Accent = Color3.fromHex("#191D25")
	theme.ElementBackground = Color3.fromHex("#242934")
	theme.Slider = Color3.fromHex("#FFC767")
	theme.Toggle = Color3.fromHex("#48CBA0")
	theme.Primary = theme.Slider
	theme.Icon = Color3.fromHex("#C2CCDA")
	wind:AddTheme(theme)
	local menu = wind:CreateWindow({
		Title = "Coin puller",
		Icon = "coins",
		Theme = theme.Name,
		Size = UDim2.fromOffset(604, 470),
		SideBarWidth = 154,
		ElementsRadius = 12,
		HideSearchBar = true,
		ToggleKey = Enum.KeyCode.RightShift,
		OpenButton = { Title = "Coin puller", Enabled = true, Draggable = true, OnlyMobile = false },
	})
	if not running then
		menu:Destroy()
		return
	end
	window = menu
	menu:OnDestroy(function()
		window = nil
		stop()
	end)
	local farm = menu:Tab({ Title = "Farm", Icon = "coins" })
	local rewards = menu:Tab({ Title = "Rewards", Icon = "gift" })
	status = farm:Paragraph({ Title = "Ready", Desc = "Waiting for a round" })
	farm:Toggle({
		Title = "Collect coins",
		Value = enabled,
		Callback = function(value: boolean)
			enabled = value
			if not enabled then
				release()
			end
		end,
	})
	farm:Slider({
		Title = "Speed",
		Desc = "Studs per second",
		Step = 1,
		Width = 145,
		Value = { Min = 10, Max = 40, Default = speed },
		Callback = function(value: number)
			speed = clampSpeed(value)
		end,
	})
	farm:Toggle({
		Title = "Avoid rivals",
		Desc = "Switch if another player is likely to win the race.",
		Value = avoidRivals,
		Callback = function(value: boolean)
			avoidRivals = value
		end,
	})
	farm:Toggle({
		Title = "Under the floor",
		Desc = "Glide 2.5 studs below the coins.",
		Value = under,
		Callback = function(value: boolean)
			if value ~= under then
				release()
			end
			under = value
		end,
	})
	local buffer = if radius == 0 then 8 else radius
	farm:Toggle({
		Title = "Avoid murderer",
		Desc = "Skip routes that get too close.",
		Value = radius > 0,
		Callback = function(value: boolean)
			radius = if value then buffer else 0
		end,
	})
	farm:Slider({
		Title = "Distance",
		Desc = "Studs from the murderer",
		Step = 1,
		Width = 130,
		Value = { Min = 5, Max = 10, Default = buffer },
		Callback = function(value: number)
			buffer = value
			if radius > 0 then
				radius = buffer
			end
		end,
	})
	rewardStatus = rewards:Paragraph({ Title = "Rewards", Desc = "Prestige off   ·   Christmas off" })
	rewards:Toggle({
		Title = "Auto prestige",
		Value = false,
		Desc = "Prestige when the game offers it. This resets your level.",
		Callback = function(value: boolean)
			autoPrestige = value
		end,
	})
	rewards:Toggle({
		Title = "Christmas rewards",
		Value = false,
		Desc = "Claim earned pass tiers and gifting rewards. No purchases.",
		Callback = function(value: boolean)
			autoChristmas = value
		end,
	})
	menu:SelectTab(1)
end

shared_.CoinPullerStop = stop
local loaded, failure = pcall(function()
	buildMenu()
	return true
end)
if not loaded then
	stop()
	warn("Coin puller menu failed", failure)
	notify("Could not load WindUI. Check the console for details.")
	return
end
if not running then
	return
end

task.spawn(function()
	local previous = ""
	while running do
		local prestige = if autoPrestige then checkPrestige() else "Prestige off"
		local christmas = "Christmas off"
		if autoChristmas then
			local ok, result = pcall(checkChristmas)
			christmas = if ok then result else "Event data unavailable"
			if not ok and not string.find(previous, christmas, 1, true) then
				warn("Coin puller event", result)
			end
		end
		local summary = prestige .. "   ·   " .. christmas
		if running and summary ~= previous then
			rewardStatus:SetDesc(summary)
			previous = summary
		end
		task.wait(2)
	end
end)

-- Integrate from the last intended step rather than the position after a physics correction.
local target: BasePart? = nil
local intended = Vector3.zero
local bestDistance, lastProgress, nextPlan = math.huge, 0, 0
local touchingSince: number? = nil
local nextTouch = 0
local idle = "Waiting for coins"
local movingRound = -1
local function resetRoute()
	if movingRoot then
		release()
	end
	scanOrigin = nil
	target, touchingSince = nil, nil
	nextPlan = 0
end

local function update(step: number)
	local root = rootOf(player)
	if not enabled or not roundOn or died or not root or not inRound(player) then
		resetRoute()
		show(if not enabled then "Paused" elseif died then "Out this round" else "Waiting for round")
		return
	end
	local now = os.clock()
	if (target and movingRoot ~= root) or roundId ~= movingRound then
		resetRoute()
		movingRound = roundId
	end
	if target and not available(target) then
		target, touchingSince = nil, nil
		nextPlan = 0
	end
	local choice = target
	local origin = pickupOrigin(root)
	if target and touchingSince and not retry[target] and now - touchingSince >= FIRST_ATTEMPT then
		-- Let confirmation arrive in transit. With no other safe target, finish
		-- the attempt here rather than waiting idle for the same coin to return.
		skipUntil[target] = now + CONFIRM_WINDOW
		retry[target] = true
		choice, idle = plan(root, nil)
		local threat = murdererPosition()
		if not choice and (not threat or safeRoute(root.Position, target.Position, threat)) then
			skipUntil[target] = nil
			choice = target
		end
		nextPlan = now + REPLAN_EVERY
	elseif now >= nextPlan then
		choice, idle = plan(root, target)
		scanOrigin = origin
		nextPlan = now + REPLAN_EVERY
	elseif not touchingSince and (not scanOrigin or (origin - scanOrigin).Magnitude >= SCAN_DISTANCE) then
		scanOrigin = origin
		choice = nearby(root, origin) or target
	end
	if choice ~= target then
		intended = root.Position
		bestDistance, lastProgress, touchingSince, nextTouch = math.huge, now, nil, 0
		target = choice
	end
	local coin = target
	if not coin then
		if movingRoot then
			release()
		end
		show(idle)
		return
	end

	local goal = if under then coin.Position - Vector3.new(0, 2.5, 0) else coin.Position
	local remaining = (root.Position - goal).Magnitude
	if remaining < bestDistance - 0.4 then
		lastProgress, bestDistance = now, remaining
	end
	if
		now - lastProgress > 0.8
		or (touchingSince and now - touchingSince > TOUCH_TIME)
		or (intended - root.Position).Magnitude > 8
	then
		retry[coin] = nil
		skipUntil[coin] = now + SKIP_TIME
		resetRoute()
		show("Switching coins")
		return
	end

	show("Collecting")
	local offset = goal - intended
	local reach = speed * math.min(step, 0.1)
	if offset.Magnitude > reach then
		intended += offset.Unit * reach
	else
		intended = goal
	end
	glide(root, intended)
	if intended == goal and now >= nextTouch then
		nextTouch = now + 0.04
		touchingSince = touchingSince or now
		touch(root, coin, 0)
		touch(root, coin, 1)
	end
end

connect(RunService.Heartbeat, update)
