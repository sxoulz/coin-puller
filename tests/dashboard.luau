-- Run with lune run tests/dashboard.luau. No network: checks what would be sent.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local serde = require("@lune/serde")
local task = require("@lune/task")
local block = assert(fs.readFile("coins.luau"):match("%-%- DASHBOARD START(.-)%-%- DASHBOARD END"))
local function open(files, code, slot)
	local sent = {}
	local state = { code = code }
	local dashboard = luau.load(block .. "\nreturn dashboard", {
		environment = {
			task = task,
			diskEnabled = true,
			config = { DashboardSlot = slot },
			player = { UserId = 987654321 },
			http = {
				JSONEncode = function(_, data)
					return serde.encode("json", data)
				end,
				JSONDecode = function(_, text)
					return serde.decode("json", text)
				end,
			},
			env = {
				isfile = function(name)
					return files[name] ~= nil
				end,
				readfile = function(name)
					return files[name]
				end,
				writefile = function(name, text)
					files[name] = text
				end,
				request = function(options)
					if state.code == "throw" then
						error("no internet")
					end
					table.insert(sent, options)
					return { StatusCode = state.code }
				end,
			},
		},
	})()
	return dashboard, sent, state
end

local off, nothing = open({}, 200)
off.event({ kind = "tier" })
assert(not off.on and not off.post({ live = {} }) and #nothing == 0, "sent something without being set up")
assert(
	not open({ ["CoinPuller-dashboard.json"] = '{"url":"http://plain.example","key":"k"}' }, 200).on,
	"accepted an unencrypted address"
)
assert(not open({ ["CoinPuller-dashboard.json"] = "broken {" }, 200).on)

local files = {
	["CoinPuller-dashboard.json"] = '{"url":"https://d.example/","key":"secret"}',
	["CoinPuller-dashboard-accounts.json"] = '{"111":1}',
}
local dashboard, sent, state = open(files, 200)
assert(dashboard.on and dashboard.post({ live = { state = "Collecting" } }))
assert(sent[1].Url == "https://d.example/api/ingest" and sent[1].Headers.Authorization == "Bearer secret")
assert(serde.decode("json", sent[1].Body).slot == 2, "a second account needs its own number")
assert(not sent[1].Body:find("987654321", 1, true), "sent the user ID")

-- Offline: rounds are kept in order and sent together later.
state.code = "throw"
dashboard.waiting = { { at = 1 } }
dashboard.flush()
table.insert(dashboard.waiting, { at = 2 })
assert(#dashboard.waiting == 2 and dashboard.on)
state.code = 200
dashboard.flush()
local last = serde.decode("json", sent[#sent].Body)
assert(#last.rounds == 2 and last.rounds[1].at == 1 and #dashboard.waiting == 0)

state.code = 401
dashboard.post({ live = {} })
local count = #sent
dashboard.post({ live = {} })
assert(not dashboard.on and #sent == count, "kept sending with a wrong key")
print("Dashboard privacy, offline and wrong key checks passed")

local copy, uploads = open(files, 200, 1)
assert(copy.post({ live = {} }) and serde.decode("json", uploads[1].Body).slot == 1)
