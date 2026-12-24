--!strict
-- Coin puller for Murder Mystery 2 private servers.
-- Plans around the other players so several people can run it without chasing the same coin.
-- Optional, before loading: getgenv().CoinPullerConfig = { Speed = 22 }

-- PLANNER START (pure logic, no Roblox API, so it can be tested offline)
type Point = { X: number, Y: number, Z: number }
type Runner = { id: number, pos: Point, speed: number }
type Coin<K> = { key: K, pos: Point }

local HORIZON = 12 -- seconds of future coins to plan for
local DISCOUNT = 5 -- lower values care more about the next coin than later ones
local CANDIDATES = 6 -- how many first coins to compare
local KEEP_BONUS = 1.1 -- a new target must be this much better before switching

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
		best[r], arrival[r] = 0, math.huge
		for c, coin in coins do
			if not taken[c] then
				local t = time[r] + distance(pos[r], coin.pos) / runners[r].speed
				if t < arrival[r] then
					best[r], arrival[r] = c, t
				end
			end
		end
	end

	for r = 1, count do
		pos[r] = runners[r].pos
		aim(r)
	end
	best[1], arrival[1] = first, distance(pos[1], coins[first].pos) / runners[1].speed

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
					local wasted = math.min(t - time[other], distance(pos[other], coins[c].pos) / runners[other].speed)
					local total = distance(pos[other], coins[c].pos) / runners[other].speed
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

-- runners[1] is you. Returns the coin to go for, or nil when there are none.
local function choose<K>(runners: { Runner }, coins: { Coin<K> }, current: K?): K?
	local me = runners[1]
	local options: { { index: number, rank: number } } = {}
	for c, coin in coins do
		local mine = distance(me.pos, coin.pos) / me.speed
		local rank = mine
		for r = 2, #runners do
			local theirs = distance(runners[r].pos, coin.pos) / runners[r].speed
			if theirs < mine or (theirs == mine and runners[r].id < me.id) then
				rank += 3 -- someone else gets there first
				break
			end
		end
		table.insert(options, { index = c, rank = if coin.key == current then -1 else rank })
	end
	table.sort(options, function(a, b)
		return a.rank < b.rank
	end)

	local bestKey: K?, bestScore = nil, -1
	for i = 1, math.min(CANDIDATES, #options) do
		local index = options[i].index
		local score = rollout(runners, coins, index)
		if coins[index].key == current then
			score *= KEEP_BONUS
		end
		if score > bestScore then
			bestKey, bestScore = coins[index].key, score
		end
	end
	return bestKey
end
-- PLANNER END

local GAME_ID = 66654135
local REPLAN_EVERY = 0.25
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

-- Only runs where everyone agreed to it. If the server type can't be read, it stays off.
local okType, serverType = pcall(function()
	local storage = game:GetService("RobloxReplicatedStorage" :: any) :: any
	return storage:WaitForChild("GetServerType", 10):InvokeServer()
end)
if not okType or serverType ~= "VIPServer" then
	notify(if okType then "Join a private server first." else "Couldn't check that this is a private server.")
	return
end
if type(touch) ~= "function" then
	notify("Your executor doesn't support firetouchinterest.")
	return
end

local config = if type(shared_.CoinPullerConfig) == "table" then shared_.CoinPullerConfig else {}
local speed = math.clamp(tonumber(config.Speed) or 22, 10, 40)

local running, enabled = true, true
local connections: { RBXScriptConnection } = {}
local coins: { [BasePart]: true } = {}
local skipUntil: { [BasePart]: number } = {}
local bags: { [string]: { count: number, max: number } } = {}
local roles: { [any]: any } = {}
local roundOn, died = false, false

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

local function inRound(who: Player): boolean
	local role = roles[who.Name] or roles[who.UserId] or roles[tostring(who.UserId)]
	return type(role) == "table" and not role.Dead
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
local function newRound()
	roundOn, died, bags = true, false, {}
end
local function endRound()
	roundOn, roles, bags = false, {}, {}
end

local function watchCharacter(character: Model)
	local humanoid = character:WaitForChild("Humanoid", 10)
	if running and humanoid and humanoid:IsA("Humanoid") then
		connect(humanoid.Died, function()
			died = roundOn
		end)
	end
end
connect(player.CharacterAdded, watchCharacter)
if player.Character then
	task.spawn(watchCharacter, player.Character)
end

local remotes = ReplicatedStorage:WaitForChild("Remotes", 15)
local gameplay = remotes and remotes:WaitForChild("Gameplay", 15)
if not gameplay then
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
		local ok, data = pcall(remote.InvokeServer, remote)
		if ok then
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
	bags[tostring(kind)] = { count = tonumber(count) or 0, max = tonumber(max) or 0 }
end)
for _, name in { "VictoryScreen", "GameOver", "RoundEndFade", "LoadingMap" } do
	onRemote(name, endRound)
end

task.spawn(function()
	-- Loaded in the middle of a round: coins on the map mean it is still going.
	refreshRoles()
	if next(coins) and inRound(player) then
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
type Track = { pos: Vector3, speed: number, movedAt: number }
local tracks: { [Player]: Track } = {}
task.spawn(function()
	local last = os.clock()
	while running do
		task.wait(0.25)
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
			local moved = (root.Position - track.pos).Magnitude
			track.pos = root.Position
			if moved > 1 then
				track.movedAt = now
				if moved / step < 60 then -- faster than this is a teleport
					track.speed += (math.clamp(moved / step, 12, 40) - track.speed) * 0.3
				end
			end
		end
	end
end)
connect(Players.PlayerRemoving, function(other)
	tracks[other] = nil
end)

local function plan(root: BasePart, current: BasePart?): BasePart?
	local list: { Coin<BasePart> } = {}
	for coin in coins do
		if available(coin) then
			table.insert(list, { key = coin, pos = coin.Position :: any })
		end
	end
	if #list == 0 then
		return nil
	end
	local runners: { Runner } = { { id = player.UserId, pos = root.Position :: any, speed = speed } }
	for other, track in tracks do
		local otherRoot = rootOf(other)
		if otherRoot and inRound(other) and os.clock() - track.movedAt < 2.5 then
			table.insert(runners, { id = other.UserId, pos = otherRoot.Position :: any, speed = track.speed })
		end
	end
	return choose(runners, list, current)
end

-- Button: shows the bag and turns it on or off
local gui = Instance.new("ScreenGui")
gui.Name = "CoinPuller"
gui.ResetOnSpawn = false
local button = Instance.new("TextButton")
button.AnchorPoint = Vector2.new(0.5, 0)
button.Position = UDim2.new(0.5, 0, 0, 8)
button.Size = UDim2.fromOffset(190, 32)
button.BackgroundColor3 = Color3.fromRGB(28, 28, 30)
button.TextColor3 = Color3.new(1, 1, 1)
button.Font = Enum.Font.GothamMedium
button.TextSize = 14
local corner = Instance.new("UICorner")
corner.CornerRadius = UDim.new(1, 0)
corner.Parent = button
button.Parent = gui
gui.Parent = if env.gethui then env.gethui() else player:WaitForChild("PlayerGui")

local function show(state: string)
	local parts = {}
	for _, bag in bags do
		table.insert(parts, `{bag.count}/{bag.max}`)
	end
	button.Text = if #parts > 0 then `{state}  ·  {table.concat(parts, "  ")}` else state
end
connect(button.Activated, function()
	enabled = not enabled
end)

local function stop()
	running = false
	for _, connection in connections do
		connection:Disconnect()
	end
	gui:Destroy()
	shared_.CoinPullerStop = nil
end
shared_.CoinPullerStop = stop

local function canFarm(): boolean
	return running and enabled and roundOn and not died and inRound(player)
end

local function place(root: BasePart, position: Vector3)
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
	root.CFrame = root.CFrame.Rotation + position
end

local function collect(coin: BasePart)
	local deadline = os.clock() + TOUCH_TIME
	while canFarm() and available(coin) do
		local root = rootOf(player)
		if not root then
			return
		end
		if os.clock() > deadline then
			skipUntil[coin] = os.clock() + SKIP_TIME
			return
		end
		place(root, coin.Position)
		touch(root, coin, 0)
		touch(root, coin, 1)
		RunService.Heartbeat:Wait()
	end
end

task.spawn(function()
	local target: BasePart? = nil
	local nextPlan = 0
	while running do
		local step = RunService.Heartbeat:Wait()
		local root = rootOf(player)
		if not root or not canFarm() then
			target = nil
			show(if not enabled then "Coins off" else "Waiting for a round")
			continue
		end
		if target and not available(target) then
			target = nil
		end
		if not target or os.clock() >= nextPlan then
			target = plan(root, target)
			nextPlan = os.clock() + REPLAN_EVERY
		end
		if not target then
			show("No coins to get")
			continue
		end
		show("Collecting")
		local offset = target.Position - root.Position
		local reach = speed * math.min(step, 0.1)
		if offset.Magnitude > reach then
			place(root, root.Position + offset.Unit * reach)
		else
			collect(target)
			target = nil
		end
	end
end)

notify("Running. Tap the button at the top to turn it on or off.")
