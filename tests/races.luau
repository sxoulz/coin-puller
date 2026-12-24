-- Run from the repo root with lune run tests/races.luau
-- Simulate equally fast collectors with exact position updates, no walls or network delay.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local source = fs.readFile(process.args[1] or "coins.luau")
local planner = assert(source:match("(.-)%-%- PLANNER END"))
local choose, distance = luau.load(planner .. "\nreturn choose, distance")()

local function nearest(runners, coins)
	local best, key = math.huge, nil
	for _, coin in coins do
		local d = distance(runners[1].pos, coin.pos)
		if d < best then
			best, key = d, coin.key
		end
	end
	return key
end

local function point(x, z)
	return { X = x, Y = 0, Z = z }
end

local function checkRoutes()
	local me = { id = 1, pos = point(0, 0), speed = 22 }
	local function coinsAt(...)
		local coins = {}
		for key, x in { ... } do
			table.insert(coins, { key = key, pos = point(x, 0) })
		end
		return coins
	end
	assert(choose({ me }, coinsAt(-1.5, 4, 6, 8, 10), 2) == 1, "missed a nearby coin")
	assert(choose({ me }, coinsAt(9, -6, -7, -9, -11), 1) == 1, "abandoned a clear route")
	local rival = { id = 2, pos = point(7, 0), speed = 22, dir = point(-1, 0) }
	assert(choose({ me, rival }, coinsAt(10, -22), 1) == 1, "yielded to a player heading away")
	rival.dir = point(1, 0)
	assert(choose({ me, rival }, coinsAt(10, -22), 1) == 2, "followed a faster rival")
	rival.pos = point(1.5, 0)
	assert(choose({ me, rival }, coinsAt(2, 20), 2) == 1, "walked past a contested pickup within two studs")
	assert(choose({ me }, coinsAt(4, 20), 2) == 1, "kept a distant destination over a close pickup")
	local function at(...)
		local coins = {}
		for key, pos in { ... } do
			table.insert(coins, { key = key, pos = pos })
		end
		return coins
	end
	assert(choose({ me }, at(point(60, 0), point(20, 6)), 1) == 2, "ran past a coin beside the route")
	assert(choose({ me }, at(point(60, 0), point(30, 2), point(12, 5)), 1) == 3, "should take the closest one first")
	assert(choose({ me }, at(point(60, 0), point(-25, 0)), 1) == 1, "turned around for a coin behind")
	rival.pos, rival.dir = point(20, 7), point(0, -1)
	assert(choose({ me, rival }, at(point(60, 0), point(20, 6)), 1) == 1, "detoured for a coin a rival is about to take")
	assert(choose({ me }, coinsAt(0, 7), 2) == 1, "skipped the coin at the current position")
end
if not process.args[1] then
	checkRoutes()
end

local function race(seed, mode)
	math.randomseed(seed)
	local coins, players, picks, targets = {}, {}, {}, {}
	for i = 1, 42 do
		local pos = point(math.random(-75, 75), math.random(-75, 75))
		table.insert(coins, { key = i, pos = pos })
	end
	for i = 1, 4 do
		local spread = if seed % 2 == 0 then 3 else 45
		local pos = point(math.random(-spread, spread), math.random(-spread, spread))
		players[i] = { id = (i + math.floor((seed - 1) / 2)) % 4, pos = pos, speed = 22 }
		picks[i] = 0
	end

	local overlaps, decisions = 0, 0
	for tick = 1, 200 do
		if #coins == 0 then
			break
		end
		local active, winners = {}, {}
		for _, coin in coins do
			active[coin.key] = coin.pos
		end
		for i, player in players do
			local runners = { player }
			for j, other in players do
				if i ~= j then
					table.insert(runners, other)
				end
			end
			local smart = mode == "all smart" or (mode == "one smart" and i == 1)
			if not active[targets[i]] or (smart and tick % 5 == 1) then
				targets[i] = (if smart then choose else nearest)(runners, coins, targets[i])
			end
		end
		for i, player in players do
			local key = targets[i]
			local pos, goal = player.pos, active[key]
			if i == 1 and #coins >= #players then
				decisions += 1
				if table.find(targets, key, 2) then
					overlaps += 1
				end
			end
			local d = distance(pos, goal)
			if d > 0 then
				player.dir = point((goal.X - pos.X) / d, (goal.Z - pos.Z) / d)
			end
			local step = player.speed * 0.05
			if d <= step then
				player.pos = goal
				if
					not winners[key]
					or d < winners[key].distance
					or (d == winners[key].distance and player.id < players[winners[key].id].id)
				then
					winners[key] = { id = i, distance = d }
				end
			else
				player.pos = point(pos.X + (goal.X - pos.X) * step / d, pos.Z + (goal.Z - pos.Z) * step / d)
			end
		end
		for j = #coins, 1, -1 do
			local winner = winners[coins[j].key]
			if winner then
				picks[winner.id] += 1
				table.remove(coins, j)
			end
		end
	end
	return picks[1], 42 - #coins, overlaps, decisions, picks[1] > math.max(picks[2], picks[3], picks[4])
end

local runs = tonumber(process.args[2]) or 60
for _, mode in { "nearest", "one smart", "all smart" } do
	local mine, group, clashes, steps, leads = 0, 0, 0, 0, 0
	for seed = 1, runs do
		local first, total, overlap, count, led = race(seed, mode)
		if led then
			leads += 1
		end
		mine += first
		group += total
		clashes += overlap
		steps += count
	end
	print(
		string.format(
			"%-10s %.2f first player, %.2f group, %.1f%% time sharing a target, %d/%d outright leads",
			mode,
			mine / runs,
			group / runs,
			100 * clashes / steps,
			leads,
			runs
		)
	)
end
