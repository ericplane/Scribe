--!strict
-- Client assembly: local mirror tree, Hello/Init handshake, diff application,
-- command RPC, leaderboard/status/shared mirrors, and the edit-mode fallback.

local RunService = game:GetService("RunService")

local Internal = script.Parent.Internal
local Util = require(Internal.Util)
local Node = require(Internal.Node)
local Wire = require(Internal.Wire)
local Template = require(Internal.Template)
local TransportModule = require(Internal.Transport)
local DerivedModule = require(Internal.Derived)
local Version = require(Internal.Version)
local Log = require(Internal.Log)
local Metrics = require(Internal.Metrics)
local Health = require(Internal.Health)
local Signal = require(Internal.Signal)
local Clock = require(script.Parent.Internal.Clock)
local Rng = require(script.Parent.Internal.Rng)
local Sched = require(Internal.Sched)
local Runtime = require(Internal.Runtime)
local Defaults = require(Internal.Defaults)
-- For RequestFailed only: the identity Request appends to its own refusals.
local Types = require(script.Parent.Types)

-- Request names are the client's to choose, so the named series are capped.
local MAX_TIMEOUT_SERIES = 32
local timeoutSeries: { [string]: true } = {}
local timeoutSeriesCount = 0

local function timeoutMetric(name: string): string
	local key = `RequestTimeouts:{name}`
	if timeoutSeries[key] then
		return key
	end
	if timeoutSeriesCount >= MAX_TIMEOUT_SERIES then
		return "RequestTimeouts:Other"
	end
	timeoutSeries[key] = true
	timeoutSeriesCount += 1
	return key
end

local Client = {}

-- Test seam: Players.LocalPlayer is read-only in Studio.
local localPlayerProbe: (() -> any)? = nil

function Client.SetLocalPlayerProbe(fn: (() -> any)?)
	localPlayerProbe = fn
end

local function readLocalPlayer(): any
	if localPlayerProbe ~= nil then
		return localPlayerProbe()
	end
	return (game:GetService("Players") :: any).LocalPlayer
end

local ID_TO_STATUS: { [number]: string } = { [0] = "Healthy", [1] = "Degraded", [2] = "Outage" }

-- The placeholder a request slot carries until it is settled. Frozen and shared
-- because it is never read or written; one allocation for the whole module.
local NO_RESULTS: { any } = table.freeze({} :: { any })

-- Applies a decoded op to a plain table (other players' Shared mirrors).
local function applyPlainOp(root: { [any]: any }, op: Wire.Op)
	local container: any = root
	for i = 1, #op.Path - 1 do
		local segment = op.Path[i]
		local nextContainer = container[segment]
		if type(nextContainer) ~= "table" then
			if op.Kind == "Remove" then
				return -- array removals always ship alongside their creating Insert
			end
			-- Materialize intermediates for Set and Clear too: a missing parent means
			-- its creating op was coalesced away in the same flush while the server
			-- still holds the container, so creating it here keeps existence parity.
			nextContainer = {}
			container[segment] = nextContainer
		end
		container = nextContainer
	end
	local key = op.Path[#op.Path]
	if op.Kind == "Set" then
		container[key] = op.Value
	elseif op.Kind == "Insert" then
		local arr = container[key]
		if type(arr) ~= "table" then
			arr = {}
			container[key] = arr
		end
		table.insert(arr, math.clamp(op.Index or #arr + 1, 1, #arr + 1), op.Value)
	elseif op.Kind == "Remove" then
		local arr = container[key]
		if type(arr) == "table" and #arr > 0 then
			table.remove(arr, math.clamp(op.Index or #arr, 1, #arr))
		end
	elseif op.Kind == "Clear" then
		local value = container[key]
		if type(value) == "table" then
			table.clear(value)
		else
			-- A Clear only emits for a container that existed server-side, so if
			-- its creating op was coalesced away, materialize the cleared {}.
			container[key] = {}
		end
	end
end

function Client.new(options: any, compiled: Template.Compiled): any
	-- Test seams: patching RunService itself is illegal on a real service Instance,
	-- so without these nothing needing edit mode or the Studio hook runs in Studio.
	local isRunning = if options.IsRunning ~= nil then options.IsRunning == true else Runtime.Read().IsRunning
	local devMode = if options.DevMode ~= nil then options.DevMode == true else RunService:IsStudio()
	local editMode = not isRunning

	if options.LogLevel then
		Log.SetLevel(options.LogLevel)
	end
	if options.LogRingLevel then
		Log.SetRingLevel(options.LogRingLevel)
	end
	if options.LogRingSize ~= nil then
		Log.SetRingSize(options.LogRingSize)
	end

	local mirror: { [string]: any } = Template.BuildDefaults(compiled, "Client")
	local loaded = editMode
	local stopped = false
	local loadedSignal = Signal.new()
	-- Suppress overlapping button requests; the server tracks the open dialog.
	local purchaseRequestPending = false

	local tree = Node.NewTree({
		-- Decoding, defaults and Shared mirrors still use the full compile.
		Compiled = if editMode then compiled else Template.ClientView(compiled),
		Stores = { Persist = mirror, Session = mirror },
		IsServer = false,
		Label = "LocalPlayer",
		OnOp = nil, -- client writes are local-only
		OnAnomaly = nil,
		BoundsPolicy = options.BoundsPolicy or "Clamp",
		DevMode = devMode,
		TimedHooks = {
			-- Clients read deadlines; only the server can change them.
			SetTimed = function()
				error("Scribe: SetTimed is server-only", 3)
			end,
			ExtendTimed = function()
				error("Scribe: ExtendTimed is server-only", 3)
			end,
			Active = function(accessor: any): (boolean, number?)
				local schema = Node.SchemaOf(accessor)
				if editMode or not schema or schema.Visibility == "ServerOnly" then
					return false, nil
				end
				local session = mirror[Template.SESSION_ROOT]
				local timers = if session then session.Timed else nil
				local expiry = if timers then timers[tostring(schema.Id)] else nil
				if type(expiry) ~= "number" or expiry ~= expiry or math.abs(expiry) == math.huge then
					return false, nil
				end
				local remaining = expiry - Clock.ServerNow()
				return remaining > 0, if remaining > 0 then remaining else nil
			end,
		},
		OnEconomy = nil,
		LogError = function(message)
			Log.Error("Lifecycle", "LISTENER_ERROR", message, {})
		end,
		OnDerivedIssue = function(code, field, detail)
			-- A mismatch means the server computed a different value than this realm,
			-- so the compute function is impure. The server's value wins.
			local report: typeof(Log.Warn) = if code == "DERIVED_MISMATCH" then Log.Warn else Log.Error
			report("Derived", code :: any, `"{field}": {detail}`, { Field = field })
		end,
	})

	local sharedMirrors: { [number]: { [string]: any } } = {}
	-- Derived fields another player's mirror has to compute for itself.
	local function isSharedLocalDerived(node: any): boolean
		return node.Visibility == "Shared" and not node.Derived.Transmit
	end
	local leaderboardCache: { [string]: { Entries: { any }, MyRank: number?, MyScore: number? } } = {}
	local mockCommands: { [string]: (...any) -> ...any } = {}
	local mockLeaderboards: { [string]: { any } } = {}

	local OnServiceStatus = Signal.new()
	local OnSharedChanged = Signal.new()
	local OnOwnershipChanged = Signal.new()
	local OnLeaderboard = Signal.new()

	local transport: any = nil
	-- One in-flight Client.Request. The slot carries the answer, not the resumption:
	-- Sched.Resume is task.spawn, so a synchronous loopback can settle the slot from
	-- inside the send while the requester is still running, and resuming a running
	-- thread raises.
	--   Parked   written only by the requester either side of its yield, so never true
	--            while it runs. coroutine.status is no substitute: a transport that
	--            yields inside SendToServer would misdeliver the reply.
	--   Settled  an answer has been claimed. The reply, the timeout and a throwing send
	--            race for it; first wins. Results carries an explicit Count because a
	--            handler may return nils and `#` on a table with a hole is undefined.
	type RequestSlot = {
		Correlation: number,
		Thread: thread,
		Parked: boolean,
		Settled: boolean,
		Results: { any },
		Count: number,
	}
	local requestWaiters: { [number]: RequestSlot } = {}
	local nextCorrelation = 0

	-- The one place a request is answered and the one place a slot leaves the map, so
	-- the "exactly one winner" rule is a single guard. Nothing after it yields.
	local function settleRequest(slot: RequestSlot, results: { any }, count: number)
		if slot.Settled then
			return
		end
		slot.Settled = true
		slot.Results = results
		slot.Count = count
		-- Cleared by identity, never by presence: correlations wrap at 2^32, so a dead
		-- request's timer must not evict the slot that inherited its number.
		if requestWaiters[slot.Correlation] == slot then
			requestWaiters[slot.Correlation] = nil
		end
		-- No values passed: the requester reads the slot, so a resumed request and one
		-- answered before it yielded cannot disagree about arity.
		if slot.Parked then
			Sched.Resume(slot.Thread)
		end
	end

	local function waitForLoaded()
		while not loaded do
			loadedSignal:Wait()
		end
	end

	-- Frame handling ------------------------------------------------------------------

	local helloSendFailLogged = false
	local function sendHello()
		if not transport then
			return
		end
		local w = Wire.NewWriter(8)
		Wire.U8(w, Wire.Frames.Hello)
		Wire.U32(w, compiled.Hash % 4294967296)
		Wire.U8(w, Wire.PROTOCOL_VERSION)
		local ok, err = pcall(function()
			transport:SendToServer(Wire.Finish(w))
		end)
		-- A dropped Hello leaves the client stuck at defaults, so surface the send error
		-- once instead of retrying silently. A sandboxed calling thread fails here.
		if not ok and not helloSendFailLogged then
			helloSendFailLogged = true
			Log.Warn("Transport", "SEND_FAIL", `client could not send its Hello handshake: {tostring(err)}`, {})
		end
	end

	local function applyInit(reader: Wire.Reader)
		local ops = Wire.DecodeOps(reader, compiled)
		-- The snapshot supersedes local state: reset to defaults, then apply.
		local defaults = Template.BuildDefaults(compiled, "Client")
		-- Reset and apply inside ReplayFire so a re-Init's Changed listeners see their
		-- true pre-snapshot value as `old`; ReplayFire snapshots olds before the closure,
		-- so resetting outside it makes every `old` the default.
		tree:ReplayFire(function()
			table.clear(mirror)
			for key, value in defaults do
				mirror[key] = value
			end
			for _, op in ops do
				tree:ApplyOp(op)
			end
		end)
		-- Foreign mirrors are superseded too. sendInit re-sends a SharedInit for every
		-- player still on the server right after this frame, so what does not come back
		-- is what left; the only way a client that missed a SharedGone drops that ghost.
		-- Cleared silently: a player who left and one whose SharedInit is a frame away
		-- are indistinguishable here, so firing would report everyone gone and then back.
		table.clear(sharedMirrors)
		if not loaded then
			loaded = true
			loadedSignal:Fire()
		end
		Log.Debug("Replication", "INIT_APPLIED", "initial snapshot applied", {})
	end

	-- Fragment reassembly ------------------------------------------------------
	--
	-- The server splits any frame larger than its MaxOutboundBytes; everything below
	-- this point sees only whole logical frames, so a snapshot still lands in one
	-- ReplayFire. Not a security boundary: only the server can raise OnClientEvent on
	-- the Down remote, which is also why the decoder below has no object budget. The
	-- ceiling only stops a corrupted length field becoming a huge allocation.
	local MAX_REASSEMBLY_BYTES = 64 * 1024 * 1024
	local fragBuf: buffer? = nil
	local fragSeq, fragTotal, fragWritten, fragExpected = -1, 0, 0, 0
	-- Set whenever a fragment lands, cleared by the handshake retry loop: a Hello sent
	-- mid-snapshot makes the server throw it away and re-encode the whole profile.
	local fragProgress = false

	local function resetFragments()
		fragBuf, fragSeq, fragTotal, fragWritten, fragExpected = nil, -1, 0, 0, 0
	end

	-- Refusals are counted, not just dropped: a gap, a replayed piece or a forged
	-- length is otherwise indistinguishable from an unfinished frame.
	local function refuseFragment(reason: string): buffer?
		resetFragments()
		Metrics.Add("FragmentsRefused")
		Log.Debug("Replication", "FRAGMENT_REFUSED", reason, {})
		return nil
	end

	local function acceptFragment(bytes: buffer): buffer?
		local size = buffer.len(bytes)
		if size < Wire.FRAGMENT_HEADER then
			return refuseFragment("fragment shorter than its header")
		end
		local seq = buffer.readu16(bytes, 1)
		local declared = buffer.readu32(bytes, 3)
		local index = buffer.readu16(bytes, 7)
		local payload = size - Wire.FRAGMENT_HEADER
		if index == 0 then
			resetFragments()
			if declared == 0 or payload == 0 then
				return refuseFragment("empty fragment")
			end
			if declared > MAX_REASSEMBLY_BYTES then
				return refuseFragment("declared length is not a plausible frame")
			end
			fragBuf, fragSeq, fragTotal, fragWritten, fragExpected = buffer.create(declared), seq, declared, 0, 0
		end
		local dest = fragBuf
		if dest == nil then
			-- Not an error and deliberately not counted: a fragment arriving with
			-- nothing in flight is the tail of a frame whose head was lost.
			return nil
		end
		if seq ~= fragSeq or index ~= fragExpected or declared ~= fragTotal or payload == 0 then
			return refuseFragment("fragment does not continue the frame in progress")
		end
		if fragWritten + payload > fragTotal then
			return refuseFragment("fragment overruns the declared length")
		end
		buffer.copy(dest, fragWritten, bytes, Wire.FRAGMENT_HEADER, payload)
		fragWritten += payload
		fragExpected += 1
		fragProgress = true
		if fragWritten < fragTotal then
			return nil
		end
		resetFragments()
		-- A reassembled frame is never itself a fragment; refusing it stops a malformed
		-- stream re-entering the dispatcher without bound.
		if buffer.readu8(dest, 0) == Wire.Frames.Fragment then
			return refuseFragment("reassembled frame is itself a fragment")
		end
		Metrics.Add("FramesReassembled")
		return dest
	end

	local function handleFrame(bytes: buffer)
		local reader = Wire.NewReader(bytes)
		local frameType = Wire.RU8(reader)

		if frameType == Wire.Frames.Fragment then
			local whole = acceptFragment(bytes)
			if whole ~= nil then
				handleFrame(whole)
			end
			return
		end

		-- The apply timers include the listeners a frame fires: what the update costs the device.
		if frameType == Wire.Frames.Init then
			local startedAt = Clock.Monotonic()
			applyInit(reader)
			Metrics.Observe("InitApplyDuration", Clock.Monotonic() - startedAt)
		elseif frameType == Wire.Frames.Diff then
			if not loaded then
				-- Op before Init is a protocol error: request a re-Init.
				Log.Warn("Replication", "OP_BEFORE_INIT", "diff arrived before Init; requesting re-Init", {})
				sendHello()
				return
			end
			local startedAt = Clock.Monotonic()
			local ops = Wire.DecodeOps(reader, compiled)
			-- Apply deadlines before values, keeping the whole frame in one batch.
			local ordered: { Wire.Op }? = nil
			for _, op in ops do
				if op.Path[1] == Template.SESSION_ROOT and op.Path[2] == "Timed" then
					if ordered == nil then
						ordered = table.create(#ops)
					end
					table.insert(ordered, op)
				end
			end
			if ordered ~= nil then
				for _, op in ops do
					if op.Path[1] ~= Template.SESSION_ROOT or op.Path[2] ~= "Timed" then
						table.insert(ordered, op)
					end
				end
				ops = ordered
			end
			tree:ApplyOps(ops)
			Metrics.Add("DiffsApplied")
			Metrics.Observe("DiffApplyDuration", Clock.Monotonic() - startedAt)
		elseif frameType == Wire.Frames.CommandReply then
			local correlation = Wire.RU32(reader)
			local ok = Wire.RU8(reader) == 1
			local count = Wire.RU8(reader)
			local results = table.create(count)
			for i = 1, count do
				results[i] = Wire.DecodeGeneric(reader)
			end
			local slot = requestWaiters[correlation]
			if slot then
				if ok then
					-- Transparent RPC: the handler's return values are the Request results,
					-- handed over by reference with the frame's own count byte.
					settleRequest(slot, results, count)
				else
					-- ok == 0: the framework refused, so results[1] is a sentinel and the
					-- appended marker is what makes that distinguishable. The count is
					-- spelled out because a malformed reply can leave results[1] nil.
					settleRequest(slot, { false, results[1], Types.RequestFailed }, 3)
				end
			end
		elseif frameType == Wire.Frames.Status then
			local status = ID_TO_STATUS[Wire.RU8(reader)] or "Healthy"
			Health.AdoptBroadcast(status :: any)
			OnServiceStatus:Fire(status)
		elseif frameType == Wire.Frames.SharedInit or frameType == Wire.Frames.SharedDiff then
			local startedAt = Clock.Monotonic()
			local userId = Wire.RF64(reader)
			local ops = Wire.DecodeOps(reader, compiled)
			local shared: { [string]: any } = sharedMirrors[userId] or {}
			if frameType == Wire.Frames.SharedInit then
				shared = {}
			end
			sharedMirrors[userId] = shared
			for _, op in ops do
				applyPlainOp(shared, op)
			end
			-- A Shared derived field the server did not send is computed per client, and
			-- a foreign mirror is a plain table with no accessor tree. Recompute before
			-- the change event so a listener never sees it without its derived fields.
			DerivedModule.EvaluateInto(compiled, shared, isSharedLocalDerived)
			-- One event per update carrying a clone of the shared data; nil is reserved
			-- for SharedGone. CloneUnpack also converts packed datatype fields back to
			-- the real datatype, so only pay for it when something is listening.
			if OnSharedChanged:HasListeners() then
				OnSharedChanged:Fire(userId, Node.CloneUnpack(compiled.Root, shared))
			end
			Metrics.Observe("SharedApplyDuration", Clock.Monotonic() - startedAt)
		elseif frameType == Wire.Frames.SharedGone then
			local userId = Wire.RF64(reader)
			sharedMirrors[userId] = nil
			OnSharedChanged:Fire(userId, nil)
		elseif frameType == Wire.Frames.Leaderboard then
			local name = Wire.RStr(reader)
			local count = Wire.RU8(reader)
			local entries = table.create(count)
			for rank = 1, count do
				local userId = Wire.RF64(reader)
				local displayName = Wire.RStr(reader)
				local score = Wire.RF64(reader)
				table.insert(entries, { Rank = rank, UserId = userId, Name = displayName, Score = score })
			end
			local cache: { Entries: { any }, MyRank: number?, MyScore: number? } =
				{ Entries = entries, MyRank = nil, MyScore = nil }
			if Wire.RU8(reader) == 1 then
				cache.MyRank = Wire.RVarint(reader)
				cache.MyScore = Wire.RF64(reader)
			end
			leaderboardCache[name] = cache
			OnLeaderboard:Fire(name, entries)
		end
	end

	-- Studio-only, opt-in; attached before the transport connects so the Init frame is captured.
	if isRunning and options.StudioHook == true and (options.IsClient == true or RunService:IsClient()) then
		local hookOk, hookErr = pcall(function()
			(require(script.DebugHook) :: any).Attach({
				Compiled = compiled,
				Mirror = mirror,
				Tree = tree,
				IsLoaded = function()
					return loaded
				end,
			})
		end)
		if not hookOk then
			Log.Warn("Lifecycle", "DEBUG_HOOK_FAIL", tostring(hookErr), {})
		end
	end

	if isRunning then
		Sched.Spawn(function()
			local resolved = TransportModule.Resolve(options.Transport, options.TransportChannel)
			transport = resolved
			resolved:ListenClient(function(bytes: buffer)
				local ok, err = pcall(handleFrame :: any, bytes)
				if not ok then
					Log.Warn("Transport", "MALFORMED_FRAME", tostring(err), {})
				end
			end)
			-- Hello retries cover server-side races and adapters that connect late.
			sendHello()
			local delaySeconds = 2
			while not loaded do
				-- The retry delay only. The first sendHello stays immediate: delaying it
				-- would slow every ordinary join to fix a problem only a mass rejoin has.
				Clock.Wait(Rng.Jitter(delaySeconds))
				if loaded or stopped then
					break
				end
				if fragProgress then
					-- A snapshot is arriving, one fragment at a time. Asking again is harmful:
					-- the server answers a Hello by re-encoding the whole profile, so a large
					-- Init would keep restarting. Clearing the flag keeps a stalled sequence
					-- from blocking retries forever.
					fragProgress = false
					delaySeconds = 2
					continue
				end
				sendHello()
				delaySeconds = math.min(delaySeconds * 1.5, 10)
			end
		end)
	end

	-- Public API -----------------------------------------------------------------------

	--[=[
		@class Client

		The client-side data API: `bundle.Client`. Read the local player's data
		through the same accessor tree as the server (`Data.Coins.Get()`,
		`Data.Coins.Observe(fn)`); those methods are documented on the [Value]
		class. Writes are **local-only** (optimistic UI). Server ops always win.
		To change data authoritatively, call a server command via [Client.Request].

		In edit mode (when `RunService:IsRunning()` is false, e.g. a storybook)
		the client skips the transport and initializes instantly to template
		defaults, so components render without a running server.
	]=]
	local Data = {} :: any

	--[=[
		@within Client
		@tag Lifecycle
		@client
		@return boolean
		Whether the first Init snapshot has arrived (non-yielding). Before this is
		true, accessor reads return template defaults. Always `true` in edit mode.
	]=]
	-- Reads snapshot readiness without yielding.
	function Data.IsReady(): boolean
		return loaded
	end

	--[=[
		@within Client
		@tag Lifecycle
		@client
		@yields
		@param timeout number?
		@return boolean
		Yields until the first Init snapshot arrives, then returns `true`. Returns
		`false` if `timeout` seconds (default 30) pass first. It never hangs. Use
		it to gate startup logic; for reactive UI prefer `Observe`/`Changed`.

		```lua
		if Data.WaitForData() then
		    showMainMenu(Data.Coins.Get())
		end
		```
	]=]
	-- Waits for the first snapshot, returning false on timeout.
	function Data.WaitForData(timeout: number?): boolean
		if loaded then
			return true
		end
		local thread = coroutine.running()
		local settled = false
		local function resume(result: boolean)
			if not settled then
				settled = true
				Sched.Resume(thread, result)
			end
		end
		local conn = loadedSignal:Connect(function()
			resume(true)
		end)
		Clock.Delay(timeout or Defaults.ClientWaitForData, function()
			resume(false)
		end)
		local result = coroutine.yield()
		conn:Disconnect()
		return result
	end

	-- The body behind Request and RequestOnce. `idemKey` is nil for a plain request
	-- and ships as an empty string, which the server reads as "no key", so a command
	-- frame has one layout. `level` keeps the arity error pointing at the caller.
	local function dispatchRequest(name: string, idemKey: string?, args: { n: number, [number]: any }, level: number)
		if editMode then
			local mock = mockCommands[name]
			if mock then
				local results
				local ok = pcall(function()
					results = table.pack(mock(table.unpack(args, 1, args.n)))
				end)
				if ok and results then
					return table.unpack(results, 1, results.n)
				end
				return false, "mock-error", Types.RequestFailed
			end
			return false, "edit-mode", Types.RequestFailed
		end
		-- Fail loud rather than clamping: dropping the extras here would run the
		-- handler with missing trailing arguments instead of the server's refusal.
		if args.n > Wire.MAX_COMMAND_ARGS then
			error(`Scribe: a command takes at most {Wire.MAX_COMMAND_ARGS} arguments (got {args.n})`, level)
		end
		-- No transport check here: waitForLoaded only returns once an Init frame arrived,
		-- which requires the transport. A nil one still surfaces as "send-failed" below.
		waitForLoaded()
		nextCorrelation = (nextCorrelation + 1) % 4294967296
		local correlation = nextCorrelation
		local w = Wire.NewWriter(64)
		Wire.U8(w, Wire.Frames.Command)
		Wire.U32(w, correlation)
		Wire.Str(w, name)
		Wire.U8(w, args.n)
		-- Ahead of the arguments, so the server can refuse an unusable key before it
		-- decodes anything attacker-sized.
		Wire.Str(w, idemKey or "")
		for i = 1, args.n do
			Wire.EncodeGeneric(w, args[i])
		end

		local slot: RequestSlot = {
			Correlation = correlation,
			Thread = coroutine.running(),
			Parked = false,
			Settled = false,
			Results = NO_RESULTS,
			Count = 0,
		}
		requestWaiters[correlation] = slot
		-- Armed before the send so the deadline covers the send itself, which matters if
		-- the spawn below ever goes. Clock.Delay cannot be cancelled, so the callback
		-- always fires and settleRequest is what makes a late one a no-op.
		Clock.Delay(options.RequestTimeout or Defaults.Request, function()
			if not slot.Settled then
				Metrics.Add("RequestTimeouts")
				Metrics.Add(timeoutMetric(name))
			end
			settleRequest(slot, { false, "timeout", Types.RequestFailed }, 3)
		end)
		-- Spawned, not deferred. Sched.Spawn runs the send immediately on this stack, so
		-- a synchronous loopback closes the round trip before this line returns and the
		-- requester never parks. A Sched.Defer would put the reply's resume inside a
		-- deferred callback, promoting the requester one re-entrancy generation per round
		-- trip until it hangs. The spawn also means a SendToServer that never returns
		-- hangs its own coroutine, so the timeout can still answer.
		local bytes = Wire.Finish(w)
		Sched.Spawn(function()
			local ok = pcall(function()
				transport:SendToServer(bytes)
			end)
			if not ok then
				-- Reached synchronously for a throwing send, so the requester is still
				-- running and this records rather than resumes.
				settleRequest(slot, { false, "send-failed", Types.RequestFailed }, 3)
			end
		end)
		-- A loop rather than an `if`, so a stray resume from outside Scribe re-parks
		-- instead of returning an unsettled slot; the timeout above always arrives.
		while not slot.Settled do
			slot.Parked = true
			coroutine.yield()
			slot.Parked = false
		end
		return table.unpack(slot.Results, 1, slot.Count)
	end

	--[=[
		@within Client
		@tag Commands
		@client
		@yields
		@param name string
		@param ... any
		@return ...any
		Calls a server command registered with [Server.Command] and returns whatever
		its handler returned. It yields until the reply arrives, and resolves
		`false, "timeout"` if none comes within `RequestTimeout`. This is the one way
		a client changes data authoritatively.

		When Scribe refuses rather than your handler, the result is `false`, one
		[Scribe.RequestReason], and [Scribe.RequestFailed] in a third slot. Test that
		third value, because a handler may return `false, "timeout"` of its own. A
		retry after a timeout runs the handler a second time, so reach for
		[Client.RequestOnce] when that is not safe. See
		[Commands & Requests](../commands.md#what-the-caller-gets-back-on-failure).
	]=]
	-- Sends a command to the server and waits for its reply.
	function Data.Request(name: string, ...: any): ...any
		return dispatchRequest(name, nil, table.pack(...), 3)
	end

	--[=[
		@within Client
		@tag Commands
		@client
		@yields
		@param name string
		@param key string
		@param ... any
		@return ...any
		Like [Client.Request], but tagged with an idempotency `key`: the server runs
		the handler at most once per key and replays its original reply, byte for
		byte, to every repeat. Use it for anything a retry must not do twice, and
		generate the key once per intent rather than once per attempt.

		The command must be registered `Idempotent = true`, and a key sent to one that
		is not, or a keyless [Client.Request] to one that is, is refused with
		`"bad-idempotency-key"`. A key must be non-empty, valid UTF-8, and at most 64
		bytes, and this call raises on your own thread rather than send one that is
		not. See
		[Running a command at most once](../commands.md#running-a-command-at-most-once).
	]=]
	-- Sends a keyed command so retries reuse the server's original result.
	function Data.RequestOnce(name: string, key: string, ...: any): ...any
		-- Rejected here rather than at the server: an unusable key is a caller mistake,
		-- and a round trip would return it looking like a genuine handler refusal.
		if type(key) ~= "string" or key == "" or #key > Wire.MAX_IDEMPOTENCY_KEY_BYTES or not utf8.len(key) then
			error(
				`Scribe: RequestOnce needs a non-empty idempotency key of at most `
					.. `{Wire.MAX_IDEMPOTENCY_KEY_BYTES} valid UTF-8 bytes`,
				2
			)
		end
		return dispatchRequest(name, key, table.pack(...), 3)
	end

	--[=[
		@within Client
		@tag Leaderboards
		@client
		@param name string
		@param limit number?
		@return { LeaderboardEntry }
		The cached top-N of a **replicated** board (`Replicate = true`), streamed
		to clients at handshake and on change. Empty for server-only boards.
	]=]
	-- Reads the replicated leaderboard cache without requesting a refresh.
	function Data.GetLeaderboard(name: string, limit: number?): { any }
		if editMode then
			local mocked = mockLeaderboards[name]
			return if mocked then Util.deepClone(mocked) else {}
		end
		local cache = leaderboardCache[name]
		if not cache then
			return {}
		end
		local out = {}
		for i = 1, math.min(limit or #cache.Entries, #cache.Entries) do
			table.insert(out, table.clone(cache.Entries[i]))
		end
		return out
	end

	--[=[
		@within Client
		@tag Leaderboards
		@client
		@param name string
		@return number?
		The local player's rank on a replicated board, or `nil` if unranked.
	]=]
	-- Finds the local player's rank in the replicated board.
	function Data.GetMyRank(name: string): number?
		local cache = leaderboardCache[name]
		return if cache then cache.MyRank else nil
	end

	--[=[
		@within Client
		@tag Leaderboards
		@client
		@prop OnLeaderboard Signal
		Fires `(boardName, entries)` whenever a replicated board updates.

		The value is a [Signal](signal.md), where `Connect`, `Once` and `Wait` are documented.
	]=]
	-- Fires when a replicated leaderboard changes.
	Data.OnLeaderboard = OnLeaderboard

	--[=[
		@within Client
		@tag Service
		@client
		@return "Healthy" | "Degraded" | "Outage"
		The replicated data-service health. Show players a "progress may save
		late" notice during a `"Degraded"`/`"Outage"`.
	]=]
	-- Reads the replicated data-service health.
	function Data.GetServiceStatus(): string
		return Health.GetStatus()
	end

	--[=[
		@within Client
		@tag Service
		@client
		@prop OnServiceStatus Signal
		Fires with the new status whenever service health changes.

		The value is a [Signal](signal.md), where `Connect`, `Once` and `Wait` are documented.
	]=]
	-- Fires when the replicated service health changes.
	Data.OnServiceStatus = OnServiceStatus

	--[=[
		@within Client
		@tag Shared Data
		@client
		@param playerOrUserId Player | number
		@return { [string]: any }?
		Reads another player's `Scribe.Shared` roots (public info replicated to
		everyone), or `nil` if not yet received.

		Never returns the **local** player's own roots: the server broadcasts a
		player's Shared data to everyone except that player, so `nil` there is
		permanent rather than pending. Read your own through the ordinary accessor.
	]=]
	-- Reads another player's replicated Shared roots.
	function Data.GetShared(playerOrUserId: Player | number): { [string]: any }?
		local userId = if typeof(playerOrUserId) == "Instance"
			then (playerOrUserId :: Player).UserId
			else playerOrUserId :: number
		local shared = sharedMirrors[userId]
		-- CloneUnpack converts packed datatype buffers (wire form) back to the real
		-- datatype; the Shared mirror has no accessor tree to do it on read.
		return if shared then Node.CloneUnpack(compiled.Root, shared) else nil
	end

	--[=[
		@within Client
		@tag Shared Data
		@client
		@prop OnSharedChanged Signal
		Fires `(userId, sharedData)` when another player's Shared data changes.

		The value is a [Signal](signal.md), where `Connect`, `Once` and `Wait` are documented.
	]=]
	-- Fires when another player's Shared data changes.
	Data.OnSharedChanged = OnSharedChanged
	--[=[
		@within Client
		@tag Ownership
		@client
		@prop OnOwnershipChanged Signal
		Fires `(key, owned, trial)` when access changes after the load baseline.
		Use [Client.ObserveOwned] for the current value of one key and later changes.

		Trial-only access reports `(true, true)`, purchase during a trial reports
		`(true, false)`, and expiry reports `(false, false)`.

		The value is a [Signal](signal.md), where `Connect`, `Once` and `Wait` are documented.
	]=]
	-- Fires for ownership changes after the initial baseline.
	Data.OnOwnershipChanged = OnOwnershipChanged

	-- Ownership: reads the replicated mirror.
	-- Client twin of the server's check. Without it a non-string key reads as "not owned"
	-- off a nil table index, so a typo is indistinguishable from a player who owns nothing.
	local function assertOwnsKey(key: any, what: string)
		if type(key) ~= "string" then
			-- 3: assertOwnsKey -> Data.<Api> -> the game code that got it wrong.
			error(`Scribe: {what}: key must be a string, got {typeof(key)}`, 3)
		end
	end

	local function ownershipFromMirror(key: string): (boolean, boolean, number?)
		local reserved = mirror[Template.RESERVED_ROOT]
		if type(reserved) == "table" and type(reserved.Perks) == "table" and reserved.Perks[key] == true then
			return true, false, nil
		end
		local session = mirror[Template.SESSION_ROOT]
		local cached = if type(session) == "table" and type(session.OwnsCache) == "table"
			then session.OwnsCache[key]
			else nil
		if type(cached) == "number" then
			return true, true, if cached > 0 then cached else nil
		end
		return cached == true, false, nil
	end

	local function ownsFromMirror(key: string): boolean
		return (ownershipFromMirror(key))
	end

	--[=[
		@within Client
		@tag Ownership
		@client
		@yields
		@param key string
		@return boolean
		Whether the local player owns a perk or pass, from the replicated mirror.
		Includes free trials. Use [Client.GetTrial] to identify trial access.
		Yields until data has loaded.
	]=]
	-- Reads mirrored ownership after the profile loads.
	function Data.Owns(key: string): boolean
		assertOwnsKey(key, "Owns")
		if not editMode then
			waitForLoaded()
		end
		return ownsFromMirror(key)
	end

	--[=[
		@within Client
		@tag Ownership
		@client
		@yields
		@param key string
		@return PassTrial?
		Waits for data to load. Returns the trial when it alone grants access,
		otherwise `nil`. A trial pass stays purchasable.

		```lua
		local trial = Data.GetTrial("DoubleCoins")
		if trial then
		    badge.Text = "Trial"
		end
		```
	]=]
	-- Reads trial-only access from the local mirror after load.
	function Data.GetTrial(key: string): { EndsAt: number? }?
		assertOwnsKey(key, "GetTrial")
		if not editMode then
			waitForLoaded()
		end
		local _, trial, trialEnds = ownershipFromMirror(key)
		return if trial then { EndsAt = trialEnds } else nil
	end

	local function ownsSyncedFromMirror(): boolean
		local session = mirror[Template.SESSION_ROOT]
		return type(session) == "table" and session.OwnsSynced == true
	end

	--[=[
		@within Client
		@tag Ownership
		@client
		@yields
		@param key string
		@param timeout number?
		@return boolean
		Like [Client.Owns], but **yields until the server has finished syncing
		ownership** (the initial async gamepass refresh, signalled by a replicated
		flag). Use it so a genuinely-owned pass is never briefly reported un-owned in
		the window right after join. Perks/gifts are already synced at load. Falls
		back to the current mirror value after `timeout` seconds (default 10).
	]=]
	-- Waits for the server's initial ownership sync before reading the mirror.
	function Data.OwnsAsync(key: string, timeout: number?): boolean
		assertOwnsKey(key, "OwnsAsync")
		if editMode then
			return ownsFromMirror(key)
		end
		waitForLoaded()
		if not ownsSyncedFromMirror() then
			local thread = coroutine.running()
			local settled = false
			local disconnect: (() -> ())? = nil
			local function wake()
				if not settled then
					settled = true
					if disconnect then
						disconnect()
					end
					Sched.Resume(thread)
				end
			end
			disconnect = tree.ReservedSession.OwnsSynced.Changed(function(v)
				if v == true then
					wake()
				end
			end) :: () -> ()
			Clock.Delay(timeout or Defaults.OwnsAsync, wake)
			-- If the flag arrived between the check and the connect, clean up and skip
			-- the yield: never task.spawn a thread that has not yielded.
			if ownsSyncedFromMirror() then
				settled = true
				if disconnect then
					disconnect()
				end
			else
				coroutine.yield()
			end
		end
		return ownsFromMirror(key)
	end

	-- Drives OnOwnershipChanged. Dedupes like ObserveOwned, but across every key the
	-- mirror holds, so a listener does not have to know keys up front.
	local ownsLast: { [string]: string? } = {}
	local ownsWatched = false
	local function scanOwnership(silent: boolean?)
		local candidates: { [string]: boolean } = {}
		local reserved = mirror[Template.RESERVED_ROOT]
		if type(reserved) == "table" and type(reserved.Perks) == "table" then
			for key in reserved.Perks do
				candidates[key] = true
			end
		end
		local session = mirror[Template.SESSION_ROOT]
		if type(session) == "table" and type(session.OwnsCache) == "table" then
			for key in session.OwnsCache do
				candidates[key] = true
			end
		end
		-- Keys that went away still need a false transition.
		for key in ownsLast do
			candidates[key] = true
		end
		for key in candidates do
			local owned, trial = ownershipFromMirror(key)
			local state = if trial then "trial" elseif owned then "owned" else nil
			if state ~= ownsLast[key] then
				ownsLast[key] = state
				if not silent then
					OnOwnershipChanged:Fire(key, owned, trial)
				end
			end
		end
	end
	-- Attached lazily on first subscribe: a game that never listens pays nothing.
	local function ensureOwnershipWatched()
		if ownsWatched or editMode then
			return
		end
		ownsWatched = true
		waitForLoaded()
		scanOwnership(true) -- baseline: current ownership is not a "change"
		-- Public reserved-root reads return copies; these handles keep live values.
		tree.Reserved.Perks.Changed(function()
			scanOwnership()
		end)
		tree.ReservedSession.OwnsCache.Changed(function()
			scanOwnership()
		end)
	end

	--[=[
		@within Client
		@tag Ownership
		@client
		@param key string
		@param callback (owned: boolean, trial: boolean) -> ()
		@return () -> ()
		Returns a disconnect function immediately. Calls `callback` with current
		ownership once data has loaded and whenever ownership changes. Buying a trial
		pass changes `(owned, trial)` from `(true, true)` to `(true, false)`.
	]=]
	-- Reports current ownership and later changes; returns a disconnect.
	function Data.ObserveOwned(key: string, callback: (owned: boolean, trial: boolean) -> ()): () -> ()
		assertOwnsKey(key, "ObserveOwned")
		local lastOwned: boolean? = nil
		local lastTrial = false
		local function push()
			local owned, trial = ownershipFromMirror(key)
			if owned ~= lastOwned or trial ~= lastTrial then
				lastOwned, lastTrial = owned, trial
				Sched.Spawn(callback, owned, trial)
			end
		end
		local disconnectPerk = tree.Reserved.Perks.Changed(push)
		local disconnectCache = tree.ReservedSession.OwnsCache.Changed(push)
		local untilLoaded: any = nil
		if loaded then
			push()
		else
			untilLoaded = loadedSignal:Once(push)
		end
		return function()
			disconnectPerk()
			disconnectCache()
			if untilLoaded then
				untilLoaded:Disconnect()
			end
		end
	end

	-- Product info --------------------------------------------------------------
	--
	-- Client-side by necessity: a live server has no player in context, so its
	-- GetProductInfoAsync answers the base catalog price, which is the one number a
	-- discounted player never pays. Studio servers DO answer personalized, so the
	-- server version tests clean and ships broken.
	--
	-- Lazy throughout: a bundle that never asks for a price pays nothing.

	-- Overridable because patching a real service Instance is illegal, the same seam
	-- as the server's UserOwnsGamePassAsync.
	local getProductInfoAsync: (assetId: number, infoType: any) -> any = options.GetProductInfoAsync
		or function(assetId: number, infoType: any): any
			local marketplace: any = game:GetService("MarketplaceService")
			return marketplace:GetProductInfoAsync(assetId, infoType)
		end
	local getPolicyInfoAsync: (player: any) -> any = options.GetPolicyInfoAsync
		or function(player: any): any
			return (game:GetService("PolicyService") :: any):GetPolicyInfoForPlayerAsync(player)
		end

	-- Distinct from nil, so an observer's first push fires while nothing is resolved.
	local UNRESOLVED: any = table.freeze({})
	local PRODUCT_ATTEMPTS = 4
	local PRODUCT_RETRY_BASE = 2

	local productAssets: { [string]: { Id: number, InfoType: any } }? = nil
	local productInfo: { [string]: any } = {}
	local productWaiters: { [string]: { { Thread: thread, Settled: boolean } } } = {}
	local productObservers: { [string]: { () -> () } } = {}
	local productQueue: { string } = {}
	local productQueued: { [string]: boolean } = {}
	local productFlushScheduled = false
	local membershipWatched = false
	local membershipConnection: any = nil

	-- Every declared pass and product, built on first use.
	local function ensureProductAssets(): { [string]: { Id: number, InfoType: any } }
		if productAssets == nil then
			local built: { [string]: { Id: number, InfoType: any } } = {}
			for passName, config in (options.Passes or {}) :: { [string]: any } do
				built[passName] = { Id = config.Id, InfoType = Enum.InfoType.GamePass }
			end
			-- The server refuses a product named like a pass, so one namespace is enough.
			for productName, config in (options.Products or {}) :: { [string]: any } do
				built[productName] = { Id = config.Id, InfoType = Enum.InfoType.Product }
			end
			productAssets = built
		end
		return productAssets :: any
	end

	-- The declared pass or product, or a raise naming the key.
	local function productAsset(name: string, api: string): { Id: number, InfoType: any }
		local asset = ensureProductAssets()[name]
		if asset == nil then
			-- 3: productAsset -> Data.<Api> -> the game code that got it wrong.
			error(`Scribe.{api}: "{tostring(name)}" is not a declared pass or product`, 3)
		end
		return asset
	end

	local function notifyProduct(name: string)
		if stopped then
			return
		end
		local observers = productObservers[name]
		if observers == nil then
			return
		end
		-- Cloned: a callback may disconnect itself, which mutates the list.
		for _, push in table.clone(observers) do
			push()
		end
	end

	local function settleProduct(name: string, info: any)
		if stopped then
			return
		end
		productQueued[name] = nil
		if info ~= nil then
			productInfo[name] = info
		end
		local waiters = productWaiters[name]
		productWaiters[name] = nil
		if waiters ~= nil then
			for _, waiter in waiters do
				-- Settled is the discriminator, not coroutine status: a caller that timed
				-- out and then parked on something else is also "suspended", and resuming
				-- it here wakes it out of an unrelated wait.
				if not waiter.Settled then
					waiter.Settled = true
					-- Directly: a wake must never travel the defer queue.
					Sched.Resume(waiter.Thread, if stopped then nil else info)
				end
			end
		end
		notifyProduct(name)
	end

	local function fetchProduct(name: string)
		local asset = if productAssets ~= nil then (productAssets :: any)[name] else nil
		if asset == nil then
			return
		end
		for attempt = 1, PRODUCT_ATTEMPTS do
			if stopped then
				return
			end
			local ok, result = pcall(getProductInfoAsync, asset.Id, asset.InfoType)
			if stopped then
				return
			end
			if ok and type(result) == "table" then
				settleProduct(name, result)
				return
			end
			if attempt == PRODUCT_ATTEMPTS then
				Log.Warn(
					"Monetization",
					"PRODUCT_INFO_FAIL",
					`could not read product info for "{name}": {tostring(result)}`,
					{ Product = name }
				)
				-- Never the base price: nil means "show a placeholder".
				settleProduct(name, nil)
				return
			end
			Log.Warn(
				"Monetization",
				"PRODUCT_INFO_THROTTLED",
				`product info for "{name}" failed, retrying ({attempt}/{PRODUCT_ATTEMPTS})`,
				{ Product = name }
			)
			Clock.Wait(Rng.Jitter(PRODUCT_RETRY_BASE * 2 ^ (attempt - 1)))
		end
	end

	local function flushProductQueue()
		productFlushScheduled = false
		if stopped then
			return
		end
		local batch = productQueue
		productQueue = {}
		-- Together on purpose: the engine only coalesces calls in flight at the same
		-- time, so one burst costs one request where N singles cost N.
		for _, name in batch do
			if stopped then
				break
			end
			Sched.Spawn(fetchProduct, name)
		end
	end

	local function enqueueProduct(name: string)
		if stopped or productInfo[name] ~= nil or productQueued[name] then
			return
		end
		productQueued[name] = true
		table.insert(productQueue, name)
		if not productFlushScheduled then
			productFlushScheduled = true
			Sched.Defer(flushProductQueue)
		end
	end

	-- Observers hear about the new value landing, not the old one being dropped, so a
	-- successful refresh does not blink the price to nil.
	local function refreshProduct(name: string?)
		if stopped then
			return
		end
		local names: { string } = {}
		if name ~= nil then
			names[1] = name
		else
			for cached in productInfo do
				table.insert(names, cached)
			end
		end
		for _, each in names do
			productInfo[each] = nil
			enqueueProduct(each)
		end
	end

	-- A Roblox Plus discount moves the price, leaving the cached one wrong for the rest
	-- of the session. Armed on first use, and one-shot: the flag flips at most once in a
	-- session. The 10% to 20% step at month three does not move it at all, which is what
	-- RefreshProductInfo is for.
	--
	-- The signal is on the PLAYER. Asking the Players service for it raises, and the
	-- pcall would swallow that into a watch that silently never fires.
	local function watchMembership()
		if stopped or membershipWatched then
			return
		end
		-- Left unarmed while there is no LocalPlayer, so the next read retries.
		membershipWatched = pcall(function()
			local localPlayer: any = readLocalPlayer()
			membershipConnection = localPlayer:GetPropertyChangedSignal("HasRobloxSubscription"):Once(function()
				refreshProduct(nil)
			end)
		end)
	end

	-- Paid random items. The server enforces; this greys the button, so unknown
	-- reads as pending.
	local POLICY_ATTEMPTS = 3
	local POLICY_RETRY_BASE = 2
	local POLICY_REARM_AFTER = 30
	local policy: any = nil
	local policyObservers: { () -> () } = {}

	local function anyPaidRandom(): boolean
		for _, config in (options.Products or {}) :: { [string]: any } do
			if config.PaidRandom == true then
				return true
			end
		end
		return false
	end

	local function notifyPolicy()
		for _, push in table.clone(policyObservers) do
			push()
		end
	end

	local function readPolicy(attempts: number)
		local mine = policy
		for attempt = 1, attempts do
			if policy ~= mine or stopped then
				return
			end
			mine.LastAttempt = Clock.Monotonic()
			local ok, info = pcall(function()
				return getPolicyInfoAsync(readLocalPlayer())
			end)
			if policy ~= mine or stopped then
				return
			end
			if ok and type(info) == "table" then
				mine.Restricted = info.ArePaidRandomItemsRestricted == true
				mine.Phase = "known"
				notifyPolicy()
				return
			end
			if attempt == attempts then
				mine.Phase = "failed"
				if not mine.Logged then
					mine.Logged = true
					Log.Warn(
						"Monetization",
						"POLICY_READ_FAIL",
						`could not read the local player's policy: {tostring(info)}; paid random items stay pending`,
						{}
					)
				end
				return
			end
			Clock.Wait(Rng.Jitter(POLICY_RETRY_BASE * 2 ^ (attempt - 1)))
		end
	end

	local function ensurePolicy(): any
		if policy == nil then
			policy = { Phase = "pending", Restricted = false, LastAttempt = 0, Logged = false }
			Sched.Spawn(readPolicy, POLICY_ATTEMPTS)
		elseif policy.Phase == "failed" and Clock.Monotonic() - policy.LastAttempt >= POLICY_REARM_AFTER then
			policy.Phase = "pending"
			Sched.Spawn(readPolicy, 1)
		end
		return policy
	end

	-- nil when the local player may buy paid random items.
	local function paidRandomState(): string?
		local current = ensurePolicy()
		if current.Phase == "known" then
			return if current.Restricted then "paid-random-restricted" else nil
		end
		return "policy-pending"
	end

	-- The same answer the server gives, from the mirror and the local policy.
	local function productStateFor(name: string): string
		if not loaded then
			return "not-loaded"
		end
		local products: any = options.Products or {}
		local passes: any = options.Passes or {}
		local config: any = products[name] or passes[name]
		if products[name] ~= nil and config.PaidRandom == true then
			local refused = paidRandomState()
			if refused ~= nil then
				return refused
			end
		end
		local ownedKey = if products[name] ~= nil then config.Grants else name
		if ownedKey ~= nil then
			local owned, trial = ownershipFromMirror(ownedKey)
			if owned and not trial then
				return "owned"
			end
		end
		return "purchasable"
	end

	--[=[
		@within Client
		@tag Monetization
		@client
		@param name string
		@return { [string]: any }?
		Marketplace info for a declared pass or product, as **this** player sees it.
		`PriceInRobux` is what they are charged, after any Roblox Plus or regional
		discount; `UserBasePriceInRobux` and `PriceDiscountDetails` are there for a
		"was 100, now 80" button.

		Returns nil until the first read lands, and starts that read. Poll it, or use
		[Client.ObserveProductInfo]. Never waits for the profile to load.

		Client-only by necessity: a live server has no player in context and reads the
		base catalog price, which is not what a discounted player pays.
	]=]
	-- Reads cached player-specific marketplace info, fetching on demand.
	function Data.GetProductInfo(name: string): { [string]: any }?
		productAsset(name, "GetProductInfo")
		if stopped then
			return nil
		end
		watchMembership()
		enqueueProduct(name)
		return productInfo[name]
	end

	--[=[
		@within Client
		@tag Monetization
		@client
		@param name string
		@return number?
		Shorthand for the `PriceInRobux` of [Client.GetProductInfo]: the Robux this
		player pays. nil until the first read lands, and starts that read.
	]=]
	-- Reads the local player's cached Robux price, or nil while loading.
	function Data.GetPrice(name: string): number?
		local info = Data.GetProductInfo(name)
		local price = if info ~= nil then info.PriceInRobux else nil
		return if type(price) == "number" then price else nil
	end

	--[=[
		@within Client
		@tag Monetization
		@client
		@param name string
		@param timeout number?
		@return { [string]: any }?
		Like [Client.GetProductInfo], but yields until the read lands. Returns nil if it
		times out (default 10s), Marketplace refused every attempt, or [Client.Stop] is called.
	]=]
	-- Waits for marketplace info, returning nil on timeout or failure.
	function Data.GetProductInfoAsync(name: string, timeout: number?): { [string]: any }?
		productAsset(name, "GetProductInfoAsync")
		if stopped then
			return nil
		end
		watchMembership()
		local cached = productInfo[name]
		if cached ~= nil then
			return cached
		end
		enqueueProduct(name)
		-- Re-checked before parking: a queue that ever resolved synchronously would
		-- leave this thread in the waiter list with nobody left to wake it.
		local resolved = productInfo[name]
		if resolved ~= nil then
			return resolved
		end
		local waiters = productWaiters[name]
		if waiters == nil then
			waiters = {}
			productWaiters[name] = waiters
		end
		local waiter = { Thread = coroutine.running(), Settled = false }
		table.insert(waiters :: { any }, waiter)
		Clock.Delay(timeout or Defaults.ProductInfo, function()
			if not waiter.Settled then
				waiter.Settled = true
				Sched.Resume(waiter.Thread, nil)
			end
		end)
		return coroutine.yield()
	end

	--[=[
		@within Client
		@tag Monetization
		@client
		@param name string
		@param timeout number?
		@return number?
		Shorthand for the `PriceInRobux` of [Client.GetProductInfoAsync]: the Robux this
		player pays. nil on timeout (default 10s), refusal, or [Client.Stop].
	]=]
	-- Waits for the local player's Robux price.
	function Data.GetPriceAsync(name: string, timeout: number?): number?
		local info = Data.GetProductInfoAsync(name, timeout)
		local price = if info ~= nil then info.PriceInRobux else nil
		return if type(price) == "number" then price else nil
	end

	--[=[
		@within Client
		@tag Monetization
		@client
		@param name string
		@param callback ({ [string]: any }?) -> ()
		@return () -> ()
		Calls `callback` with the info now (nil if it has not landed), again when it
		does, and again if the price changes. Returns a disconnect function. The
		reactive way to price a shop button.
	]=]
	-- Reports cached product info and updates; returns a disconnect.
	function Data.ObserveProductInfo(name: string, callback: ({ [string]: any }?) -> ()): () -> ()
		productAsset(name, "ObserveProductInfo")
		if stopped then
			return function() end
		end
		watchMembership()
		local last: any = UNRESOLVED
		local alive = true
		local function push()
			if not alive or stopped then
				return
			end
			local info = productInfo[name]
			if info ~= last then
				last = info
				Sched.Spawn(callback, info)
			end
		end
		local list = productObservers[name]
		if list == nil then
			list = {}
			productObservers[name] = list
		end
		table.insert(list :: { () -> () }, push)
		enqueueProduct(name)
		push()
		return function()
			alive = false
			local current = productObservers[name]
			if current ~= nil then
				local index = table.find(current, push)
				if index ~= nil then
					table.remove(current, index)
				end
			end
		end
	end

	--[=[
		@within Client
		@tag Monetization
		@client
		@param names { string }?
		Warms `names`, or every declared pass and product when omitted, as one batch.
		Optional: every read path fetches on demand anyway. Worth calling before opening
		a shop with many items, because one burst costs one request where the same reads
		trickling in frame by frame cost one each.
	]=]
	-- Warms selected product info in one batch.
	function Data.PrefetchProductInfo(names: { string }?)
		if stopped then
			return
		end
		watchMembership()
		if anyPaidRandom() then
			ensurePolicy()
		end
		if names == nil then
			for name in ensureProductAssets() do
				enqueueProduct(name)
			end
			return
		end
		-- Validated in full first, so a typo raises instead of half-warming.
		for _, name in names do
			productAsset(name, "PrefetchProductInfo")
		end
		for _, name in names do
			enqueueProduct(name)
		end
	end

	--[=[
		@within Client
		@tag Monetization
		@client
		@param name string?
		Drops the cached info for `name`, or for everything when omitted, and reads it
		again. Scribe already does this the first time the local player's
		`HasRobloxSubscription` flips; use this for any later move.
	]=]
	-- Invalidates cached marketplace info and starts fresh reads.
	function Data.RefreshProductInfo(name: string?)
		if name ~= nil then
			productAsset(name, "RefreshProductInfo")
		end
		refreshProduct(name)
	end

	--[=[
		@within Client
		@tag Monetization
		@client
		@param name string
		@return ProductState
		The state of a declared pass or product for the local player, as one
		[Scribe.ProductState] string: `"purchasable"`, `"owned"`, `"paid-random-restricted"`,
		`"policy-pending"` or `"not-loaded"`. The same answer the server's
		[Server.GetProductState] gives, computed here from the mirror and the local
		player's own policy, so a shop can grey a button without a round trip. Raises
		for a name that is not declared.
	]=]
	-- Reads the mirrored ownership and policy state for shop UI.
	function Data.GetProductState(name: string): string
		productAsset(name, "GetProductState")
		return productStateFor(name)
	end

	--[=[
		@within Client
		@tag Monetization
		@client
		@yields
		@param name string
		@return boolean
		@return string?
		@return table?
		Calls [Server.PromptPurchase] for the requesting player and returns its result.
		The server resolves the name, checks ownership and paid-random policy, and
		opens Roblox's purchase prompt. No custom command is needed.

		`true` means the prompt call succeeded, not that the player bought anything.
		Receipts and grants stay on the server. Refusals match [Server.PromptPurchase];
		request failures additionally return [Scribe.RequestFailed] in the third slot.
		Overlapping requests are refused, and the server blocks a second prompt while
		one is open. Busy calls return `false, "purchase prompt already open"`.
		Edit mode returns `false, "edit-mode", Scribe.RequestFailed` without prompting.

		A timeout means the result is unknown: the server may already have opened the
		prompt even though its reply did not arrive. This call never retries itself.
		[Client.Stop] cannot cancel a request that has already been sent.

		```lua
		local opened, reason, failed = Data.PromptPurchase("CoinBag")
		if not opened then
		    warn(reason)
		end
		```
	]=]
	-- Asks the server to validate and open the purchase prompt.
	function Data.PromptPurchase(name: string): (boolean, string?, {}?)
		if type(name) ~= "string" then
			error("Scribe.PromptPurchase: name must be a string", 2)
		end
		if stopped then
			return false, "not-loaded"
		end
		if editMode then
			return false, "edit-mode", Types.RequestFailed
		end
		if not loaded then
			return false, "not-loaded"
		end
		if purchaseRequestPending then
			return false, "purchase prompt already open"
		end
		purchaseRequestPending = true
		local requested, prompted, reason, failed =
			pcall(dispatchRequest, Wire.PURCHASE_PROMPT_COMMAND, nil, table.pack(name), 3)
		purchaseRequestPending = false
		if not requested then
			return false, `purchase prompt failed: {prompted}`
		end
		return prompted, reason, failed
	end

	--[=[
		@within Client
		@tag Monetization
		@client
		@param name string
		@param callback (state: ProductState) -> ()
		@return () -> ()
		Calls `callback` with the current [Client.GetProductState] and again whenever
		it changes: the profile loading, the policy landing, ownership changing.
		Returns a disconnect.
	]=]
	-- Reports the current shop state and later changes.
	function Data.ObserveProductState(name: string, callback: (state: string) -> ()): () -> ()
		productAsset(name, "ObserveProductState")
		local last: string? = nil
		local function push()
			local state = productStateFor(name)
			if state ~= last then
				last = state
				Sched.Spawn(callback, state)
			end
		end
		local loadedConn = if loaded then nil else loadedSignal:Connect(push)
		table.insert(policyObservers, push)
		local disconnectPerk = tree.Reserved.Perks.Changed(push)
		local disconnectCache = tree.ReservedSession.OwnsCache.Changed(push)
		push()
		return function()
			if loadedConn ~= nil then
				loadedConn:Disconnect()
			end
			local index = table.find(policyObservers, push)
			if index ~= nil then
				table.remove(policyObservers, index)
			end
			disconnectPerk()
			disconnectCache()
		end
	end

	--[=[
		@within Client
		@tag Reads
		@client
		@yields
		@return SaveInfo
		The owner's replicated save state (`{ LastSaveAt, LastResult, Dirty, Size }`)
		for "Saving… / Saved ✓" UI. `Size` is the approximate byte size of the last
		successful save (nil before the first). Yields until data has loaded.
	]=]
	-- Reads the owner's replicated save status.
	function Data.GetSaveInfo(): { [string]: any }
		if not editMode then
			waitForLoaded()
		end
		local session = mirror[Template.SESSION_ROOT]
		local info = if type(session) == "table" then session.SaveInfo else nil
		return if type(info) == "table" then Util.deepClone(info) else { Dirty = false }
	end

	--[=[
		@within Client
		@tag Monetization
		@client
		@yields
		@return { [string]: number }
		Yields until data has loaded, then returns unassigned gift credits by product name.
	]=]
	-- Reads unassigned gift credits from the local mirror.
	function Data.GetGiftCredits(): { [string]: number }
		if not editMode then
			waitForLoaded()
		end
		local reserved = mirror[Template.RESERVED_ROOT]
		local credits = if type(reserved) == "table" then reserved.GiftCredits else nil
		return if type(credits) == "table" then Util.deepClone(credits) else {}
	end

	--[=[
		@within Client
		@tag Monetization
		@client
		@yields
		@param filter PurchaseFilter?
		@return { table }
		Yields until data has loaded, then returns the purchase logs enabled by
		`PurchaseLog.ReplicateRobux` or `PurchaseLog.ReplicateInGame`.

		`PurchaseFilter` is `{ Kind: ("Robux" | "InGame")?, Category: string?,
		ItemId: string?, Since: number?, Limit: number? }`, exported as
		`Scribe.PurchaseFilter`.
	]=]
	-- Reads purchase history only when its replication is enabled.
	function Data.GetPurchases(filter: { [string]: any }?): { { [string]: any } }
		if not editMode then
			waitForLoaded()
		end
		local reserved = mirror[Template.RESERVED_ROOT]
		local logs = if type(reserved) == "table" then reserved.PurchaseLogs else nil
		if type(logs) ~= "table" then
			return {}
		end
		local out = {}
		local function collect(kind: string, ring: any)
			if filter and filter.Kind and filter.Kind ~= kind then
				return
			end
			if type(ring) ~= "table" then
				return
			end
			for _, item in ring do
				if filter then
					if filter.Category and item.Category ~= filter.Category then
						continue
					end
					if filter.ItemId and item.ItemId ~= filter.ItemId then
						continue
					end
					if filter.Since and (tonumber(item.Ts) or 0) < filter.Since then
						continue
					end
				end
				local record = Util.deepClone(item)
				record.Kind = kind
				table.insert(out, record)
			end
		end
		collect("Robux", logs.Robux)
		collect("InGame", logs.InGame)
		table.sort(out, function(a, b)
			return (tonumber(a.Ts) or 0) > (tonumber(b.Ts) or 0)
		end)
		if filter and filter.Limit then
			for i = #out, (filter.Limit :: number) + 1, -1 do
				out[i] = nil
			end
		end
		return out
	end

	-- Edit-mode mocks -------------------------------------------------------------

	local function assertEditMode(what: string)
		if not editMode then
			error(`Scribe: {what} is only available in edit mode (storybooks, command bar)`, 3)
		end
	end

	-- Infer lists in untyped mock data from the key count and array length.
	local function isSequence(t: { [any]: any }): boolean
		local count = 0
		for _ in t do
			count += 1
		end
		return count == #t
	end

	local function mockMerge(base: any, over: any, schema: Template.SchemaNode?): any
		if type(base) ~= "table" or type(over) ~= "table" then
			return Util.deepClone(over)
		end
		if schema ~= nil and (schema.Kind == "leaf" or schema.ValueType == "flags" or schema.Container == "Array") then
			return Util.deepClone(over)
		end
		local untyped = schema == nil
			or schema.Kind == "any"
			or (schema.Container == nil and (schema.Children == nil or next(schema.Children) == nil))
		if untyped and isSequence(over) and (#over > 0 or isSequence(base)) then
			return Util.deepClone(over)
		end
		local out = Util.deepClone(base)
		for key, value in over do
			-- ChildSchema can cache an undeclared key on the shared schema.
			local child: Template.SchemaNode? = nil
			if schema ~= nil then
				if type(key) == "string" and schema.Children ~= nil then
					child = schema.Children[key]
				end
				if child == nil and schema.Container == "Dict" then
					child = schema.AnyChild
				end
			end
			out[key] = mockMerge(out[key], value, child)
		end
		return out
	end

	--[=[
		@within Client
		@tag Edit Mode
		@client
		@param values { [string]: any }?
		@param scribeState { Perks: { string }?, Trials: { [string]: number }?, GiftCredits: { [string]: number }?, PurchaseLogs: { Robux: { any }?, InGame: { any }? }?, Leaderboards: { [string]: { LeaderboardEntry } }? }?
		Seeds mock data for a storybook / edit mode. **Errors outside edit mode.**
		Use it to render Scribe-backed components with realistic state.

		`values` merges records, dictionaries and maps by key. Use the field's `Set`
		to remove entries. Pass arrays and sets as complete lists with contiguous
		indices. For Flags, pass all enabled names as values. `{}` clears any of
		these lists. `scribeState` seeds monetization and leaderboard state.
	]=]
	-- Seeds local mirror data in edit mode only.
	function Data.Mock(values: { [string]: any }?, scribeState: { [string]: any }?)
		assertEditMode("Data.Mock")
		-- Batch the whole-root Sets through ReplayFire so a nested observer registered
		-- before Mock still fires; a whole-root Set fires only the container's Changed.
		tree:ReplayFire(function()
			if values then
				for key, value in values do
					local current = mirror[key]
					local rootSchema = if compiled.Root.Children then compiled.Root.Children[key] else nil
					tree.Accessor.Child(key).Set(mockMerge(current, value, rootSchema))
				end
			end
			if scribeState then
				-- The privileged handle: Data.Mock seeds Scribe's own ledgers, which the
				-- public accessor refuses to write.
				local reservedAccessor = tree.Reserved
				if scribeState.Perks then
					for _, perk in scribeState.Perks :: { string } do
						reservedAccessor.Perks.Child(perk).Set(true)
					end
				end
				if scribeState.Trials then
					-- Unix seconds, or 0 for an unknown end.
					for pass, endsAt in scribeState.Trials :: { [string]: number } do
						tree.ReservedSession.OwnsCache.Child(pass).Set(endsAt)
					end
				end
				if scribeState.GiftCredits then
					reservedAccessor.GiftCredits.Set(scribeState.GiftCredits)
				end
				if scribeState.PurchaseLogs then
					local logs = scribeState.PurchaseLogs :: { [string]: any }
					if logs.Robux then
						reservedAccessor.PurchaseLogs.Robux.Set(logs.Robux)
					end
					if logs.InGame then
						reservedAccessor.PurchaseLogs.InGame.Set(logs.InGame)
					end
				end
				if scribeState.Leaderboards then
					for name, entries in scribeState.Leaderboards :: { [string]: { any } } do
						mockLeaderboards[name] = entries
					end
				end
			end
		end)
	end

	--[=[
		@within Client
		@tag Edit Mode
		@client
		@param name string
		@param handler (...any) -> ...any
		Registers a fake handler so [Client.Request] resolves in edit mode without
		a server. **Errors outside edit mode.**
	]=]
	-- Registers an edit-mode command handler without a server.
	function Data.MockCommand(name: string, handler: (...any) -> ...any)
		assertEditMode("Data.MockCommand")
		mockCommands[name] = handler
	end

	-- Data.<rootField> resolves through the mirror tree, returning the accessor
	-- immediately: reads give template defaults until Init lands. A metamethod must
	-- never yield, so waiting here errors with "yield across metamethod/C-call".
	setmetatable(Data :: any, {
		__index = function(_, key: any)
			if type(key) ~= "string" then
				return nil
			end
			return tree.Accessor[key]
		end,
	})

	--[=[
		@within Client
		@tag Reads
		@client
		@prop Raw Client
		The same `Data` object without the typed accessor tree: the untyped
		escape hatch if the type solver ever trips on your template.
	]=]
	-- Server store roots are in this mirror like any other root; they simply are never
	-- written from here. Same per-root shape as the server exposes.
	--[=[
		@within Client
		@tag Reads
		@client
		@prop ServerStore table
		The server-owned tree as this client mirrors it, present only when the
		bundle declares `ServerStore`. Read and observe it like any other root,
		with no player argument; writes belong on the server.
		
		See [Server-owned state](../server-store.md).
	]=]
	if compiled.Views.Store ~= nil then
		local proxy = {}
		for _, key in compiled.Views.Store.RootOrder do
			proxy[key] = tree.Accessor.Child(key)
		end
		Data.ServerStore = table.freeze(proxy)
	end

	--[=[
		@within Client
		@tag Lifecycle
		@client
		@param callback () -> ()
		Runs `callback` as a batch: every local write inside coalesces into one
		`Changed` pass per container, the same way [Server.Batch] does on the server.
		Client writes are optimistic and never leave the client, so this changes nothing
		on the wire; it only stops a listener firing once per write when a UI updates
		several fields at once.

		Frames the server sends are already applied as one batch each, so a
		[Server.Batch] arrives as one fire without any call here.

		```lua
		Data.Batch(function()
		    Data.Equipped.Set("Sword")
		    Data.Inventory.Sword.Qty.Decrement(1)
		end)
		-- Data.Inventory.Changed fires ONCE
		```
	]=]
	-- Coalesces local container notifications; writes stay on this client.
	function Data.Batch(callback: () -> ())
		tree:RunBatch(callback)
	end

	--[=[
		@within Client
		@tag Lifecycle
		@client
		Releases what this client bundle holds on the process: the transport listener,
		the Hello retry loop, the subscription watch behind [Client.GetProductInfo], and
		the mirror tree's listeners. The counterpart of [Server.Stop].
		Product-info retries and observers stop; pending info/price reads return nil.

		A game never needs it. A storybook that remounts a bundle per story, or a test
		suite that builds many, otherwise stacks a listener per build. Idempotent.
	]=]
	-- Releases this bundle's listeners, retry loop, and mirror.
	function Data.Stop()
		if stopped then
			return
		end
		stopped = true
		table.clear(productQueue)
		table.clear(productQueued)
		table.clear(productInfo)
		table.clear(productObservers)
		local waiters = productWaiters
		productWaiters = {}
		if transport ~= nil and type((transport :: any).Release) == "function" then
			pcall((transport :: any).Release, transport)
		end
		if membershipConnection ~= nil then
			pcall(function()
				membershipConnection:Disconnect()
			end)
			membershipConnection = nil
		end
		tree:Destroy()
		for _, waiting in waiters do
			for _, waiter in waiting do
				if not waiter.Settled then
					waiter.Settled = true
					Sched.Resume(waiter.Thread, nil)
				end
			end
		end
	end

	-- Exposes the same API without template-aware types.
	Data.Raw = Data

	-- One line confirming the bundle initialized (Banner = false to silence).
	if options.Banner ~= false then
		print(`Running Scribe v{Version} by ericplane. Client is now initialized`)
	end

	-- Drive OnOwnershipChanged once the first snapshot lands.
	Sched.Spawn(ensureOwnershipWatched)

	-- A root field named like a client Data API is silently shadowed by that real key
	-- (a real key always wins over __index), so it is unreachable as `Data.<name>`.
	-- Reported always rather than only in Studio, and at Error level so it reaches
	-- Scribe.OnIssue: the case worth catching is a shipped game upgrading into a
	-- collision. Keep this last: `for key in Data` sees only the keys that exist when
	-- it runs, and raw iteration means only real keys are judged.
	local rootChildren = compiled.Root.Children :: { [string]: any }
	for key in Data do
		if type(key) == "string" and rootChildren[key] then
			Log.Error(
				"Lifecycle",
				"API_NAME_COLLISION",
				`template root field "{key}" collides with a client Data API name, so it is unreachable as `
					.. `Data.{key} on the client. Rename the field, or read it through the accessor tree.`,
				{ Field = key }
			)
		end
	end

	return Data
end

return Client
