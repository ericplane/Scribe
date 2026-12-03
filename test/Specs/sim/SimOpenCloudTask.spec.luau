--!nonstrict
-- Exercise task operations against the vendored ProfileStore.

local JestGlobals = require(game:GetService("ReplicatedStorage").ScribeDev.DevPackages.JestGlobals)
local it = JestGlobals.it
local expect = JestGlobals.expect
local afterEach = JestGlobals.afterEach

local HttpService = game:GetService("HttpService")

local Root = script.Parent.Parent.Parent.Parent
local Scribe = require(Root.Scribe)
local Universe = require(Root.Test.Sim.Universe)
local Guard = require(Root.Test.Sim.Guard)
local runIt = if require(Root.Test.Sim.Available).Ready then it else it.skip
local StubTransport = require(Root.Test.Helpers.StubTransport)
local FakePlayer = require(Root.Test.Helpers.FakePlayer)

local LIVE_ELSEWHERE = "profile has an active session on another server"

afterEach(function()
	Guard.Reset()
end)

local function build()
	local universe = Universe.new({
		Seed = 20261202,
		Servers = 1,
		Constants = { AUTO_SAVE_PERIOD = 20, SESSION_STEAL = 10, FIRST_LOAD_REPEAT = 2, ASSUME_DEAD = 630 },
		Transport = StubTransport.new({ AutoPump = false }),
		LatencyProfile = "Nominal",
		NoBudget = true,
		StatusThresholds = { FailWindow = 60, FailCount = 1000, RecoverStreak = 1 },
		Template = { Coins = Scribe.Int(0, { Min = 0, Max = 1000000 }) },
		Options = {},
	})
	Guard.Install(universe)
	return universe, universe:Server(1), universe:AddTask()
end

-- Store calls yield on the simulated clock.
local function call(uni, fn, seconds: number?): { any }
	local result
	uni.Sched:Spawn(function()
		result = table.pack(pcall(fn))
	end)
	uni:Run(seconds or 60)
	expect(result ~= nil).toBe(true)
	expect(result[1] == true or tostring(result[2])).toBe(true)
	return { table.unpack(result, 2, result.n) }
end

local function seed(uni, server, userId: number, coins: number)
	local player = FakePlayer.new(userId)
	server:Join(userId, player)
	uni:Run(10)
	server.Bundle.Data.Get(player).Coins.Set(coins)
	local flushed = call(uni, function()
		return server.Bundle.Data.Flush(player, { Timeout = 30 })
	end)
	expect(flushed[1]).toBe(true)
	server:Leave(userId)
	uni:Settle(60)
end

runIt("picks the offline half by the production rule, on a live store", function()
	local uni, _, task_ = build()
	expect(task_.Module.DataStoreState).toBe("Access")
	expect(type(task_.Data.GetOffline)).toBe("function")
	expect(task_.Data.ProfileStore.Name).toBe("Default")
	local ok, err = pcall(function()
		return task_.Data.WaitForData
	end)
	expect(ok).toBe(false)
	expect(
		string.find(tostring(err), "only the offline operations are available in an Open Cloud task", 1, true) ~= nil
	).toBe(true)
	-- ProfileStore binds both hooks at load. ExternalShutdown skips its drain.
	uni:Run(1)
	expect(`heartbeat={#task_.Env.HeartbeatHandlers} close={#task_.Env.CloseHandlers}`).toBe("heartbeat=1 close=1")
	expect(task_.Module.ExternalShutdown).toBe(true)
end)

runIt("reads and edits an offline profile, and refuses one a live server holds", function()
	local uni, server, task_ = build()
	seed(uni, server, 92001, 10)

	local read = call(uni, function()
		return task_.Data.GetOffline(92001)
	end)[1]
	expect(`coins={read.Coins} reserved={type(read._Scribe)}`).toBe("coins=10 reserved=table")

	local edited = call(uni, function()
		return task_.Data.UpdateOffline(92001, function(data)
			data.Coins = 25
		end, { Validate = true })
	end)
	expect(`{tostring(edited[1])} {tostring(edited[2])}`).toBe("true nil")

	local broken = call(uni, function()
		return task_.Data.UpdateOffline(92001, function(data)
			data.Coins = -1
		end, { Validate = true })
	end)
	expect(`{tostring(broken[1])} findings={type(broken[3])}`).toBe("false findings=table")

	local raised = call(uni, function()
		return task_.Data.UpdateOffline(92001, function(data)
			data.Coins = 999
			error("callback failed")
		end)
	end)
	expect(raised[1]).toBe(false)
	local after = call(uni, function()
		return task_.Data.GetOffline(92001)
	end)[1]
	expect(after.Coins).toBe(25)

	seed(uni, server, 92002, 4)
	local holder = FakePlayer.new(92002)
	server:Join(92002, holder)
	uni:Run(10)
	local ran = false
	local held = call(uni, function()
		return task_.Data.UpdateOffline(92002, function(data)
			ran = true
			data.Coins = 1
		end)
	end)
	expect(`{tostring(held[1])} {tostring(held[2])} ran={ran}`).toBe(`false {LIVE_ELSEWHERE} ran=false`)
	expect(server.Bundle.Data.Get(holder).Coins.Get()).toBe(4)
end)

runIt("commits a message that the live server's OnMessage receives", function()
	local uni, server, task_ = build()
	seed(uni, server, 92003, 1)
	local player = FakePlayer.new(92003)
	server:Join(92003, player)
	uni:Run(10)
	local received = {}
	server.Bundle.Data.OnMessage:Connect(function(who, message)
		table.insert(received, `{who.UserId}:{message.Kind}:{message.Id}`)
	end)
	local sent = call(uni, function()
		return task_.Data.SendMessage(92003, {
			Kind = "steward.grant",
			Id = "0123456789abcdef0123456789abcdef",
			Add = { { Path = { "Coins" }, Amount = 5 } },
		})
	end)
	expect(sent[1]).toBe(true)
	uni:Run(90)
	expect(table.concat(received, ",")).toBe("92003:steward.grant:0123456789abcdef0123456789abcdef")
end)

runIt("lists, reads and restores versions, exports, and erases twice", function()
	local uni, server, task_ = build()
	seed(uni, server, 92004, 1)
	-- The simulated store keeps one version per UTC hour.
	uni:Run(3600)
	seed(uni, server, 92004, 2)
	local versions = call(uni, function()
		return task_.Data.ListVersions(92004, 25)
	end)[1]
	expect(#versions >= 2).toBe(true)
	local target
	for _, version in versions do
		local data = call(uni, function()
			return task_.Data.GetVersion(92004, version.VersionId)
		end)[1]
		if data and data.Coins == 1 then
			target = version.VersionId
		end
	end
	expect(target ~= nil).toBe(true)
	local restored = call(uni, function()
		return task_.Data.RestoreVersion(92004, target)
	end)
	expect(`{tostring(restored[1])} {tostring(restored[2])}`).toBe("true nil")
	local exported = call(uni, function()
		return task_.Data.Export(92004)
	end)[1]
	expect(HttpService:JSONDecode(exported).Coins).toBe(1)
	local first = call(uni, function()
		return task_.Data.Erase(92004)
	end)
	local second = call(uni, function()
		return task_.Data.Erase(92004)
	end)
	local gone = call(uni, function()
		return task_.Data.GetOffline(92004)
	end)[1]
	expect(`{tostring(first[1])},{tostring(first[2])} {tostring(second[1])},{tostring(second[2])} gone={gone == nil}`).toBe(
		"true,nil true,nil gone=true"
	)
	expect(task_.Bundle.Health.GetStatus()).toBe("Healthy")
end)
