--!nonstrict
-- Exercise Scribe(options) with Open Cloud task flags.

local JestGlobals = require(game:GetService("ReplicatedStorage").ScribeDev.DevPackages.JestGlobals)
local describe = JestGlobals.describe
local it = JestGlobals.it
local expect = JestGlobals.expect
local afterEach = JestGlobals.afterEach

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

local Root = script.Parent.Parent.Parent.Parent
local Scribe = require(Root.Scribe) :: any
local Config = require(Root.Scribe.Internal.Config)
local Runtime = require(Root.Scribe.Internal.Runtime)
local Template = require(Root.Scribe.Internal.Template)
local Sched = require(Root.Scribe.Internal.Sched)
local Clock = require(Root.Scribe.Internal.Clock)
local Version = require(Root.Scribe.Internal.Version)
local Server = require(Root.Scribe.Server) :: any
local TestCtx = require(Root.Test.Helpers.TestCtx)
local FakeProfileStore = require(Root.Test.Helpers.FakeProfileStore)
local StubTransport = require(Root.Test.Helpers.StubTransport)

local TASK = { IsServer = true, IsRunning = false, IsStudio = false }
local OFFLINE_REFUSAL = "only the offline operations are available in an Open Cloud task"
local LIVE_ELSEWHERE = "profile has an active session on another server"

local STEWARD_PROBES = {
	"GetOffline",
	"UpdateOffline",
	"ListVersions",
	"GetVersion",
	"RestoreVersion",
	"Export",
	"Erase",
	"SendMessage",
	"OnMessage",
	"GetLeaderboard",
	"GetLeaderboardStatus",
	"GetLeaderboardResetIn",
	"ProfileStore",
}
local OFFLINE = {
	GetOffline = true,
	UpdateOffline = true,
	ListVersions = true,
	GetVersion = true,
	RestoreVersion = true,
	Export = true,
	Erase = true,
	SendMessage = true,
	GetLeaderboardResetIn = true,
	ProfileStore = true,
	Describe = true,
}

local function template(): { [string]: any }
	return {
		Coins = Scribe.Int(0, { Min = 0, Max = 1000000 }),
		Level = Scribe.Int(1, { Min = 1 }),
		Name = Scribe.String("", { MaxLength = 16 }),
		Team = Scribe.Enum("Red", { "Red", "Blue" }),
		Badges = Scribe.Flags({ "Early", "Beta" }),
		Spawn = Scribe.Vector3(Vector3.new(1, 2, 3)),
		Score = Scribe.Big(5),
		Inventory = Scribe.ArrayOf({ Id = Scribe.String(""), Count = Scribe.Int(1, { Min = 1 }) }, { MaxItems = 50 }),
		Owned = Scribe.MapOf("integer", Scribe.Int(0)),
		Settings = { Music = true },
		Nick = Scribe.Optional(Scribe.String("")),
		Secret = Scribe.ServerOnly({ Flagged = false }),
		Runtime = Scribe.Session({ InCombat = false }),
		Double = Scribe.Derived(Scribe.Int(0), { "Coins" }, function(coins)
			return coins * 2
		end),
		Seed = Scribe.Dynamic(function()
			return 7
		end),
	}
end

local stoppers: { () -> () } = {}

afterEach(function()
	Runtime.Reset()
	for i = #stoppers, 1, -1 do
		pcall(stoppers[i])
	end
	table.clear(stoppers)
end)

local function options(fake: any, extra: { [string]: any }?): { [string]: any }
	local out: { [string]: any } = {
		Template = template(),
		ProfileStore = fake,
		ProfileStoreIndex = "Default",
		ProfileKeyPrefix = "PLAYER_",
		Mode = "Live",
		LogLevel = "Fatal",
		Banner = false,
	}
	for key, value in extra or {} do
		out[key] = value
	end
	return out
end

local function build(facts: { [string]: boolean }, opts: { [string]: any }): any
	local constructed = Config.BundleConstructed
	Runtime.Install(facts)
	local ok, bundle = pcall(Scribe, opts)
	Runtime.Reset()
	Config.BundleConstructed = constructed
	if not ok then
		error(bundle, 0)
	end
	return bundle
end

local function taskBundle(fake: any, extra: { [string]: any }?): any
	local bundle = build(TASK, options(fake, extra))
	table.insert(stoppers, function()
		bundle.Server.Stop()
	end)
	return bundle
end

local function liveServer(fake: any, extra: { [string]: any }?): any
	local harness = TestCtx.make({ Fake = fake, Template = template(), Options = extra })
	table.insert(stoppers, harness.Cleanup)
	return harness
end

local function seed(harness: any, userId: number, coins: number)
	local player, _, data = harness.Join(userId)
	data.Coins.Set(coins)
	harness.Data.Flush(player)
	harness.Leave(player)
end

local function refusalOf(fn: () -> any): string?
	local ok, err = pcall(fn)
	return if ok then nil else tostring(err)
end

-- Find the first value JSON cannot round-trip.
local function unsafeAt(value: any, path: string): string?
	local kind = type(value)
	if kind == "string" or kind == "boolean" then
		return nil
	elseif kind == "number" then
		return if value == value and math.abs(value) ~= math.huge then nil else path
	elseif kind ~= "table" then
		return `{path} ({typeof(value)})`
	end
	local strings, indices, count = 0, 0, 0
	for key, item in value do
		count += 1
		if type(key) == "string" then
			strings += 1
		elseif type(key) == "number" and key % 1 == 0 and key >= 1 then
			indices += 1
		else
			return `{path} (key {tostring(key)})`
		end
		local inner = unsafeAt(item, `{path}.{tostring(key)}`)
		if inner then
			return inner
		end
	end
	if strings > 0 and indices > 0 then
		return `{path} (mixed table)`
	end
	for i = 1, indices do
		if value[i] == nil then
			return `{path} (sparse array)`
		end
	end
	return nil
end

local function fieldAt(description: any, path: string): any?
	for _, field in description.Fields do
		if table.concat(field.Path, ".") == path then
			return field
		end
	end
	return nil
end

describe("which half Scribe(options) builds", function()
	it("follows the documented rule for every situation", function()
		local rows = {}
		for _, isServer in { true, false } do
			for _, isRunning in { true, false } do
				for _, isStudio in { true, false } do
					for _, option in { "absent", "true", "false" } do
						Runtime.Install({ IsServer = isServer, IsRunning = isRunning, IsStudio = isStudio })
						local half = Runtime.Half(if option == "absent" then nil else option == "true")
						table.insert(
							rows,
							`server={isServer} running={isRunning} studio={isStudio} option={option} -> {half}`
						)
						Runtime.Reset()
					end
				end
			end
		end
		expect(table.concat(rows, "\n")).toBe(table.concat({
			"server=true running=true studio=true option=absent -> Server",
			"server=true running=true studio=true option=true -> Server",
			"server=true running=true studio=true option=false -> Client",
			"server=true running=true studio=false option=absent -> Server",
			"server=true running=true studio=false option=true -> Server",
			"server=true running=true studio=false option=false -> Client",
			"server=true running=false studio=true option=absent -> Client",
			"server=true running=false studio=true option=true -> Server",
			"server=true running=false studio=true option=false -> Client",
			"server=true running=false studio=false option=absent -> Offline",
			"server=true running=false studio=false option=true -> Server",
			"server=true running=false studio=false option=false -> Client",
			"server=false running=true studio=true option=absent -> Client",
			"server=false running=true studio=true option=true -> Client",
			"server=false running=true studio=true option=false -> Client",
			"server=false running=true studio=false option=absent -> Client",
			"server=false running=true studio=false option=true -> Client",
			"server=false running=true studio=false option=false -> Client",
			"server=false running=false studio=true option=absent -> Client",
			"server=false running=false studio=true option=true -> Client",
			"server=false running=false studio=true option=false -> Client",
			"server=false running=false studio=false option=absent -> Client",
			"server=false running=false studio=false option=true -> Client",
			"server=false running=false studio=false option=false -> Client",
		}, "\n"))
	end)

	it("reads RunService when nothing is installed", function()
		local RunService = game:GetService("RunService")
		local facts = Runtime.Read()
		expect(facts.IsServer).toBe(RunService:IsServer())
		expect(facts.IsRunning).toBe(RunService:IsRunning())
		expect(facts.IsStudio).toBe(RunService:IsStudio())
	end)

	it("builds the offline half in a task, with the Client stub of a server", function()
		local bundle = taskBundle(FakeProfileStore.new())
		expect(type(bundle.Server.GetOffline)).toBe("function")
		local err = refusalOf(function()
			return bundle.Client.Coins
		end)
		expect(err ~= nil and string.find(err, "Client API is not available on the server", 1, true) ~= nil).toBe(true)
	end)

	it("still builds the edit-mode client half in Studio edit mode", function()
		local bundle = build({ IsServer = true, IsRunning = false, IsStudio = true }, options(FakeProfileStore.new()))
		bundle.Client.Mock({ Coins = 25 })
		expect(bundle.Client.Coins.Get()).toBe(25)
		local err = refusalOf(function()
			return bundle.Server.GetOffline
		end)
		expect(err ~= nil and string.find(err, "edit mode", 1, true) ~= nil).toBe(true)
	end)

	it("keeps IsRunning = false building the edit-mode client half, even in a task", function()
		local bundle = build(TASK, options(FakeProfileStore.new(), { IsRunning = false }))
		bundle.Client.Mock({ Coins = 3 })
		expect(bundle.Client.Coins.Get()).toBe(3)
		local err = refusalOf(function()
			return bundle.Server.GetOffline
		end)
		expect(err ~= nil and string.find(err, "edit mode", 1, true) ~= nil).toBe(true)
	end)

	it("still builds the live server half on a running server", function()
		local transport = StubTransport.new({ AutoPump = false })
		local bundle = build(
			{ IsServer = true, IsRunning = true, IsStudio = false },
			options(FakeProfileStore.new(), { Transport = transport, OwnReceipts = false, Mode = "Mock" })
		)
		table.insert(stoppers, function()
			bundle.Server.Stop()
		end)
		expect(type(bundle.Server.WaitForData)).toBe("function")
		expect(type(bundle.Server.Command)).toBe("function")
		expect(type(bundle.Server.Describe)).toBe("function")
		expect(table.isfrozen(bundle.Server)).toBe(false)
	end)
end)

describe("the offline half's surface", function()
	it("answers Steward's probes: offline members are present, the rest refuse", function()
		local server = taskBundle(FakeProfileStore.new()).Server
		local seen = {}
		for _, name in STEWARD_PROBES do
			local ok, member = pcall(function()
				return server[name]
			end)
			if OFFLINE[name] then
				local kind = if name == "ProfileStore" then "table" else "function"
				table.insert(seen, `{name}={ok and type(member) == kind}`)
			else
				local refused = not ok and string.find(tostring(member), OFFLINE_REFUSAL, 1, true) ~= nil
				table.insert(seen, `{name}=refused:{refused}`)
			end
		end
		expect(table.concat(seen, " ")).toBe(
			"GetOffline=true UpdateOffline=true ListVersions=true GetVersion=true RestoreVersion=true "
				.. "Export=true Erase=true SendMessage=true OnMessage=refused:true GetLeaderboard=refused:true "
				.. "GetLeaderboardStatus=refused:true GetLeaderboardResetIn=true ProfileStore=true"
		)
	end)

	it("refuses everything that needs a running place with one message, never naming edit mode", function()
		local server = taskBundle(FakeProfileStore.new()).Server
		local fakePlayer = require(Root.Test.Helpers.FakePlayer).new(4401)
		local probes = {
			function()
				return server[fakePlayer]
			end,
			function()
				return server.Get
			end,
			function()
				return server.WaitForData
			end,
			function()
				return server.Command
			end,
			function()
				return server.PromptPurchase
			end,
			function()
				return server.GetLeaderboard
			end,
			function()
				return server.OnSave
			end,
			function()
				return server.ServerStore
			end,
		}
		for _, probe in probes do
			local err = refusalOf(probe)
			expect(err).never.toBeNil()
			expect(string.find(err :: string, "Scribe: " .. OFFLINE_REFUSAL, 1, true) ~= nil).toBe(true)
			expect(string.find(err :: string, "the place is not running and has no players", 1, true) ~= nil).toBe(true)
			expect(string.find(string.lower(err :: string), "edit mode", 1, true)).toBe(nil)
		end
		local named = refusalOf(function()
			return server.WaitForData
		end) :: string
		expect(string.find(named, "Data.WaitForData is not one of them", 1, true) ~= nil).toBe(true)
		-- Headless players are tables.
		expect(string.find(refusalOf(probes[1]) :: string, "Data[table] is not one of them", 1, true) ~= nil).toBe(true)
		expect(refusalOf(function()
			server.WaitForData = function() end
		end)).never.toBeNil()
	end)

	it("reports the right store name, key prefix and version", function()
		local bundle =
			taskBundle(FakeProfileStore.new(), { ProfileStoreIndex = "Steward_Store", ProfileKeyPrefix = "U_" })
		expect(bundle.Server.ProfileStore.Name).toBe("Steward_Store")
		expect(Scribe.GetProfileKeyPrefix()).toBe("U_")
		expect(Scribe.Version).toBe(Version)
		expect(bundle.Server.Raw).toBe(bundle.Server)
		expect(function()
			Scribe.GetLeaderboardSnapshot()
		end).never.toThrow()
	end)
end)

describe("requiring the data module in a task", function()
	-- selene: allow(incorrect_standard_library_use)
	local function counted(): ({ [string]: number }, () -> ())
		local counts = { Spawn = 0, Defer = 0, Delay = 0, BindToClose = 0 }
		local realBind = game.BindToClose
		Sched.Install({
			Spawn = function(fn, ...)
				counts.Spawn += 1
				return task.spawn(fn, ...)
			end,
			Defer = function(fn, ...)
				counts.Defer += 1
				return task.defer(fn, ...)
			end,
		})
		Clock.Install({
			Delay = function(seconds, fn, ...)
				counts.Delay += 1
				return task.delay(seconds, fn, ...)
			end,
		})
		game.BindToClose = function(...)
			counts.BindToClose += 1
			return realBind(...)
		end
		return counts, function()
			Sched.Reset()
			Clock.Reset()
			game.BindToClose = realBind
		end
	end

	local function handlers(signal: any): number
		local n = 0
		for _ in signal._handlers do
			n += 1
		end
		return n
	end

	it("starts no thread, binds nothing to close, connects no Players signal and writes nothing", function()
		local fake = FakeProfileStore.new()
		local added = handlers(Players.PlayerAdded)
		local removing = handlers(Players.PlayerRemoving)
		local transport = ReplicatedStorage:FindFirstChild("ScribeTransport")
		local snapshot = #Scribe.GetLeaderboardSnapshot()
		local counts, restore = counted()
		local ok, err = pcall(taskBundle, fake, {
			Leaderboards = { Coins = { Stat = "Coins", Period = "Daily" } },
		})
		restore()
		if not ok then
			error(err, 0)
		end
		expect(`spawn={counts.Spawn} defer={counts.Defer} delay={counts.Delay} close={counts.BindToClose}`).toBe(
			"spawn=0 defer=0 delay=0 close=0"
		)
		expect(handlers(Players.PlayerAdded)).toBe(added)
		expect(handlers(Players.PlayerRemoving)).toBe(removing)
		expect(ReplicatedStorage:FindFirstChild("ScribeTransport")).toBe(transport)
		expect(#Scribe.GetLeaderboardSnapshot()).toBe(snapshot)
		expect(next(fake.Persisted)).toBe(nil)
		expect(next(fake.Mailboxes)).toBe(nil)
		expect(next(fake.SaveCounts)).toBe(nil)
	end)

	it("returns from Scribe(options) without yielding", function()
		local thread = coroutine.create(taskBundle)
		local ok, bundle = coroutine.resume(thread, FakeProfileStore.new(), {
			Leaderboards = { Coins = { Stat = "Coins", Period = "Daily" } },
		})
		expect(ok or tostring(bundle)).toBe(true)
		expect(coroutine.status(thread)).toBe("dead")
		expect(type(bundle.Server.GetOffline)).toBe("function")
	end)

	it("builds no transport, replication, command, monetization, timed or exchange layer", function()
		local compiled = Template.Compile(template(), {})
		local Data, ctx = Server.buildOffline(options(FakeProfileStore.new()), compiled)
		table.insert(stoppers, Data.Stop)
		local built = {}
		for _, name in
			{ "Transport", "Replication", "Commands", "Monetization", "Timed", "Exchanges", "ServerStore", "Analytics" }
		do
			if ctx[name] ~= nil then
				table.insert(built, name)
			end
		end
		expect(table.concat(built, ",")).toBe("")
		local workers = ctx.Leaderboards.Workers()
		expect(`pacer={workers.Pacer} refresh={workers.Refresh}`).toBe("pacer=false refresh=false")
	end)
end)

describe("offline operations against stored profiles", function()
	it("reads a stored profile with its reserved root, and nil for a missing one", function()
		local fake = FakeProfileStore.new()
		seed(liveServer(fake), 5101, 40)
		local server = taskBundle(fake).Server
		local data = server.GetOffline(5101)
		expect(data).never.toBeNil()
		expect(data.Coins).toBe(40)
		expect(type(data[Template.RESERVED_ROOT])).toBe("table")
		expect(server.GetOffline(5199)).toBe(nil)
	end)

	it("lists versions and reads one back", function()
		local fake = FakeProfileStore.new()
		local live = liveServer(fake)
		seed(live, 5102, 11)
		seed(live, 5102, 22)
		local server = taskBundle(fake).Server
		local versions = server.ListVersions(5102, 25)
		expect(#versions >= 2).toBe(true)
		expect(type(versions[1].VersionId)).toBe("string")
		expect(type(versions[1].CreatedAt)).toBe("number")
		local coins = {}
		for _, version in versions do
			local data = server.GetVersion(5102, version.VersionId)
			table.insert(coins, data and data.Coins)
		end
		expect(table.find(coins, 11) ~= nil and table.find(coins, 22) ~= nil).toBe(true)
	end)

	it("writes a valid change and refuses a template break with findings", function()
		local fake = FakeProfileStore.new()
		seed(liveServer(fake), 5103, 10)
		local server = taskBundle(fake).Server

		local ok, reason = server.UpdateOffline(5103, function(data)
			data.Coins = 75
		end, { Validate = true })
		expect(`{ok} {tostring(reason)}`).toBe("true nil")
		expect(server.GetOffline(5103).Coins).toBe(75)

		local refused, why, findings = server.UpdateOffline(5103, function(data)
			data.Coins = -5
		end, { Validate = true })
		expect(refused).toBe(false)
		expect(type(why)).toBe("string")
		expect(type(findings)).toBe("table")
		local finding = findings[1]
		expect(table.concat(finding.Path, ".")).toBe("Coins")
		expect(type(finding.Kind)).toBe("string")
		expect(type(finding.Detail)).toBe("string")
		expect(server.GetOffline(5103).Coins).toBe(75)
	end)

	it("refuses a profile a live server holds, before the callback runs", function()
		local fake = FakeProfileStore.new()
		local live = liveServer(fake)
		seed(live, 5104, 8)
		local player = live.Join(5104)
		live.Data.Flush(player)
		local server = taskBundle(fake).Server
		local ran = false
		local ok, reason = server.UpdateOffline(5104, function(data)
			ran = true
			data.Coins = 1
		end, { Validate = true })
		expect(`{ok} {reason} ran={ran}`).toBe(`false {LIVE_ELSEWHERE} ran=false`)
	end)

	it("writes nothing when the callback raises", function()
		local fake = FakeProfileStore.new()
		seed(liveServer(fake), 5105, 30)
		local server = taskBundle(fake).Server
		local before = fake.Meta["Default/PLAYER_5105"].WriteIndex
		local ok = server.UpdateOffline(5105, function(data)
			data.Coins = 999
			error("callback failed")
		end, { Validate = true })
		expect(ok).toBe(false)
		expect(server.GetOffline(5105).Coins).toBe(30)
		expect(fake.Meta["Default/PLAYER_5105"].WriteIndex).toBe(before)
	end)

	it("commits a message that a live server's OnMessage receives", function()
		local fake = FakeProfileStore.new()
		local live = liveServer(fake)
		local player = live.Join(5106)
		local received = {}
		live.Data.OnMessage:Connect(function(who, message)
			table.insert(received, { UserId = who.UserId, Message = message })
		end)
		local server = taskBundle(fake).Server
		local grant = {
			Kind = "steward.grant",
			Id = "0123456789abcdef0123456789abcdef",
			Add = { { Path = { "Coins" }, Amount = 5 } },
		}
		expect(server.SendMessage(5106, grant)).toBe(true)
		live.Data.Flush(player)
		expect(#received).toBe(1)
		expect(received[1].UserId).toBe(5106)
		expect(received[1].Message.Kind).toBe("steward.grant")
		expect(received[1].Message.Id).toBe(grant.Id)
		expect(received[1].Message.Add[1].Amount).toBe(5)
	end)

	it("restores, exports and erases (twice) exactly as a live server does", function()
		local fake = FakeProfileStore.new()
		local live = liveServer(fake)
		-- Give both profiles the same version history.
		for _, userId in { 5107, 5108 } do
			seed(live, userId, 1)
			seed(live, userId, 2)
		end
		local server = taskBundle(fake).Server
		local sides = { { Data = server, UserId = 5107 }, { Data = live.Data, UserId = 5108 } }
		local answers = {}
		for _, side in sides do
			local data, userId = side.Data, side.UserId
			local oldest = data.ListVersions(userId, 25)
			local target
			for _, version in oldest do
				local snapshot = data.GetVersion(userId, version.VersionId)
				if snapshot and snapshot.Coins == 1 then
					target = version.VersionId
					break
				end
			end
			local restored, restoreWhy = data.RestoreVersion(userId, target)
			local coinsAfterRestore = data.GetOffline(userId).Coins
			local exported = data.Export(userId)
			local decoded = HttpService:JSONDecode(exported)
			local erased, eraseWhy = data.Erase(userId)
			local again, againWhy = data.Erase(userId)
			table.insert(
				answers,
				`restore={restored},{tostring(restoreWhy)} coins={coinsAfterRestore} export={decoded.Coins} `
					.. `erase={erased},{tostring(eraseWhy)} again={again},{tostring(againWhy)} `
					.. `gone={data.GetOffline(userId) == nil} export2={data.Export(userId) == nil}`
			)
		end
		expect(answers[1]).toBe(answers[2])
		expect(answers[1]).toBe(
			"restore=true,nil coins=1 export=1 erase=true,nil again=true,nil gone=true export2=true"
		)
	end)

	it("answers GetLeaderboardResetIn from the config, without the boards running", function()
		local server = taskBundle(FakeProfileStore.new(), {
			Mode = "Mock",
			Leaderboards = {
				Today = { Stat = "Coins", Period = "Daily" },
				Ever = { Stat = "Level" },
			},
		}).Server
		local resetIn = server.GetLeaderboardResetIn("Today")
		expect(type(resetIn) == "number" and resetIn > 0 and resetIn <= 86400).toBe(true)
		expect(server.GetLeaderboardResetIn("Ever")).toBe(nil)
		expect(server.GetLeaderboardResetIn("Missing")).toBe(nil)
	end)

	it("sweeps leaderboard stores on erase without the boards running", function()
		local fake = FakeProfileStore.new()
		seed(liveServer(fake), 5109, 9)
		local compiled = Template.Compile(template(), {})
		local opts = options(fake, {
			Mode = "Mock",
			Leaderboards = { Today = { Stat = "Coins", Period = "Daily" }, Ever = { Stat = "Level" } },
		})
		local Data, ctx = Server.buildOffline(opts, compiled)
		table.insert(stoppers, Data.Stop)
		local today = ctx.Leaderboards.MockStoreFor("Today")
		local ever = ctx.Leaderboards.MockStoreFor("Ever")
		today:SetAsync("5109", 9)
		ever:SetAsync("5109", 1)
		ever:SetAsync("5110", 3)
		local ok, reason = Data.Erase(5109)
		expect(`{ok} {tostring(reason)}`).toBe("true nil")
		local function keys(store): string
			local out = {}
			for _, item in store:GetSortedAsync(false, 100):GetCurrentPage() do
				table.insert(out, item.key)
			end
			table.sort(out)
			return table.concat(out, ",")
		end
		expect(`today=[{keys(today)}] ever=[{keys(ever)}]`).toBe("today=[] ever=[5110]")
		expect(Data.GetOffline(5109)).toBe(nil)
	end)
end)

describe("NoSave and Mock in a task", function()
	local function script(data: any, userId: number): string
		local updated, updateWhy = data.UpdateOffline(userId, function(d)
			d.Coins = 4
		end, { Validate = true })
		local sent = data.SendMessage(userId, { Kind = "probe" })
		local versions = data.ListVersions(userId, 25)
		local restored, restoreWhy = data.RestoreVersion(userId, if versions[1] then versions[1].VersionId else "none")
		local erased, eraseWhy = data.Erase(userId)
		return `update={updated},{tostring(updateWhy)} send={sent} restore={restored},{tostring(restoreWhy)} `
			.. `erase={erased},{tostring(eraseWhy)} read={data.GetOffline(userId) ~= nil}`
	end

	for _, mode in { "NoSave", "Mock" } do
		it(`{mode} answers exactly as a live server in {mode}`, function()
			local fake = FakeProfileStore.new()
			local seeder = liveServer(fake)
			seed(seeder, 5201, 3)
			seed(seeder, 5202, 3)
			local live = liveServer(fake, { Mode = mode })
			local server = taskBundle(fake, { Mode = mode }).Server
			expect(script(server, 5201)).toBe(script(live.Data, 5202))
		end)
	end
end)

describe("Describe", function()
	it("returns the documented shape, and JSONEncode accepts it", function()
		local server = taskBundle(FakeProfileStore.new(), {
			Mode = "Mock",
			ProfileKeyPrefix = "P_",
			Migrations = {
				[2] = function() end,
				[3] = function() end,
			},
			Leaderboards = {
				Today = { Stat = "Coins", Period = "Daily", Mode = "Peak" },
				Ever = { Stat = "Level" },
				Rich = { Stat = "Score", SigFigs = 9 },
				Room = { Stat = "Level", Scope = "Server" },
			},
		}).Server
		local description = server.Describe()
		expect(unsafeAt(description, "Describe")).toBe(nil)
		expect(type(HttpService:JSONEncode(description))).toBe("string")

		expect(description.Format).toBe(1)
		expect(description.Scribe).toBe(Version)
		expect(`{description.Store.Name}|{description.Store.KeyPrefix}|{description.Store.Mode}`).toBe(
			"Default|P_|Mock"
		)
		expect(description.SchemaVersion).toBe(3)
		expect(type(description.TemplateHash)).toBe("number")
		expect(table.concat(description.Reserved, ",")).toBe("_Scribe,_ScribeSession")
		for _, field in description.Fields do
			expect(field.Path[1] ~= "_Scribe" and field.Path[1] ~= "_ScribeSession").toBe(true)
		end

		local coins = fieldAt(description, "Coins")
		expect(`{coins.Kind} {coins.Type} {coins.Min} {coins.Max} {coins.Default} {coins.Persist} {coins.Visibility}`).toBe(
			"leaf int 0 1000000 0 true Replicated"
		)
		local spawn = fieldAt(description, "Spawn")
		expect(`{spawn.Type} {spawn.Datatype} {spawn.Packed} {spawn.DefaultOmitted} {spawn.Default}`).toBe(
			"datatype Vector3 true true nil"
		)
		local score = fieldAt(description, "Score")
		expect(`{score.Type} {score.Packed} {type(score.Default)}`).toBe("big true table")
		local team = fieldAt(description, "Team")
		expect(`{table.concat(team.Members, ",")} {team.Default}`).toBe("Red,Blue Red")
		local badges = fieldAt(description, "Badges")
		expect(`{badges.Kind} {badges.Type} {table.concat(badges.Members, ",")} {#badges.Default}`).toBe(
			"table flags Early,Beta 0"
		)
		local inventory = fieldAt(description, "Inventory")
		expect(`{inventory.Container} {inventory.MaxItems} {#inventory.Default}`).toBe("Array 50 0")
		local element = fieldAt(description, "Inventory.[]")
		expect(`{element.Kind} {element.Closed} {element.Default}`).toBe("table true nil")
		local count = fieldAt(description, "Inventory.[].Count")
		expect(`{count.Type} {count.Min} {count.Default}`).toBe("int 1 1")
		local owned = fieldAt(description, "Owned")
		expect(`{owned.Container} {owned.KeyType}`).toBe("Dict integer")
		local settings = fieldAt(description, "Settings")
		expect(`{settings.Kind} {settings.Default} {settings.DefaultOmitted}`).toBe("table nil nil")
		expect(fieldAt(description, "Settings.Music").Default).toBe(true)
		local nick = fieldAt(description, "Nick")
		expect(`{nick.Nullable} {nick.Default} {nick.DefaultOmitted}`).toBe("true nil nil")
		expect(fieldAt(description, "Secret.Flagged").Visibility).toBe("ServerOnly")
		local runtime = fieldAt(description, "Runtime")
		expect(`{runtime.Persist}`).toBe("nil")
		local double = fieldAt(description, "Double")
		expect(`{double.Derived} {double.Persist} {double.Default}`).toBe("true nil nil")
		local seedField = fieldAt(description, "Seed")
		expect(`{seedField.Dynamic} {seedField.DefaultOmitted} {seedField.Default}`).toBe("true true nil")

		local boards = {}
		for _, board in description.Boards do
			table.insert(
				boards,
				`{board.Name}:{board.Scope}:{board.Period}:{tostring(board.Mode)}:{tostring(board.Big)}:`
					.. `{tostring(board.SigFigs)}:{tostring(board.StoreName)}:{tostring(board.Store)}`
			)
		end
		local today = description.Boards[4]
		expect(today.Name).toBe("Today")
		local day = today.PeriodIndex
		expect(type(day)).toBe("number")
		expect(table.concat(boards, "\n")).toBe(table.concat({
			"Ever:Global:AllTime:nil:nil:nil:LB_Ever:LB_Ever",
			"Rich:Global:AllTime:nil:true:9:LB_Rich_big9:LB_Rich_big9",
			"Room:Server:AllTime:nil:nil:nil:nil:nil",
			`Today:Global:Daily:Peak:nil:nil:LB_Today:LB_Today_d{day}`,
		}, "\n"))
	end)

	it("answers the same in a task as on a live server, and a fresh table each call", function()
		local fake = FakeProfileStore.new()
		local live = liveServer(fake, { Mode = "Mock" })
		local server = taskBundle(fake, { Mode = "Mock" }).Server
		local fromTask = HttpService:JSONEncode(server.Describe())
		local fromLive = HttpService:JSONEncode(live.Data.Describe())
		expect(fromTask).toBe(fromLive)
		local first = server.Describe()
		first.Fields[1].Path[1] = "changed"
		expect(server.Describe().Fields[1].Path[1] ~= "changed").toBe(true)
	end)

	it("costs about 120 bytes of JSON per bounded field", function()
		local big = {}
		for i = 1, 2000 do
			big[`Field{i}`] = Scribe.Int(0, { Min = 0, Max = 100 })
		end
		local server = taskBundle(FakeProfileStore.new(), { Template = big }).Server
		local perField = #HttpService:JSONEncode(server.Describe()) / 2000
		expect(perField > 80 and perField < 130).toBe(true)
	end)
end)
