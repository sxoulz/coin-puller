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

-- A coin close to the line we're travelling costs almost nothing extra, so take it first.
local DETOUR = 20 -- most extra studs worth walking for one more coin
local function onTheWay<K>(me: Runner, coins: { Coin<K> }, free: { { index: number, eta: number } }, goal: number): number
	local whole = distance(me.pos, coins[goal].pos)
	-- On a short trip only a small detour makes sense, so it never turns back for nothing.
	local limit = math.min(DETOUR, whole / 2)
	local pick, nearest = goal, whole
	for _, option in free do
		local pos = coins[option.index].pos
		local first = option.eta * me.speed
		if option.index ~= goal and first < nearest and first + distance(pos, coins[goal].pos) - whole <= limit then
			pick, nearest = option.index, first
		end
	end
	return pick
end

-- Keep the current route unless it disappears, becomes unsafe or is a losing race.
type Evaluation<K> = { rival: { [K]: number }, scores: { [K]: number } }
local function choose<K>(runners: { Runner }, coins: { Coin<K> }, current: K?, evaluation: Evaluation<K>?): (K?, string)
	local me = runners[1]
	type Option = { index: number, eta: number }
	local free: { Option }, contested: { Option } = {}, {}
	local order: { Option } = {}
	local keepDistance, closestFree = math.huge, math.huge
	local keepIndex = 0
	local close: K? = nil
	local closest = math.huge
	for c, coin in coins do
		local d = distance(me.pos, coin.pos)
		local mine = d / me.speed
		local choices = free
		for r = 2, #runners do
			if beatsMe(runners[r], coin.pos, mine, coin.key == current, me.id) then
				choices = contested
				if evaluation then
					evaluation.rival[coin.key] = distance(runners[r].pos, coin.pos) / runners[r].speed
				end
				break
			end
		end
		if choices == free then
			if coin.key == current then
				keepDistance, keepIndex = d, c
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
		return close, "pickup_radius"
	end
	if keepDistance < math.huge and (closestFree > CLOSE_RADIUS or keepDistance <= 1.75 * closestFree) then
		local stop = onTheWay(me, coins, free, keepIndex)
		return coins[stop].key, if stop == keepIndex then "keep_route" else "on_the_way"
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
		return nil, "no_options"
	end
	table.sort(options, function(a: Option, b: Option)
		return a.eta < b.eta
	end)
	if #options == 1 or options[1].eta * me.speed <= CLOSE_RADIUS then
		return coins[options[1].index].key, if #options == 1 then "only_option" else "nearest"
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
	local bestIndex, bestScore = options[1].index, -math.huge
	for i = 1, math.min(CANDIDATES, #options) do
		local option = options[i]
		local delay = option.eta - options[1].eta
		if delay > 0.55 then
			break
		end
		local score = rollout(runners, forecast, indices[option.index] or option.index) - delay * 0.7
		if evaluation then
			evaluation.scores[coins[option.index].key] = score
		end
		if score > bestScore then
			bestIndex, bestScore = option.index, score
		end
	end
	local stop = onTheWay(me, coins, options, bestIndex)
	return coins[stop].key, if stop == bestIndex then "forecast" else "on_the_way"
end
-- PLANNER END

local GAME_ID = 66654135
local REPLAN_EVERY = 0.25
local SCAN_DISTANCE = 1.25
local FIRST_ATTEMPT = 0.10
local CONFIRM_WINDOW = 0.5
local TOUCH_TIME = 0.6
local EARLY_REACH = 4 -- studs from the coin where an early touch is tried
local EARLY_WINDOW = 0.35 -- confirmations usually take 0.2 to 0.3 seconds; after that turn back while it's close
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

-- Explicit loader options override saved preferences for this player.
local http = game:GetService("HttpService")
local prefsFile = `CoinPuller-{player.UserId}.json`
local diskEnabled = type(env.readfile) == "function" and type(env.writefile) == "function"
local function readPrefs(): { [string]: unknown }
	local memory = shared_.CoinPullerPreferences
	if type(memory) == "table" and memory.user == player.UserId then
		return memory
	end
	if not diskEnabled then
		return {}
	end
	local ok, data = pcall(function(): { [string]: unknown }
		if type(env.isfile) == "function" and not env.isfile(prefsFile) then
			return {}
		end
		return http:JSONDecode(env.readfile(prefsFile))
	end)
	if ok and type(data) == "table" and data.user == player.UserId then
		return data
	end
	return {}
end

local prefs = readPrefs()
local config = if type(shared_.CoinPullerConfig) == "table" then shared_.CoinPullerConfig else {}
local function flag(key: string, default: boolean): boolean
	local explicit = config[key]
	if type(explicit) == "boolean" then
		return explicit
	end
	local saved = prefs[key]
	return if type(saved) == "boolean" then saved else default
end
local function numberOption(key: string, default: number): number
	local value = tonumber(config[key]) or tonumber(prefs[key]) or default
	return if value == value and math.abs(value) < math.huge then value else default
end
local function clampSpeed(value: number): number
	return if value ~= value then 22 else math.clamp(math.round(value), 10, 40)
end
local speed = clampSpeed(numberOption("Speed", 22))
local avoidRivals = flag("AvoidRivals", true)
local earlyGrab = flag("EarlyGrab", true)
-- Under the floor became the default in settings version 2. Drop the old saved default once.
if prefs.version ~= 2 then
	prefs.Under = nil
end
local under = flag("Under", true)
local configuredRadius = numberOption("MurdererDistance", 8)
local radius = if configuredRadius == 0 then 0 else math.clamp(math.round(configuredRadius), 5, 10)
local autoPrestige, autoChristmas = flag("AutoPrestige", false), flag("AutoChristmas", false)
local autoBuyTiers, autoBuyFinal = flag("AutoBuyTiers", false), flag("AutoBuyFinal", false)
-- The event whose final reward auto-buy already bought once.
local finalBought = if type(prefs.FinalBought) == "string" then prefs.FinalBought else ""
local autoClose = flag("AutoClosePopups", true)
local keepTokens = math.clamp(math.floor(numberOption("KeepTokens", 0)), 0, 10000)
local running, enabled = true, flag("AutoStart", true)
local economy = flag("LowPower", config.DashboardSlot == 1 or config.DashboardSlot == 2)
local antiAfk = flag("AntiAfk", true)
local barX = math.clamp(numberOption("BarX", 0.5), 0, 1)
local barY = math.clamp(numberOption("BarY", 0), 0, 1)
local pendingSave = false
local function flushPrefs()
	if not pendingSave then
		return
	end
	pendingSave = false
	if not diskEnabled then
		return
	end
	local ok, reason = pcall(function()
		env.writefile(prefsFile, http:JSONEncode(shared_.CoinPullerPreferences))
	end)
	if not ok then
		diskEnabled = false
		warn("Coin puller preferences", reason)
		notify("Could only save settings for this session.")
	end
end

local connections: { RBXScriptConnection } = {}
local coins: { [BasePart]: true } = {}
local skipUntil: { [BasePart]: number } = {}
local retry: { [BasePart]: boolean } = {}
local scanOrigin: Vector3? = nil
local earlyTouch: { [BasePart]: number } = {}
local earlyWorks, earlyFails, earlyStreak = 0, 0, 0
local earlyRefused = false
local freshCoin = false
local rivalCount = 0
local lastReason = ""
local bags: { [string]: { count: number, max: number } } = {}
local roles: { [any]: any } = {}
local roundOn, died = false, false
local roundId = 0
local bagVersion = 0

-- Round counters use reported bag changes, never local touch attempts.
local function newStats()
	local pickups: { number } = {} -- collecting time at each coin
	return {
		coins = 0,
		seconds = 0,
		losses = 0,
		dropped = 0,
		rivalSeconds = 0,
		pickups = pickups,
		earlyHits = 0,
		earlyMisses = 0,
	}
end
local stats = newStats()
local previousRound: typeof(stats)? = nil
local function rate(round: typeof(stats)): string
	if round.seconds < 1 then
		return "–"
	end
	return string.format("%.1f", 60 * round.coins / round.seconds)
end
local function summary(round: typeof(stats)): string
	local elapsed = math.floor(round.seconds)
	return string.format(
		"%d coins in %d:%02d   ·   %s/min   ·   %d races lost   ·   %d targets dropped",
		round.coins,
		math.floor(elapsed / 60),
		elapsed % 60,
		rate(round),
		round.losses,
		round.dropped
	)
end

-- Finished rounds are kept across sessions, so speed and settings can be compared over time.
-- DASHBOARD START
-- Optional and off by default. Only runs when this file exists in the executor's workspace:
-- CoinPuller-dashboard.json with { "url": "https://...", "key": "..." }.
-- Sends results and status to that address. Never the player's name, user ID or server.
type Report = { [string]: any } -- becomes JSON
local dashboard = {
	on = false,
	status = "Not connected",
	pass = nil :: Report?, -- event tier and tokens
	waiting = {} :: { Report }, -- rounds that couldn't be sent yet
	closed = false,
}
do
	local file = "CoinPuller-dashboard.json"
	local slots = "CoinPuller-dashboard-accounts.json"
	local send = env.request or env.http_request or (type(env.syn) == "table" and env.syn.request)
	local url, key, slot = "", "", 1
	local function load(name: string): any
		local ok, data = pcall(function(): any
			return if env.isfile(name) then http:JSONDecode(env.readfile(name)) else nil
		end)
		return if ok and type(data) == "table" then data else nil
	end
	if diskEnabled and type(env.isfile) == "function" and type(send) == "function" then
		local found = load(file)
		if found and type(found.url) == "string" and type(found.key) == "string" and found.url:sub(1, 8) == "https://" then
			url, key = found.url:gsub("/+$", "") .. "/api/ingest", found.key
			-- Accounts are only numbered. The list that says which is which stays on this device.
			local known = load(slots) or {}
			local id = tostring(player.UserId)
			-- A managed instance has a fixed dashboard slot, even on a cloned installation.
			local assigned = config and config.DashboardSlot
			if type(assigned) == "number" and assigned % 1 == 0 and assigned >= 1 and assigned <= 50 then
				known[id] = assigned
			elseif type(known[id]) ~= "number" then
				local highest = 0
				for _, value in known do
					highest = math.max(highest, tonumber(value) or 0)
				end
				known[id] = highest + 1
				pcall(function()
					env.writefile(slots, http:JSONEncode(known))
				end)
			end
			slot = known[id]
			dashboard.on = true
			dashboard.status = "Connecting"
		end
	end
	-- Yields. Returns whether the dashboard accepted it.
	function dashboard.post(body: Report): boolean
		if not dashboard.on then
			return false
		end
		body.slot = slot
		local ok, response = pcall(function(): any
			return send({
				Url = url,
				Method = "POST",
				Headers = { ["Content-Type"] = "application/json", Authorization = "Bearer " .. key },
				Body = http:JSONEncode(body),
			})
		end)
		local code = if ok and type(response) == "table" then tonumber(response.StatusCode) or 0 else 0
		if code == 401 then
			dashboard.on = false
			dashboard.status = "Wrong key"
		else
			dashboard.status = if code == 200 then "Connected" else "Can't reach it, trying again"
		end
		return code == 200
	end
	function dashboard.event(event: Report)
		if dashboard.on then
			task.spawn(dashboard.post, { events = { event } })
		end
	end
	function dashboard.flush()
		local batch = dashboard.waiting
		if #batch == 0 then
			return
		end
		dashboard.waiting = {}
		if not dashboard.post({ rounds = batch, fresh = #batch == 1 }) then
			for _, item in dashboard.waiting do
				table.insert(batch, item)
			end
			while #batch > 50 do
				table.remove(batch, 1)
			end
			dashboard.waiting = batch
		end
	end
end
-- DASHBOARD END

-- HISTORY START
type Result = {
	at: number,
	map: string,
	players: number,
	coins: number,
	seconds: number,
	losses: number,
	dropped: number,
	speed: number,
	under: boolean,
	rivals: boolean,
	against: number?, -- average number of other players collecting
	version: string,
	early: boolean?,
}
local VERSION = "24 Dec j"
local MAX_RESULTS = 500
local historyFile = `CoinPuller-history-{player.UserId}.json`
local history: { Result } = {}
local mapName = "Unknown map"
local canStore = diskEnabled
if canStore then
	local ok, data = pcall(function(): any
		if type(env.isfile) == "function" and not env.isfile(historyFile) then
			return {}
		end
		return http:JSONDecode(env.readfile(historyFile))
	end)
	if ok and type(data) == "table" then
		for _, item in data do
			if type(item) == "table" and type(item.coins) == "number" and type(item.seconds) == "number" then
				table.insert(history, item)
			end
		end
	end
end
local function remember(round: typeof(stats), extra: Report?)
	if round.seconds < 10 then
		return
	end
	local result: Result = {
		at = os.time(),
		map = mapName,
		players = #Players:GetPlayers(),
		coins = round.coins,
		seconds = math.round(round.seconds),
		losses = round.losses,
		dropped = round.dropped,
		speed = speed,
		under = under,
		rivals = avoidRivals,
		against = math.round(10 * round.rivalSeconds / round.seconds) / 10,
		version = VERSION,
		early = earlyGrab,
	}
	table.insert(history, result)
	if dashboard.on then
		local report: Report = table.clone(result) :: any
		report.pickups = round.pickups
		report.earlyHits, report.earlyMisses = round.earlyHits, round.earlyMisses
		if extra then
			for name, value in extra do
				report[name] = value
			end
		end
		table.insert(dashboard.waiting, report)
		task.spawn(dashboard.flush)
	end
	while #history > MAX_RESULTS do
		table.remove(history, 1)
	end
	if canStore then
		local ok, reason = pcall(function()
			env.writefile(historyFile, http:JSONEncode(history))
		end)
		if not ok then
			canStore = false
			warn("Coin puller history", reason)
		end
	end
end
local function average(first: number, map: string?): (number, number, number)
	local rounds, count, seconds = 0, 0, 0
	for index = math.max(1, first), #history do
		local item = history[index]
		if not map or item.map == map then
			rounds += 1
			count += item.coins
			seconds += item.seconds
		end
	end
	return rounds, count, if seconds > 0 then 60 * count / seconds else 0
end
-- Average of every saved round plus the one being played. The clock stops with a full bag and between rounds.
local function longTerm(): string
	local _, count = average(1)
	local seconds = 0
	for _, item in history do
		seconds += item.seconds
	end
	if roundOn then
		count += stats.coins
		seconds += stats.seconds
	end
	return if seconds >= 1 then string.format("%.1f", 60 * count / seconds) else "–"
end
local function overview(): string
	local rounds, count, perMinute = average(1)
	if rounds == 0 then
		return "Finish a round to start your history."
	end
	local recent, _, recentRate = average(#history - 19)
	return string.format(
		"%d rounds   ·   %d coins   ·   %.1f/min\nLast %d: %.1f/min",
		rounds,
		count,
		perMinute,
		recent,
		recentRate
	)
end
-- Text for the clipboard: totals and one line per map.
local function overall(): string
	local lines = { "Coin puller " .. VERSION, (overview():gsub("   ·   ", ", ")) }
	local seen: { [string]: boolean } = {}
	for _, item in history do
		if not seen[item.map] then
			seen[item.map] = true
			local rounds, _, perMinute = average(1, item.map)
			table.insert(lines, string.format("%s: %d rounds, %.1f/min", item.map, rounds, perMinute))
		end
	end
	-- Compare versions together with how many rivals they faced.
	local versions: { string } = {}
	for _, item in history do
		if item.version and not table.find(versions, item.version) then
			table.insert(versions, item.version)
		end
	end
	for _, name in versions do
		local rounds, count, seconds, against, known = 0, 0, 0, 0, 0
		for _, item in history do
			if item.version == name then
				rounds += 1
				count += item.coins
				seconds += item.seconds
				if item.against then
					against += item.against * item.seconds
					known += item.seconds
				end
			end
		end
		local faced = if known > 0 then string.format(", %.1f rivals on average", against / known) else ""
		table.insert(lines, string.format("Version %s: %d rounds, %.1f/min%s", name, rounds, 60 * count / seconds, faced))
	end
	for from, name in { [0] = "0-1 rivals", "1-2 rivals", "2-3 rivals", "3+ rivals" } do
		local rounds, count, seconds = 0, 0, 0
		for _, item in history do
			if item.against and math.min(3, math.floor(item.against)) == from then
				rounds += 1
				count += item.coins
				seconds += item.seconds
			end
		end
		if rounds > 0 then
			table.insert(lines, string.format("%s: %d rounds, %.1f/min", name, rounds, 60 * count / seconds))
		end
	end
	return table.concat(lines, "\n")
end
-- HISTORY END

-- Session diagnostics stay local. Keep scalar snapshots, not instances or player IDs.
-- JSON encoding only runs on export. The circular buffer bounds long-session memory.
-- SESSION LOG START
local function createLog()
	type Event = { [string]: unknown }
	local capacity = 16000
	local events: { Event } = {}
	local started, serial, round = os.clock(), 0, 0
	local fileName = `CoinPuller-session-{os.time()}.json`
	local ids: { [BasePart]: number } = {}
	setmetatable(ids, { __mode = "k" })
	local nextId = 0
	local function id(coin: BasePart): number
		if not ids[coin] then
			nextId += 1
			ids[coin] = nextId
		end
		return ids[coin]
	end
	local function ms(seconds: number): number
		return math.round(seconds * 1000)
	end
	local function tenth(value: number): number
		return math.round(value * 10) / 10
	end
	local function emit(name: string, fields: Event)
		fields.event = name
		fields.round = round
		fields.timeMs = ms(os.clock() - started)
		events[serial % capacity + 1] = fields
		serial += 1
	end
	local function settings(): Event
		return {
			speed = speed,
			enabled = enabled,
			avoidRivals = avoidRivals,
			earlyGrab = earlyGrab,
			under = under,
			murdererDistance = radius,
			autoBuyTiers = autoBuyTiers,
			autoBuyFinal = autoBuyFinal,
			keepTokens = keepTokens,
		}
	end
	local previous = settings()
	local function changed()
		local current = settings()
		for key, value in current do
			if previous[key] ~= value then
				previous = current
				emit("settings", current)
				break
			end
		end
	end

	local function counters()
		return {
			travel = 0,
			waiting = 0,
			collecting = 0,
			distance = 0,
			switches = 0,
			stalls = 0,
			retries = 0,
			plans = 0,
			planSeconds = 0,
		}
	end
	local totals = counters()
	local function snapshot(): Event
		return {
			activeMs = ms(stats.seconds),
			coins = stats.coins,
			estimatedLosses = stats.losses,
			droppedTargets = stats.dropped,
			coinsPerMinute = if stats.seconds >= 1 then tenth(60 * stats.coins / stats.seconds) else nil,
			travelMs = ms(totals.travel),
			waitingMs = ms(totals.waiting),
			pickupMs = ms(totals.collecting),
			studs = tenth(totals.distance),
			observedSpeed = if totals.travel > 0 then tenth(totals.distance / totals.travel) else nil,
			switches = totals.switches,
			stalls = totals.stalls,
			retries = totals.retries,
			decisions = totals.plans,
			planningMs = ms(totals.planSeconds),
		}
	end
	local function export(): string
		local ordered = {}
		local dropped = math.max(0, serial - capacity)
		for index = dropped, serial - 1 do
			table.insert(ordered, events[index % capacity + 1])
		end
		return http:JSONEncode({
			schema = "coin-puller/1",
			elapsedMs = ms(os.clock() - started),
			droppedEvents = dropped,
			settings = settings(),
			activeRound = roundOn,
			current = if roundOn then snapshot() else nil,
			events = ordered,
		})
	end
	-- A short text version that fits in a chat message: one line per target, newest rounds in detail.
	local function brief(limit: number): string
		type Section = { head: string, rows: { string } }
		local sections: { Section } = {}
		local section: Section = { head = "Before the first round", rows = {} }
		local open: { coin: unknown, at: number, studs: unknown }? = nil
		local why: { [unknown]: unknown } = {}
		local tried: { [unknown]: boolean } = {}
		local early: { [unknown]: boolean } = {}
		local begun = 0
		local function clock(at: unknown): string
			return string.format("%.1f", ((tonumber(at) or 0) - begun) / 1000)
		end
		local function close(at: unknown, result: string?)
			if open then
				local outcome = result or (if early[open.coin] then "early grab" elseif tried[open.coin] then "touched" else `dropped: {why[open.coin] or "better coin"}`)
				local spent = ((tonumber(at) or 0) - open.at) / 1000
				table.insert(
					section.rows,
					`{clock(open.at)} #{open.coin} {open.studs}st {string.format("%.1f", spent)}s {outcome}`
				)
				open = nil
			end
		end
		for index = math.max(0, serial - capacity), serial - 1 do
			local e = events[index % capacity + 1]
			local name = e.event
			if name == "round_start" then
				close(e.timeMs)
				begun = tonumber(e.timeMs) or 0
				table.clear(why)
				table.clear(tried)
				table.clear(early)
				section = { head = `Round {e.round} ({e.source})`, rows = {} }
				table.insert(sections, section)
			elseif name == "round_end" then
				close(e.timeMs, "round ended")
				section.head ..= ` {e.coins} coins, {e.coinsPerMinute or "-"}/min, active {clock((tonumber(e.activeMs) or 0) + begun)}s, travel {clock(
					(tonumber(e.travelMs) or 0) + begun
				)}s, waiting {clock((tonumber(e.waitingMs) or 0) + begun)}s, lost {e.estimatedLosses}, dropped {e.droppedTargets}, stalls {e.stalls}, retries {e.retries}`
			elseif name == "target" then
				close(e.timeMs, if e.cause == "on_the_way" then "grabbing one on the way" else nil)
				if e.coin then
					open = { coin = e.coin, at = tonumber(e.timeMs) or 0, studs = e.studs }
				end
			elseif name == "target_end" then
				close(e.timeMs, if e.estimatedLoss then "lost race" else tostring(e.reason))
			elseif name == "skip" then
				why[e.coin] = e.reason
			elseif name == "attempt" then
				tried[e.coin] = true
				early[e.coin] = e.early == true
			elseif name == "early_result" then
				if not e.worked then
					table.insert(section.rows, `{clock(e.timeMs)} early grab of #{e.coin} didn't count`)
				end
			elseif name == "early_off" then
				table.insert(section.rows, `{clock(e.timeMs)} early grab switched off`)
			elseif name == "bag" then
				table.insert(section.rows, `{clock(e.timeMs)} bag {e.count}`)
			elseif name == "roles_ready" or name == "first_move" or name == "no_clear_space" then
				table.insert(section.rows, `{clock(e.timeMs)} {name}`)
			elseif name == "position_gap" or name == "clearance_recovery" then
				table.insert(section.rows, `{clock(e.timeMs)} {name} {e.studs}st`)
			end
		end
		if roundOn then
			section.head ..= ` still going, {stats.coins} coins, {rate(stats)}/min`
		end
		local size = 0
		local parts: { string } = {}
		for index = #sections, 1, -1 do
			local item = sections[index]
			local text = item.head .. "\n" .. table.concat(item.rows, "\n")
			if size + #text > limit then
				text = item.head .. " (details left out)"
			end
			if size + #text > limit then
				table.insert(parts, 1, `{index} older rounds left out`)
				break
			end
			size += #text + 2
			table.insert(parts, 1, text)
		end
		return `Speed {speed} | Under {under} | Avoid rivals {avoidRivals} | Murderer {radius}\n\n{table.concat(parts, "\n\n")}`
	end
	local function save(toFile: boolean)
		local ok, reason = pcall(function()
			if toFile then
				env.writefile(fileName, export())
			else
				env.setclipboard(overall() .. "\n" .. brief(9000))
			end
		end)
		if ok then
			notify(if toFile then `Saved {fileName}` else "Log copied.")
		else
			warn("Session log export failed", reason)
			notify("Could not export the session log. The recording is still available.")
		end
	end

	local lastState, lastSample = "", 0
	local previousPos: Vector3? = nil
	local previousTravel = false
	local maxStep, lastCorrection = 0, -math.huge
	local skipped: { [number]: string } = {}
	local predictions: { [number]: number } = {}
	type Attempt = { coin: number, kind: string, at: number }
	local pending: { Attempt } = {}
	local function prune()
		local now = os.clock()
		while pending[1] and now - pending[1].at > 2 do
			local expired = pending[1]
			table.remove(pending, 1)
			emit("no_matching_update", { coin = expired.coin })
		end
	end
	local function start(source: string)
		round += 1
		totals = counters()
		lastCorrection = -math.huge
		lastState, lastSample, previousPos, previousTravel, maxStep = "", 0, nil, false, 0
		table.clear(skipped)
		table.clear(predictions)
		table.clear(pending)
		emit("round_start", { source = source, settings = settings() })
	end
	local function state(value: string)
		if lastState ~= value then
			lastState = value
			emit("state", { value = value })
		end
		if not enabled or not roundOn or died or value == "Waiting for round" then
			previousPos, previousTravel = nil, false
		end
	end
	local function motion(
		dt: number,
		pos: Vector3,
		coin: BasePart?,
		touching: boolean,
		correction: number,
		active: boolean
	)
		if not active then
			previousPos, previousTravel = nil, false
			return
		end
		if previousPos and previousTravel then
			totals.distance += (pos - previousPos).Magnitude
		end
		previousPos, previousTravel = pos, coin ~= nil and not touching
		if not coin then
			totals.waiting += dt
		elseif touching then
			totals.collecting += dt
		else
			totals.travel += dt
		end
		maxStep = math.max(maxStep, dt)
		if correction >= 2 and stats.seconds - lastCorrection >= 0.3 then
			emit("position_gap", { coin = if coin then id(coin) else nil, studs = tenth(correction) })
			lastCorrection = stats.seconds
		end
		if stats.seconds - lastSample >= 2 then
			prune()
			local data = snapshot()
			data.maxFrameMs = ms(maxStep)
			data.x, data.y, data.z = tenth(pos.X), tenth(pos.Y), tenth(pos.Z)
			if coin then
				data.coin = id(coin)
				data.remaining = tenth((coin.Position - pos).Magnitude)
			end
			emit("sample", data)
			lastSample, maxStep = stats.seconds, 0
		end
	end
	local function skip(coin: BasePart, reason: string, distanceToCoin: number, rival: number?, score: number?)
		local key = id(coin)
		if skipped[key] == reason then
			return
		end
		skipped[key] = reason
		if rival then
			predictions[key] = os.clock() + rival
		end
		emit("skip", {
			coin = key,
			reason = reason,
			studs = tenth(distanceToCoin),
			myEtaMs = ms(distanceToCoin / speed),
			score = if score then math.round(score * 1000) / 1000 else nil,
			rivalEtaMs = if rival then ms(rival) else nil,
		})
	end
	local function gone(coin: BasePart)
		local key = ids[coin]
		if not key then
			return
		end
		local eta = predictions[key]
		if eta then
			emit("predicted_target_gone", { coin = id(coin), relativeToRivalEtaMs = ms(os.clock() - eta) })
			predictions[key] = nil
		end
	end
	local function decide(
		coin: BasePart?,
		old: BasePart?,
		why: string,
		origin: Vector3,
		elapsed: number,
		eligible: number,
		rivals: number,
		rivalEta: number?,
		score: number?
	)
		totals.plans += 1
		totals.planSeconds += elapsed
		if coin then
			skipped[id(coin)] = nil
		end
		if not coin and not old then
			return
		end
		local d = if coin then (coin.Position - origin).Magnitude else nil
		emit("plan", {
			coin = if coin then id(coin) else nil,
			from = if old then id(old) else nil,
			reason = why,
			eligible = eligible,
			rivals = rivals,
			studs = if d then tenth(d) else nil,
			myEtaMs = if d then ms(d / speed) else nil,
			rivalEtaMs = if rivalEta then ms(rivalEta) else nil,
			score = if score then math.round(score * 1000) / 1000 else nil,
			costUs = math.round(elapsed * 1000000),
		})
	end
	local routeAt = 0
	local function route(coin: BasePart?, old: BasePart?, cause: string, origin: Vector3)
		local now = os.clock()
		if old and coin then
			totals.switches += 1
		end
		if coin then
			skipped[id(coin)] = nil
		end
		local delta = if coin then coin.Position - origin else nil
		emit("target", {
			dx = if delta then tenth(delta.X) else nil,
			dy = if delta then tenth(delta.Y) else nil,
			dz = if delta then tenth(delta.Z) else nil,
			coin = if coin then id(coin) else nil,
			from = if old then id(old) else nil,
			cause = cause,
			previousMs = if old then ms(now - routeAt) else nil,
			studs = if delta then tenth(delta.Magnitude) else nil,
			previousRemaining = if old then tenth((old.Position - origin).Magnitude) else nil,
		})
		routeAt = now
	end
	local function targetEnd(coin: BasePart, reason: string, remaining: number, gap: number, loss: boolean)
		if reason == "stalled" or reason == "displaced" then
			totals.stalls += 1
		end
		emit("target_end", {
			coin = id(coin),
			reason = reason,
			remaining = tenth(remaining),
			gap = tenth(gap),
			durationMs = ms(os.clock() - routeAt),
			estimatedLoss = loss,
		})
	end
	local function attempt(coin: BasePart, again: boolean, early: number?)
		prune()
		if again then
			totals.retries += 1
		end
		local now = os.clock()
		table.insert(pending, { coin = id(coin), kind = tostring(coin:GetAttribute("CoinID") or ""), at = now })
		emit("attempt", {
			coin = id(coin),
			travelMs = ms(now - routeAt),
			retry = again,
			early = early ~= nil,
			studs = if early then tenth(early) else nil,
		})
	end
	local function bag(key: string, count: number, gain: number, credited: boolean)
		prune()
		local matches = 0
		local candidate: Attempt? = nil
		if gain > 0 then
			for i = #pending, 1, -1 do
				local item = pending[i]
				if item.kind == key or item.kind == "" then
					matches += 1
					candidate = item
					table.remove(pending, i)
				end
			end
		end
		-- A bag update contains no coin identifier. Do not assign ambiguous confirmations.
		local match = if matches == 1 and gain == 1 then candidate else nil
		emit("bag", {
			count = count,
			gain = gain,
			credited = credited,
			possibleAttempts = matches,
			possibleCoin = if match then match.coin else nil,
			estimatedDelayMs = if match then ms(os.clock() - match.at) else nil,
		})
	end
	-- Whether an early touch counted. Tells us if the game accepts them.
	local function early(coin: BasePart, worked: boolean, seconds: number)
		emit("early_result", { coin = id(coin), worked = worked, afterMs = ms(seconds) })
	end
	-- Overwrites one file after each round, so the newest log is always there without pressing save.
	local latest = `CoinPuller-latest-{player.UserId}.json`
	local function autosave()
		if diskEnabled then
			pcall(function()
				env.writefile(latest, export())
			end)
		end
	end
	emit("start", settings())
	return {
		early = early,
		autosave = autosave,
		emit = emit,
		save = save,
		export = export,
		changed = changed,
		start = start,
		snapshot = snapshot,
		state = state,
		motion = motion,
		skip = skip,
		gone = gone,
		decide = decide,
		route = route,
		targetEnd = targetEnd,
		attempt = attempt,
		bag = bag,
		count = function()
			return math.min(serial, capacity), math.max(0, serial - capacity)
		end,
	}
end
-- SESSION LOG END
local log = createLog()
shared_.CoinPullerLog = log.export

local function savePrefs()
	if not running then
		return
	end
	log.changed()
	shared_.CoinPullerPreferences = {
		user = player.UserId,
		version = 2,
		Speed = speed,
		AutoStart = enabled,
		LowPower = economy,
		AntiAfk = antiAfk,
		AvoidRivals = avoidRivals,
		EarlyGrab = earlyGrab,
		Under = under,
		MurdererDistance = radius,
		AutoPrestige = autoPrestige,
		AutoChristmas = autoChristmas,
		AutoBuyTiers = autoBuyTiers,
		AutoBuyFinal = autoBuyFinal,
		KeepTokens = keepTokens,
		FinalBought = finalBought,
		AutoClosePopups = autoClose,
		BarX = barX,
		BarY = barY,
	}
	if not pendingSave and diskEnabled then
		pendingSave = true
		task.delay(0.35, flushPrefs)
	end
end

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

-- The murderer moves too, so the far end of a route says little about when we get there.
-- For the current target only judge the next stretch. This is checked again every replan.
local LOOK_AHEAD = 25
local function safeAhead(start: Vector3, goal: Vector3, threat: Vector3): boolean
	local path = goal - start
	if path.Magnitude <= LOOK_AHEAD then
		return safeRoute(start, goal, threat)
	end
	return safeRoute(start, start + path.Unit * LOOK_AHEAD, threat)
end

local function bagsFull(): boolean
	for _, bag in bags do
		if not (bag.max > 0 and bag.count >= bag.max) then
			return false
		end
	end
	return next(bags) ~= nil
end

local function available(coin: BasePart): (boolean, string)
	if not coin:IsDescendantOf(workspace) then
		return false, "removed"
	end
	if coin:GetAttribute("Collected") == true then
		return false, "collected"
	end
	if os.clock() < (skipUntil[coin] or 0) then
		return false, if retry[coin] then "awaiting_update" else "cooldown"
	end
	local bag = bags[tostring(coin:GetAttribute("CoinID") or "")]
	if bag and bag.max > 0 and bag.count >= bag.max then
		return false, "full"
	end
	return true, "eligible"
end

-- Coins
local function addCoin(item: Instance)
	if item:IsA("BasePart") then
		coins[item] = true
		scanOrigin = nil
		freshCoin = true
		local container = item:FindFirstAncestor("CoinContainer")
		if container and container.Parent and container.Parent ~= workspace then
			mapName = container.Parent.Name
		end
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
		if coins[item] then
			log.gone(item)
		end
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

-- SERVER TROUBLE START
-- Only the managed launcher can request a server change. Count played rounds,
-- not character resets or repeated round-end events.
local trouble = {}
do
	local activeRound, playedAt, lastAlive = -1, 0, 0
	local earlyDeaths, counted, flung = 0, false, false
	local callback = config.OnServerTrouble
	-- Accumulate playable seconds across short rounds. The managed launcher
	-- reads this local table, so a confirmed pickup can also cancel a pending hop.
	local watch = config.CollectionWatch
	function trouble.activity(step: number, active: boolean)
		if type(watch) == "table" then
			watch.active = active
			if active then
				watch.seconds = (watch.seconds or 0) + math.clamp(step, 0, 0.5)
			end
		end
	end
	function trouble.pickup()
		if type(watch) == "table" then
			watch.seconds = 0
		end
	end

	local function signal(reason: string)
		log.emit("server_trouble", { reason = reason, earlyDeaths = earlyDeaths })
		if type(callback) == "function" then
			task.defer(callback, reason)
		end
	end

	function trouble.play(now: number, root: BasePart, expected: Vector3?)
		if activeRound ~= roundId then
			if not counted then
				earlyDeaths = 0
			end
			activeRound, playedAt, counted, flung = roundId, now, false, false
		end
		lastAlive = now
		if not expected or flung or now - playedAt < 2 then
			return
		end
		-- A correction can move the root without imparting velocity. Require
		-- momentum in the direction of the displacement, and exclude free fall.
		local velocity = root.AssemblyLinearVelocity
		local speedNow = velocity.Magnitude
		if speedNow < 150 or speedNow ~= speedNow or speedNow == math.huge or velocity.Y < -0.85 * speedNow then
			return
		end
		local jump = root.Position - expected
		if jump:Dot(velocity) < 4 * speedNow and root.AssemblyAngularVelocity.Magnitude < 40 then
			return
		end
		flung = true
		log.emit("fling", { speed = speedNow, displacement = jump.Magnitude })
		signal("fling")
	end

	function trouble.death(now: number)
		if activeRound ~= roundId or counted or now - lastAlive > 2 or now - playedAt > 30 then
			return
		end
		local current = roundId
		-- Round cleanup can also kill the character. Wait for the end events.
		task.delay(3, function()
			if not running or not enabled or not roundOn or roundId ~= current or counted then
				return
			end
			counted = true
			earlyDeaths += 1
			log.emit("early_death", { streak = earlyDeaths, seconds = now - playedAt })
			if earlyDeaths >= 3 then
				signal("early_deaths")
				earlyDeaths = 0
			end
		end)
	end

	-- Three poor rounds in a row: they end too fast, or there is nothing left to earn.
	local poor = 0
	function trouble.finished(collected: number, seconds: number)
		if not enabled or seconds < 5 then
			return
		end
		poor = if collected < 15 then poor + 1 else 0
		if poor >= 3 then
			poor = 0
			signal("few_coins")
		end
	end

	-- Too few players or a stuck server: no round to play for 5 minutes.
	local waitingSince: number? = nil
	function trouble.waiting(now: number, waiting: boolean)
		if not waiting then
			waitingSince = nil
		elseif not waitingSince then
			waitingSince = now
		elseif now - waitingSince >= 300 then
			waitingSince = now
			signal("no_rounds")
		end
	end
end
-- SERVER TROUBLE END

-- Round state
-- ROUND START BEGIN
-- Ignore empty or unrelated tables, so they can't erase the roles we already have.
local function setRoles(data: any): boolean
	if type(data) ~= "table" then
		return false
	end
	for _, entry in data do
		if type(entry) == "table" and entry.Role ~= nil then
			roles = data
			return true
		end
	end
	return false
end
local function clearRound()
	if roundOn then
		log.emit("round_end", log.snapshot())
	end
	if stats.seconds > 0 or stats.coins > 0 then
		previousRound = stats
		local totals = log.snapshot()
		local size = 0
		for _, bag in bags do
			size += bag.max
		end
		remember(stats, {
			bagMax = if size > 0 then size else nil,
			travel = (tonumber(totals.travelMs) or 0) / 1000,
			waiting = (tonumber(totals.waitingMs) or 0) / 1000,
		})
		task.delay(1, log.autosave)
		trouble.finished(stats.coins, stats.seconds)
	end
	stats = newStats()
	roundId += 1
	bagVersion += 1
	table.clear(skipUntil)
	table.clear(retry)
	table.clear(earlyTouch)
	-- Try again next round, unless it has mostly been refused so far.
	earlyStreak = 0
	earlyRefused = earlyFails > earlyWorks
	table.clear(bags)
end
local function newRound(source: string)
	clearRound()
	roundOn, died = true, false
	log.start(source)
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
			if running and roundOn and enabled and not died and character == player.Character then
				trouble.death(os.clock())
			end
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
-- Movement needs to know we're in the round. Ask right away and keep asking
-- instead of leaving it to the slow refresh below.
local function confirmRoles()
	local current, deadline = roundId, os.clock() + 8
	while running and roundOn and roundId == current and not inRound(player) and os.clock() < deadline do
		refreshRoles()
		if not inRound(player) then
			task.wait(0.2)
		end
	end
	if running and roundOn and roundId == current then
		log.emit("roles_ready", { playing = inRound(player) })
	end
end
local function beginRound(source: string, ...: any)
	if source == "RoundStart" or not roundOn then
		newRound(source)
	end
	for index = 1, select("#", ...) do
		if setRoles((select(index, ...))) then
			break
		end
	end
	task.spawn(confirmRoles)
end
-- ROUND START END
onRemote("PlayerDataChanged", setRoles)
onRemote("RoundStart", function(...)
	beginRound("RoundStart", ...)
end)
onRemote("CoinsStarted", function()
	beginRound("CoinsStarted")
end)
onRemote("CoinCollected", function(kind, count, max)
	if not roundOn then
		return
	end
	local key, amount = tostring(kind), tonumber(count)
	if not amount or amount < 0 or amount ~= amount or amount == math.huge then
		return
	end
	local previous = bags[key]
	-- Loading mid-round must not credit the entire pre-existing bag.
	local gain = if previous then amount - previous.count else math.min(1, amount)
	local credited = enabled and not died and inRound(player) and gain > 0
	log.bag(key, amount, gain, credited)
	if credited then
		trouble.pickup()
		stats.coins += gain
		for _ = 1, math.min(gain, 20) do
			table.insert(stats.pickups, math.round(stats.seconds * 10) / 10)
		end
	end
	bagVersion += 1
	bags[key] = { count = amount, max = tonumber(max) or 0 }
end)
for _, name in { "VictoryScreen", "GameOver", "RoundEndFade", "LoadingMap" } do
	onRemote(name, endRound)
end

task.spawn(function()
	-- Loaded in the middle of a round: coins on the map mean it is still going.
	refreshRoles()
	if running and roundId == 0 and next(coins) and inRound(player) then
		roundOn = true
		log.start("joined_mid_round")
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
		if d > PICKUP_RADIUS then
			continue
		end
		local ok, reason = available(coin)
		if not ok then
			log.skip(coin, reason, d, nil)
		elseif threat and not safeRoute(root.Position, coin.Position, threat) then
			log.skip(coin, "murderer", d, nil)
		elseif d <= best then
			if nearest then
				log.skip(nearest, "closer_pickup", best, nil)
			end
			best, nearest = d, coin
		else
			log.skip(coin, "closer_pickup", d, nil)
		end
	end
	return nearest
end

local function plan(root: BasePart, current: BasePart?): (BasePart?, string)
	local started = os.clock()
	local list: { Coin<BasePart> } = {}
	local threat = murdererPosition()
	local unsafe = false
	local origin = pickupOrigin(root)
	for coin in coins do
		local ok, reason = available(coin)
		local safe = true
		if ok and threat then
			safe = if coin == current
				then safeAhead(root.Position, coin.Position, threat)
				else safeRoute(root.Position, coin.Position, threat)
		end
		if not safe then
			ok, reason, unsafe = false, "murderer", true
		end
		if ok then
			table.insert(list, { key = coin, pos = point(coin.Position) })
		else
			if reason == "collected" or reason == "removed" then
				log.gone(coin)
			end
			local d = (origin - coin.Position).Magnitude
			if d <= CLOSE_RADIUS or coin == current then
				log.skip(coin, reason, d, nil)
			end
		end
	end
	if #list == 0 then
		log.decide(nil, current, if unsafe then "murderer" else "empty", origin, os.clock() - started, 0, 0, nil, nil)
		if unsafe then
			return nil, "Murderer nearby"
		end
		return nil, if bagsFull() then "Bag full" else "Waiting for coins"
	end
	local runners: { Runner } = { { id = player.UserId, pos = point(origin), speed = speed } }
	if avoidRivals then
		for other, track in tracks do
			local otherRoot = rootOf(other)
			if otherRoot and inRound(other) and track.dir and os.clock() - track.movedAt < 0.45 then
				table.insert(
					runners,
					{ id = other.UserId, pos = point(otherRoot.Position), speed = track.speed, dir = point(track.dir) }
				)
			end
		end
	end
	rivalCount = #runners - 1
	local evaluation: Evaluation<BasePart> = { rival = {}, scores = {} }
	local selected, why = choose(runners, list, current, evaluation)
	lastReason = why
	local elapsed = os.clock() - started
	log.decide(
		selected,
		current,
		why,
		origin,
		elapsed,
		#list,
		#runners - 1,
		if selected then evaluation.rival[selected] else nil,
		if selected then evaluation.scores[selected] else nil
	)
	for _, item in list do
		local coin = item.key
		if coin == selected then
			continue
		end
		local d = (origin - coin.Position).Magnitude
		local rival = evaluation.rival[coin]
		if d <= CLOSE_RADIUS or coin == current or (rival and d <= 18) or evaluation.scores[coin] then
			log.skip(
				coin,
				if rival then "rival" elseif evaluation.scores[coin] then "lower_score" else why,
				d,
				rival,
				evaluation.scores[coin]
			)
		end
	end
	return selected, "Collecting"
end

-- Prestige and Christmas rewards. Only server updates change balances and tiers.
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

-- CHRISTMAS BUYER START
type Purchase = {
	event: string,
	tier: number,
	balance: number,
	lowest: number,
	spent: number,
	tiers: number,
	sent: number,
}
local TIER_WAIT = 10 -- seconds to let the tier catch up after the tokens are gone
local REJECT_WAIT = 30 -- seconds without any change before a purchase counts as refused
local MAX_REFUSED = 3
local pendingPurchase: Purchase? = nil
local refused = 0
-- Tiers paid for that the game's local profile hasn't shown yet.
local boughtTier: { [string]: number } = {}

local function whole(value: unknown): number?
	local n = tonumber(value)
	return if n and n >= 0 and n < math.huge and n % 1 == 0 then n else nil
end

local function buyPass(
	title: string,
	actions: Instance,
	balance: number,
	tier: number,
	total: number,
	tierPrice: number?,
	finalPrice: number?
): string
	local now = os.clock()
	local prefix = `Tier {tier}/{total} · {balance} tokens`
	local pending = pendingPurchase
	if pending and pending.event == title then
		-- The pass and wallet can replicate separately, and the profile's tier may not
		-- update at all. Coins earned meanwhile can hide the drop, so remember the lowest balance.
		pending.lowest = math.min(pending.lowest, balance)
		local waited = now - pending.sent
		local paid = pending.balance - pending.lowest >= pending.spent / 2
		local tierShown = tier >= pending.tier + pending.tiers
		if paid and (tierShown or waited >= TIER_WAIT) then
			if not tierShown then
				boughtTier[title] = pending.tier + pending.tiers
			end
			log.emit("purchase_update", { tiers = pending.tiers, cost = pending.spent, tier = tier, balance = balance })
			pendingPurchase, refused = nil, 0
			if pending.tiers == 0 then
				finalBought = title
				savePrefs()
			end
			dashboard.event({
				kind = if pending.tiers == 0 then "final" else "tier",
				tier = pending.tier + pending.tiers,
				detail = `Spent {pending.spent}, {balance} left`,
			})
			return prefix .. (if pending.tiers > 0 then " · Tiers unlocked" else " · Tokens spent")
		end
		-- Only retry when neither side moved, so a slow update can't cause a second purchase.
		if waited >= REJECT_WAIT and not paid and tier == pending.tier then
			log.emit("purchase_refused", { tiers = pending.tiers, cost = pending.spent, tier = tier, balance = balance })
			pendingPurchase = nil
			refused += 1
			return prefix .. " · Purchase didn't go through"
		end
		return prefix .. (if waited < TIER_WAIT then " · Confirming" else " · Waiting for purchase update")
	end
	if refused >= MAX_REFUSED then
		return prefix .. " · Buying paused, switch it off and on to retry"
	end

	local final = tier == total
	-- Auto-buy saves up for the final reward once. Buying it again needs its own switch.
	local wanted = if final then autoBuyFinal or (autoBuyTiers and finalBought ~= title) else autoBuyTiers
	if not wanted then
		return prefix .. (if final then " · Pass complete" else " · Finish pass first")
	end
	local price = if final then finalPrice else tierPrice
	if not price or price <= 0 then
		return prefix .. " · Price unavailable"
	end
	if not final and price > 600 then
		return prefix .. " · Tier price above 600"
	end
	local affordable = math.floor((balance - keepTokens) / price)
	if affordable < 1 then
		return prefix .. ` · Need {price + keepTokens - balance} more{if final then " for the final reward" else ""}`
	end

	local name = if final then "BuyBattlePassFinalReward" else "BuyBattlePassTiers"
	local remote = actions:FindFirstChild(name)
	if not remote or not remote:IsA("RemoteEvent") then
		return prefix .. " · Purchase unavailable"
	end
	local tiers = if final then 0 else math.min(affordable, total - tier)
	local spent = price * math.max(1, tiers)
	pendingPurchase = {
		event = title,
		tier = tier,
		balance = balance,
		lowest = balance,
		spent = spent,
		tiers = tiers,
		sent = now,
	}
	log.emit(
		"purchase_request",
		{ item = if final then "final" else "tiers", tiers = tiers, cost = spent, balance = balance, tier = tier }
	)
	if final then
		remote:FireServer()
	else
		remote:FireServer(tiers)
	end
	return prefix .. ` · Spending {spent}`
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
	local profiles = require(data)
	local profile = profiles[title]
	local rules = event.EventStartInfo
	local events = remotes and remotes:FindFirstChild("Events")
	local actions = events and events:FindFirstChild(title .. "Remotes")
	if not actions or not rules or type(profile) ~= "table" then
		return "Waiting for event data"
	end
	local pass = rules.BattlePass
	if dashboard.on and pass then
		local owned = profiles.Materials and profiles.Materials.Owned
		dashboard.pass = {
			event = title,
			tier = math.max(tonumber(profile.CurrentTier) or 0, boughtTier[title] or 0),
			tiers = tonumber(pass.TotalTiers),
			tokens = if type(owned) == "table" then tonumber(owned[rules.CurrencyName]) else nil,
		}
	end
	if not running or not (autoChristmas or autoBuyTiers or autoBuyFinal) then
		return "Off"
	end
	local tier = math.max(tonumber(profile.CurrentTier) or 0, boughtTier[title] or 0)
	local purchaseStatus: string? = nil
	if autoBuyTiers or autoBuyFinal then
		local currency = rules.CurrencyName
		local owned = profiles.Materials and profiles.Materials.Owned
		local balance = if type(owned) == "table" then whole(owned[currency]) else nil
		local total = pass and whole(pass.TotalTiers)
		local token = if type(currency) == "string" then currency:lower() else ""
		if not (token:find("snowflake", 1, true) or token:find("token", 1, true)) then
			purchaseStatus = "Unknown event currency · Buying paused"
		elseif not balance or not total or total < 1 or not whole(profile.CurrentTier) or tier > total then
			purchaseStatus = "Waiting for token balance and tier data"
		else
			purchaseStatus =
				buyPass(title, actions, balance, tier, total, whole(pass.TierCost), whole(pass.FinalRewardCost))
		end
	end
	local claimed = profile.ClaimedRewards
	local claim = actions:FindFirstChild("ClaimBattlePassReward")
	local nextTier: number? = nil
	local rewardKey: (number | string)? = nil
	local now = os.clock()
	if
		(autoChristmas or autoBuyTiers)
		and pass
		and type(pass.Rewards) == "table"
		and claim
		and claim:IsA("RemoteEvent")
	then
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
			return purchaseStatus or `Claim requested for tier {nextTier}`
		end
	end
	local required = rules.Gifting and tonumber(rules.Gifting.RewardRequiredAmount)
	local given = tonumber(profile.GiftsGiven) or 0
	local redeemed = tonumber(profile.GiftRewardClaimedAmount) or 0
	local gift = actions:FindFirstChild("ClaimGiftReward")
	local giftKey = title .. "/gift/" .. redeemed
	if
		autoChristmas
		and required
		and required > 0
		and given >= (redeemed + 1) * required
		and player:GetAttribute("Authenticated") == true
		and gift
		and gift:IsA("RemoteEvent")
		and now >= (claimAfter[giftKey] or 0)
	then
		claimAfter[giftKey] = now + 60
		gift:FireServer()
		return purchaseStatus or "Gift reward requested"
	end
	return purchaseStatus or `Checking earned rewards  ·  Tier {tier}`
end

-- CHRISTMAS BUYER END

-- Only change collisions during an active glide. Remember each part's own flag.
local movingRoot: BasePart? = nil
local original: { [BasePart]: boolean } = {}
local travelRotation = CFrame.identity
local below = false
-- Keep one known clear stop for the current character. Never move a new
-- character, or return to an old position after a server teleport.
local lastClear: Vector3? = nil
local lastStep: Vector3? = nil
local nextClearCheck = 0
local bounds = OverlapParams.new()
bounds.MaxParts = 1
bounds.RespectCanCollide = true
local bodySize = Vector3.new(2.4, 5, 2.4)
local bodyOffset = Vector3.zero
local function clearAt(position: Vector3): boolean
	local box = travelRotation + position + bodyOffset
	return #workspace:GetPartBoundsInBox(box, bodySize, bounds) == 0
end

local function exitPosition(position: Vector3): Vector3?
	if clearAt(position) then
		return position
	end
	-- A coin often sits near the floor, below standing root height.
	for _, lift in { 1, 2, 3 } do
		local candidate = position + Vector3.new(0, lift, 0)
		if clearAt(candidate) then
			return candidate
		end
	end
	if lastClear and clearAt(lastClear) then
		return lastClear
	end
	for _, distance in { 3, 6, 9 } do
		for _, direction in { Vector3.xAxis, -Vector3.xAxis, Vector3.zAxis, -Vector3.zAxis, Vector3.yAxis } do
			local candidate = position + direction * distance
			if clearAt(candidate) then
				return candidate
			end
		end
	end
	return nil
end

local function release()
	local root = movingRoot
	if
		root
		and root.Parent
		and root.Parent == player.Character
		and lastStep
		and (root.Position - lastStep).Magnitude <= 8
	then
		local position = if below then root.Position + Vector3.new(0, 2.5, 0) else root.Position
		local exit = exitPosition(position)
		if exit then
			local shift = (exit - position).Magnitude
			if shift > 0.1 then
				log.emit("clearance_recovery", { studs = math.round(shift * 10) / 10 })
			end
			root.CFrame = travelRotation + exit
		else
			log.emit("no_clear_space", {})
			warn("Coin puller could not find clear space nearby")
		end
	end
	for part, flag in original do
		if part.Parent then
			part.CanCollide = flag
		end
	end
	table.clear(original)
	bounds.ExcludeInstances = {}
	movingRoot, below, lastClear, lastStep = nil, false, nil, nil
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
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		local feet = root.Size.Y / 2 + (if humanoid and humanoid.HipHeight > 0 then humanoid.HipHeight else 2)
		local head = root.Size.Y / 2 + 1.5
		local width = math.max(2.4, root.Size.X + 0.4)
		bodySize = Vector3.new(width, feet + head - 0.15, width)
		bodyOffset = Vector3.new(0, (head - feet + 0.15) / 2, 0)
		bounds.ExcludeInstances = { character }
		bounds.CollisionGroup = root.CollisionGroup
		if clearAt(root.Position) then
			lastClear = root.Position
		end
		nextClearCheck = os.clock() + 0.15
		for _, part in character:GetChildren() do
			if part:IsA("BasePart") then
				original[part] = part.CanCollide
			end
		end
	end
	below = under
	lastStep = position
	if os.clock() >= nextClearCheck then
		nextClearCheck = os.clock() + 0.15
		local upright = if below then position + Vector3.new(0, 2.5, 0) else position
		if clearAt(upright) then
			lastClear = upright
		end
	end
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

-- The compact bar works without any menu download.
local input = game:GetService("UserInputService")
local gui = Instance.new("ScreenGui")
gui.Name = "CoinPuller"
gui.DisplayOrder = 20
gui.ResetOnSpawn = false
local ink = Color3.fromHex("#141820")
local white = Color3.fromHex("#F7F9FC")
local muted = Color3.fromHex("#BFC8D6")
local accent = Color3.fromHex("#FFCB70")
local green = Color3.fromHex("#58DCAD")
local track = Color3.fromHex("#323A47")

local function rounded(object: GuiObject, radius: number)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, radius)
	corner.Parent = object
end
local function rect(parent: Instance, name: string, x: number, y: number, w: number, h: number, color: Color3)
	local item = Instance.new("Frame")
	item.Name = name
	item.BorderSizePixel = 0
	item.BackgroundColor3 = color
	item.Position = UDim2.fromOffset(x, y)
	item.Size = UDim2.fromOffset(w, h)
	item.Parent = parent
	return item
end

local width, height = 382, 64
local bar = rect(gui, "Bar", 0, 0, width, height, ink)
bar.Active = true
rounded(bar, 15)
local scale = Instance.new("UIScale")
scale.Parent = bar
local function label(name: string, x: number, y: number, w: number, size: number, center: boolean)
	local item = Instance.new("TextLabel")
	item.Name = name
	item.BackgroundTransparency = 1
	item.Position = UDim2.fromOffset(x, y)
	item.Size = UDim2.fromOffset(w, 20)
	item.Font = if size >= 14 then Enum.Font.GothamBold else Enum.Font.GothamMedium
	item.TextSize = size
	item.TextColor3 = if size >= 14 then white else muted
	item.TextXAlignment = if center then Enum.TextXAlignment.Center else Enum.TextXAlignment.Left
	item.Text = ""
	item.TextTruncate = Enum.TextTruncate.AtEnd
	item.Parent = bar
	return item
end
local function button(name: string, x: number, w: number)
	local item = Instance.new("TextButton")
	item.Name = name
	item.Position = UDim2.fromOffset(x, 11)
	item.Size = UDim2.fromOffset(w, 42)
	item.BackgroundColor3 = track
	item.TextColor3 = white
	item.Text = name
	item.Font = Enum.Font.GothamBold
	item.TextSize = 14
	rounded(item, 10)
	item.Parent = bar
	return item
end

local dot = rect(bar, "Indicator", 15, 17, 8, 8, green)
rounded(dot, 4)
local stateText = label("Status", 29, 11, 134, 14, false)
local progress = rect(bar, "Bag", 15, 39, 82, 6, track)
rounded(progress, 3)
local fill = rect(progress, "Fill", 0, 0, 0, 6, accent)
rounded(fill, 3)
local bagText = label("Count", 104, 32, 60, 12, false)
local cpmText = label("Rate", 159, 11, 70, 18, true)
label("Unit", 159, 32, 70, 12, true).Text = "avg/min"
local pause = button("Pause", 236, 68)
pause.TextColor3, pause.BackgroundColor3 = ink, accent
local open = button("Menu", 311, 60)
gui.Parent = if env.gethui then env.gethui() else player:WaitForChild("PlayerGui")

-- Store the fraction of the available space so rotation and resizing keep it on screen.
local room = Vector2.zero
local function layout()
	local size = gui.AbsoluteSize
	scale.Scale = math.clamp((size.X - 12) / width, 0.1, 1)
	room = Vector2.new(math.max(0, size.X - width * scale.Scale - 12), math.max(0, size.Y - height * scale.Scale - 16))
	bar.Position = UDim2.fromOffset(6 + barX * room.X, 8 + barY * room.Y)
end
layout()
connect(gui:GetPropertyChangedSignal("AbsoluteSize"), layout)
local drag: InputObject? = nil
local startPointer, startFraction = Vector2.zero, Vector2.zero
connect(bar.InputBegan, function(event: InputObject)
	if
		drag
		or (event.UserInputType ~= Enum.UserInputType.MouseButton1 and event.UserInputType ~= Enum.UserInputType.Touch)
	then
		return
	end
	local pointer = Vector2.new(event.Position.X, event.Position.Y)
	for _, control in { pause, open } do
		local delta = pointer - control.AbsolutePosition
		if
			delta.X >= 0
			and delta.Y >= 0
			and delta.X <= control.AbsoluteSize.X
			and delta.Y <= control.AbsoluteSize.Y
		then
			return
		end
	end
	drag, startPointer, startFraction = event, pointer, Vector2.new(barX, barY)
end)
connect(input.InputChanged, function(event: InputObject)
	if
		not drag
		or (
			event ~= drag
			and not (
				drag.UserInputType == Enum.UserInputType.MouseButton1
				and event.UserInputType == Enum.UserInputType.MouseMovement
			)
		)
	then
		return
	end
	local delta = Vector2.new(event.Position.X, event.Position.Y) - startPointer
	if room.X > 0 then
		barX = math.clamp(startFraction.X + delta.X / room.X, 0, 1)
	end
	if room.Y > 0 then
		barY = math.clamp(startFraction.Y + delta.Y / room.Y, 0, 1)
	end
	layout()
end)
connect(input.InputEnded, function(event: InputObject)
	if
		event == drag
		or (
			drag
			and drag.UserInputType == Enum.UserInputType.MouseButton1
			and event.UserInputType == Enum.UserInputType.MouseButton1
		)
	then
		drag = nil
		if barX ~= startFraction.X or barY ~= startFraction.Y then
			savePrefs()
		end
	end
end)

type Menu = { Destroy: (Menu) -> (), Toggle: (Menu) -> () }
local window: Menu? = nil
type Paragraph = { SetDesc: (Paragraph, string) -> (), SetTitle: (Paragraph, string) -> () }
type Switch = { Set: (Switch, boolean, boolean) -> () }
local status: Paragraph? = nil
local rewardStatus: Paragraph? = nil
local totalStatus: Paragraph? = nil
local logStatus: Paragraph? = nil
local dashboardStatus: Paragraph? = nil
local farmToggle: Switch? = nil
local rewardSummary = ""
local lastState, lastBag, lastSecond = "", -1, -1
local shownRounds = -1
local function show(state: string)
	log.state(state)
	local second = math.floor(stats.seconds)
	if lastState == state and lastBag == bagVersion and lastSecond == second then
		return
	end
	lastState, lastBag, lastSecond = state, bagVersion, second
	if dashboardStatus then
		dashboardStatus:SetDesc(dashboard.status)
	end
	if logStatus then
		local kept, dropped = log.count()
		logStatus:SetTitle(
			if dropped > 0 then `{kept} events · {dropped} older events dropped` else `Recording · {kept} events`
		)
	end
	stateText.Text = if state == "Waiting for round" then "Between rounds" else state
	dot.BackgroundColor3 = if state == "Collecting" then green elseif enabled then accent else muted
	local count, capacity = 0, 0
	for _, bag in bags do
		count += bag.count
		capacity += bag.max
	end
	local fraction = if capacity > 0 then math.clamp(count / capacity, 0, 1) else 0
	fill.Visible = fraction > 0
	fill.Size = UDim2.fromScale(fraction, 1)
	bagText.Text = if capacity > 0 then `{count}/{capacity}` elseif count > 0 then tostring(count) else "Bag"
	local result = if roundOn then stats else previousRound
	cpmText.Text = longTerm()
	if status then
		status:SetTitle(if roundOn then "This round" elseif result then "Last round" else "Round stats")
		status:SetDesc(if result then summary(result) else "Stats appear when the round starts.")
	end
	if totalStatus and shownRounds ~= #history then
		shownRounds = #history
		totalStatus:SetDesc(overview())
	end
end

-- POWER BEGIN
local function powerControl()
	local hidden = false
	local previous: number? = nil
	return function(active: boolean)
		if active ~= hidden then
			if pcall(function()
				RunService:Set3dRenderingEnabled(not active)
			end) then
				hidden = active
			else
				warn("Coin puller could not change 3D rendering")
			end
		end
		-- Never change a cap we cannot read back and restore.
		if active and previous == nil and type(env.getfpscap) == "function" and type(env.setfpscap) == "function" then
			local ok, cap = pcall(env.getfpscap)
			if ok and type(cap) == "number" and cap < math.huge and (cap == 0 or cap > 30) then
				if pcall(env.setfpscap, 30) then
					previous = cap
				else
					warn("Coin puller could not lower the frame cap")
				end
			end
		elseif not active and previous ~= nil then
			if pcall(env.setfpscap, previous) then
				previous = nil
			else
				warn("Coin puller could not restore the frame cap")
			end
		end
	end
end
-- POWER END
local applyPower = powerControl()

local function setEnabled(value: boolean)
	if not running or enabled == value then
		return
	end
	enabled = value
	applyPower(enabled and economy)
	if not enabled then
		release()
	end
	pause.Text = if enabled then "Pause" else "Start"
	savePrefs()
end
pause.Text = if enabled then "Pause" else "Start"
connect(pause.Activated, function()
	setEnabled(not enabled)
	if farmToggle then
		farmToggle:Set(enabled, false)
	end
end)

local function stop()
	if not running then
		return
	end
	running = false
	applyPower(false)
	log.emit("stop", log.snapshot())
	if dashboard.on and not dashboard.closed then
		task.spawn(dashboard.post, { live = { state = "Stopped", stopped = true } })
	end
	flushPrefs()
	release()
	clearCharacter()
	for _, connection in connections do
		connection:Disconnect()
	end
	gui:Destroy()
	if shared_.CoinPullerStop == stop then
		shared_.CoinPullerStop = nil
	end
	if window then
		window:Destroy()
	end
end
shared_.CoinPullerStop = stop
connect(gui.Destroying, stop)

-- ANTI AFK START
-- Roblox disconnects after 20 minutes without input. Moving the character doesn't count.
do
	connect(player.Idled, function(seconds: number)
		log.emit("idle", { seconds = math.round(seconds), handled = antiAfk })
		if not antiAfk then
			return
		end
		local ok, reason = pcall(function()
			local user = game:GetService("VirtualUser")
			user:CaptureController()
			user:ClickButton2(Vector2.zero)
		end)
		if not ok then
			warn("Coin puller anti AFK", reason)
		end
	end)
	task.spawn(function()
		while running do
			task.wait(45)
			if running and antiAfk then
				pcall(function()
					local manager = game:GetService("VirtualInputManager") :: any
					local at = input:GetMouseLocation()
					manager:SendMouseMoveEvent(at.X + 1, at.Y, game)
					task.wait(0.1)
					manager:SendMouseMoveEvent(at.X, at.Y, game)
				end)
			end
		end
	end)
end
-- ANTI AFK END

-- SETTINGS SYNC START
-- Optional. The dashboard's launcher writes the settings chosen there to this file,
-- so accounts can share them. Changes made in the menu are reported back.
type Values = { [string]: any }
local synced = { rev = 0, sent = nil :: Values?, fresh = false, controls = {} :: Values }
do
	local file = "CoinPuller-settings.json"
	local set: { [string]: (any) -> () } = {
		Speed = function(value)
			speed = clampSpeed(value)
		end,
		LowPower = function(value)
			economy = value
			applyPower(enabled and economy)
		end,
		AntiAfk = function(value)
			antiAfk = value
		end,
		AvoidRivals = function(value)
			avoidRivals = value
		end,
		EarlyGrab = function(value)
			earlyGrab = value
			earlyRefused, earlyWorks, earlyFails, earlyStreak = false, 0, 0, 0
		end,
		Under = function(value)
			release()
			under = value
		end,
		MurdererDistance = function(value)
			radius = if value == 0 then 0 else math.clamp(math.round(value), 5, 10)
		end,
		AutoBuyTiers = function(value)
			autoBuyTiers, refused = value, 0
		end,
		AutoBuyFinal = function(value)
			autoBuyFinal, refused = value, 0
		end,
		KeepTokens = function(value)
			keepTokens = math.clamp(math.floor(value), 0, 10000)
		end,
		AutoChristmas = function(value)
			autoChristmas = value
		end,
		AutoClosePopups = function(value)
			autoClose = value
		end,
		AutoPrestige = function(value)
			autoPrestige = value
		end,
	}
	function synced.values(): Values
		return {
			Speed = speed,
			LowPower = economy,
			AntiAfk = antiAfk,
			AvoidRivals = avoidRivals,
			EarlyGrab = earlyGrab,
			Under = under,
			MurdererDistance = radius,
			AutoBuyTiers = autoBuyTiers,
			AutoBuyFinal = autoBuyFinal,
			KeepTokens = keepTokens,
			AutoChristmas = autoChristmas,
			AutoClosePopups = autoClose,
			AutoPrestige = autoPrestige,
		}
	end
	-- Whether the menu changed something, or a file arrived, that the dashboard hasn't heard about.
	function synced.changed(): boolean
		if synced.fresh then
			return true
		end
		for key, value in synced.values() do
			if synced.sent and synced.sent[key] ~= value then
				return true
			end
		end
		return false
	end
	function synced.read()
		if not diskEnabled or type(env.isfile) ~= "function" then
			return
		end
		local ok, data = pcall(function(): any
			return if env.isfile(file) then http:JSONDecode(env.readfile(file)) else nil
		end)
		if not ok or type(data) ~= "table" or type(data.values) ~= "table" or type(data.rev) ~= "number" then
			return
		end
		if data.rev == synced.rev then
			return
		end
		synced.rev, synced.fresh = data.rev, true
		local before, sent = synced.values(), synced.sent
		local touched = false
		for key, value in data.values do
			local current = before[key]
			-- A menu change that wasn't reported yet is newer than this file.
			if current ~= value and type(current) == type(value) and value == value and (not sent or sent[key] == current) then
				set[key](value)
				touched = true
				local control = synced.controls[key]
				if control then
					pcall(function()
						if key == "MurdererDistance" then
							control:Select(if radius == 0 then "Off" else `{radius} studs`)
						elseif type(value) == "boolean" then
							control:Set(value, false)
						else
							control:Set(value)
						end
					end)
				end
				if sent then
					sent[key] = synced.values()[key]
				end
			end
		end
		if touched then
			savePrefs()
		end
	end
end
-- SETTINGS SYNC END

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
		Size = UDim2.fromOffset(538, 366),
		MinSize = Vector2.new(506, 334),
		SideBarWidth = 136,
		ElementsRadius = 11,
		HideSearchBar = true,
		ScrollBarEnabled = true,
		OpenButton = { Enabled = false },
	})
	if not running then
		menu:Destroy()
		return
	end
	window = menu
	local farm = menu:Tab({ Title = "Farm", Icon = "coins" })
	local settings = menu:Tab({ Title = "Settings", Icon = "sliders-horizontal" })
	local rewards = menu:Tab({ Title = "Rewards", Icon = "gift" })
	local logs = menu:Tab({ Title = "Logs", Icon = "file-text" })
	if dashboard.on then
		dashboardStatus = logs:Paragraph({ Title = "Dashboard", Desc = dashboard.status })
	end
	logStatus = logs:Paragraph({
		Title = "Session log",
		Desc = "Records decisions, movement and pickups across rounds. Nothing is uploaded.",
	})
	if type(env.writefile) == "function" then
		logs:Button({
			Title = "Save full log to a file",
			Icon = "download",
			Callback = function()
				log.save(true)
			end,
		})
	end
	if type(env.setclipboard) == "function" then
		logs:Button({
			Title = "Copy log",
			Desc = "Short version that fits in one message.",
			Icon = "copy",
			Callback = function()
				log.save(false)
			end,
		})
	end
	if type(env.writefile) ~= "function" and type(env.setclipboard) ~= "function" then
		logs:Paragraph({ Title = "Manual export", Desc = "Get the JSON with getgenv().CoinPullerLog()" })
	end
	farmToggle = farm:Toggle({ Title = "Collect coins", Value = enabled, Callback = setEnabled })
	synced.controls.Speed = farm:Slider({
		Title = "Speed",
		Desc = "Studs per second",
		Step = 1,
		Width = 132,
		Value = { Min = 10, Max = 40, Default = speed },
		Callback = function(value: number)
			speed = clampSpeed(value)
			savePrefs()
		end,
	})
	status = farm:Paragraph({ Title = "Round stats", Desc = "Waiting for a round" })
	totalStatus = farm:Paragraph({ Title = "All time", Desc = overview() })
	if type(env.setclipboard) == "function" then
		farm:Button({
			Title = "Copy round stats",
			Icon = "copy",
			Callback = function()
				local result = if roundOn then stats else previousRound
				if not result then
					notify("No round recorded yet.")
					return
				end
				local report = overall()
					.. "\n\n"
					.. summary(result)
					.. `\nSpeed {speed} | Avoid rivals {avoidRivals} | Under {under} | Murderer distance {radius}`
				local ok = pcall(env.setclipboard, report)
				notify(if ok then "Round stats copied." else "Couldn't copy round stats.")
			end,
		})
	end
	synced.controls.LowPower = settings:Toggle({
		Title = "Low power",
		Desc = "Hide the 3D world and limit FPS to 30 where supported. Pause to see the world again.",
		Value = economy,
		Callback = function(value: boolean)
			if running and value ~= economy then
				economy = value
				applyPower(enabled and economy)
				savePrefs()
			end
		end,
	})
	synced.controls.AntiAfk = settings:Toggle({
		Title = "Anti AFK",
		Desc = "Stops Roblox from kicking you for being idle.",
		Value = antiAfk,
		Callback = function(value: boolean)
			antiAfk = value
			savePrefs()
		end,
	})
	synced.controls.AvoidRivals = settings:Toggle({
		Title = "Avoid rivals",
		Desc = "Skip races another player is likely to win.",
		Value = avoidRivals,
		Callback = function(value: boolean)
			avoidRivals = value
			savePrefs()
		end,
	})
	synced.controls.EarlyGrab = settings:Toggle({
		Title = "Early grab",
		Desc = "Touch coins just before reaching them and keep moving.",
		Value = earlyGrab,
		Callback = function(value: boolean)
			earlyGrab = value
			earlyRefused, earlyWorks, earlyFails, earlyStreak = false, 0, 0, 0
			savePrefs()
		end,
	})
	synced.controls.Under = settings:Toggle({
		Title = "Under the floor",
		Desc = "Travel 2.5 studs below the coins.",
		Value = under,
		Callback = function(value: boolean)
			if value ~= under then
				release()
			end
			under = value
			savePrefs()
		end,
	})
	synced.controls.MurdererDistance = settings:Dropdown({
		Title = "Avoid murderer",
		Desc = "Minimum distance",
		MenuWidth = 128,
		Values = { "Off", "5 studs", "6 studs", "7 studs", "8 studs", "9 studs", "10 studs" },
		Value = if radius == 0 then "Off" else `{radius} studs`,
		AllowNone = false,
		Callback = function(value: string)
			radius = tonumber(string.match(value, "^%d+") or "0") or 0
			savePrefs()
		end,
	})
	rewardStatus = rewards:Paragraph({ Title = "Rewards", Desc = rewardSummary })
	synced.controls.KeepTokens = rewards:Slider({
		Title = "Keep tokens",
		Desc = "Minimum balance",
		Step = 100,
		Width = 110,
		Value = { Min = 0, Max = 10000, Default = keepTokens },
		Callback = function(value: number)
			keepTokens = math.clamp(math.floor(value), 0, 10000)
			savePrefs()
		end,
	})
	synced.controls.AutoBuyTiers = rewards:Toggle({
		Title = "Auto-buy tiers",
		Value = autoBuyTiers,
		Desc = "Buys and claims every tier, then the final reward once.",
		Callback = function(value: boolean)
			autoBuyTiers = value
			refused = 0
			savePrefs()
		end,
	})
	synced.controls.AutoBuyFinal = rewards:Toggle({
		Title = "Repeat final reward",
		Value = autoBuyFinal,
		Desc = "Keeps buying it again. This keeps spending tokens.",
		Callback = function(value: boolean)
			autoBuyFinal = value
			refused = 0
			savePrefs()
		end,
	})
	synced.controls.AutoChristmas = rewards:Toggle({
		Title = "Claim Christmas rewards",
		Value = autoChristmas,
		Desc = "Collect unlocked tiers and gifts.",
		Callback = function(value: boolean)
			autoChristmas = value
			savePrefs()
		end,
	})
	synced.controls.AutoClosePopups = rewards:Toggle({
		Title = "Close reward popups",
		Value = autoClose,
		Desc = "Presses Claim on item popups for you.",
		Callback = function(value: boolean)
			autoClose = value
			savePrefs()
		end,
	})
	synced.controls.AutoPrestige = rewards:Toggle({
		Title = "Auto prestige",
		Value = autoPrestige,
		Desc = "Prestige when eligible. This resets your level.",
		Callback = function(value: boolean)
			autoPrestige = value
			savePrefs()
		end,
	})
	menu:SelectTab(1)
	lastSecond = -1
	menu:OnOpen(function()
		bar.Visible = false
	end)
	menu:OnClose(function()
		if running then
			bar.Visible = true
		end
	end)
	menu:OnDestroy(function()
		if window == menu then
			window = nil
			synced.controls = {}
			stop()
		end
	end)
	bar.Visible = false
end

local loading = false
local function toggleMenu()
	if loading or not running then
		return
	end
	if window then
		window:Toggle()
		return
	end
	loading = true
	open.Text = "…"
	local ok, reason = pcall(function()
		buildMenu()
		return true
	end)
	loading = false
	if not running then
		return
	end
	open.Text = if ok then "Menu" else "Retry"
	if not ok then
		log.emit("menu_error", {})
		local partial = window
		window, status, rewardStatus, farmToggle, logStatus = nil, nil, nil, nil, nil
		totalStatus, dashboardStatus = nil, nil
		bar.Visible = true
		if partial then
			partial:Destroy()
		end
		warn("Coin puller menu", reason)
		notify("Menu unavailable. The bar still works. Tap Retry to try again.")
	end
end
connect(open.Activated, toggleMenu)
connect(input.InputBegan, function(event: InputObject, processed: boolean)
	if not processed and event.KeyCode == Enum.KeyCode.RightShift then
		toggleMenu()
	end
end)

task.spawn(function()
	while running do
		local prestige = if autoPrestige then checkPrestige() else "Prestige off"
		local christmas = "Christmas off"
		if autoChristmas or autoBuyTiers or autoBuyFinal then
			local ok, result = pcall(checkChristmas)
			christmas = if ok then result else "Event data unavailable"
			if not ok and not string.find(rewardSummary, christmas, 1, true) then
				warn("Coin puller event", result)
			end
		elseif dashboard.on then
			-- Only reads the tier and tokens. Nothing is claimed or bought with the switches off.
			pcall(checkChristmas)
		end
		local summary = prestige .. "   ·   " .. christmas
		if running and summary ~= rewardSummary then
			if rewardStatus then
				rewardStatus:SetDesc(summary)
			end
			rewardSummary = summary
		end
		task.wait(2)
	end
end)

-- Status for the dashboard: every 5 seconds in a round, every 20 between rounds.
if dashboard.on then
	synced.read()
	local function report(): Report
		local count, size = 0, 0
		for _, bag in bags do
			count += bag.count
			size += bag.max
		end
		local live: Report = {
			state = if lastState ~= "" then lastState else "Starting",
			map = mapName,
			inRound = roundOn and not died,
			bag = count,
			bagMax = size,
			coins = stats.coins,
			seconds = math.round(stats.seconds),
			rivals = rivalCount,
			players = #Players:GetPlayers(),
			speed = speed,
			version = VERSION,
			settings = { rev = synced.rev, values = synced.values() },
		}
		local pass = dashboard.pass
		if pass then
			for name, value in pass do
				live[name] = value
			end
		end
		return live
	end
	-- Not part of the public API, so some executors may not allow it. The dashboard
	-- still notices when updates stop.
	pcall(function()
		local errors = game:GetService("GuiService") :: any
		connect(errors.ErrorMessageChanged, function()
			local message = tostring(errors:GetErrorMessage())
			if message ~= "" and not dashboard.closed then
				dashboard.closed = true
				dashboard.event({ kind = "kicked", detail = message:sub(1, 180) })
			end
		end)
	end)
	task.spawn(function()
		-- Rounds played while the dashboard was away. It ignores the ones it already has.
		if #history > 0 then
			dashboard.post({ rounds = history })
		end
		local sent, state, looked = 0, "", 0
		while running and dashboard.on and not dashboard.closed do
			local now = os.clock()
			if now - looked >= 1 then
				looked = now
				synced.read()
			end
			local wait = if roundOn and not died then 5 else 20
			if now - sent >= wait or ((lastState ~= state or synced.changed()) and now - sent >= 2) then
				sent, state = now, lastState
				local live = report()
				if dashboard.post({ live = live }) then
					synced.sent, synced.fresh = live.settings.values, synced.rev ~= live.settings.rev
					dashboard.flush()
				elseif dashboard.on then
					task.wait(20)
				end
			end
			task.wait(0.5)
		end
	end)
end

-- Item popups cover the screen until Claim is pressed.
local function press(target: GuiButton)
	if type(env.firesignal) == "function" then
		pcall(env.firesignal, target.Activated)
		pcall(env.firesignal, target.MouseButton1Click)
	elseif type(env.getconnections) == "function" then
		for _, signal in { target.Activated, target.MouseButton1Click } :: { any } do
			for _, connection in env.getconnections(signal) do
				pcall(connection.Fire, connection)
			end
		end
	end
end
task.spawn(function()
	while running do
		if autoClose then
			local node: Instance? = player:FindFirstChildOfClass("PlayerGui")
			for _, name in { "CrossPlatform", "NewItem", "Medium" } do
				node = node and node:FindFirstChild(name)
			end
			if node and node:IsA("GuiObject") and node.Visible then
				local container = node:FindFirstChild("Container")
				local claim = container and container:FindFirstChild("Claim")
				if claim and claim:IsA("GuiButton") then
					press(claim)
				end
			end
		end
		task.wait(0.4)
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
local movedRound = -1
local function resetRoute()
	if movingRoot then
		release()
	end
	scanOrigin = nil
	target, touchingSince = nil, nil
	nextPlan = 0
end

-- MM2 does not tell us who got a disappearing coin. Only estimate a loss
-- when a live rival is at an untouched target and closer than we are.
local function rivalAtCoin(coin: BasePart, origin: Vector3): boolean
	if coin:IsDescendantOf(workspace) and coin:GetAttribute("Collected") ~= true then
		return false
	end
	local limit = math.min(5, (origin - coin.Position).Magnitude)
	for _, other in Players:GetPlayers() do
		if other ~= player and inRound(other) then
			local root = rootOf(other)
			if root and (root.Position - coin.Position).Magnitude < limit then
				return true
			end
		end
	end
	return false
end

-- Stay below the floor between coins, so the next one is reached without surfacing first.
local holdGoal: Vector3? = nil
local function hold(root: BasePart, step: number)
	if movingRoot ~= root then
		local character = root.Parent
		if not character then
			return
		end
		local params = RaycastParams.new()
		params.FilterDescendantsInstances = { character }
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.RespectCanCollide = true
		local floor = workspace:Raycast(root.Position, Vector3.new(0, -12, 0), params)
		if not floor then
			return
		end
		intended = root.Position
		holdGoal = Vector3.new(intended.X, floor.Position.Y - 1, intended.Z)
	elseif (root.Position - intended).Magnitude > 8 then
		-- The server moved us. Let go and start again from there.
		holdGoal = nil
		release()
		return
	end
	if holdGoal then
		local offset = holdGoal - intended
		local reach = speed * math.min(step, 0.1)
		intended = if offset.Magnitude > reach then intended + offset.Unit * reach else holdGoal
	end
	glide(root, intended)
end

-- Touch a coin just before reaching it and carry on, instead of stopping on top of it.
-- If that doesn't count, the coin becomes a normal target again and is collected up close.
local nextEarly = 0
local function finishEarly(root: BasePart, now: number)
	local again = now >= nextEarly
	if again then
		nextEarly = now + 0.04
	end
	for coin, since in earlyTouch do
		local gone = not coin:IsDescendantOf(workspace) or coin:GetAttribute("Collected") == true
		if gone or now - since > EARLY_WINDOW then
			earlyTouch[coin] = nil
			log.early(coin, gone, now - since)
			if gone then
				earlyWorks += 1
				stats.earlyHits += 1
				earlyStreak = 0
			else
				earlyFails += 1
				stats.earlyMisses += 1
				earlyStreak += 1
			end
			-- Several refusals in a row: collect normally for the rest of the round.
			if not earlyRefused and earlyStreak >= 4 then
				earlyRefused = true
				log.emit("early_off", { worked = earlyWorks, failed = earlyFails })
			end
		elseif again and now - since < 0.12 and (root.Position - coin.Position).Magnitude <= EARLY_REACH + 1.5 then
			touch(root, coin, 0)
			touch(root, coin, 1)
		end
	end
end

local function update(step: number)
	local root = rootOf(player)
	local role = roleOf(player)
	if not enabled or not roundOn or died or not root or not role then
		trouble.activity(0, false)
		trouble.waiting(os.clock(), enabled)
		resetRoute()
		show(if not enabled then "Paused" elseif died and roundOn then "Out this round" else "Waiting for round")
		return
	end
	local now = os.clock()
	trouble.waiting(now, false)
	if role.Role == "Murderer" and bagsFull() then
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		if humanoid and humanoid.Health > 0 then
			-- Mark this round over locally before Died can count it as an early death.
			died = true
			resetRoute()
			trouble.activity(0, false)
			log.emit("murderer_bag_reset", {})
			humanoid.Health = 0
			return
		end
	end
	trouble.play(now, root, if movingRoot == root and movingRound == roundId then lastStep else nil)
	if (target and movingRoot ~= root) or roundId ~= movingRound then
		resetRoute()
		movingRound = roundId
	end
	if target then
		local ok, reason = available(target)
		if not ok then
			local loss = not touchingSince and not retry[target] and rivalAtCoin(target, pickupOrigin(root))
			log.targetEnd(
				target,
				reason,
				(pickupOrigin(root) - target.Position).Magnitude,
				(root.Position - intended).Magnitude,
				loss
			)
			if loss then
				stats.losses += 1
			end
			target, touchingSince = nil, nil
			nextPlan = 0
		end
	end
	finishEarly(root, now)
	local choice = target
	local cause = "replan"
	local origin = pickupOrigin(root)
	if target and touchingSince and not retry[target] and now - touchingSince >= FIRST_ATTEMPT then
		-- Let confirmation arrive in transit. With no other safe target, finish
		-- the attempt here rather than waiting idle for the same coin to return.
		cause = "awaiting_confirmation"
		skipUntil[target] = now + CONFIRM_WINDOW
		retry[target] = true
		choice, idle = plan(root, nil)
		local threat = murdererPosition()
		if not choice and (not threat or safeRoute(root.Position, target.Position, threat)) then
			skipUntil[target] = nil
			choice = target
		end
		nextPlan = now + REPLAN_EVERY
	elseif now >= nextPlan or (freshCoin and not target) then
		freshCoin = false
		choice, idle = plan(root, target)
		scanOrigin = origin
		nextPlan = now + REPLAN_EVERY
	elseif not touchingSince and (not scanOrigin or (origin - scanOrigin).Magnitude >= SCAN_DISTANCE) then
		scanOrigin = origin
		cause = "nearby_pickup"
		choice = nearby(root, origin) or target
	end
	if choice ~= target then
		if target and choice and cause == "replan" and lastReason == "on_the_way" then
			cause = "on_the_way"
		elseif target and cause == "replan" and not touchingSince and not retry[target] then
			stats.dropped += 1
		end
		log.route(choice, target, cause, origin)
		intended = root.Position
		bestDistance, lastProgress, touchingSince, nextTouch = math.huge, now, nil, 0
		target = choice
	end
	-- Only when there is another coin to go to. Otherwise finish this one normally.
	if target and earlyGrab and not earlyRefused and not touchingSince and not retry[target] then
		local coin = target
		local gap = (root.Position - coin.Position).Magnitude
		if gap <= EARLY_REACH then
			skipUntil[coin] = now + EARLY_WINDOW
			retry[coin] = true
			local following: BasePart?
			following, idle = plan(root, nil)
			if following then
				log.attempt(coin, false, gap)
				touch(root, coin, 0)
				touch(root, coin, 1)
				earlyTouch[coin] = now
				log.route(following, coin, "early_grab", origin)
				intended = root.Position
				bestDistance, lastProgress, nextTouch = math.huge, now, 0
				target = following
				nextPlan = now + REPLAN_EVERY
			else
				skipUntil[coin] = nil
				retry[coin] = nil
				idle = "Collecting"
			end
		end
	end
	trouble.activity(step, target ~= nil or idle == "Waiting for coins")
	if target or idle ~= "Bag full" then
		stats.seconds += step
		stats.rivalSeconds += step * rivalCount
	end
	local coin = target
	log.motion(
		step,
		origin,
		coin,
		touchingSince ~= nil,
		if movingRoot then (root.Position - intended).Magnitude else 0,
		coin ~= nil or idle ~= "Bag full"
	)
	if not coin then
		if under and idle ~= "Bag full" then
			hold(root, step)
		elseif movingRoot then
			release()
		end
		show(idle)
		return
	end
	holdGoal = nil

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
		local gap = (intended - root.Position).Magnitude
		log.targetEnd(
			coin,
			if gap > 8 then "displaced" elseif touchingSince then "pickup_timeout" else "stalled",
			remaining,
			gap,
			false
		)
		retry[coin] = nil
		skipUntil[coin] = now + SKIP_TIME
		if under and gap <= 8 then
			scanOrigin, target, touchingSince, nextPlan = nil, nil, nil, 0
			intended = root.Position
		else
			resetRoute()
		end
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
	if movedRound ~= roundId then
		movedRound = roundId
		log.emit("first_move", {})
	end
	if intended == goal and now >= nextTouch then
		nextTouch = now + 0.04
		if not touchingSince then
			log.attempt(coin, retry[coin] == true)
		end
		touchingSince = touchingSince or now
		touch(root, coin, 0)
		touch(root, coin, 1)
	end
end

connect(RunService.Heartbeat, update)
applyPower(running and enabled and economy)
