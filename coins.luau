--!strict
-- Coin puller for Murder Mystery 2.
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
	-- Only fall back to a race when there is no uncontested first choice.
	-- Keep all coins in the rollout so rivals still spend time reaching theirs.
	type Option = { index: number, rank: number }
	local free: { Option }, contested: { Option } = {}, {}
	for c, coin in coins do
		local mine = distance(me.pos, coin.pos) / me.speed
		local choices = free
		for r = 2, #runners do
			local theirs = distance(runners[r].pos, coin.pos) / runners[r].speed
			if theirs < mine or (theirs == mine and runners[r].id < me.id) then
				choices = contested
				break
			end
		end
		table.insert(choices, { index = c, rank = if coin.key == current then -1 else mine })
	end
	-- When boxed in, leave each faster rival their closest likely pickup.
	-- Being closer to every coin doesn't mean they can take them all at once.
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
	table.sort(options, function(a: Option, b: Option)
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
local configuredRadius = tonumber(config.MurdererDistance) or 8
if configuredRadius ~= configuredRadius then
	configuredRadius = 8
end
local radius = if configuredRadius == 0 then 0 else math.clamp(math.round(configuredRadius), 5, 10)

local running, enabled = true, config.AutoStart ~= false
local connections: { RBXScriptConnection } = {}
local coins: { [BasePart]: true } = {}
local skipUntil: { [BasePart]: number } = {}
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
local function clearRound()
	roundId += 1
	bagVersion += 1
	table.clear(skipUntil)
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
type Track = { pos: Vector3, speed: number, movedAt: number }
local tracks: { [Player]: Track } = {}
task.spawn(function()
	local last = os.clock()
	while running do
		task.wait(0.25)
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

local function point(v: Vector3): Point
	return { X = v.X, Y = v.Y, Z = v.Z }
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
	local runners: { Runner } = { { id = player.UserId, pos = point(root.Position), speed = speed } }
	if not avoidRivals then
		return choose(runners, list, current), "Collecting"
	end
	for other, track in tracks do
		local otherRoot = rootOf(other)
		if otherRoot and inRound(other) and os.clock() - track.movedAt < 2.5 then
			table.insert(runners, { id = other.UserId, pos = point(otherRoot.Position), speed = track.speed })
		end
	end
	return choose(runners, list, current), "Collecting"
end

-- Compact controls stay accessible when settings are closed.
local gui = Instance.new("ScreenGui")
gui.Name = "CoinPuller"
gui.ResetOnSpawn = false
gui.DisplayOrder = 20

local ink = Color3.fromRGB(24, 26, 31)
local surface = Color3.fromRGB(49, 53, 62)
local light = Color3.fromRGB(247, 248, 250)
local muted = Color3.fromRGB(191, 197, 208)
local gold = Color3.fromRGB(255, 202, 92)

local function roundCorners(item: GuiObject, radius: number)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, radius)
	corner.Parent = item
end

local function frame(parent: Instance, name: string, x: number, y: number, w: number, h: number, color: Color3)
	local item = Instance.new("Frame")
	item.Name = name
	item.BorderSizePixel = 0
	item.BackgroundColor3 = color
	item.Position = UDim2.fromOffset(x, y)
	item.Size = UDim2.fromOffset(w, h)
	item.Parent = parent
	return item
end

local function label(parent: Frame, text: string, x: number, y: number, width: number, size: number)
	local item = Instance.new("TextLabel")
	item.Name = text
	item.Position = UDim2.fromOffset(x, y)
	item.Size = UDim2.fromOffset(width, 22)
	item.BackgroundTransparency = 1
	item.TextXAlignment = Enum.TextXAlignment.Left
	item.TextTruncate = Enum.TextTruncate.AtEnd
	item.TextColor3 = light
	item.Font = Enum.Font.GothamMedium
	item.TextSize = size
	item.Text = text
	item.Parent = parent
	return item
end

local function button(parent: Frame, name: string, text: string, x: number, y: number, width: number)
	local item = Instance.new("TextButton")
	item.Name = name
	item.Position = UDim2.fromOffset(x, y)
	item.Size = UDim2.fromOffset(width, 42)
	item.BackgroundColor3 = surface
	item.TextColor3 = light
	item.Font = Enum.Font.GothamBold
	item.TextSize = 14
	item.Text = text
	roundCorners(item, 9)
	item.Parent = parent
	return item
end

local panel = frame(gui, "Panel", 0, 0, 320, 68, ink)
panel.AnchorPoint = Vector2.new(1, 0)
panel.Position = UDim2.new(1, -12, 0, 12)
roundCorners(panel, 15)
local scale = Instance.new("UIScale")
scale.Parent = panel
local title = label(panel, "Coin puller", 16, 11, 138, 17)
title.Font = Enum.Font.GothamBold
local status = label(panel, "Status", 16, 34, 138, 13)
status.TextColor3 = muted
local toggle = button(panel, "Toggle", "Start", 158, 13, 66)
local expand = button(panel, "Settings", "Settings", 232, 13, 76)
local bagRow = frame(panel, "Progress", 16, 65, 288, 30, ink)
local bagName = label(bagRow, "Bag", 0, 0, 100, 13)
bagName.TextColor3 = muted
local bar = frame(bagRow, "Bar", 104, 8, 102, 6, surface)
local fill = frame(bar, "Fill", 0, 0, 0, 6, gold)
roundCorners(bar, 3)
roundCorners(fill, 3)
local count = label(bagRow, "Count", 210, 0, 78, 13)
count.TextXAlignment = Enum.TextXAlignment.Right

local settings = frame(panel, "Options", 0, 68, 320, 220, ink)
settings.BackgroundTransparency = 1
frame(settings, "Divider", 16, 0, 288, 1, surface)

local refreshControls: () -> ()
local function stepper(name: string, y: number, change: (number) -> ())
	label(settings, name, 16, y + 10, 148, 14)
	local less = button(settings, name .. "Down", "-", 168, y, 42)
	local more = button(settings, name .. "Up", "+", 266, y, 42)
	less.TextSize, more.TextSize = 21, 21
	local value = label(settings, name .. "Value", 210, y + 10, 56, 15)
	value.TextSize = 13
	value.TextXAlignment = Enum.TextXAlignment.Center
	connect(less.Activated, function()
		change(-1)
		refreshControls()
	end)
	connect(more.Activated, function()
		change(1)
		refreshControls()
	end)
	return function(text: string, atMin: boolean, atMax: boolean)
		value.Text = text
		less.Interactable, more.Interactable = not atMin, not atMax
		less.TextTransparency = if atMin then 0.6 else 0
		more.TextTransparency = if atMax then 0.6 else 0
	end
end

local expanded = false
local function layout()
	local top = if bagRow.Visible then 100 else 68
	local height = top + (if expanded then 220 else 0)
	settings.Position = UDim2.fromOffset(0, top)
	settings.Visible = expanded
	expand.Text = if expanded then "Done" else "Settings"
	panel.Size = UDim2.fromOffset(320, height)
	local viewport = gui.AbsoluteSize
	scale.Scale = math.clamp(math.min((viewport.X - 24) / 320, (viewport.Y - 24) / height), 0.5, 1)
end

local showSpeed = stepper("Speed", 12, function(delta)
	speed = clampSpeed(speed + delta)
end)
label(settings, "Avoid rivals", 16, 75, 146, 14)
local rivals = button(settings, "Rivals", "On", 232, 65, 76)
local showRadius = stepper("Avoid murderer", 118, function(delta)
	if radius == 0 then
		radius = if delta > 0 then 5 else 0
	elseif radius == 5 and delta < 0 then
		radius = 0
	else
		radius = math.clamp(radius + delta, 5, 10)
	end
end)
local reset = button(settings, "Defaults", "Reset settings", 12, 166, 152)
local unload = button(settings, "Unload", "Unload", 172, 166, 136)
unload.TextColor3 = Color3.fromRGB(255, 174, 166)

refreshControls = function()
	toggle.Text = if enabled then "Pause" else "Start"
	toggle.BackgroundColor3 = gold
	toggle.TextColor3 = ink
	showSpeed(tostring(speed), speed <= 10, speed >= 40)
	showRadius(if radius == 0 then "Off" else `{radius} studs`, radius == 0, radius >= 10)
	rivals.Text = if avoidRivals then "On" else "Off"
	rivals.TextColor3 = if avoidRivals then gold else light
end

local displayedVersion = -1
local function show(state: string)
	if status.Text ~= state then
		status.Text = state
	end
	if displayedVersion == bagVersion then
		return
	end
	displayedVersion = bagVersion
	local keys = {}
	for kind in bags do
		table.insert(keys, kind)
	end
	table.sort(keys)
	bagRow.Visible = #keys > 0
	if bagRow.Visible then
		local parts = {}
		local total, capacity = 0, 0
		for _, kind in keys do
			local bag = bags[kind]
			table.insert(parts, if bag.max > 0 then `{bag.count}/{bag.max}` else tostring(bag.count))
			total += bag.count
			capacity += bag.max
		end
		bagName.Text = if #keys == 1 then "Coin bag" else "Bags"
		count.Text = table.concat(parts, "  ")
		bar.Visible = #keys == 1 and capacity > 0
		fill.Size = UDim2.fromScale(if capacity > 0 then math.clamp(total / capacity, 0, 1) else 0, 1)
		count.Position = UDim2.fromOffset(if bar.Visible then 210 else 74, 0)
		count.Size = UDim2.fromOffset(if bar.Visible then 78 else 214, 22)
	end
	layout()
end

local function stop()
	if not running then
		return
	end
	running = false
	clearCharacter()
	for _, connection in connections do
		connection:Disconnect()
	end
	gui:Destroy()
	shared_.CoinPullerStop = nil
end
shared_.CoinPullerStop = stop
connect(gui.Destroying, stop)
connect(gui:GetPropertyChangedSignal("AbsoluteSize"), layout)
connect(toggle.Activated, function()
	enabled = not enabled
	refreshControls()
end)
connect(expand.Activated, function()
	expanded = not expanded
	layout()
end)
connect(rivals.Activated, function()
	avoidRivals = not avoidRivals
	refreshControls()
end)
connect(reset.Activated, function()
	speed, avoidRivals, radius = 22, true, 8
	refreshControls()
end)
connect(unload.Activated, stop)
gui.Parent = if env.gethui then env.gethui() else player:WaitForChild("PlayerGui")
refreshControls()
show(if enabled then "Waiting for round" else "Paused")

local function place(root: BasePart, position: Vector3)
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
	root.CFrame = root.CFrame.Rotation + position
end

-- Integrate travel from the intended position. Physics may push the root
-- back to the same edge every frame. Verify progress against the real root.
local target: BasePart? = nil
local movingRoot: BasePart? = nil
local intended = Vector3.zero
local bestDistance, lastProgress, nextPlan = math.huge, 0, 0
local touchingSince: number? = nil
local idle = "Waiting for coins"
local movingRound = -1

local function release()
	target, movingRoot, touchingSince = nil, nil, nil
	nextPlan = 0
end

local function update(step: number)
	local root = rootOf(player)
	if not enabled or not roundOn or died or not root or not inRound(player) then
		release()
		show(if not enabled then "Paused" elseif died then "Out this round" else "Waiting for round")
		return
	end

	local now = os.clock()
	if movingRoot ~= root or roundId ~= movingRound then
		release()
		movingRoot, movingRound = root, roundId
	end
	if target and not available(target) then
		target = nil
		nextPlan = 0
	end
	if now >= nextPlan then
		local choice, reason = plan(root, target)
		if choice ~= target then
			intended = root.Position
			bestDistance, lastProgress, touchingSince = math.huge, now, nil
		end
		target, idle = choice, reason
		nextPlan = now + REPLAN_EVERY
	end
	local coin = target
	if not coin then
		show(idle)
		return
	end

	local remaining = (root.Position - coin.Position).Magnitude
	if remaining < bestDistance - 0.4 then
		lastProgress, bestDistance = now, remaining
	end
	if now - lastProgress > 0.8 or (touchingSince and now - touchingSince > TOUCH_TIME) then
		skipUntil[coin] = now + SKIP_TIME
		release()
		show("Switching coins")
		return
	end

	show("Collecting")
	local offset = coin.Position - intended
	local reach = speed * math.min(step, 0.1)
	if offset.Magnitude > reach then
		intended += offset.Unit * reach
	else
		intended = coin.Position
	end
	-- Stop advancing if the character is pinned or moved away from the route.
	if (intended - root.Position).Magnitude > 8 then
		skipUntil[coin] = now + SKIP_TIME
		release()
		return
	end
	place(root, intended)
	if intended == coin.Position and remaining <= 3 + reach then
		touchingSince = touchingSince or now
		touch(root, coin, 0)
		touch(root, coin, 1)
	end
end

connect(RunService.Heartbeat, update)
