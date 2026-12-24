-- Run with lune run tests/session.luau. Uses the same local-only recorder as the loader.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local serde = require("@lune/serde")
local source = fs.readFile("coins.luau")
local logger = assert(source:match("%-%- SESSION LOG START(.-)%-%- SESSION LOG END"))
local now, saved, copied = 0, nil, nil
local make = luau.load(logger .. "\nreturn createLog", {
	environment = {
		os = {
			clock = function()
				return now
			end,
			time = function()
				return 123
			end,
		},
		http = {
			JSONEncode = function(_, data)
				return serde.encode("json", data)
			end,
		},
		env = {
			writefile = function(path, text)
				assert(path == "CoinPuller-session-123.json")
				saved = text
			end,
			setclipboard = function(text)
				copied = text
			end,
		},
		notify = function() end,
		stats = { seconds = 20, coins = 4, losses = 1, dropped = 2 },
		rate = function()
			return "12.0"
		end,
		overall = function()
			return "TOTALS"
		end,
		speed = 22,
		enabled = true,
		avoidRivals = true,
		earlyGrab = true,
		diskEnabled = false,
		player = { UserId = 1 },
		under = false,
		radius = 8,
		roundOn = true,
	},
})()
local log = make()
local function read()
	return serde.decode("json", log.export())
end
local function last()
	local events = read().events
	return events[#events]
end
local function coin()
	return {
		GetAttribute = function()
			return "Gold"
		end,
	}
end
local a, b = coin(), coin()
log.start("test")
log.skip(a, "rival", 5, 0.125)
log.skip(a, "rival", 4, 0.1)
assert(log.count() == 3, "duplicate skip recorded")
now = 0.15
log.gone(a)
assert(last().relativeToRivalEtaMs == 25)
log.attempt(a, false)
now = 0.25
log.bag("Gold", 1, 1, true)
assert(last().possibleCoin == 1 and last().estimatedDelayMs == 100)
log.attempt(a, true)
log.attempt(b, false)
log.bag("Gold", 2, 1, true)
assert(last().possibleAttempts == 2 and last().possibleCoin == nil and last().estimatedDelayMs == nil)
log.attempt(b, false)
now = 4
log.bag("Gold", 3, 1, true)
assert(last().possibleAttempts == 0, "a stale attempt was credited")
log.emit("round_end", log.snapshot())
log.start("next")
assert(last().round == 2 and read().current.retries == 0)
log.save(true)
log.save(false)
assert(saved and copied and copied:sub(1, 6) == "TOTALS")
assert(copied:find("Round 1 (test) 4 coins, 12/min", 1, true) and copied:find("Round 2 (next)", 1, true))
assert(serde.decode("json", saved).current.coinsPerMinute == 12)
local before = log.count()
for i = 1, 16001 do
	log.emit("sample", { index = i })
end
log.save(false)
assert(#copied < 9500, "copied log is too long to paste")
local data = read()
assert(#data.events == 16000 and data.droppedEvents == before + 1)
assert(data.events[1].index == 2 and data.events[16000].index == 16001)
print("Session exports, timing, ambiguity, retries, deduplication and retention passed")

-- A long session: every target of the newest rounds, still short enough to paste.
do
	local long = make()
	for round = 1, 12 do
		long.start("RoundStart")
		for target = 1, 45 do
			now += 1.5
			long.emit("target", { coin = target, studs = 30.5 })
			long.emit("attempt", { coin = target })
			long.emit("bag", { count = target })
		end
		long.emit("round_end", long.snapshot())
	end
	long.save(false)
	assert(#copied < 9500, "copied log is too long to paste")
	assert(copied:find("#45 30.5st", 1, true) and copied:find("Round 12", 1, true), "newest round is missing")
	print(`Copied log for 12 rounds: {#copied} characters`)
end
