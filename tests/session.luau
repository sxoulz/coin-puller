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
		stats = { seconds = 20, coins = 4, losses = 1 },
		speed = 22,
		enabled = true,
		avoidRivals = true,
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
assert(saved and copied and saved == copied)
assert(serde.decode("json", saved).current.coinsPerMinute == 12)
local before = log.count()
for i = 1, 16001 do
	log.emit("sample", { index = i })
end
local data = read()
assert(#data.events == 16000 and data.droppedEvents == before + 1)
assert(data.events[1].index == 2 and data.events[16000].index == 16001)
print("Session exports, timing, ambiguity, retries, deduplication and retention passed")
