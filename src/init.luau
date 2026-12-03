--!strict
-- Scribe: persistent, fully-typed, automatically-replicated player data for Roblox
-- Luau, built on ProfileStore. One shared module declares the template and options and
-- returns { Server, Client }. The typed accessor tree needs the new Luau type solver;
-- without it the library still runs correctly (use `.Raw` as the untyped escape hatch).

local RunService = game:GetService("RunService")

local Types = require(script.Types)
local Util = require(script.Internal.Util)
local Marker = require(script.Internal.Marker)
local Template = require(script.Internal.Template)
local Log = require(script.Internal.Log)
local Metrics = require(script.Internal.Metrics)
local Health = require(script.Internal.Health)
local Addons = require(script.Internal.Addons)
local Config = require(script.Internal.Config)
local Budget = require(script.Internal.Budget)
local LeaderboardDiagnostics = require(script.Internal.LeaderboardDiagnostics)
local Runtime = require(script.Internal.Runtime)
-- Named BigMath because `Scribe.Big` is the declarator; this is the arithmetic.
local BigMath = require(script.Internal.Big)
-- Types only. Both are leaf modules with no services, so this is safe on the client.
local Exchange = require(script.Internal.Exchange)
local ExchangeLegType = require(script.Internal.ExchangeLeg)

export type ScribeTransport = Types.ScribeTransport
export type Op = Types.Op
export type LogEntry = Types.LogEntry
export type LogCode = Types.LogCode
export type LogLevel = Types.LogLevel
export type LogSinkOptions = Types.LogSinkOptions
export type LogCategory = Types.LogCategory
export type Status = Types.Status
export type LoadPhase = Types.LoadPhase
export type SaveInfo = Types.SaveInfo
export type BudgetSnapshot = Budget.Snapshot
export type ExchangeLeg = ExchangeLegType.Leg
export type OpenExchange = Exchange.OpenExchange
export type OpenLeg = Exchange.OpenLeg
--- One entry of the `Exchangeable` allowlist. See the Exchange guide for the rules.
export type ExchangeableSpec = {
	Path: { string },
	Kind: "Key" | "Qty" | "Stack",
	Count: string?,
	Identity: { string }?,
	Ignore: { string }?,
}
export type LifecycleReason = Types.LifecycleReason
export type RequestReason = Types.RequestReason
export type PurchaseReason = Types.PurchaseReason
export type GiftReason = Types.GiftReason
export type ProductState = Types.ProductState
export type LeaderboardEntry = Types.LeaderboardEntry
export type LeaderboardStatus = Types.LeaderboardStatus
export type LeaderboardStatusInfo = Types.LeaderboardStatusInfo
export type LeaderboardSnapshotEntry = Types.LeaderboardSnapshotEntry
export type BundleDescription = Types.BundleDescription
export type FieldDescription = Types.FieldDescription
export type BoardDescription = Types.BoardDescription
export type PassConfig = Types.PassConfig
export type PurchaseFilter = Types.PurchaseFilter
export type PassTrial = Types.PassTrial
export type EconomyMeta = Types.EconomyMeta
export type EconomyConfig = Types.EconomyConfig
export type EconomyCurrencyConfig = Types.EconomyCurrencyConfig
export type EconomyFieldSpec = Types.EconomyFieldSpec
export type EconomyLogFn = Types.EconomyLogFn
export type PathSegment = Types.PathSegment
export type Path = Types.Path
export type OpKind = Types.OpKind
export type SessionState = Types.SessionState
export type Visibility = Types.Visibility
export type BigScore = Types.BigScore
export type Disconnect = Types.Disconnect
export type LogFilter = Log.LogFilter
export type Percentiles = Metrics.Percentiles
export type AddonAction = Addons.Action
export type AddonActions = Addons.Actions
--- Shared read methods for helpers and adapters.
export type ReadableNode<T> = {
	--[[
	Returns the current value.
	]]
	read Get: () -> T,
	--[[
	Calls back immediately and on changes; returns a disconnect function.
	]]
	read Observe: (callback: (value: T) -> ()) -> () -> (),
	--[[
	Calls back with new and previous values; returns a disconnect function.
	]]
	read Changed: (callback: (value: T, previous: T) -> ()) -> () -> (),
}
-- LeaderboardConfig<T>, ProductConfig<T> and PurchaseSpec<T> are defined after the
-- type functions below, which they need to derive their paths from the template.

--------------------------------------------------------------------------------
-- The type function: walks the template type at type-check time and produces
-- the recursive typed accessor tree.
--------------------------------------------------------------------------------

-- Copy these small signatures to retain editor labels without changing node types.
type NodeFunctionNames = {
	Listener: (callback: any) -> (),
	Value: (value: any) -> (),
	Change: (newValue: any, oldValue: any) -> (),
	ChildChange: (key: any, newValue: any, oldValue: any) -> (),
	IndexedValue: (value: any, index: any) -> (),
	KeyValue: (key: any, value: any) -> (),
	Set: (value: any, replicate: any) -> (),
	Update: (callback: any, replicate: any) -> (),
	Increment: (delta: any, tagsOrReplicate: any) -> (),
	Insert: (value: any, index: any, replicate: any) -> (),
	RemoveIndex: (index: any, replicate: any) -> (),
	RemoveKey: (key: any, replicate: any) -> (),
	Key: (key: any) -> (),
	Flag: (name: any) -> (),
	FlagWrite: (name: any, replicate: any) -> (),
	Replicate: (replicate: any) -> (),
	SetTimed: (value: any, seconds: any, replicate: any) -> (),
	ExtendTimed: (seconds: any, replicate: any) -> (),
}

-- Read-only EconomyMeta fields accept tags declared in a local.
type AmountTags = {
	read Flow: ("Source" | "Sink")?,
	read TransactionType: (Enum.AnalyticsEconomyTransactionType | string)?,
	read ItemSku: string?,
	read Currency: string?,
	read Fields: { [string]: any }?,
	read Source: string?,
	read Item: string?,
}

-- selene: allow(undefined_variable) -- `types` is the type-function runtime library
-- "client" omits timer writes; "clientstore" omits all writes. Defaults to server.
-- "pair" builds T and ClientT with a shared node cache.
type function BuildNodes(T, Names: type?, Mode: type?, ClientT: type?)
	local ts = types
	local mode = if Mode ~= nil and Mode:is("singleton") then Mode:value() else nil

	local nilType = ts.singleton(nil)

	local function optional(t: type): type
		return ts.unionof(t, nilType)
	end

	local anyType = ts.any
	local optBool = optional(ts.boolean)
	local optNumber = optional(ts.number)
	-- Strings otherwise satisfy the all-optional tags shape through their metatable.
	local amountOptions = optional(ts.unionof(ts.boolean, ts.intersectionof(AmountTags, ts.negationof(ts.string))))

	local function fn(params: { type }, rets: { type }, name: string?): type
		if name ~= nil and Names ~= nil then
			local prototype = Names:readproperty(ts.singleton(name))
			if prototype ~= nil then
				local result = ts.copy(prototype)
				result:setparameters(params)
				result:setreturns(rets)
				return result
			end
		end
		return ts.newfunction({ head = params }, { head = rets })
	end

	local disconnectType = fn({}, {})
	-- Share method types so Luau compares each signature once.
	local clearFn = fn({ optBool }, {}, "Replicate")
	local countFn = fn({}, { ts.number })
	local recordChild = fn({ ts.unionof(ts.string, ts.number) }, { anyType }, "Key")
	local optAny = optional(anyType)
	local wideChildChanged = fn(
		{ fn({ ts.string, optAny, optAny }, {}, "ChildChange") },
		{ disconnectType },
		"Listener"
	)

	local function widen(t: type): type
		if t:is("singleton") then
			local value = t:value()
			if type(value) == "boolean" then
				return ts.boolean
			elseif type(value) == "string" then
				return ts.string
			end
		end
		return t
	end

	-- Recursion budget: a self-referential template type would blow the type-function
	-- stack, degrading the whole accessor tree to an error type. One past
	-- Util.MAX_VALUE_DEPTH, so it can never bind before the runtime does and only a
	-- cyclic type is cut off. Matches StatPathsType's cap below.
	local MAX_DEPTH = 25
	local MAX_CHILD_UNION = 12

	-- One shared Scribe.Big type for the whole template. Luau resolves `<` and `<=`
	-- by metatable identity rather than by shape, so a fresh type per field leaves
	-- two big fields in the same template incomparable.
	local bigType: type? = nil
	local function bigValueType(): type
		if bigType ~= nil then
			return bigType
		end
		-- The shape Get returns; arithmetic resolves through the metatable.
		local bigProps: { [type]: type } = {}
		bigProps[ts.singleton("M")] = ts.number
		bigProps[ts.singleton("E")] = ts.number
		bigProps[ts.singleton("Short")] = ts.newfunction(
			{ head = { ts.any, ts.unionof(ts.number, ts.singleton(nil)) } },
			{ head = { ts.string } }
		)
		bigProps[ts.singleton("ToNumber")] = ts.newfunction({ head = { ts.any } }, { head = { ts.number } })
		bigProps[ts.singleton("Log10")] = ts.newfunction({ head = { ts.any } }, { head = { ts.number } })

		-- The metamethods must be typed over this table with its metatable, so the table
		-- is built first and the metatable attached after. Typed over a metatable-less
		-- copy they describe a different type from the one Get returns, and every
		-- operator becomes an error. Operands widen to the union those methods accept,
		-- because BIG_MT resolves both sides through Big.from.
		local big = ts.newtable(bigProps, nil, nil)
		-- Pow returns the big type itself, so it cannot go in bigProps: ts.newtable
		-- snapshots that table. setproperty on the live type object instead.
		big:setproperty(ts.singleton("Pow"), ts.newfunction({ head = { big, ts.number } }, { head = { big } }))
		local operand = ts.unionof(big, ts.number, ts.string)
		local binaryMethod = ts.newfunction({ head = { big, operand } }, { head = { big } })
		for _, name in { "Add", "Subtract", "Multiply", "Divide" } do
			big:setproperty(ts.singleton(name), binaryMethod)
		end
		big:setproperty(ts.singleton("Negate"), ts.newfunction({ head = { big } }, { head = { big } }))
		big:setproperty(ts.singleton("Compare"), ts.newfunction({ head = { big, operand } }, { head = { ts.number } }))
		big:setproperty(ts.singleton("Equals"), ts.newfunction({ head = { big, operand } }, { head = { ts.boolean } }))
		local arith = ts.newfunction({ head = { operand, operand } }, { head = { big } })
		local cmp = ts.newfunction({ head = { operand, operand } }, { head = { ts.boolean } })
		local mtProps: { [type]: type } = {}
		mtProps[ts.singleton("__add")] = arith
		mtProps[ts.singleton("__sub")] = arith
		mtProps[ts.singleton("__mul")] = arith
		mtProps[ts.singleton("__div")] = arith
		mtProps[ts.singleton("__unm")] = ts.newfunction({ head = { big } }, { head = { big } })
		mtProps[ts.singleton("__lt")] = cmp
		mtProps[ts.singleton("__le")] = cmp
		-- __eq only ever runs with two tables, so it stays narrow.
		mtProps[ts.singleton("__eq")] = ts.newfunction({ head = { big, big } }, { head = { ts.boolean } })
		mtProps[ts.singleton("__tostring")] = ts.newfunction({ head = { big } }, { head = { ts.string } })
		big:setmetatable(ts.newtable(mtProps, nil, nil))
		bigType = big
		return big
	end

	-- Big, Flags and SetOf carry their brands in the metatable.
	local function hasMarker(t: type, name: string): boolean
		local mt = t:metatable()
		return mt ~= nil and mt:readproperty(ts.singleton(name)) ~= nil
	end

	local function isBigMarker(t: type): boolean
		return hasMarker(t, "__scribeBig")
	end

	-- Canonical subtree key and maximum depth.
	local signed: (t: type) -> (string?, number)
	local function fits(depth: number, reach: number): boolean
		return depth + reach + 2 <= MAX_DEPTH
	end

	-- Timed and ServerOnly read back as a bare T, which may not be a table, so unlike
	-- the branded declarators their label has to be an ordinary field and a
	-- whole-subtree read strips it here. This only ever removes a wrapper, which is
	-- what keeps it cheap enough to run over every node.
	-- Inputs are read-only so a narrower caller type is accepted; a mutable property is
	-- invariant. Indexers are copied as is, since the runtime cannot make one read-only.
	-- Separate reads of the same shape can return distinct type objects.
	local readOnlyCache: { [string]: type } = {}
	local function readOnlyDeep(t: type, depth: number): type
		if depth > MAX_DEPTH or not t:is("table") then
			return t
		end
		local shape, reach = signed(t)
		local shared = shape ~= nil and fits(depth, reach)
		if shared then
			local cached = readOnlyCache[shape :: string]
			if cached ~= nil then
				return cached
			end
		end
		local indexer = t:indexer()
		local spec = if indexer ~= nil
			then { index = indexer.index, readresult = indexer.readresult, writeresult = indexer.writeresult }
			else nil
		local out = ts.newtable(nil, spec, t:metatable())
		for key, prop in t:properties() do
			local childType = prop.read or prop.write
			if childType ~= nil then
				out:setreadproperty(key, readOnlyDeep(childType, depth + 1))
			end
		end
		if shared then
			readOnlyCache[shape :: string] = out
		end
		return out
	end

	-- Unwrap Optional(ServerOnly(x)); leave other unions alone.
	local function optionalServerOnly(t: type): type?
		local marked: type? = nil
		for _, member in t:components() do
			local inner = if member:is("table") then member:readproperty(ts.singleton("__scribeServerOnly")) else nil
			if inner ~= nil then
				marked = inner
			elseif not member:is("nil") then
				return nil
			end
		end
		return marked
	end

	local unwrapCache: { [string]: type } = {}
	local function unwrapWrappers(t: type, depth: number): type
		if depth > MAX_DEPTH then
			return t
		end
		if t:is("union") then
			local inner = optionalServerOnly(t)
			return if inner ~= nil then optional(unwrapWrappers(widen(inner), depth + 1)) else t
		end
		if not t:is("table") then
			return t
		end
		local shape, reach = signed(t)
		local shared = shape ~= nil and fits(depth, reach)
		if shared then
			local cached = unwrapCache[shape :: string]
			if cached ~= nil then
				return cached
			end
		end
		local function memo(result: type): type
			if shared then
				unwrapCache[shape :: string] = result
			end
			return result
		end
		local timed = t:readproperty(ts.singleton("__scribeTimed"))
		if timed ~= nil then
			return memo(unwrapWrappers(widen(timed), depth + 1))
		end
		local serverOnly = t:readproperty(ts.singleton("__scribeServerOnly"))
		if serverOnly ~= nil then
			return memo(unwrapWrappers(widen(serverOnly), depth + 1))
		end
		local derived = t:readproperty(ts.singleton("__scribeDerived"))
		if derived ~= nil then
			return memo(unwrapWrappers(widen(derived), depth + 1))
		end
		-- Big and Flags already have read shapes; set elements may still contain markers.
		if hasMarker(t, "__scribeBig") or hasMarker(t, "__scribeFlags") then
			return memo(t)
		end
		local props: { { key: type, ty: type, read: boolean, write: boolean } } = {}
		local rebuilt = false
		local nested = false
		for key, prop in t:properties() do
			local childType = prop.read or prop.write
			if childType ~= nil then
				local mapped = unwrapWrappers(childType, depth + 1)
				table.insert(props, { key = key, ty = mapped, read = prop.read ~= nil, write = prop.write ~= nil })
				if mapped ~= childType then
					rebuilt = true
				elseif mapped:is("table") then
					nested = true
				end
			end
		end
		local spec: { index: type, readresult: type, writeresult: type }? = nil
		local indexer = t:indexer()
		if indexer ~= nil then
			local mapped = unwrapWrappers(indexer.readresult, depth + 1)
			spec = { index = indexer.index, readresult = mapped, writeresult = mapped }
			if mapped ~= indexer.readresult then
				rebuilt = true
			end
		end
		-- Rebuild nested records to share cached children. Rebuilding an indexed type
		-- can lose its read-only indexer, so keep it unless a child changed.
		if not rebuilt and (indexer ~= nil or not nested or not shared) then
			return memo(t)
		end
		-- Preserve set and map brands.
		local out = ts.newtable(nil, spec, t:metatable())
		for _, entry in props do
			if entry.read and entry.write then
				out:setproperty(entry.key, entry.ty)
			elseif entry.read then
				out:setreadproperty(entry.key, entry.ty)
			else
				out:setwriteproperty(entry.key, entry.ty)
			end
		end
		return memo(out)
	end

	-- A canonical key for a subtree, so two identical subtrees are built once. A template
	-- repeats declarators heavily and Luau interns none of them.
	--
	-- Returns nil for anything it cannot describe exactly, and nil means do not cache.
	-- tostring() is not the key: it truncates past roughly 25 fields, so two records
	-- sharing a long prefix would collide. Only `table` and `singleton` are probed,
	-- because an unknown tag fails the whole type function.
	local opaqueIds: { [type]: string } = {}
	local opaqueCount = 0
	local sigReach = 0
	local signatureOf: (type, number, { [type]: boolean }) -> string?
	signatureOf = function(t: type, depth: number, seen: { [type]: boolean }): string?
		-- A cut-short walk or a cycle cannot be keyed.
		if depth > MAX_DEPTH + 2 or seen[t] then
			return nil
		end
		if depth > sigReach then
			sigReach = depth
		end
		if t:is("singleton") then
			local value = t:value()
			return `s<{type(value)}:{tostring(value)}>`
		end
		if t:is("table") then
			seen[t] = true
			local function sub(child: type?): string?
				if child == nil then
					return "-"
				end
				return signatureOf(child, depth + 1, seen)
			end
			local parts: { string } = {}
			for key, prop in t:properties() do
				-- Distinguish read and write types. Repeating identical signatures doubles the key at each level.
				local keySig, readSig = sub(key), sub(prop.read)
				local writeSig = if prop.read ~= nil and prop.read == prop.write then "=" else sub(prop.write)
				if keySig == nil or readSig == nil or writeSig == nil then
					seen[t] = nil
					return nil
				end
				table.insert(parts, `{keySig}={readSig}|{writeSig}`)
			end
			-- Sorted, because property iteration order is not guaranteed.
			table.sort(parts)
			local indexerSig = "-"
			local indexer = t:indexer()
			if indexer ~= nil then
				local i, r = sub(indexer.index), sub(indexer.readresult)
				local w = if indexer.readresult == indexer.writeresult then "=" else sub(indexer.writeresult)
				if i == nil or r == nil or w == nil then
					seen[t] = nil
					return nil
				end
				indexerSig = `{i}=>{r}|{w}`
			end
			-- The metatable carries the declarator brands, which pick the accessor.
			local metaSig = "-"
			local mt = t:metatable()
			if mt ~= nil then
				local m = sub(mt)
				if m == nil then
					seen[t] = nil
					return nil
				end
				metaSig = m
			end
			seen[t] = nil
			return `t<{table.concat(parts, ",")};i:{indexerSig};m:{metaSig}>`
		end
		-- Rendered unions can truncate or hide a table's shape.
		if t:is("union") then
			local parts: { string } = {}
			for _, member in t:components() do
				local memberSig = signatureOf(member, depth + 1, seen)
				if memberSig == nil then
					return nil
				end
				table.insert(parts, memberSig)
			end
			return `u<{table.concat(parts, "|")}>`
		end
		-- Not a table, so its rendering is its structure and is short enough not to
		-- truncate.
		local rendered = tostring(t)
		if #rendered <= 64 then
			return `p<{rendered}>`
		end
		-- Anything longer falls back to identity: exact, but never shared.
		local id = opaqueIds[t]
		if id == nil then
			opaqueCount += 1
			id = `o<{opaqueCount}>`
			opaqueIds[t] = id
		end
		return id
	end
	signed = function(t: type): (string?, number)
		sigReach = 0
		local key = signatureOf(t, 0, {})
		return key, sigReach
	end

	local buildUncached: (type, boolean, number) -> type
	local buildCache: { [string]: type } = {}
	local deepCache: { [number]: { [string]: type } } = {}
	local function build(rawType: type, isRoot: boolean, depth: number): type
		-- Roots are never cached: isRoot changes what is emitted.
		if isRoot then
			return buildUncached(rawType, isRoot, depth)
		end
		local key, reach = signed(rawType)
		if key == nil then
			return buildUncached(rawType, isRoot, depth)
		end
		-- Timed fields have different server and client methods.
		if string.find(key, "__scribeTimed", 1, true) ~= nil then
			key = `{mode}@{key}`
		end
		-- Include depth only when MAX_DEPTH can truncate the subtree.
		local cache = buildCache
		if not fits(depth, reach) then
			local atDepth = deepCache[depth]
			if atDepth == nil then
				atDepth = {}
				deepCache[depth] = atDepth
			end
			cache = atDepth
		end
		local hit = cache[key]
		if hit ~= nil then
			return hit
		end
		local built = buildUncached(rawType, isRoot, depth)
		cache[key] = built
		return built
	end
	buildUncached = function(rawType: type, isRoot: boolean, depth: number): type
		if depth > MAX_DEPTH then
			return anyType
		end
		local t = widen(rawType)

		-- The Scribe.ServerOnly marker has to come off first: every declarator check below
		-- reads a marker off `t`, so with the wrapper on, ServerOnly(SetOf/Big/Flags/Timed)
		-- matches none of them and the node loses its declarator surface. A second unwrap
		-- after the SetOf block handles the inverse nesting, e.g. Timed(ServerOnly(false)).
		if t:is("table") then
			local inner = t:readproperty(ts.singleton("__scribeServerOnly"))
			if inner ~= nil then
				t = widen(inner)
			end
		elseif t:is("union") then
			-- Scribe.Optional(Scribe.ServerOnly(x)): the node is x?.
			local inner = optionalServerOnly(t)
			if inner ~= nil then
				t = optional(widen(inner))
			end
		end

		-- A Scribe.Derived node reads as V and never writes, so this only records the
		-- flag; the mutator block below is skipped as it is for the root accessor.
		local isDerived = false
		if t:is("table") then
			local inner = t:readproperty(ts.singleton("__scribeDerived"))
			if inner ~= nil then
				isDerived = true
				t = widen(inner)
			end
		end

		local isTimed = false
		if t:is("table") then
			local inner = t:readproperty(ts.singleton("__scribeTimed"))
			if inner ~= nil then
				isTimed = true
				t = widen(inner)
			end
		end

		-- Without the marker a flags field is just { string } and would pick up the
		-- array surface, none of which it supports. `t` is already the { string } a
		-- read returns; the label is on the metatable.
		local isFlags = t:is("table") and hasMarker(t, "__scribeFlags")

		-- A big's value is an object with arithmetic metamethods rather than a number,
		-- so it gets its own method surface and none of the table one.
		local isBig = false
		if t:is("table") and isBigMarker(t) then
			isBig = true
			t = bigValueType()
		end

		-- Without the marker a set is just { T } and would pick up Insert plus
		-- index-based Remove, neither of which a set has. `t` is already the members.
		local isSet = t:is("table") and hasMarker(t, "__scribeSet")

		-- Derived fields and client stores are read-only.
		local writable = not isDerived and mode ~= "clientstore"

		-- Second ServerOnly unwrap, for a marker nested inside another declarator
		-- rather than wrapped around one. The server reads these normally;
		-- StripServerOnly is what drops them from the client type.
		if t:is("table") then
			local inner = t:readproperty(ts.singleton("__scribeServerOnly"))
			if inner ~= nil then
				t = widen(inner)
			end
		end

		-- Scribe.MapOf carries its key type as a singleton, the only way to tell a sparse
		-- {[number]: V} map from an array: at the type level those are the same indexer.
		-- Last, so a map wrapped in Scribe.ServerOnly is still seen as a map. `t` stays the
		-- whole map; only the element is pulled back out, for the key events and Remove.
		local mapKey: type? = nil
		local mapValue: type? = nil
		local mapElement: type? = nil
		if t:is("table") and hasMarker(t, "__scribeMapKey") then
			local indexer = t:indexer()
			if indexer ~= nil then
				mapKey = indexer.index
				mapValue = indexer.readresult
				mapElement = unwrapWrappers(widen(indexer.readresult), depth + 1)
			end
		end

		-- Insertion ordered, because the properties are applied one at a time below and a
		-- later entry must overwrite an earlier one of the same name. A map keyed by type
		-- cannot do that: two ts.singleton("Remove") calls are distinct objects.
		local props: { { key: type, ty: type } } = {}
		local indexerSpec: { index: type, readresult: type, writeresult: type }? = nil
		local lookups = 0
		local onlyLookup: type? = nil
		local function lookup(key: type, node: type)
			lookups += 1
			if lookups == 1 then
				onlyLookup = fn({ key }, { node }, "Key")
			end
		end

		-- Strips a nested Timed / ServerOnly label, the one thing a read should not show.
		local valueType = unwrapWrappers(t, depth)
		local function add(name: string, ty: type)
			table.insert(props, { key = ts.singleton(name), ty = ty })
		end

		-- Static children and container methods first, so the common node methods below win
		-- on name collisions. Maps are excluded: their own block builds the same surface
		-- with the declared key type, and two ts.singleton("Remove") calls are distinct
		-- keys, so letting a map through here duplicates rather than overrides.
		if t:is("table") and mapKey == nil and not isTimed and not isFlags and not isSet and not isBig then
			-- OnChildChanged reports an existing child's value moving, once per write
			-- and never coalesced, unlike Changed.
			local childKeys: { type } = {}
			local childTypes: { type } = {}
			for key, prop in t:properties() do
				local childType = prop.read or prop.write
				if childType ~= nil then
					local childNode = build(childType, false, depth + 1)
					table.insert(props, { key = key, ty = childNode })
					lookup(key, childNode)
					table.insert(childKeys, key)
					table.insert(childTypes, childType)
				end
			end

			local indexer = t:indexer()
			local elementValue: type? = nil
			if indexer ~= nil then
				-- Read values exclude nested markers.
				local elementType = unwrapWrappers(widen(indexer.readresult), depth + 1)
				local elementIn = readOnlyDeep(elementType, depth + 1)
				local optElement = optional(elementType)
				if indexer.index:is("number") then
					-- Array node: the indexer makes `arr[i]` an accessor node, which is
					-- the only way to reach a Scribe.ArrayOf element field.
					local elemNode = build(indexer.readresult, false, depth + 1)
					lookup(indexer.index, elemNode)
					indexerSpec = {
						index = indexer.index,
						readresult = elemNode,
						writeresult = elemNode,
					}
					if writable then
						add("Insert", fn({ elementIn, optNumber, optBool }, {}, "Insert"))
						-- Remove returns nil on an empty/missing array (matches RemoveValue).
						add("Remove", fn({ optNumber, optBool }, { optElement }, "RemoveIndex"))
						add("RemoveValue", fn({ elementIn, optBool }, { optElement, optNumber }, "Set"))
					end
					add("Find", fn({ elementIn }, { optNumber }, "Value"))
					add("Has", fn({ elementIn }, { ts.boolean }, "Value"))
					local onIndexed = fn(
						{ fn({ elementType, ts.number }, {}, "IndexedValue") },
						{ disconnectType },
						"Listener"
					)
					add("OnInsert", onIndexed)
					add("OnRemove", onIndexed)
				else
					-- Dictionary node: children are accessor nodes.
					local childNode = build(indexer.readresult, false, depth + 1)
					lookup(indexer.index, childNode)
					indexerSpec = {
						index = indexer.index,
						readresult = childNode,
						writeresult = childNode,
					}
					if writable then
						add("Remove", fn({ ts.string, optBool }, { optElement }, "RemoveKey"))
					end
					local onKey = fn(
						{ fn({ indexer.index, elementType }, {}, "KeyValue") },
						{ disconnectType },
						"Listener"
					)
					add("OnKeyAdded", onKey)
					add("OnKeyRemoved", onKey)
				end
				if writable then
					add("Clear", clearFn)
				end
				add("Count", countFn)
				-- A dynamic container's children are homogeneous, so the key and value
				-- types here are exact rather than a union over declared fields.
				table.insert(childKeys, indexer.index)
				elementValue = elementType
			end

			if #childKeys > MAX_CHILD_UNION then
				-- Past MAX_CHILD_UNION the pair is widened; a growing union is what exceeds the budget.
				add("OnChildChanged", wideChildChanged)
			elseif #childKeys > 0 then
				-- (key, new, old), matching Changed's new-first order. Both values are
				-- optional: an added key has no old, a removed key has no new. On a
				-- heterogeneous static table they widen to a union Luau will not narrow from
				-- the key, which is accepted; that node kind has exact per-field listeners.
				local childValues: { type } = {}
				for _, childType in childTypes do
					table.insert(childValues, unwrapWrappers(widen(childType), depth + 1))
				end
				if elementValue ~= nil then
					table.insert(childValues, elementValue)
				end
				local childKey = ts.unionof(table.unpack(childKeys))
				local childValue = optional(ts.unionof(table.unpack(childValues)))
				add(
					"OnChildChanged",
					fn({ fn({ childKey, childValue, childValue }, {}, "ChildChange") }, { disconnectType }, "Listener")
				)
			end
		end

		if mapKey ~= nil then
			-- A map's children are accessor nodes keyed by the declared type; the key
			-- events and Remove carry the element rather than the whole map.
			local element = mapElement :: type
			local optElement = optional(element)
			local childNode = build(mapValue :: type, false, depth + 1)
			lookup(mapKey, childNode)
			indexerSpec = { index = mapKey, readresult = childNode, writeresult = childNode }
			if writable then
				add("Remove", fn({ mapKey, optBool }, { optElement }, "RemoveKey"))
			end
			local onKey = fn({ fn({ mapKey, element }, {}, "KeyValue") }, { disconnectType }, "Listener")
			add("OnKeyAdded", onKey)
			add("OnKeyRemoved", onKey)
			add(
				"OnChildChanged",
				fn({ fn({ mapKey, optElement, optElement }, {}, "ChildChange") }, { disconnectType }, "Listener")
			)
			if writable then
				add("Clear", clearFn)
			end
			add("Count", countFn)
		end

		-- A homogeneous container keeps the exact child type. Static records use
		-- an untyped lookup: overloads duplicate every recursive child node in the
		-- callable surface and push ordinary templates past the Luau solver budget.
		-- Direct property access remains exact; TypeScript can type this lookup too.
		if lookups == 1 then
			add("Child", onlyLookup :: type)
		elseif lookups > 1 then
			add("Child", recordChild)
		end

		-- Common node methods.
		local reader = fn({}, { valueType })
		add("Get", reader)
		-- The root accessor cannot be Set or Updated at runtime, so those are left off the
		-- root type. A big field declares its own wider Set and Update below; adding them
		-- here too would duplicate rather than override, as the singletons are distinct keys.
		if not isRoot and not isBig and writable then
			-- Writes take the unbranded shape: a caller writing a plain table literal
			-- has no way to produce a map's metatable brand. Reads still hand back the
			-- branded type, which assigns freely to the plain shape.
			local writeType = if mapKey ~= nil and mapElement ~= nil
				then ts.newtable(nil, { index = mapKey, readresult = mapElement, writeresult = mapElement }, nil)
				else valueType
			local writeIn = if mapKey ~= nil then writeType else readOnlyDeep(writeType, depth + 1)
			add("Set", fn({ writeIn, optBool }, { valueType }, "Set"))
			add("Update", fn({ fn({ valueType }, { writeIn }, "Value"), optBool }, { valueType }, "Update"))
		end
		add("Clone", reader)
		add("Default", reader)
		-- (new, old) on every node. On a container it reports state, coalesced to one
		-- fire per batch or received frame; which child moved is OnChildChanged's job.
		add("Changed", fn({ fn({ valueType, valueType }, {}, "Change") }, { disconnectType }, "Listener"))
		add("Observe", fn({ fn({ valueType }, {}, "Value") }, { disconnectType }, "Listener"))

		-- Optional numbers and booleans keep their methods; Big exceeds the type budget.
		local scalar = t
		if t:is("union") then
			local inner: type? = nil
			local members = 0
			for _, member in t:components() do
				if not member:is("nil") then
					members += 1
					inner = member
				end
			end
			if members == 1 and inner ~= nil and (inner:is("number") or inner:is("boolean")) then
				scalar = inner
			end
		end

		if scalar:is("number") then
			-- Min/Max read the declared bounds, so they stay on a derived field; the
			-- two mutators do not.
			if writable then
				local step = fn({ ts.number, amountOptions }, { ts.number }, "Increment")
				add("Increment", step)
				add("Decrement", step)
			end
			local bound = fn({}, { optNumber })
			add("Min", bound)
			add("Max", bound)
		elseif scalar:is("boolean") and writable then
			add("Toggle", fn({ optBool }, { ts.boolean }, "Replicate"))
		end

		if isBig then
			-- Every entry point, Set included, takes a number, a numeric string, or
			-- another big value, so the operand type is the same union everywhere.
			if writable then
				local operand = ts.unionof(ts.number, ts.string, valueType)
				add("Set", fn({ operand, optBool }, { valueType }, "Set"))
				add("Update", fn({ fn({ valueType }, { operand }, "Value"), optBool }, { valueType }, "Update"))
				local step = fn({ operand, amountOptions }, { valueType }, "Increment")
				add("Increment", step)
				add("Decrement", step)
				local scale = fn({ operand, optBool }, { valueType }, "Set")
				add("Multiply", scale)
				add("Divide", scale)
			end
			-- A big bound past the double range is only expressible as a numeric string,
			-- so these return the same union the declarator accepts.
			local bound = fn({}, { optional(ts.unionof(ts.number, ts.string)) })
			add("Min", bound)
			add("Max", bound)
		end

		if isSet then
			-- Membership uses unwrapped elements; Get/Set use the whole set.
			local setIndexer = t:indexer()
			local element = if setIndexer ~= nil
				then unwrapWrappers(widen(setIndexer.readresult), depth + 1)
				else anyType
			local elementIn = readOnlyDeep(element, depth + 1)
			if writable then
				local member = fn({ elementIn, optBool }, { ts.boolean }, "Set")
				add("Add", member)
				add("Remove", member)
				add("Clear", clearFn)
			end
			add("Has", fn({ elementIn }, { ts.boolean }, "Value"))
			add("Find", fn({ elementIn }, { optNumber }, "Value"))
			add("Count", countFn)
		end

		if isFlags then
			-- Named-member surface. Get/Set still take the whole { string } set.
			if writable then
				local switch = fn({ ts.string, optBool }, {}, "FlagWrite")
				add("Enable", switch)
				add("Disable", switch)
				add("Toggle", fn({ ts.string, optBool }, { ts.boolean }, "FlagWrite"))
				add("Clear", clearFn)
			end
			add("Has", fn({ ts.string }, { ts.boolean }, "Flag"))
		end

		if isTimed then
			-- Only the server changes deadlines.
			if writable and mode ~= "client" then
				add("SetTimed", fn({ valueType, ts.number, optBool }, {}, "SetTimed"))
				add("ExtendTimed", fn({ ts.number, optBool }, {}, "ExtendTimed"))
			end
			add("Active", fn({}, { ts.boolean, optNumber }))
		end

		-- Read-only, not read/write. An accessor is never assigned to, and a read/write
		-- property makes comparing two accessor trees invariant: the solver has to prove
		-- each side is exactly the other, which is what exceeds its budget at Scribe().
		local out = ts.newtable(nil, indexerSpec, nil)
		for _, entry in props do
			out:setreadproperty(entry.key, entry.ty)
		end
		return out
	end

	if mode == "pair" and ClientT ~= nil then
		local halves = ts.newtable(nil, nil, nil)
		mode = "server"
		halves:setproperty(ts.singleton("Server"), build(T, true, 0))
		mode = "client"
		halves:setproperty(ts.singleton("Client"), build(ClientT, true, 0))
		return halves
	end

	return build(T, true, 0)
end

-- selene: allow(undefined_variable)
type function BuildValueType(T, Names: type?, Mode: type?)
	return BuildNodes(T, Names, Mode, nil)
end

-- Keep the original type-function arity for existing callers.
-- selene: allow(undefined_variable)
export type function ValueType(T)
	return BuildValueType(T, nil)
end

-- Union of every static rankable leaf path in the template, dot-joined ("Coins",
-- "Stats.Wins"), for leaderboard `Stat` and purchase cost paths. Dynamic segments cannot
-- be enumerated at type level, so those paths must be cast to `any`; falls back to plain
-- `string` when the template has no such leaf. `IncludeBig` is true for leaderboards and
-- false for cost paths, which must be plain numbers.
-- selene: allow(undefined_variable)
export type function StatPathsType(T: type, IncludeBig: type?): type
	local ts = types
	local MAX_STAT_PATHS = 32
	local includeBig = IncludeBig ~= nil and IncludeBig:is("singleton") and IncludeBig:value() == true

	local function hasMarker(t: type, name: string): boolean
		local mt = t:metatable()
		return mt ~= nil and mt:readproperty(ts.singleton(name)) ~= nil
	end

	local function isBigMarker(t: type): boolean
		return hasMarker(t, "__scribeBig")
	end

	local function isMapMarker(t: type): boolean
		return hasMarker(t, "__scribeMapKey")
	end

	local WRAPPERS = { "__scribeTimed", "__scribeServerOnly", "__scribeDerived" }
	local paths: { type } = {}

	local function widen(t: type): type
		if t:is("singleton") then
			local value = t:value()
			if type(value) == "boolean" then
				return ts.boolean
			elseif type(value) == "string" then
				return ts.string
			end
		end
		return t
	end

	local function walk(rawType: type, prefix: string, depth: number)
		if depth > 8 then
			return
		end
		local t = widen(rawType)
		-- Unwrap markers to find server-only and derived leaderboard stats.
		for _ = 1, 8 do
			local inner: type? = nil
			if t:is("table") then
				for _, label in WRAPPERS do
					inner = t:readproperty(ts.singleton(label))
					if inner ~= nil then
						break
					end
				end
			end
			if inner == nil then
				break
			end
			t = widen(inner)
		end
		if t:is("table") and isMapMarker(t) then
			-- A map's entries live under dynamic keys, which cannot be enumerated at type
			-- level. Recursing would offer the unaddressable "Field.__scribeMapValue".
			return
		end
		if t:is("table") and isBigMarker(t) then
			-- Always terminal: a big's type is its real shape, so recursing would expose the
			-- object's own M and E and offer "Coins.M" as a stat path. When a big counts, the
			-- field itself is the path, or a template whose only rankable field is big
			-- produces an empty union and collapses the gate to `string`.
			if includeBig and prefix ~= "" then
				table.insert(paths, ts.singleton(prefix))
			end
			return
		end
		if t:is("number") then
			if prefix ~= "" then
				table.insert(paths, ts.singleton(prefix))
			end
			return
		end
		if t:is("table") then
			for key, prop in t:properties() do
				local childType = prop.read or prop.write
				if childType ~= nil and key:is("singleton") then
					local name = key:value()
					if type(name) == "string" then
						walk(childType, if prefix == "" then name else `{prefix}.{name}`, depth + 1)
					end
				end
			end
		end
	end

	walk(T, "", 0)

	if #paths == 0 then
		return ts.string
	end
	if #paths == 1 then
		return paths[1]
	end
	if #paths > MAX_STAT_PATHS then
		-- A union this size is what the solver cannot afford.
		return ts.string
	end
	return ts.unionof(table.unpack(paths))
end

-- T with every Scribe.ServerOnly subtree removed, at any depth, so the client type
-- cannot name a field that reads nil there. Applied to the raw template before
-- ValueType, which unwraps the marker and loses the information.
-- selene: allow(undefined_variable)
type function StripServerOnly(T)
	local ts = types
	local MARKER = ts.singleton("__scribeServerOnly")
	-- Matches ValueType's budget: a cyclic template must not blow the stack.
	local MAX_DEPTH = 25

	-- ServerOnly still applies inside Timed, Derived or Optional.
	local function isServerOnly(t: type): boolean
		for _ = 1, 8 do
			if t:is("union") then
				local inner: type? = nil
				local members = 0
				for _, member in t:components() do
					if not member:is("nil") then
						members += 1
						inner = member
					end
				end
				if members == 1 and inner ~= nil then
					t = inner
				else
					return false
				end
			end
			if not t:is("table") then
				return false
			end
			if t:readproperty(MARKER) ~= nil then
				return true
			end
			local inner = t:readproperty(ts.singleton("__scribeTimed"))
				or t:readproperty(ts.singleton("__scribeDerived"))
			if inner == nil then
				return false
			end
			t = inner
		end
		return false
	end

	local function strip(t: type, depth: number): type
		if depth > MAX_DEPTH or not t:is("table") then
			return t
		end
		local out = ts.copy(t)
		for key, prop in t:properties() do
			local childType = prop.read or prop.write
			if childType ~= nil then
				if isServerOnly(childType) then
					out:setproperty(key, nil) -- the whole subtree leaves the client type
				else
					out:setproperty(key, strip(childType, depth + 1))
				end
			end
		end
		-- Strip hidden fields inside elements; wholly hidden elements become never.
		local indexer = t:indexer()
		if indexer ~= nil then
			local element = if isServerOnly(indexer.readresult) then ts.never else strip(indexer.readresult, depth + 1)
			out:setindexer(indexer.index, element)
		end
		return out
	end

	return strip(T, 0)
end

-- Grant callbacks receive the typed accessor tree when a template type is supplied,
-- and stay `any` for the untyped default so un-annotated configs stay clean.
-- selene: allow(undefined_variable)
type function BuildGrantDataType(T, Names: type?)
	if T:is("any") or T:is("unknown") then
		return types.any
	end
	return BuildValueType(T, Names)
end

-- selene: allow(undefined_variable)
export type function GrantDataType(T)
	return BuildGrantDataType(T, nil)
end

-- Copy parameter names into API signatures, as with NodeFunctionNames.
type ServerApiNames = {
	Get: (player: any) -> (),
	WaitForData: (player: any, timeout: any) -> (),
	GetState: (player: any) -> (),
	Batch: (player: any, fn: any) -> (),
	Transaction: (player: any, fn: any) -> (),
	Flush: (player: any, options: any) -> (),
	GetSaveInfo: (player: any) -> (),
	GetOffline: (userId: any) -> (),
	UpdateOffline: (userId: any, fn: any, options: any) -> (),
	ListVersions: (userId: any, limit: any) -> (),
	GetVersion: (userId: any, versionId: any) -> (),
	RestoreVersion: (userId: any, versionId: any, options: any) -> (),
	Command: (name: any, specOrHandler: any, handler: any) -> (),
	GetLeaderboard: (name: any, limit: any, offset: any) -> (),
	GetMyRank: (player: any, name: any) -> (),
	GetLeaderboardRefreshIn: (name: any) -> (),
	GetLeaderboardStatus: (name: any) -> (),
	GetLeaderboardResetIn: (name: any) -> (),
	PromptGift: (buyer: any, productName: any, recipientUserId: any) -> (),
	PromptPurchase: (player: any, name: any) -> (),
	GetProductState: (player: any, name: any) -> (),
	GetGiftCredits: (player: any) -> (),
	HandleReceipt: (receiptInfo: any) -> (),
	TryHandleReceipt: (receiptInfo: any) -> (),
	Owns: (player: any, key: any) -> (),
	OwnsAsync: (player: any, key: any, timeout: any) -> (),
	GetTrial: (player: any, key: any) -> (),
	ObserveOwned: (player: any, key: any, callback: any) -> (),
	GrantPerk: (player: any, key: any) -> (),
	RevokePerk: (player: any, key: any) -> (),
	Purchase: (player: any, spec: any) -> (),
	RecordPurchase: (player: any, entry: any) -> (),
	GetPurchases: (player: any, filter: any) -> (),
	OnCooldown: (player: any, key: any, seconds: any, options: any) -> (),
	PeekCooldown: (player: any, key: any) -> (),
	ClearCooldown: (player: any, key: any) -> (),
	Erase: (userId: any) -> (),
	Export: (userId: any) -> (),
	SendMessage: (userId: any, message: any) -> (),
}

type ClientApiNames = {
	WaitForData: (timeout: any) -> (),
	Batch: (fn: any) -> (),
	Request: (name: any, ...any) -> (),
	RequestOnce: (name: any, key: any, ...any) -> (),
	GetLeaderboard: (name: any, limit: any) -> (),
	GetMyRank: (name: any) -> (),
	GetShared: (playerOrUserId: any) -> (),
	Owns: (key: any) -> (),
	OwnsAsync: (key: any, timeout: any) -> (),
	GetTrial: (key: any) -> (),
	ObserveOwned: (key: any, callback: any) -> (),
	GetPurchases: (filter: any) -> (),
	GetProductInfo: (name: any) -> (),
	GetPrice: (name: any) -> (),
	GetProductInfoAsync: (name: any, timeout: any) -> (),
	GetPriceAsync: (name: any, timeout: any) -> (),
	ObserveProductInfo: (name: any, callback: any) -> (),
	PromptPurchase: (name: any) -> (),
	GetProductState: (name: any) -> (),
	ObserveProductState: (name: any, callback: any) -> (),
	PrefetchProductInfo: (names: any) -> (),
	RefreshProductInfo: (name: any) -> (),
	Mock: (values: any, scribeState: any) -> (),
	MockCommand: (name: any, handler: any) -> (),
}

-- Store proxies expose declared roots, without the root accessor's methods.
-- selene: allow(undefined_variable)
type function StoreDataType(S: type, Names: type?, Mode: type?): type
	local ts = types
	if not S:is("table") then
		return ts.any
	end

	local fields = ts.newtable(nil, S:indexer(), nil)
	local names: { [type]: type } = {}
	local index = 0
	for key, prop in S:properties() do
		local fieldType = prop.read or prop.write
		if fieldType ~= nil then
			index += 1
			-- Avoid accessor names such as Get while building each field's type.
			local alias = ts.singleton(`_storeField{index}`)
			fields:setproperty(alias, fieldType)
			names[key] = alias
		end
	end
	local nodes = BuildValueType(fields, Names, Mode)
	local roots = ts.newtable(nil, nodes:indexer(), nil)
	for key, alias in names do
		roots:setproperty(key, nodes:readproperty(alias))
	end
	return roots
end

-- The client `Data` is the accessor tree root plus the client API. A type function
-- rather than `ValueType<T> & { ... }`, because normalizing an intersection over a
-- large accessor tree exceeds the solver's budget at the Scribe() call site.
-- selene: allow(undefined_variable)
type function BuildClientApi(T, S, Names: type?, Node: type?)
	local ts = types

	local function optional(t: type): type
		return ts.unionof(t, ts.singleton(nil))
	end

	local function fn(params: { type }, rets: { type }): type
		return ts.newfunction({ head = params }, { head = rets })
	end

	local anyTable = ts.newtable(nil, { index = ts.string, readresult = ts.any, writeresult = ts.any }, nil)
	local stringToNumber = ts.newtable(nil, { index = ts.string, readresult = ts.number, writeresult = ts.number }, nil)

	local entryProps: { [type]: type } = {}
	entryProps[ts.singleton("Rank")] = ts.number
	entryProps[ts.singleton("UserId")] = ts.number
	entryProps[ts.singleton("Name")] = ts.string
	-- `number | BigScore`, not `number`: a Scribe.Big board hands back the big itself,
	-- and the board's kind is a runtime property of the name passed in, so the type
	-- cannot pick one and the caller narrows.
	local bigScoreProps: { [type]: type } = {}
	bigScoreProps[ts.singleton("M")] = ts.number
	bigScoreProps[ts.singleton("E")] = ts.number
	bigScoreProps[ts.singleton("Short")] = ts.newfunction(
		{ head = { ts.any, ts.unionof(ts.number, ts.singleton(nil)) } },
		{ head = { ts.string } }
	)
	bigScoreProps[ts.singleton("ToNumber")] = ts.newfunction({ head = { ts.any } }, { head = { ts.number } })
	bigScoreProps[ts.singleton("Log10")] = ts.newfunction({ head = { ts.any } }, { head = { ts.number } })
	entryProps[ts.singleton("Score")] = ts.unionof(ts.number, ts.newtable(bigScoreProps, nil, nil))
	local leaderboardEntry = ts.newtable(entryProps, nil, nil)
	local entryArray =
		ts.newtable(nil, { index = ts.number, readresult = leaderboardEntry, writeresult = leaderboardEntry }, nil)
	local anyArray = ts.newtable(nil, { index = ts.number, readresult = anyTable, writeresult = anyTable }, nil)

	local statusType = ts.unionof(ts.singleton("Healthy"), ts.singleton("Degraded"), ts.singleton("Outage"))

	local saveInfoProps: { [type]: type } = {}
	saveInfoProps[ts.singleton("LastSaveAt")] = optional(ts.number)
	saveInfoProps[ts.singleton("LastResult")] = optional(ts.unionof(ts.singleton("Ok"), ts.singleton("Fail")))
	saveInfoProps[ts.singleton("Dirty")] = ts.boolean
	saveInfoProps[ts.singleton("Size")] = optional(ts.number)
	local saveInfo = ts.newtable(saveInfoProps, nil, nil)

	local out = if Node ~= nil then Node else ts.copy(BuildValueType(StripServerOnly(T), Names, ts.singleton("client")))
	-- Read-only members avoid invariant type comparisons.
	local function add(name: string, ty: type)
		local prototype = if ty:is("function") then ClientApiNames:readproperty(ts.singleton(name)) else nil
		if prototype ~= nil then
			local named = ts.copy(prototype)
			local params, rets = ty:parameters(), ty:returns()
			named:setparameters(params.head, params.tail)
			named:setreturns(rets.head, rets.tail)
			ty = named
		end
		out:setreadproperty(ts.singleton(name), ty)
	end

	add("IsReady", fn({}, { ts.boolean }))
	add("Batch", fn({ fn({}, {}) }, {}))
	add("Stop", fn({}, {}))
	add("WaitForData", fn({ optional(ts.number) }, { ts.boolean }))
	add("Request", ts.newfunction({ head = { ts.string }, tail = ts.any }, { tail = ts.any }))
	-- RequestOnce(name, key, ...): the key is a required second string, so a plain
	-- Request argument list fails to type-check rather than silently becoming a key.
	add("RequestOnce", ts.newfunction({ head = { ts.string, ts.string }, tail = ts.any }, { tail = ts.any }))
	add("GetLeaderboard", fn({ ts.string, optional(ts.number) }, { entryArray }))
	add("GetMyRank", fn({ ts.string }, { optional(ts.number) }))
	add("OnLeaderboard", ts.any)
	add("GetServiceStatus", fn({}, { statusType }))
	add("OnServiceStatus", ts.any)
	add("GetShared", fn({ ts.any }, { optional(anyTable) }))
	add("OnSharedChanged", ts.any)
	add("Owns", fn({ ts.string }, { ts.boolean }))
	add("OwnsAsync", fn({ ts.string, optional(ts.number) }, { ts.boolean }))
	local passTrialProps: { [type]: type } = {}
	passTrialProps[ts.singleton("EndsAt")] = optional(ts.number)
	add("GetTrial", fn({ ts.string }, { optional(ts.newtable(passTrialProps, nil, nil)) }))
	add("ObserveOwned", fn({ ts.string, fn({ ts.boolean, ts.boolean }, {}) }, { fn({}, {}) }))
	add("OnOwnershipChanged", ts.any)
	add("GetSaveInfo", fn({}, { saveInfo }))
	add("GetGiftCredits", fn({}, { stringToNumber }))
	local purchaseFilterProps: { [type]: type } = {}
	purchaseFilterProps[ts.singleton("Kind")] = optional(ts.unionof(ts.singleton("Robux"), ts.singleton("InGame")))
	purchaseFilterProps[ts.singleton("Category")] = optional(ts.string)
	purchaseFilterProps[ts.singleton("ItemId")] = optional(ts.string)
	purchaseFilterProps[ts.singleton("Since")] = optional(ts.number)
	purchaseFilterProps[ts.singleton("Limit")] = optional(ts.number)
	local purchaseFilter = optional(ts.newtable(purchaseFilterProps, nil, nil))
	add("GetPurchases", fn({ purchaseFilter }, { anyArray }))
	local stringArray = ts.newtable(nil, { index = ts.number, readresult = ts.string, writeresult = ts.string }, nil)
	add("GetProductInfo", fn({ ts.string }, { optional(anyTable) }))
	add("GetPrice", fn({ ts.string }, { optional(ts.number) }))
	add("GetProductInfoAsync", fn({ ts.string, optional(ts.number) }, { optional(anyTable) }))
	add("GetPriceAsync", fn({ ts.string, optional(ts.number) }, { optional(ts.number) }))
	add("ObserveProductInfo", fn({ ts.string, fn({ optional(anyTable) }, {}) }, { fn({}, {}) }))
	add("PromptPurchase", fn({ ts.string }, { ts.boolean, optional(ts.string), optional(ts.newtable(nil, nil, nil)) }))
	add("GetProductState", fn({ ts.string }, { ts.string }))
	add("ObserveProductState", fn({ ts.string, fn({ ts.string }, {}) }, { fn({}, {}) }))
	add("PrefetchProductInfo", fn({ optional(stringArray) }, {}))
	add("RefreshProductInfo", fn({ optional(ts.string) }, {}))
	add("Mock", fn({ optional(anyTable), optional(anyTable) }, {}))
	add(
		"MockCommand",
		ts.newfunction({ head = { ts.string, ts.newfunction({ tail = ts.any }, { tail = ts.any }) } }, { head = {} })
	)
	add("Raw", ts.any)
	add("ServerStore", StoreDataType(StripServerOnly(S), Names, ts.singleton("clientstore")))

	return out
end

-- selene: allow(undefined_variable)
type function BuildClientDataType(T, S, Names: type?)
	return BuildClientApi(T, S, Names, nil)
end

-- selene: allow(undefined_variable)
export type function ClientDataType(T)
	return BuildClientDataType(T, types.any, nil)
end

-- A type alias supplies the read-only player indexer so Luau compares each node one way.
-- Pass both halves together because separate type arguments are copied independently.
type BundleSeed<P, Halves> = {
	Server: { read [P]: index<Halves, "Server"> },
	Client: index<Halves, "Client">,
}

-- selene: allow(undefined_variable)
type function BuildBundleSeed(P: type, Halves: type): type
	local ts = types
	local seed = BundleSeed(P, Halves)
	local server = seed:readproperty(ts.singleton("Server"))
	if server ~= nil and server:indexer() ~= nil then
		return seed
	end
	-- Older analyzers drop read-only indexers. Restore player lookup for them.
	local node = Halves:readproperty(ts.singleton("Server")) :: type
	local out = ts.newtable(nil, nil, nil)
	out:setproperty(ts.singleton("Server"), ts.newtable(nil, { index = P, readresult = node, writeresult = node }, nil))
	out:setproperty(ts.singleton("Client"), Halves:readproperty(ts.singleton("Client")))
	return out
end

-- The server `Data` API. P is the Player class type, passed in as a type argument
-- because class types are not constructible inside a type function. A type function
-- for the same complexity-budget reason as ClientDataType.
-- selene: allow(undefined_variable)
type function BuildServerApi(T, P, S, Names: type?, Indexed: type?)
	local ts = types

	local seeded = Indexed
	if seeded == nil then
		local halves = ts.newtable(nil, nil, nil)
		halves:setproperty(ts.singleton("Server"), BuildValueType(T, Names))
		halves:setproperty(ts.singleton("Client"), ts.any)
		seeded = BuildBundleSeed(P, halves):readproperty(ts.singleton("Server"))
	end
	local api = seeded :: type
	local node = (api:indexer() :: { readresult: type }).readresult

	local function optional(t: type): type
		return ts.unionof(t, ts.singleton(nil))
	end

	local function fn(params: { type }, rets: { type }): type
		return ts.newfunction({ head = params }, { head = rets })
	end

	local anyTable = ts.newtable(nil, { index = ts.string, readresult = ts.any, writeresult = ts.any }, nil)
	local stringToNumber = ts.newtable(nil, { index = ts.string, readresult = ts.number, writeresult = ts.number }, nil)
	local optAnyTable = optional(anyTable)
	local anyArray = ts.newtable(nil, { index = ts.number, readresult = anyTable, writeresult = anyTable }, nil)
	local boolAndReason = { ts.boolean, optional(ts.string) }

	local entryProps: { [type]: type } = {}
	entryProps[ts.singleton("Rank")] = ts.number
	entryProps[ts.singleton("UserId")] = ts.number
	entryProps[ts.singleton("Name")] = ts.string
	-- `number | BigScore`: a Scribe.Big board hands back the big itself, as in
	-- ClientDataType above.
	local bigScoreProps: { [type]: type } = {}
	bigScoreProps[ts.singleton("M")] = ts.number
	bigScoreProps[ts.singleton("E")] = ts.number
	bigScoreProps[ts.singleton("Short")] = ts.newfunction(
		{ head = { ts.any, ts.unionof(ts.number, ts.singleton(nil)) } },
		{ head = { ts.string } }
	)
	bigScoreProps[ts.singleton("ToNumber")] = ts.newfunction({ head = { ts.any } }, { head = { ts.number } })
	bigScoreProps[ts.singleton("Log10")] = ts.newfunction({ head = { ts.any } }, { head = { ts.number } })
	local bigScore = ts.newtable(bigScoreProps, nil, nil)
	entryProps[ts.singleton("Score")] = ts.unionof(ts.number, bigScore)
	local leaderboardEntry = ts.newtable(entryProps, nil, nil)
	local entryArray =
		ts.newtable(nil, { index = ts.number, readresult = leaderboardEntry, writeresult = leaderboardEntry }, nil)

	local saveInfoProps: { [type]: type } = {}
	saveInfoProps[ts.singleton("LastSaveAt")] = optional(ts.number)
	saveInfoProps[ts.singleton("LastResult")] = optional(ts.unionof(ts.singleton("Ok"), ts.singleton("Fail")))
	saveInfoProps[ts.singleton("Dirty")] = ts.boolean
	saveInfoProps[ts.singleton("Size")] = optional(ts.number)
	local saveInfo = ts.newtable(saveInfoProps, nil, nil)

	local versionProps: { [type]: type } = {}
	versionProps[ts.singleton("VersionId")] = ts.string
	versionProps[ts.singleton("CreatedAt")] = ts.number
	versionProps[ts.singleton("Size")] = optional(ts.number)
	local versionRecord = ts.newtable(versionProps, nil, nil)
	local versionArray =
		ts.newtable(nil, { index = ts.number, readresult = versionRecord, writeresult = versionRecord }, nil)

	local flushOptsProps: { [type]: type } = {}
	flushOptsProps[ts.singleton("Force")] = optional(ts.boolean)
	flushOptsProps[ts.singleton("Timeout")] = optional(ts.number)
	local flushOpts = optional(ts.newtable(flushOptsProps, nil, nil))

	local restoreOptsProps: { [type]: type } = {}
	restoreOptsProps[ts.singleton("RollBackReserved")] = optional(ts.boolean)
	local restoreOpts = optional(ts.newtable(restoreOptsProps, nil, nil))

	-- Keep in sync with Types.LifecycleReason. Spelled out here because a type
	-- function cannot reference an exported type alias.
	local reasonUnion = ts.unionof(
		ts.singleton("load-failed"),
		ts.singleton("migration-failed"),
		ts.singleton("erasing"),
		ts.singleton("session-ended"),
		ts.singleton("player-left"),
		ts.singleton("shutdown"),
		ts.singleton("still-loading"),
		ts.singleton("timeout")
	)

	local props: { [type]: type } = {}
	local function add(name: string, ty: type)
		local prototype = if ty:is("function") then ServerApiNames:readproperty(ts.singleton(name)) else nil
		if prototype ~= nil then
			local named = ts.copy(prototype)
			local params, rets = ty:parameters(), ty:returns()
			named:setparameters(params.head, params.tail)
			named:setreturns(rets.head, rets.tail)
			ty = named
		end
		props[ts.singleton(name)] = ty
	end

	add("Get", fn({ P }, { node }))
	add("WaitForData", fn({ P, optional(ts.number) }, { optional(node), optional(reasonUnion) }))
	add(
		"GetState",
		fn({ P }, {
			ts.unionof(ts.singleton("Loading"), ts.singleton("Ready"), ts.singleton("SessionEnded")),
			optional(
				ts.unionof(
					ts.singleton("WaitingForErase"),
					ts.singleton("AcquiringSession"),
					ts.singleton("ReadingProfile"),
					ts.singleton("Retrying"),
					ts.singleton("Initializing"),
					ts.singleton("Importing"),
					ts.singleton("ImportThrottled")
				)
			),
		})
	)

	add("Batch", fn({ P, fn({}, {}) }, {}))
	add("Transaction", fn({ P, fn({}, {}) }, boolAndReason))

	add("Flush", fn({ P, flushOpts }, { ts.boolean }))
	add("GetSaveInfo", fn({ P }, { saveInfo }))
	add("GetOffline", fn({ ts.number }, { optAnyTable }))
	local updateOfflineOptsProps: { [type]: type } = {}
	updateOfflineOptsProps[ts.singleton("Validate")] = optional(ts.boolean)
	local updateOfflineOpts = optional(ts.newtable(updateOfflineOptsProps, nil, nil))
	add(
		"UpdateOffline",
		fn(
			{ ts.number, fn({ anyTable }, {}), updateOfflineOpts },
			{ ts.boolean, optional(ts.string), optional(anyArray) }
		)
	)
	add("ListVersions", fn({ ts.number, optional(ts.number) }, { versionArray }))
	add("GetVersion", fn({ ts.number, ts.string }, { optAnyTable }))
	add("RestoreVersion", fn({ ts.number, ts.string, restoreOpts }, boolAndReason))

	-- Command(name, spec?, handler): the spec shape and the handler's `player` param are
	-- typed; per-arg types cannot be recovered, since the Args literals widen. Args
	-- elements are `any` rather than `string` because Commands.Register also accepts
	-- declarators and shape tables, and validates the entries itself at register time.
	local commandArgs = ts.newtable(nil, { index = ts.number, readresult = ts.any, writeresult = ts.any }, nil)
	local commandSpecProps: { [type]: type } = {}
	commandSpecProps[ts.singleton("Args")] = optional(commandArgs)
	commandSpecProps[ts.singleton("Idempotent")] = optional(ts.boolean)
	local commandSpec = ts.newtable(commandSpecProps, nil, nil)
	local commandHandler = ts.newfunction({ head = { P }, tail = ts.any }, { tail = ts.any })
	add("Command", fn({ ts.string, ts.unionof(commandSpec, commandHandler), optional(commandHandler) }, {}))

	add("GetLeaderboard", fn({ ts.string, optional(ts.number), optional(ts.number) }, { entryArray }))
	add("GetMyRank", fn({ P, ts.string }, { optional(ts.number) }))
	add("GetLeaderboardRefreshIn", fn({ ts.string }, { optional(ts.number) }))
	local boardStatusProps: { [type]: type } = {}
	boardStatusProps[ts.singleton("Status")] =
		ts.unionof(ts.singleton("Starting"), ts.singleton("Healthy"), ts.singleton("Degraded"))
	for _, key in { "PendingWrites", "RetryingWrites", "RejectedWrites" } do
		boardStatusProps[ts.singleton(key)] = ts.number
	end
	for _, key in { "LastReadAt", "ReadAge", "LastWriteAt" } do
		boardStatusProps[ts.singleton(key)] = optional(ts.number)
	end
	for _, key in { "LastReadError", "LastWriteError" } do
		boardStatusProps[ts.singleton(key)] = optional(ts.string)
	end
	add("GetLeaderboardStatus", fn({ ts.string }, { optional(ts.newtable(boardStatusProps, nil, nil)) }))
	add("GetLeaderboardResetIn", fn({ ts.string }, { optional(ts.number) }))

	add("PromptGift", fn({ P, ts.string, ts.number }, boolAndReason))
	add("PromptPurchase", fn({ P, ts.string }, boolAndReason))
	add("GetProductState", fn({ P, ts.string }, { ts.string }))
	add("GetGiftCredits", fn({ P }, { stringToNumber }))
	add("HandleReceipt", fn({ ts.any }, { ts.any }))
	add("TryHandleReceipt", fn({ ts.any }, { optional(ts.any) }))
	add("Owns", fn({ P, ts.string }, { ts.boolean }))
	add("OwnsAsync", fn({ P, ts.string, optional(ts.number) }, { ts.boolean }))
	local passTrialProps: { [type]: type } = {}
	passTrialProps[ts.singleton("EndsAt")] = optional(ts.number)
	add("GetTrial", fn({ P, ts.string }, { optional(ts.newtable(passTrialProps, nil, nil)) }))
	add("ObserveOwned", fn({ P, ts.string, fn({ ts.boolean, ts.boolean }, {}) }, { fn({}, {}) }))
	add("OnOwnershipChanged", ts.any)
	add("GrantPerk", fn({ P, ts.string }, {}))
	add("RevokePerk", fn({ P, ts.string }, {}))

	-- Cost.Path accepts numeric leaves. Grant receives the typed tree and player.
	local costProps: { [type]: type } = {}
	-- Include Big currency paths.
	costProps[ts.singleton("Path")] = StatPathsType(T, ts.singleton(true))
	-- Validate path/amount pairs at runtime to avoid a costly per-path type union.
	costProps[ts.singleton("Amount")] = ts.unionof(ts.number, ts.string, bigScore)
	local purchaseProps: { [type]: type } = {}
	purchaseProps[ts.singleton("Cost")] = ts.newtable(costProps, nil, nil)
	purchaseProps[ts.singleton("Category")] = optional(ts.string)
	purchaseProps[ts.singleton("ItemId")] = ts.string
	purchaseProps[ts.singleton("Grant")] = optional(fn({ node, P }, {}))
	purchaseProps[ts.singleton("Meta")] = optAnyTable
	purchaseProps[ts.singleton("IdempotencyKey")] = optional(ts.string)
	purchaseProps[ts.singleton("PaidRandom")] = optional(ts.boolean)
	-- Read-only inputs avoid an invariant comparison of Grant's accessor tree.
	local purchaseSpec = ts.newtable(nil, nil, nil)
	for key, ty in purchaseProps do
		purchaseSpec:setreadproperty(key, ty)
	end
	add("Purchase", fn({ P, purchaseSpec }, boolAndReason))
	add("RecordPurchase", fn({ P, anyTable }, {}))
	-- OpenLeg and OpenExchange are rebuilt here: a type function cannot reach an alias.
	local openLegProps: { [type]: type } = {}
	local pathSegment = ts.unionof(ts.string, ts.number)
	openLegProps[ts.singleton("Path")] =
		ts.newtable(nil, { index = ts.number, readresult = pathSegment, writeresult = pathSegment }, nil)
	openLegProps[ts.singleton("Kind")] = ts.string
	openLegProps[ts.singleton("Key")] = optional(ts.any)
	openLegProps[ts.singleton("Amount")] = optional(ts.number)
	local openLeg = ts.newtable(openLegProps, nil, nil)
	local openLegArray = ts.newtable(nil, { index = ts.number, readresult = openLeg, writeresult = openLeg }, nil)
	local openProps: { [type]: type } = {}
	openProps[ts.singleton("Id")] = ts.string
	openProps[ts.singleton("State")] =
		ts.unionof(ts.singleton("Claimed"), ts.unionof(ts.singleton("Staked"), ts.singleton("Delivering")))
	openProps[ts.singleton("Partner")] = optional(ts.number)
	openProps[ts.singleton("Staked")] = openLegArray
	openProps[ts.singleton("Owed")] = openLegArray
	openProps[ts.singleton("Since")] = optional(ts.number)
	local openExchange = ts.newtable(openProps, nil, nil)
	local openArray =
		ts.newtable(nil, { index = ts.number, readresult = openExchange, writeresult = openExchange }, nil)
	local exchangeProps: { [type]: type } = {}
	exchangeProps[ts.singleton("Attempt")] = fn(
		{ P, anyArray, P, anyArray },
		{ optional(ts.string), optional(ts.string) }
	)
	exchangeProps[ts.singleton("Open")] = fn({ P }, { openArray })
	exchangeProps[ts.singleton("Discard")] = fn({ ts.string }, boolAndReason)
	exchangeProps[ts.singleton("Settle")] = fn({ ts.string, ts.string }, boolAndReason)
	exchangeProps[ts.singleton("Redirect")] = fn({ ts.string, ts.number, ts.string }, boolAndReason)
	add("Exchange", ts.newtable(exchangeProps, nil, nil))

	-- Returned by Scribe.Server.
	add("Stop", fn({}, {}))
	local purchaseFilterProps: { [type]: type } = {}
	purchaseFilterProps[ts.singleton("Kind")] = optional(ts.unionof(ts.singleton("Robux"), ts.singleton("InGame")))
	purchaseFilterProps[ts.singleton("Category")] = optional(ts.string)
	purchaseFilterProps[ts.singleton("ItemId")] = optional(ts.string)
	purchaseFilterProps[ts.singleton("Since")] = optional(ts.number)
	purchaseFilterProps[ts.singleton("Limit")] = optional(ts.number)
	local purchaseFilter = optional(ts.newtable(purchaseFilterProps, nil, nil))
	add("GetPurchases", fn({ P, purchaseFilter }, { anyArray }))

	local cooldownOptsProps: { [type]: type } = {}
	cooldownOptsProps[ts.singleton("IncludeOfflineTime")] = optional(ts.boolean)
	local cooldownOpts = optional(ts.newtable(cooldownOptsProps, nil, nil))
	add("OnCooldown", fn({ P, ts.string, ts.number, cooldownOpts }, { ts.boolean, ts.number }))
	add("PeekCooldown", fn({ P, ts.string }, { ts.boolean, ts.number }))
	add("ClearCooldown", fn({ P, ts.string }, {}))

	add("Erase", fn({ ts.number }, boolAndReason))
	add("Export", fn({ ts.number }, { optional(ts.string) }))

	add("OnSave", ts.any)
	add("SessionEnded", ts.any)
	add("OnCooldownEnded", ts.any)
	add("OnLeaderboard", ts.any)
	add("OnAnomaly", ts.any)
	add("OnGiftReceived", ts.any)
	add("OnGiftCredit", ts.any)
	add("OnMessage", ts.any)
	add("SendMessage", fn({ ts.number, ts.any }, { ts.boolean }))
	add("ProfileStore", ts.any)

	-- Type functions cannot use the Types.BundleDescription alias.
	local optBoolean = optional(ts.boolean)
	local optNumber = optional(ts.number)
	local optString = optional(ts.string)
	local stringArray = ts.newtable(nil, { index = ts.number, readresult = ts.string, writeresult = ts.string }, nil)
	local fieldProps: { [type]: type } = {}
	fieldProps[ts.singleton("Path")] = stringArray
	fieldProps[ts.singleton("Kind")] = ts.unionof(ts.singleton("leaf"), ts.singleton("table"))
	fieldProps[ts.singleton("Type")] = ts.unionof(
		ts.singleton("number"),
		ts.singleton("int"),
		ts.singleton("boolean"),
		ts.singleton("string"),
		ts.singleton("enum"),
		ts.singleton("flags"),
		ts.singleton("big"),
		ts.singleton("buffer"),
		ts.singleton("datatype"),
		ts.singleton("table")
	)
	fieldProps[ts.singleton("Datatype")] = optString
	fieldProps[ts.singleton("Visibility")] =
		ts.unionof(ts.singleton("Replicated"), ts.singleton("ServerOnly"), ts.singleton("Shared"))
	for _, key in { "Persist", "Derived", "Dynamic", "Timed", "Nullable", "Packed", "Unique", "Closed" } do
		fieldProps[ts.singleton(key)] = optBoolean
	end
	for _, key in { "Min", "Max", "Precision" } do
		fieldProps[ts.singleton(key)] = optional(ts.unionof(ts.number, ts.string))
	end
	for _, key in { "MaxLength", "MaxItems", "MaxKeys", "MaxKeyLength" } do
		fieldProps[ts.singleton(key)] = optNumber
	end
	fieldProps[ts.singleton("Members")] = optional(stringArray)
	fieldProps[ts.singleton("Container")] = optional(ts.unionof(ts.singleton("Array"), ts.singleton("Dict")))
	fieldProps[ts.singleton("KeyType")] = optional(ts.unionof(ts.singleton("integer"), ts.singleton("string")))
	fieldProps[ts.singleton("Evict")] = optional(ts.unionof(ts.singleton("Front"), ts.singleton("Back")))
	fieldProps[ts.singleton("Default")] = ts.any
	fieldProps[ts.singleton("DefaultOmitted")] = optBoolean
	local fieldRecord = ts.newtable(fieldProps, nil, nil)
	local boardProps: { [type]: type } = {}
	boardProps[ts.singleton("Name")] = ts.string
	boardProps[ts.singleton("Stat")] = stringArray
	boardProps[ts.singleton("Scope")] = ts.unionof(ts.singleton("Global"), ts.singleton("Server"))
	boardProps[ts.singleton("Period")] =
		ts.unionof(ts.singleton("AllTime"), ts.singleton("Daily"), ts.singleton("Weekly"))
	boardProps[ts.singleton("Mode")] = optional(ts.unionof(ts.singleton("Gain"), ts.singleton("Peak")))
	boardProps[ts.singleton("Big")] = optBoolean
	boardProps[ts.singleton("SigFigs")] = optNumber
	boardProps[ts.singleton("Scale")] = ts.number
	boardProps[ts.singleton("Limit")] = ts.number
	boardProps[ts.singleton("StoreName")] = optString
	boardProps[ts.singleton("Store")] = optString
	boardProps[ts.singleton("PeriodIndex")] = optNumber
	local boardRecord = ts.newtable(boardProps, nil, nil)
	local storeProps: { [type]: type } = {}
	storeProps[ts.singleton("Name")] = ts.string
	storeProps[ts.singleton("KeyPrefix")] = ts.string
	storeProps[ts.singleton("Mode")] = ts.unionof(ts.singleton("Live"), ts.singleton("Mock"), ts.singleton("NoSave"))
	local descriptionProps: { [type]: type } = {}
	descriptionProps[ts.singleton("Format")] = ts.number
	descriptionProps[ts.singleton("Scribe")] = ts.string
	descriptionProps[ts.singleton("Store")] = ts.newtable(storeProps, nil, nil)
	descriptionProps[ts.singleton("SchemaVersion")] = ts.number
	descriptionProps[ts.singleton("TemplateHash")] = ts.number
	descriptionProps[ts.singleton("Reserved")] = stringArray
	descriptionProps[ts.singleton("Fields")] =
		ts.newtable(nil, { index = ts.number, readresult = fieldRecord, writeresult = fieldRecord }, nil)
	descriptionProps[ts.singleton("Boards")] =
		ts.newtable(nil, { index = ts.number, readresult = boardRecord, writeresult = boardRecord }, nil)
	add("Describe", fn({}, { ts.newtable(descriptionProps, nil, nil) }))

	add("Raw", ts.any)
	add("ServerStore", StoreDataType(S, Names))

	-- Read-only members avoid invariant type comparisons.
	for key, ty in props do
		api:setreadproperty(key, ty)
	end
	return api
end

-- selene: allow(undefined_variable)
type function BuildServerDataType(T, P, S, Names: type?)
	return BuildServerApi(T, P, S, Names, nil)
end

-- selene: allow(undefined_variable)
export type function ServerDataType(T, P)
	return BuildServerDataType(T, P, types.any, nil)
end

-- Sharing nodes across both APIs reduces the cost of checking a Scribe() call.
-- selene: allow(undefined_variable)
type function BuildBundleType(T, P, S, Names: type?)
	local ts = types
	local seed = BuildBundleSeed(P, BuildNodes(T, Names, ts.singleton("pair"), StripServerOnly(T)))
	local server = seed:readproperty(ts.singleton("Server"))
	local client = seed:readproperty(ts.singleton("Client"))
	local out = ts.newtable(nil, nil, nil)
	out:setreadproperty(ts.singleton("Server"), BuildServerApi(T, P, S, Names, server))
	out:setreadproperty(ts.singleton("Client"), BuildClientApi(T, S, Names, client))
	return out
end

--------------------------------------------------------------------------------
-- Typed field declarators
--------------------------------------------------------------------------------

export type Timed<T> = { __scribeTimed: T }
-- What a Scribe.Flags field reads back: the enabled member names. The label sits in
-- the metatable so a whole-table read shows the members rather than the label.
export type Flags = typeof(setmetatable({} :: { string }, {} :: { __scribeFlags: true }))
-- A set reads back as its members. Label in the metatable, as above.
export type SetOf<T> = typeof(setmetatable({} :: { T }, {} :: { __scribeSet: true }))
export type ServerOnly<T> = { __scribeServerOnly: T }
-- A derived field reads back as its output type, which may be a scalar, so the label
-- is an ordinary field stripped by unwrapWrappers rather than a metatable entry.
export type Derived<T> = { __scribeDerived: T }

export type NumberMeta = { Min: number?, Max: number? }
-- Scribe.Number only. `Precision` opts into a narrower wire form; Min and Max alone
-- select nothing. Kept off NumberMeta because a bounded Int already packs from its
-- own bounds, so Precision has nothing to say there.
export type FloatMeta = { Min: number?, Max: number?, Precision: (number | "f32")? }
-- Scribe.Big only. A bound past 1.8e308 must be written as a numeric string, because
-- a larger literal is already math.huge and the template validator rejects it.
export type BigMeta = { Min: (number | string)?, Max: (number | string)? }
export type StringMeta = { MaxLength: number? }
-- Scribe.CFrame only. The same knob as FloatMeta's Precision pointing the other way,
-- since a CFrame defaults to the lossy form. "exact" is the only value: a CFrame has no
-- intermediate widths to name.
export type CFrameMeta = { Precision: "exact"? }
-- Container declarator options. Not generic in the element type on purpose: an
-- element-typed option would let Luau infer the element type from it rather than
-- from `shape`, silently redefining the field.
-- Read-only fields accept partial option literals.
export type ArrayOpts = { read MaxItems: number?, read Evict: ("Front" | "Back")? }
export type SetOpts = { read MaxItems: number? }
export type CooldownOptions = { IncludeOfflineTime: boolean? }
export type MapKeyType = "integer" | "string"
-- What a Scribe.Big field reads back, which is also what the declarator returns.
-- `__scribeBig` lives in the metatable rather than in the fields: a label field travels
-- into every read, so `Get().Wealth.__scribeBig` would typecheck while being nil.
type BigFields = {
	M: number,
	E: number,
	--[[
	Formats the value with suffixes and rounded decimal places.
	]]
	Short: (self: any, decimals: number?) -> string,
	--[[
	Converts to a number; values outside its range may overflow or underflow.
	]]
	ToNumber: (self: any) -> number,
	-- Pow returns another big, typed `any` rather than BigValue: spelling the recursion
	-- here tips bundles in test/TypeCheck.luau past the solver's complexity budget. The
	-- accessor tree gets the real self-referential type from ValueType above.
	--[[
	Returns a new value raised to the given power.
	]]
	Pow: (self: any, n: number) -> any,
	--[[
	Returns the base-10 logarithm.
	]]
	Log10: (self: any) -> number,
	-- The marker stays shallow, like Pow; accessor reads gain exact recursive
	-- result types from bigValueType above. BigMath.Big is only the M/E shape.
	--[[
	Returns the sum as a new Big value.
	]]
	Add: (self: any, other: BigMath.Big | number | string) -> any,
	--[[
	Returns the difference as a new Big value.
	]]
	Subtract: (self: any, other: BigMath.Big | number | string) -> any,
	--[[
	Returns the product as a new Big value.
	]]
	Multiply: (self: any, other: BigMath.Big | number | string) -> any,
	--[[
	Returns the quotient as a new Big value.
	]]
	Divide: (self: any, other: BigMath.Big | number | string) -> any,
	--[[
	Returns a new Big value with the opposite sign.
	]]
	Negate: (self: any) -> any,
	--[[
	Returns -1, 0 or 1 for less than, equal to or greater than the other value.
	]]
	Compare: (self: any, other: BigMath.Big | number | string) -> number,
	--[[
	Returns whether both values are equal.
	]]
	Equals: (self: any, other: BigMath.Big | number | string) -> boolean,
}
type BigMt = { __scribeBig: true }
export type BigValue = typeof(setmetatable({} :: BigFields, {} :: BigMt))
-- What a Scribe.MapOf field reads back: the whole map. The declared key is a
-- singleton that has to become a real indexer key type, hence the type function; the
-- label and the key ride the metatable, as with Big, Flags and SetOf.
-- selene: allow(undefined_variable)
type function MapShape(K, V)
	local ts = types
	local key = if K:is("singleton") and K:value() == "integer" then ts.number else ts.string
	local out = ts.newtable(nil, { index = key, readresult = V, writeresult = V }, nil)
	local mt: { [type]: type } = {}
	mt[ts.singleton("__scribeMapKey")] = K
	out:setmetatable(ts.newtable(mt, nil, nil))
	return out
end
export type MapOf<K, V> = MapShape<K, V>
export type DictOpts = { read MaxKeys: number?, read MaxKeyLength: number? }

-- Template-aware config types. Annotate a config local with one and `Stat` / `Cost.Path`
-- become the template's numeric leaf-path union while `Grant` receives the typed accessor
-- tree. The annotation is required: in the same table literal that declares the template,
-- Luau widens the string literals before the template type is known.
export type LeaderboardConfig<T = any> = {
	Stat: StatPathsType<T, true>,
	Limit: number?,
	Scale: number?,
	-- Scribe.Big stats only: significant figures the ranking key carries, 1 to 15
	-- (default 12). Every extra figure costs a factor of ten of exponent range,
	-- because the two halves share one integer under 2^53.
	SigFigs: number?,
	Replicate: boolean?, -- default false: server-only (Data.GetLeaderboard on the server); true streams the board to clients
	RefreshInterval: number?, -- approximate seconds between reads of this board (default 60, floor 60, jittered)
	WriteInterval: number?, -- minimum seconds between changed-score writes per player/store (default 30, minimum 1); ignored for Server scope
	StoreName: string?, -- override the OrderedDataStore name (default "LB_<board>"); a periodic board appends the period
	Period: ("Daily" | "Weekly")?, -- a board that resets; nil is lifetime
	Mode: ("Gain" | "Peak")?, -- with Period: the gain since it began (default) or the peak seen in it
	Scope: ("Global" | "Server")?, -- "Server" ranks the players on this server, with no store behind it
}

export type ProductConfig<T = any> = {
	Id: number,
	Category: string?,
	Grant: ((data: BuildGrantDataType<T, NodeFunctionNames>, player: Player) -> ())?,
	Grants: string?,
	PaidRandom: boolean?,
}

export type PurchaseSpec<T = any> = {
	-- Strings and BigValue amounts require a Big currency.
	Cost: { Path: StatPathsType<T, true>, Amount: number | string | BigValue },
	Category: string?,
	ItemId: string,
	Grant: ((data: BuildGrantDataType<T, NodeFunctionNames>, player: Player) -> ())?,
	Meta: { [string]: any }?,
	IdempotencyKey: string?,
	PaidRandom: boolean?,
}

-- Loose, read-only option shapes. They deliberately do not depend on T: inside the
-- Scribe({ ... }) literal the template type is still being inferred, so strict fields
-- would widen and reject valid configs. Read-only props keep annotated strict tables
-- assignable.
type LeaderboardConfigLoose = {
	read Stat: string,
	read Limit: number?,
	read Scale: number?,
	read SigFigs: number?,
	read Replicate: boolean?,
	read RefreshInterval: number?,
	read WriteInterval: number?,
	read StoreName: string?,
	read Period: string?,
	read Mode: string?,
	read Scope: string?,
}

type ProductConfigLoose = {
	read Id: number,
	read Category: string?,
	read Grant: ((data: any, player: Player) -> ())?,
	read Grants: string?,
	read PaidRandom: boolean?,
}

-- Economy is loose for the same reason: a Resolve lambda's parameter would
-- generalize inside the literal and a strict field would reject it. Annotate a
-- config local with the exported `Scribe.EconomyConfig` for strict checking.
type EconomyCurrencyConfigLoose = {
	read Label: string?,
	read Fields: { Types.EconomyFieldSpec }?,
	read Resolve: ((player: any) -> { [string]: any })?,
}

type EconomyConfigLoose = {
	read Resolve: ((player: any) -> { [string]: any })?,
	read Prefix: boolean?,
	read Currencies: { read [string]: EconomyCurrencyConfigLoose }?,
	read LogEconomyEvent: Types.EconomyLogFn?,
}

--- Passed to ImportLegacyData and OnPlayerInit for pacing legacy-store reads.
export type MigrationContext = {
	--[[
	Waits for budget; returns success and a release function. Release after issuing requests.
	]]
	AwaitBudget: (requestType: string, count: number?, timeout: number?) -> (boolean, () -> ()),
}

export type ScribeOptions<T, S = any> = {
	Template: T,
	-- One unsaved tree per server, replicated to everyone.
	ServerStore: S?,
	Transport: (Types.ScribeTransport | "Default")?,

	Migrations: { [number]: (data: { [string]: any }) -> () }?,
	UserOwnsGamePassAsync: ((userId: number, passId: number) -> boolean)?, -- advanced/test seam
	GetPassOwnershipAsync: ((player: Player, passId: number) -> { [string]: any })?, -- advanced/test seam
	GetProductInfoAsync: ((assetId: number, infoType: any) -> { [string]: any }?)?, -- advanced/test seam
	GetPolicyInfoAsync: ((player: Player) -> { [string]: any }?)?, -- advanced/test seam
	DevMode: boolean?, -- advanced/test seam: overrides the RunService:IsStudio() default
	IsRunning: boolean?, -- advanced/test seam: overrides the RunService:IsRunning() default (false builds the edit-mode client half)
	MigrationShadow: boolean?, -- audit aid: re-runs migrations against raw pre-Reconcile data and warns on divergence (re-executes your migration bodies)
	-- Adopt data from another library, once, before Scribe has ever saved for this player.
	-- The third argument paces reads on the DataStore budget.
	ImportLegacyData: ((player: Player, userId: number, migration: MigrationContext) -> { [string]: any }?)?,
	MigrationConcurrency: number?, -- imports allowed to run at once; defaults to 2
	-- The fourth argument is the same MigrationContext: ImportLegacyData only fires for a
	-- player who has never saved, so a game already on Scribe finishes moving here.
	OnPlayerInit: ((
		player: Player,
		rawData: { [string]: any },
		isNewProfile: boolean,
		migration: MigrationContext
	) -> ())?,
	OnPlayerLeaving: ((player: Player, data: any, reason: LifecycleReason) -> ())?,

	-- persistence
	ProfileStoreIndex: string, -- REQUIRED: the DataStore name (each game must name its own store)
	ProfileKeyPrefix: string, -- REQUIRED: prefix for per-player keys (e.g. "PLAYER_"); "" means bare user-id keys
	SaveInterval: number?, -- seconds between autosaves per profile (default 300, floor 15)
	ProfileStore: any?, -- explicit ProfileStore module (module table or ModuleScript)
	Mode: ("Live" | "Mock" | "NoSave")?, -- persistence mode (default "Live"); overrides the legacy flags below
	TargetUserId: number?, -- load this user's profile instead of the joining player's
	-- Legacy persistence flags, superseded by Mode. Still honoured when Mode is
	-- absent; ignored (with a startup warning) when it is present.
	UseMock: boolean?,
	ViewedUserId: number?,
	OverriddenUserId: number?,
	DontSave: boolean?,
	ResetData: boolean?,
	LoadFailurePolicy: ("Kick" | "Wait")?,
	LoadTimeout: number?,
	EraseJoinTimeout: number?,
	VersionAheadPolicy: ("Kick" | "Allow")?, -- default "Kick": fail closed when data is from a newer deploy
	KickOnSessionEnd: boolean?,
	LoadFailureMessage: string?,
	-- Per-cause overrides for the kick text. Each falls back to LoadFailureMessage when
	-- that is set, and to its own wording otherwise, so naming one never flattens the rest.
	LegacyImportFailureMessage: string?,
	MigrationFailureMessage: string?,
	VersionAheadMessage: string?,
	SchemaFailureMessage: string?,
	RateLimitedMessage: string?,
	ErasingMessage: string?,
	SessionEndMessage: string?,
	-- Per-cause overrides for the session-end kick, falling back to SessionEndMessage.
	SessionStolenMessage: string?,
	SessionInterruptedMessage: string?,

	-- services
	Leaderboards: { read [string]: LeaderboardConfigLoose }?,
	PeriodReset: { read UtcOffset: number?, read WeekStart: string? }?, -- the clock periodic boards reset on: hours from UTC (-12 to 14, default 0) and the day a week starts (default Monday)
	Products: { read [string]: ProductConfigLoose }?,
	RetiredProducts: { read [string]: ProductConfigLoose }?,
	Passes: { [string]: PassConfig }?,
	Perks: { string }?,
	OwnReceipts: boolean?,

	-- exchanging
	Exchangeable: { [string]: ExchangeableSpec }?,
	PurchaseLog: {
		RobuxCap: number?,
		InGameCap: number?,
		ReplicateRobux: boolean?,
		ReplicateInGame: boolean?,
		PurchaseLogCategories: { string }?,
	}?,

	-- gifting
	GiftCooldown: number?,
	GiftMaxPending: number?,
	GiftIntentTTL: number?,
	PurchaseIdTTL: number?,
	MaxProcessedPurchaseIds: number?,
	MaxReceiptHistoryBytes: number?,
	PurchaseClaimTTL: number?,
	MaxPurchaseClaims: number?,
	AllowDuplicateGifts: boolean?,
	NoGiftIntentPolicy: ("GrantOrCredit" | "Hold")?,

	-- economy analytics
	Economy: EconomyConfigLoose?,

	-- behaviour / limits
	CommandRateLimit: number?,
	RequestTimeout: number?,
	MaxInboundBytes: number?,
	MaxInboundRetainedBytes: number?,
	MaxOutboundBytes: number?,
	MaxInboundFrameRate: number?,
	TransportChannel: string?,

	-- integrity
	BoundsPolicy: ("Clamp" | "Reject")?,
	WipeGuardPolicy: ("Warn" | "Block")?,
	SchemaPolicy: ("Warn" | "Reject")?, -- check stored data against the template at load; off when absent
	BudgetPolicy: "Defer"?, -- burst-drain eligible leaderboard writes and budget-pace erasure; background request pacing is always on
	WipeGuardShrinkRatio: number?,

	-- diagnostics
	LogLevel: ("Debug" | "Info" | "Warn" | "Error" | "Fatal")?,
	LogRingLevel: Types.LogLevel?,
	LogRingSize: number?, -- entries Log.GetRecent retains (default 512)
	StatusThresholds: { FailWindow: number?, FailCount: number?, RecoverStreak: number? }?,
	Banner: boolean?, -- default true: print one "Scribe vX.Y.Z ... ready" line on load
	StudioHook: boolean?, -- default false: the Studio debug hooks the Scribe Studio plugin reads
}

export type ServerData<T, S = any> = BuildServerDataType<T, Player, S, NodeFunctionNames>

export type ClientData<T, S = any> = BuildClientDataType<T, S, NodeFunctionNames>

-- Server accessor tree; clients use ClientData. Export an alias because type functions
-- cannot be called across modules: Scribe.ValueType<T> would resolve to any.
export type PlayerData<T> = BuildValueType<T, NodeFunctionNames, "server">

export type Bundle<T, S = any> = BuildBundleType<T, Player, S, NodeFunctionNames>

--[=[
	@within Scribe
	@interface Bundle
	@tag Setup
	.Server Server -- the server-side data API (use on the server)
	.Client Client -- the client-side data API (use on the client)
	What `Scribe(options)` returns. The same shared module is required on both
	sides; use `.Server` on the server and `.Client` on the client.
]=]

--[=[
	@within Scribe
	@interface ScribeOptions
	@tag Setup
	.Template T -- your data shape, built from plain values and declarators
	.ProfileStoreIndex string -- the DataStore name, which has no default
	.ProfileKeyPrefix string -- per-player key prefix such as "PLAYER_"; "" means bare user-id keys
	The table you hand `Scribe(options)`. Only the three fields above are
	required, and every other option has a working default, so the smallest real
	configuration is three lines long.

	Roughly fifty further options cover persistence, monetization, gifting,
	limits, integrity and diagnostics. Each is listed with its default, its
	accepted values and what happens when it is wrong in the
	[Configuration reference](../configuration.md), which is the source of truth
	for all of them. This entry deliberately does not restate that page.
]=]

--------------------------------------------------------------------------------
-- Exported type reference
--
-- Doc blocks for the exported types, gathered here rather than beside the declarations:
-- @interface/@type blocks are keyed by name, and half of these types are re-exported
-- from Types.luau with nothing here to sit beside. A new exported type needs a block or
-- it renders nowhere.
--------------------------------------------------------------------------------

--[=[
	@type Timed<T> { __scribeTimed: T }
	@tag Declarators
	What [Scribe.Timed] returns, and the type a cooldown field carries in your
	template. You never build one of these yourself. Emberfall declares
	`LastDaily = Scribe.Timed(86400)`, arms it with [Value.SetTimed], and asks
	about it with [Server.OnCooldown] and [Server.PeekCooldown]. See
	[Timers & Cooldowns](../time.md).
]=]

--[=[
	@type Flags { string }
	@tag Declarators
	What a [Scribe.Flags] field reads back: the member names currently enabled,
	not the full set of declared members. Emberfall's
	`Settings = Scribe.Flags({ "Music", "Sfx", "Tips" })` reads back as
	`{ "Music", "Tips" }` for a player who turned Sfx off. Flip one member with
	[Value.Enable], [Value.Disable] or [Value.Toggle], and test one with
	[Value.Has].
]=]

--[=[
	@type SetOf<T> { T }
	@tag Declarators
	What a [Scribe.SetOf] field reads back: its members, deduplicated and in
	sorted order, so two profiles holding the same members hold the same table.
	A set has no positions, so you change it with [Value.Add] and [Value.Remove]
	rather than by index, and both return `false` when they would be a no-op.
	See [Containers](../containers.md).
]=]

--[=[
	@type ServerOnly<T> { __scribeServerOnly: T }
	@tag Declarators
	Wraps a field so it never leaves the server. A [Scribe.ServerOnly] field is
	absent from the replicated tree entirely, so no part of it reaches the wire
	even inside a whole-subtree read, and a client cannot ask for it. Use it for
	anything an exploiter must not see, such as Emberfall's anti-cheat counters.
	See [Replication & Visibility](../visibility.md).
]=]

--[=[
	@type Derived<T> { __scribeDerived: T }
	@tag Declarators
	What [Scribe.Derived] returns. A derived field is computed from other fields
	rather than stored, so it is read-only and [Value.Set] on one throws.
	Emberfall's `Level` derives from `Xp`, recomputes whenever Xp changes, and
	replicates like any other field. See [Derived Fields](../derived.md).
]=]

--[=[
	@type MapOf<K,V> { [K]: V }
	@tag Declarators
	What a [Scribe.MapOf] field reads back: the whole map, keyed by the type you
	declared. Unlike a dictionary the key set is open, so Emberfall's
	`Friends = Scribe.MapOf("integer", { ... })` accepts any user id. Add and
	remove keys with [Value.Set] and [Value.Remove], and watch them with
	[Value.OnKeyAdded] and [Value.OnKeyRemoved].
]=]

--[=[
	@type MapKeyType "integer" | "string"
	@tag Declarators
	The key type you name in the first argument to [Scribe.MapOf]. It is a
	declaration rather than a hint. A DataStore serializes every object key to a
	string, so an integer map would come back holding `"123"` where it stored
	`123`; the declared type is what lets Scribe convert the keys back
	unambiguously on load.
]=]

--[=[
	@type BigValue
	@tag Declarators
	What a [Scribe.Big] field reads back, and what its arithmetic returns. It is
	an object rather than a number, so `data.Get().Wealth` hands you something
	carrying `.M`, `.E` and a handful of methods. Its surface has its own page:
	see [BigValue](bigvalue.md) and [Big Numbers](../big-numbers.md).
]=]

--[=[
	@interface FloatMeta
	.Min number? -- lowest accepted value; a write below it clamps or rejects per BoundsPolicy
	.Max number? -- highest accepted value
	.Precision (number | "f32")? -- opt in to a narrower wire form; omit to keep the full f64
	@tag Declarator options
	The options table for [Scribe.Number]. `Precision` is the only thing that
	narrows the field on the wire, and declaring Min and Max alone does not imply
	it. [Scribe.Int] takes Min and Max but refuses Precision, because a bounded
	integer already packs from its own bounds and there would be nothing left for
	Precision to say.
]=]

--[=[
	@interface BigMeta
	.Min (number | string)? -- lowest accepted value
	.Max (number | string)? -- highest accepted value
	@tag Declarator options
	The options table for [Scribe.Big]. A bound past 1.8e308 has to be written as
	a numeric string, because a larger Lua literal is already `math.huge` and the
	template validator rejects that. Emberfall caps prestige currency with
	`Scribe.Big(0, { Max = "1e400" })`.
]=]

--[=[
	@interface CFrameMeta
	.Precision "exact"? -- store and send the full-fidelity CFrame instead of the packed one
	@tag Declarator options
	The options table for [Scribe.CFrame]. A CFrame packs lossily by default,
	which is what you want for a saved checkpoint or camera. `"exact"` is the only
	other value, because a CFrame has no intermediate widths to offer the way a
	float does.
]=]

--[=[
	@interface ArrayOpts
	.MaxItems number? -- cap on length; growth past it is refused unless Evict is set
	.Evict ("Front" | "Back")? -- turn the cap into a rolling window, dropping from that end
	@tag Declarator options
	The options table for [Scribe.ArrayOf], and the only container options that
	include Evict. Without MaxItems the array grows unbounded, which is how a
	profile quietly outgrows its DataStore budget. Emberfall keeps a rolling
	combat log with `Scribe.ArrayOf(Scribe.String(""), { MaxItems = 50, Evict = "Front" })`.
	See [Containers](../containers.md).
]=]

--[=[
	@interface SetOpts
	.MaxItems number? -- cap on membership; growth past it is refused
	@tag Declarator options
	The options table for [Scribe.SetOf]. The cap always refuses rather than
	evicting, and Evict itself is rejected as an unknown option here, because a
	set has no oldest member to drop.
]=]

--[=[
	@interface DictOpts
	.MaxKeys number? -- cap on how many keys the container may hold
	.MaxKeyLength number? -- cap on the byte length of any one key, string keys only
	@tag Declarator options
	The options table for [Scribe.DictOf] and [Scribe.MapOf]. Both caps matter
	because keys are attacker-controlled the moment a client command can name
	one, and an unbounded key set is the quickest way past a profile's size
	limit. MaxKeyLength counts bytes rather than characters, and an integer
	[Scribe.MapOf] refuses it outright, where it would read as a cap that does
	nothing.
]=]

--[=[
	@interface PurchaseSpec
	.Cost { Path: string, Amount: number | string | BigValue } -- the numeric field to debit, and by how much
	.ItemId string -- what is being bought; recorded on the log entry
	.Category string? -- a grouping label of your choosing, for filtering later
	.Grant ((data, player) -> ())? -- runs inside the same transaction as the debit
	.Meta { [string]: any }? -- extra fields stored with the log entry
	.IdempotencyKey string? -- max 64 bytes; two calls carrying the same key apply once
	.PaidRandom boolean? -- applies paid-random policy checks
	@tag Monetization
	The table you hand [Server.Purchase] for a soft-currency purchase. The debit
	and the Grant either both happen or neither does, so a Grant that throws
	leaves the balance exactly where it was. A refused purchase claims nothing,
	which is why retrying after one still works even with a key.

	For a [Scribe.Big] currency, `Amount` accepts a number, a numeric string up to
	256 bytes, or a [BigValue](bigvalue.md). Other currencies require a number.
	This is checked at runtime; the types accept every form on every cost path.
	See [Monetization](../monetization.md).
]=]

--[=[
	@interface PurchaseFilter
	.Kind ("Robux" | "InGame")? -- Robux receipts, soft-currency purchases, or both when omitted
	.Category string? -- match the Category recorded on the purchase
	.ItemId string? -- match a single item id
	.Since number? -- only entries at or after this Unix timestamp, in seconds
	.Limit number? -- the most recent N matches
	@tag Monetization
	The optional filter you pass [Server.GetPurchases] or [Client.GetPurchases].
	The fields combine with AND, so omitting all of them returns the whole
	retained log, which is itself capped. See [Monetization](../monetization.md).
]=]

--[=[
	@interface PassTrial
	.EndsAt number? -- expected end in Unix seconds, nil if unknown
	@tag Monetization
	Returned by [Server.GetTrial] and [Client.GetTrial]. Display `EndsAt` as an
	estimate. Scribe reports expiry after Roblox confirms it.
	See [Monetization](../monetization.md#pass-free-trials).
]=]

--[=[
	@interface EconomyMeta
	.Flow ("Source" | "Sink")? -- default: Increment is a Source, Decrement is a Sink
	.TransactionType (Enum.AnalyticsEconomyTransactionType | string)? -- default "Gameplay"
	.ItemSku string? -- what was bought or awarded
	.Currency string? -- override the logged currency label; defaults to the field's name
	.Fields { [string]: any }? -- values for the custom fields you declared in Economy
	@tag Monetization
	The tag you pass [Value.Increment] or [Value.Decrement] to have Scribe emit a
	Roblox economy event alongside the write. Every field is optional and an
	untagged Increment emits nothing, so you opt in per call rather than per
	field. `Source` and `Item` are still accepted as aliases of TransactionType
	and ItemSku. See [Economy Analytics](../economy.md).
]=]

--[=[
	@interface LeaderboardEntry
	.Rank number -- 1 for the top entry
	.UserId number -- the player's user id
	.Name string -- the username recorded when the score was written
	.Score (number | BigScore) -- a big board hands back the big itself, not the packed key
	@tag Leaderboards
	One row of the array [Server.GetLeaderboard] and [Client.GetLeaderboard]
	return. `Name` is a snapshot rather than a live lookup, so a player who has
	since changed their username shows the old one until their score is written
	again. See [Leaderboards](../leaderboards.md).
]=]

--[=[
	@interface ExchangeLeg
	.Path { string } -- the exchangeable path, a top-level field or container
	.Kind ("Key" | "Qty" | "Stack") -- whole entry, an amount, or part of a stacked entry
	.Key any? -- Key and Stack: the container key, set member or array value
	.Amount number? -- Qty and Stack: how much to move
	@tag Exchange
	One item in a basket handed to [Server.Exchange.Attempt], naming what that player
	GIVES. Every `Path` must be declared in the `Exchangeable` option, and a leg is
	checked against that list by path AND by kind before any value moves. See
	[Exchange](../exchange.md).
]=]

--[=[
	@interface OpenLeg
	.Path { string } -- the path the value came from, or is going to
	.Kind string -- "Key", "Qty" or "Stack"
	.Key any? -- the container key, where the leg has one
	.Amount number? -- how much, for a Qty or Stack leg
	@tag Exchange
	One leg of what a player has staked or is owed, as reported by
	[Server.Exchange.Open]. Freshly built on every call and aliases nothing in Scribe's
	ledger, so it is safe to keep or mutate.
]=]

--[=[
	@interface OpenExchange
	.Id string -- the exchange id, which the operator verbs take
	.State ("Claimed" | "Staked" | "Delivering") -- how far this exchange got
	.Partner number? -- the counterparty's UserId
	.Staked { OpenLeg } -- what this player handed over
	.Owed { OpenLeg } -- what this player is owed
	.Since number? -- Unix timestamp the exchange reached its current state
	@tag Exchange
	One open exchange, as reported by [Server.Exchange.Open]. Escrow takes value out of
	the balance on purpose and resolution is not time bounded, so `Staked` and `Owed`
	are how a game shows a player where their items went rather than leaving them
	looking at a hole. See [Exchange](../exchange.md).
]=]

--[=[
	@interface SaveInfo
	.Dirty boolean -- true when there are writes that have not reached the DataStore
	.LastSaveAt number? -- Unix timestamp of the last successful save, in seconds; nil before the first
	.LastResult ("Ok" | "Fail")? -- how the last save attempt ended
	.Size number? -- approximate bytes written by the last successful save
	@tag Diagnostics
	What [Server.GetSaveInfo] and [Client.GetSaveInfo] return. `Size` is the field
	worth watching: a profile creeping toward the DataStore limit shows up here
	long before a save actually starts failing. See
	[Diagnostics](../diagnostics.md).
]=]

--[=[
	@interface BudgetSnapshot
	.Available boolean -- false when the engine could not be asked at all
	.Reason string? -- why not, when Available is false
	.Budgets { [string]: number } -- remaining requests, keyed by DataStoreRequestType name
	.At number -- Unix timestamp when the snapshot was taken, in seconds
	@tag Diagnostics
	What [Scribe.GetBudgetSnapshot] returns. It is resolved per call and never
	cached, and a server with no DataStoreService at all, such as a simulated
	one, reports Available false rather than raising. See
	[Diagnostics](../diagnostics.md).
]=]

--[=[
	@interface LogEntry
	.At number -- Unix timestamp when the entry was recorded, in seconds
	.Level LogLevel -- Debug through Fatal
	.Category LogCategory -- which subsystem emitted it
	.Code LogCode -- the stable identifier you branch on
	.Message string -- human-readable text, not stable across versions
	.Context { [string]: any }? -- structured detail; the keys vary by Code
	@tag Diagnostics
	One record from [Scribe.GetRecentLogs], and the single argument every sink
	registered with [Scribe.AddLogSink] receives. Branch on `Code`, never on
	`Message`. See [Diagnostics](../diagnostics.md).
]=]

--[=[
	@type LogLevel "Debug" | "Info" | "Warn" | "Error" | "Fatal"
	@tag Diagnostics
	How severe a [LogEntry] is. `LogLevel` filters the console and default sinks;
	`LogRingLevel` controls retained history. A sink can set its own `Level`.
]=]

--[=[
	@interface LogSinkOptions
	.Level LogLevel? -- minimum severity; defaults to the configured LogLevel
	.MaxQueued number? -- waiting entries per sink, 1 to 4096; default 128
	@tag Diagnostics
	Options for [Scribe.AddLogSink]. One callback runs at a time per sink.
]=]

--[=[
	@type LeaderboardStatus "Starting" | "Healthy" | "Degraded"
	@tag Leaderboards
	Health of one board, independent of profile persistence health.
]=]

--[=[
	@type LoadPhase "WaitingForErase" | "AcquiringSession" | "ReadingProfile" | "Retrying" | "Initializing" | "Importing" | "ImportThrottled"
	@tag Lifecycle
	The stage of a pending load, returned by [Server.GetState].
]=]

--[=[
	@interface LeaderboardStatusInfo
	.Status LeaderboardStatus -- Starting before a refresh succeeds or a failure is reported
	.PendingWrites number -- latest scores waiting to be written, including rejected scores
	.RetryingWrites number -- pending scores whose last write failed
	.RejectedWrites number -- permanently rejected scores waiting for a new value
	.LastReadAt number? -- Unix timestamp of the last successful refresh
	.ReadAge number? -- seconds since the last successful refresh
	.LastWriteAt number? -- Unix timestamp of the last successful write
	.LastReadError string? -- current refresh failure
	.LastWriteError string? -- latest write failure
	@tag Leaderboards
	Returned by [Server.GetLeaderboardStatus]. Reading it makes no requests.
]=]

--[=[
	@interface LeaderboardSnapshotEntry
	.BundleId number -- stable within this process; distinguishes bundles
	.Name string -- configured board name
	.Status LeaderboardStatus -- current board health
	.PendingWrites number -- queued, in-flight and rejected scores
	.RetryingWrites number -- pending scores whose last write failed
	.RejectedWrites number -- rejected scores waiting for a changed value
	.LastReadAt number? -- Unix timestamp of the last successful refresh
	.ReadAge number? -- seconds since that refresh
	.LastWriteAt number? -- Unix timestamp of the last successful write
	.LastReadError string? -- current refresh failure
	.LastWriteError string? -- latest write failure
	@tag Diagnostics
	One record from [Scribe.GetLeaderboardSnapshot].
]=]

--[=[
	@interface BundleDescription
	.Format number -- 1. Increases when a key is removed or changes meaning
	.Scribe string -- Scribe version
	.Store { Name: string, KeyPrefix: string, Mode: "Live" | "Mock" | "NoSave" } -- the profile key is KeyPrefix followed by the user ID
	.SchemaVersion number -- highest migration step, or 1
	.TemplateHash number -- hash of the compiled layout, including ServerStore
	.Reserved { string } -- library-owned roots excluded from Fields
	.Fields { FieldDescription } -- player fields, parents first and siblings sorted by name
	.Boards { BoardDescription } -- leaderboards sorted by name
	@tag Tooling
	[Server.Describe] returns this table for JSON encoding. Empty tables encode as `[]`.
	Compare `Fields` to detect changed defaults outside container elements. With
	`Validate = true`, [Server.UpdateOffline] requires a matching `SchemaVersion`.
]=]

--[=[
	@interface FieldDescription
	.Path { string } -- keys from the player root, with "[]" for a container element
	.Kind "leaf" | "table"
	.Type "number" | "int" | "boolean" | "string" | "enum" | "flags" | "big" | "buffer" | "datatype" | "table"
	.Datatype string? -- Roblox datatype name, such as "Vector3"
	.Visibility "Replicated" | "ServerOnly" | "Shared"
	.Persist boolean? -- saved with the profile
	.Derived boolean? -- computed from other fields
	.Dynamic boolean? -- a factory seeds new profiles
	.Timed boolean? -- returns to its default on expiry
	.Nullable boolean? -- optional field, absent on new profiles
	.Packed boolean? -- datatype stored as a buffer, or Big as { mantissa, exponent }
	.Min (number | string)? -- lower bound, possibly a numeric string for Big
	.Max (number | string)? -- upper bound
	.Precision (number | string)? -- "f32", a fixed-point step or a datatype precision name
	.MaxLength number? -- Scribe.String's byte limit
	.Members { string }? -- enum or flag names in declared order
	.Container ("Array" | "Dict")? -- "Array" for ArrayOf/SetOf, "Dict" for DictOf/MapOf
	.KeyType ("integer" | "string")? -- Scribe.MapOf's key type
	.MaxItems number?
	.MaxKeys number?
	.MaxKeyLength number?
	.Unique boolean? -- sorted, unique SetOf members
	.Evict ("Front" | "Back")? -- end to drop when an array exceeds MaxItems
	.Closed boolean? -- element record with fixed fields
	.Default any -- template default when available
	.DefaultOmitted boolean? -- factory or default omitted from JSON
	@tag Tooling
	[Server.Describe] includes metadata flags only when true. For records with
	children, look up each child's default by path. Optional and derived fields
	omit `Default`. Packed buffers and factory defaults set `DefaultOmitted`.

	For example, `{ "Inventory", "[]", "Count" }` describes `Count` on each inventory entry.
]=]

--[=[
	@interface BoardDescription
	.Name string
	.Stat { string } -- the field path the board ranks
	.Scope "Global" | "Server" -- only Global boards have store names
	.Period "AllTime" | "Daily" | "Weekly"
	.Mode ("Gain" | "Peak")? -- periodic boards only
	.Big boolean? -- ranks packed Scribe.Big scores
	.SigFigs number? -- significant figures in a packed Big score
	.Scale number -- plain scores are stored as floor(score * Scale + 0.5)
	.Limit number -- number of top entries to read (1 to 100)
	.StoreName string? -- base store name before the period suffix
	.Store string? -- current global board store name, including any period suffix
	.PeriodIndex number? -- current day or week under PeriodReset
	@tag Tooling
	[Server.Describe] reports the store name at the time of the call. A live global
	board keys entries by user ID as a string. Mock and NoSave boards use memory.
]=]

--[=[
	@type LogCategory "Persistence" | "Replication" | "Transport" | "Commands" | "Leaderboards" | "Monetization" | "Gifting" | "Integrity" | "Lifecycle" | "Derived"
	@tag Diagnostics
	Which subsystem emitted a [LogEntry]. A sink added with [Scribe.AddLogSink]
	usually filters on this rather than on individual codes, so you can route
	Persistence somewhere loud and Replication somewhere quiet.
]=]

--[=[
	@type LogCode
	@tag Diagnostics
	The stable identifier on a [LogEntry], such as `PROFILE_LOAD_FAILED`. There
	are over 150 of them, and every one is listed with its meaning, its severity
	and what to do about it in the [Log Code Reference](../log-codes.md). This is
	the field to branch on. `Message` is prose and is free to change between
	versions.
]=]

--[=[
	@type LifecycleReason "load-failed" | "migration-failed" | "erasing" | "session-ended" | "player-left" | "shutdown" | "still-loading" | "timeout"
	@tag Reasons
	Why a data session ended, or why waiting for data produced no tree. There is
	one value per state so you can branch exhaustively. It is the second return
	of [Server.WaitForData], the argument [Server.SessionEnded] fires with, and
	the reason [Server.GetState] stores. The names are also on [Scribe.Reason] if
	you would rather not spell the strings. See
	[Session Lifecycle](../lifecycle.md).
]=]

--[=[
	@type RequestReason "rate-limited" | "not-ready" | "unknown-command" | "bad-args" | "bad-idempotency-key" | "error" | "reply-encode-failed" | "timeout" | "send-failed" | "edit-mode" | "mock-error"
	@tag Reasons
	Why Scribe itself refused a [Client.Request]. The last four are produced on
	the client and never reach the server. A handler that throws yields "error",
	and its traceback goes to the COMMAND_ERROR log rather than to the client, so
	an exploiter learns nothing from a crash. The names are also on
	[Scribe.RequestReason]. See [Commands & Requests](../commands.md).
]=]

--[=[
	@type PurchaseReason "player data not loaded" | "invalid Cost spec" | "invalid Cost amount" | "invalid cost path" | "cost path is not a spendable number" | "insufficient funds" | "paid random items are not available for this account" | "cannot check account settings right now; try again in a moment" | "invalid IdempotencyKey"
	@tag Reasons
	The fixed refusals of [Server.Purchase]. They are not exhaustive over the
	second return: a Grant that throws passes its own error text through instead.
	Test for `"insufficient funds"` specifically rather than assuming any other
	string is one of these. The names are also on [Scribe.PurchaseReason].
]=]

--[=[
	@type GiftReason
	@tag Reasons
	The fixed refusals of [Server.PromptGift]. Each one is a finished sentence you
	can show a player unaltered: `"buyer data not loaded"`,
	`"invalid recipient"`, `"cannot gift yourself"`, `"gift cooldown"`,
	`"product retired"`,
	`"too many pending gifts"`, `"recipient already owns this"`,
	`"data services are experiencing issues; try again later"`,
	`"could not reserve gift credit; try again later"`,
	`"could not deliver gift; try again later"`,
	`"gift delivery could not be confirmed; do not send it again"`,
	`"could not record gift intent; try again later"`,
	`"a gift of this item is already pending; try again shortly"`,
	`"paid random items are not available for this account"` and
	`"cannot check account settings right now; try again in a moment"`. Two further
	refusals interpolate a value and so cannot be members. The names are also on
	[Scribe.GiftReason]. See [Gifting](../gifting.md).

	The last two delivery refusals are not interchangeable. `DeliveryFailed` means
	the gift provably did not go out and a spent credit has been handed back, so a
	retry is the right advice. `DeliveryUnconfirmed` means the delivery write may
	have landed with only its answer lost: the credit stays spent on purpose, and a
	retry would send a SECOND gift under an id the recipient cannot dedupe. Show
	them as different outcomes.
]=]

--[=[
	@interface MigrationContext
	@tag Setup
	.AwaitBudget (requestType: string, count: number?, timeout: number?) -> (boolean, () -> ()) -- pace a legacy read on the DataStore request budget
	The third argument to `ImportLegacyData` and the fourth to `OnPlayerInit`, for
	pacing reads of the stores you are migrating away from.

	`AwaitBudget` yields until `count` requests of that type are spare or `timeout`
	passes (default 120 seconds), then returns whether they were granted plus a
	release. Waiters are served first come, first served, per request type, and a
	queued one shows as `"ImportThrottled"` on [Server.GetState].

	Release once you stop asking, not when a read succeeds: the request counts either
	way. Retry on a fresh grant, never release before the call returns, and when in
	doubt do nothing. See [Migrating to Scribe](../migrating.md).
]=]

--[=[
	@interface ProductConfig
	@tag Monetization
	.Id number -- the developer product id
	.Category string? -- purchase-log category, for [Server.GetPurchases]
	.Grant ((data, player) -> ())? -- grants to the buyer or gift recipient inside a transaction. Must not yield.
	.Grants string? -- name of a perk to set instead of, or as well as, running Grant
	.PaidRandom boolean? -- a paid random item, refused on every purchase path for a player whose policy restricts them
	One entry in the `Products` table. See [Monetization](../monetization.md).
]=]

--[=[
	@interface PassConfig
	@tag Monetization
	.Id number -- the game pass id
	.Category string? -- purchase-log category, for [Server.GetPurchases]
	One entry in the `Passes` table. The pass name is its own ownership key, so
	[Server.Owns] answers for it with no extra declaration.
]=]

--[=[
	@interface LeaderboardConfig
	@tag Leaderboards
	.Stat string -- dotted path to the field being ranked
	.Limit number? -- entries to keep (default 100)
	.Scale number? -- multiplier applied before the score is stored as an integer
	.SigFigs number? -- Scribe.Big stats only: ranking-key significant figures, 1 to 15 (default 12)
	.Replicate boolean? -- default false (server-only); true streams the board to clients
	.RefreshInterval number? -- approximate seconds between reads (default 60, floor 60, jittered)
	.WriteInterval number? -- minimum seconds between changed-score writes per player/store (default 30, minimum 1); ignored for Server scope
	.StoreName string? -- override the OrderedDataStore name (default "LB_<board>"); a periodic board appends the period
	.Period ("Daily" | "Weekly")? -- a board that resets on the bundle's `PeriodReset` clock; nil is lifetime
	.Mode ("Gain" | "Peak")? -- with Period: rank the gain since it began (default) or the peak seen in it
	.Scope ("Global" | "Server")? -- "Server" ranks the players on this server only, with no store, no request cost, and a 5 second default refresh
	One entry in the `Leaderboards` table. See [Leaderboards](../leaderboards.md).
]=]

--[=[
	@interface ExchangeableSpec
	@tag Exchange
	.Path { string } -- the container or balance a leg may move
	.Kind "Key" | "Qty" | "Stack" -- whole entry, an amount off a balance, or part of a stack
	.Count string? -- Stack only: the field holding the count
	.Identity { string }? -- fields that decide whether two stack entries are the same item
	.Ignore { string }? -- fields excluded from that identity check
	One entry in the `Exchangeable` allowlist. Nothing moves through
	[Server.Exchange] unless a spec permits it. See [Exchange](../exchange.md).
]=]

--[=[
	@interface ScribeTransport
	@tag Setup
	.Name string -- shown in transport diagnostics
	.MaxFrameBytes number? -- largest buffer this channel wants in one call; only ever lowers the budget
	.SendToClient (self, player: Player, bytes: buffer) -> () -- server to one client
	.SendToAllClients ((self, bytes: buffer) -> ())? -- optional broadcast fast path
	.ListenServer (self, callback: (player: Player, bytes: buffer) -> ()) -> () -- server inbound
	.SendToServer (self, bytes: buffer) -> () -- client to server
	.ListenClient (self, callback: (bytes: buffer) -> ()) -> () -- client inbound
	.Release ((self) -> ())? -- optional; Client.Stop calls it to disconnect what ListenClient connected
	A replacement for Scribe's built-in RemoteEvent channel, passed as `Transport`.
	See [Custom transports](../transports.md).
]=]

--[=[
	@interface EconomyConfig
	@tag Diagnostics
	.Resolve ((player: Player) -> { [string]: any })? -- ambient values shared across every currency
	.Prefix boolean? -- format custom-field values as "Team - Red" (default true)
	.Currencies { [string]: EconomyCurrencyConfig }? -- per-currency overrides
	.LogEconomyEvent EconomyLogFn? -- advanced/test seam; defaults to AnalyticsService
	The `Economy` option. Declares how a tagged [Value.Increment] reaches Roblox's
	economy dashboard. See [Economy Analytics](../economy.md).
]=]

--[=[
	@interface EconomyCurrencyConfig
	@tag Diagnostics
	.Label string? -- logged currency name (default: the field's name)
	.Fields { EconomyFieldSpec }? -- up to three dimensions, mapped to CustomField01/02/03 in order
	.Resolve ((player: Player) -> { [string]: any })? -- ambient values for this currency, merged over the global Resolve
	One entry in [EconomyConfig]'s `Currencies` table.
]=]

--[=[
	@type EconomyFieldSpec string | { Name: string, Prefix: boolean? }
	@tag Diagnostics
	One custom-field dimension in [EconomyCurrencyConfig]. A bare string names the
	field; the table form also turns the "Label - Value" prefix off for that field.
]=]

--[=[
	@type EconomyLogFn (userId: number, flowType, currency: string, amount: number, endBalance: number, transactionType: string, itemSku: string?, fields: { [string]: any }?) -> ()
	@tag Diagnostics
	The seam [EconomyConfig] uses to reach `AnalyticsService:LogEconomyEvent`.
	Replace it in tests; leave it alone in a live game.
]=]

--[=[
	@type Status "Healthy" | "Degraded" | "Outage"
	@tag Diagnostics
	Scribe's view of whether DataStores are answering, from [Scribe.GetStatus],
	[Client.GetServiceStatus] and [Scribe.OnStatusChanged].
]=]

--[=[
	@type CooldownOptions { IncludeOfflineTime: boolean? }
	@tag Declarator options
	The optional second argument to [Server.OnCooldown]. Set
	`IncludeOfflineTime = false` for a cooldown that only ticks while the player is
	in the server.
]=]

--[=[
	@type NumberMeta { Min: number?, Max: number? }
	@tag Declarator options
	The bounds table accepted by [Scribe.Int] and read back from a field as
	`Value.Min` and `Value.Max`.
]=]

--[=[
	@type StringMeta { MaxLength: number? }
	@tag Declarator options
	The options table accepted by [Scribe.String].
]=]

--[=[
	@type PlayerData<T> ValueType<T>
	@tag Setup
	One player's server accessor tree: `Data[player]` or `Data.Get(player)`.
	Use this alias when passing player data to a function. The client uses [ClientData],
	which omits `ServerOnly` fields, `SetTimed` and `ExtendTimed`. A helper that reads
	one field on either side can take [ReadableNode].
]=]

--[=[
	@type ReadableNode<T> { read Get: () -> T, read Observe: ..., read Changed: ... }
	@tag Setup
	The `Get`, `Observe` and `Changed` methods shared by all accessors, on server and
	client. Use it for a helper that reads one field; `T` is the field's value type.
]=]

--[=[
	@type ServerData<T, S = any> BuildServerDataType<T, Player, S>
	@tag Setup
	The type of the `.Server` half of [Bundle], for annotating a variable that holds
	it. Pass the server-store template as `S` to type its accessors too.
]=]

--[=[
	@type ClientData<T, S = any> BuildClientDataType<T, S>
	@tag Setup
	The type of the `.Client` half of [Bundle]. `Scribe.ServerOnly` roots are absent
	from it. Pass the server-store template as `S` to type its visible accessors too.
]=]

--[=[
	@interface Op
	@tag Diagnostics
	.Kind "Init" | "Set" | "Insert" | "Remove" | "Clear" -- what the change did
	.Path { string | number } -- the field it landed on, from the root
	.Value unknown? -- the new value, absent for Remove and Clear
	.Index number? -- array position, for Insert and Remove
	One replicated change, as the debug hook and the Studio plugin's change feed
	see it. You never build one; it is the shape handed to a stream digest.
]=]

--[=[
	@type ScribeModule typeof(Scribe) & <T, S>(options: ScribeOptions<T, S>) -> Bundle<T, S>
	@tag Setup
	The module itself: every `Scribe.*` declarator and helper, plus the call
	signature that builds a [Bundle]. Name it when you pass the module around.
]=]

--------------------------------------------------------------------------------
-- Runtime
--------------------------------------------------------------------------------

local KNOWN_OPTION_KEYS: { [string]: boolean } = {
	Template = true,
	ServerStore = true,
	Exchangeable = true,
	Transport = true,
	TransportChannel = true,
	Migrations = true,
	UserOwnsGamePassAsync = true,
	GetPassOwnershipAsync = true,
	GetProductInfoAsync = true,
	GetPolicyInfoAsync = true,
	DevMode = true,
	IsRunning = true,
	MigrationShadow = true,
	ImportLegacyData = true,
	MigrationConcurrency = true,
	OnPlayerInit = true,
	OnPlayerLeaving = true,
	ProfileStoreIndex = true,
	ProfileKeyPrefix = true,
	SaveInterval = true,
	ProfileStore = true,
	Mode = true,
	TargetUserId = true,
	UseMock = true,
	ViewedUserId = true,
	OverriddenUserId = true,
	DontSave = true,
	ResetData = true,
	LoadFailurePolicy = true,
	LoadTimeout = true,
	EraseJoinTimeout = true,
	VersionAheadPolicy = true,
	KickOnSessionEnd = true,
	LoadFailureMessage = true,
	LegacyImportFailureMessage = true,
	MigrationFailureMessage = true,
	VersionAheadMessage = true,
	SchemaFailureMessage = true,
	RateLimitedMessage = true,
	ErasingMessage = true,
	SessionEndMessage = true,
	SessionStolenMessage = true,
	SessionInterruptedMessage = true,
	Leaderboards = true,
	PeriodReset = true,
	Products = true,
	RetiredProducts = true,
	Passes = true,
	Perks = true,
	OwnReceipts = true,
	PurchaseLog = true,
	GiftCooldown = true,
	GiftMaxPending = true,
	GiftIntentTTL = true,
	PurchaseIdTTL = true,
	MaxProcessedPurchaseIds = true,
	MaxReceiptHistoryBytes = true,
	PurchaseClaimTTL = true,
	MaxPurchaseClaims = true,
	AllowDuplicateGifts = true,
	NoGiftIntentPolicy = true,
	Economy = true,
	CommandRateLimit = true,
	RequestTimeout = true,
	MaxInboundBytes = true,
	MaxInboundRetainedBytes = true,
	MaxOutboundBytes = true,
	MaxInboundFrameRate = true,
	BoundsPolicy = true,
	WipeGuardPolicy = true,
	SchemaPolicy = true,
	BudgetPolicy = true,
	WipeGuardShrinkRatio = true,
	LogLevel = true,
	LogRingLevel = true,
	LogRingSize = true,
	StatusThresholds = true,
	Banner = true,
	StudioHook = true,
}

--[[
Builds the server and client data APIs from a template and options.
]]
local function buildBundle<T, S>(options: ScribeOptions<T, S>): Bundle<T, S>
	if type(options) ~= "table" then
		error("Scribe: options must be a table", 2)
	end
	if type((options :: any).Template) ~= "table" then
		error("Scribe: options.Template is required and must be a table", 2)
	end
	local anyOpts = options :: any
	-- Server only on purpose: the client reads neither of these. Validating them before
	-- the realm branch would force the live DataStore name and key format into the shared
	-- module every client requires, rather than behind `if RunService:IsServer()`.
	if Runtime.Read().IsServer then
		-- Storage location is intentional, never defaulted: two games (or a test
		-- build) accidentally sharing the "Default" store is a silent data hazard.
		if type(anyOpts.ProfileStoreIndex) ~= "string" or anyOpts.ProfileStoreIndex == "" then
			error("Scribe: options.ProfileStoreIndex is required: name your game's DataStore explicitly", 2)
		end
		-- Required, but "" is legitimate: it means bare user-id keys, which is what a
		-- game adopting an existing store keyed only by user id needs. Absent or
		-- non-string is still an error, so the choice stays explicit.
		if type(anyOpts.ProfileKeyPrefix) ~= "string" then
			error(
				'Scribe: options.ProfileKeyPrefix is required: set a per-player key prefix (e.g. "PLAYER_"), or "" for bare user-id keys',
				2
			)
		end
	end

	-- Scribe.Configure refuses to run past this point, because its process-wide values
	-- are applied during construction. Set after the option guards, so a call that
	-- only fails a guard does not poison the flag for a later Configure.
	Config.BundleConstructed = true

	-- Luau does not reject unknown table keys, so a misspelled option name is silently
	-- ignored. Catch it in Studio with a startup warning.
	if RunService:IsStudio() then
		for key in options :: any do
			if type(key) == "string" and not KNOWN_OPTION_KEYS[key] then
				Log.Warn(
					"Lifecycle",
					"UNKNOWN_OPTION",
					`unknown Scribe option "{key}": check the spelling`,
					{ Option = key }
				)
			end
		end
	end

	local anyOptions = options :: any
	local purchaseLog = anyOptions.PurchaseLog or {}
	-- Purchase logs are server-only unless explicitly opted in: they exist for
	-- auditing/support first, and most games never show them to the client.
	local compiled = Template.Compile(anyOptions.Template, {
		ReplicateRobuxLog = purchaseLog.ReplicateRobux == true,
		ReplicateInGameLog = purchaseLog.ReplicateInGame == true,
		ServerStore = anyOptions.ServerStore,
	})

	-- Template safety: deep-freeze after compilation; any accidental
	-- mutation of the shared template throws at the call site.
	Util.deepFreeze(anyOptions.Template)
	Util.deepFreeze(anyOptions.ServerStore)

	-- A Sandboxed script cannot fire a non-Sandboxed event, so a Sandboxed Scribe
	-- silently never sends a replication frame and nothing syncs. Usually caused by
	-- inserting the package from the toolbox rather than syncing it from source.
	local sandboxOk, sandboxed = pcall(function()
		return (script :: any).Sandboxed
	end)
	if sandboxOk and sandboxed == true then
		Log.Warn(
			"Lifecycle",
			"SANDBOXED",
			"the Scribe package is Sandboxed, so it cannot fire its replication RemoteEvents and nothing will sync. "
				.. "Set Sandboxed = false on the Scribe package (and ProfileStore).",
			{}
		)
	end

	-- Studio edit mode uses the client to avoid creating RemoteEvents in the place.
	local half = Runtime.Half(anyOptions.IsRunning)
	local isRunning = if anyOptions.IsRunning ~= nil then anyOptions.IsRunning == true else Runtime.Read().IsRunning

	local bundle: any
	if half ~= "Client" then
		local Server = require(script.Server) :: any
		local serverData = if half == "Offline"
			then Server.newOffline(anyOptions, compiled)
			else Server.new(anyOptions, compiled)
		local clientStub = setmetatable({}, {
			__index = function()
				error("Scribe: the Client API is not available on the server", 2)
			end,
		})
		bundle = { Server = serverData, Client = clientStub }
	else
		local Client = require(script.Client) :: any
		local clientData = Client.new(anyOptions, compiled)
		local serverStub = setmetatable({}, {
			__index = function()
				error(
					if isRunning
						then "Scribe: the Server API is not available on the client. Client writes go through Data.Request commands"
						else "Scribe: the Server API is not available in edit mode. Scribe builds only the client half there (storybooks, the command bar)",
					2
				)
			end,
		})
		bundle = { Server = serverStub, Client = clientData }
	end

	-- Studio-only: expose the (frozen) raw template so Scribe Studio's
	-- edit-mode lint can introspect the canonical bundle-returning module.
	if RunService:IsStudio() then
		bundle.__ScribeTemplate = anyOptions.Template
	end

	return bundle :: any
end

--[=[
	@class Scribe

	The module you require and call. `Scribe(options)` compiles your template
	and returns a `{ Server, Client }` bundle. Use `.Server` on the server and
	`.Client` on the client from the same shared module. Every option the table
	accepts is documented in [Configuration](../configuration.md).

	Studio edit mode builds the client half for storybooks and the command bar.
	On a non-running server outside Studio, `.Server` exposes the
	[Open Cloud task operations](../open-cloud.md). Reading a live-only member throws.

	`Scribe` also exposes the field *declarators* (`Scribe.Int`, `Scribe.Vector3`,
	â€¦) you use inside a template, the visibility wrappers (`Scribe.ServerOnly`,
	`Scribe.Shared`, `Scribe.Session`), and library-wide diagnostics.

	```lua
	local Scribe = require(ReplicatedStorage.Packages.Scribe)
	return Scribe({
	    Template = { Coins = Scribe.Int(0, { Min = 0 }) },
	    ProfileStoreIndex = "PlayerData",
	    ProfileKeyPrefix = "PLAYER_",
	})
	```
]=]
-- Shared entry point for bundle creation, declarators, and diagnostics.
local Scribe = {}

--[=[
	@within Scribe
	@tag Setup
	@prop Version string
	The library version (e.g. `"1.0.0"`).
]=]
Scribe.Version = require(script.Internal.Version)

--[=[
	@within Scribe
	@tag Visibility
	@function ServerOnly
	@param value T
	@return ServerOnly<T>
	Marks a field server-only: it persists and is readable on the server,
	but is never replicated to any client. Can also wrap a nested subtree.

	The field is absent from the **client's** accessor type, so reading it there
	is a type error rather than a `nil` at runtime. On the server it reads like
	any other field.

	For [Scribe.ArrayOf], [Scribe.DictOf], [Scribe.MapOf] and [Scribe.SetOf], a
	`ServerOnly` element schema hides all elements from replication. Luau client
	types use `never` for these elements, rejecting writes that add values.

	Combines with [Scribe.Session] for runtime state only the server sees:
	`Scribe.ServerOnly(Scribe.Session(v))`. Combining it with [Scribe.Shared] is
	a startup error, since a field has one replication target, not two.
]=]

--[[
Keeps this field and its subtree off the client.
]]
function Scribe.ServerOnly<T>(value: T): ServerOnly<T>
	return Marker.make("ServerOnly", value) :: any
end

--[=[
	@within Scribe
	@tag Visibility
	@function Shared
	@param value T
	@return T
	Marks a **root** field shared: it replicates to *every* client (not just the
	owner), for public info like a display name or team.

	Combines with [Scribe.Session] for runtime state everyone sees and nothing
	saves: `Scribe.Shared(Scribe.Session(v))`. Combining it with
	[Scribe.ServerOnly] is a startup error.
]=]

--[[
Replicates a root field to every client.
]]
function Scribe.Shared<T>(value: T): T
	return Marker.make("Shared", value) :: any
end

--[=[
	@within Scribe
	@tag Visibility
	@function Session
	@param value T
	@return T
	Marks a **root** field session-only: never persisted, and replicated to the
	owner unless another wrapper says otherwise. Ideal for runtime state like
	`InCombat` that should reset on rejoin.

	Saving and replication are independent, so this composes with exactly one of
	[Scribe.ServerOnly] (nobody sees it) or [Scribe.Shared] (everyone does), in
	either order. Doubling it up is a startup error.
]=]

--[[
Keeps a root field unsaved; its visibility wrappers still apply.
]]
function Scribe.Session<T>(value: T): T
	return Marker.make("Session", value) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function Int
	@param default number
	@param meta { Min: number?, Max: number? }?
	@return number
	Declares an integer field. Non-integer writes round (or reject under
	`BoundsPolicy = "Reject"`); out-of-range writes clamp. Bounded ints also
	pack to a smaller wire width.
]=]

--[[
Declares integer data with optional bounds.
]]
function Scribe.Int(default: number, meta: NumberMeta?): number
	return Marker.make("Int", default, meta :: any) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function Number
	@param default number
	@param meta FloatMeta?
	@return number
	Declares a floating-point field with optional bounds and an optional narrowed
	wire form.

	`Min` and `Max` must be finite, since `math.huge` and `NaN` would each declare a
	bound that silently checks nothing. For a bound past the double range use
	[Scribe.Big], whose bounds may be written as numeric strings.

	`Precision` is opt-in and narrows only the replicated copy; the server keeps and
	persists the full double either way. A fixed-point step requires both `Min` and
	`Max`, and bounds too wide for the width you ask for refuse to compile.

	```lua
	Health = Scribe.Number(100, { Min = 0, Max = 100, Precision = 0.5 }), -- 1 byte
	```

	See [Narrowing a float](../templates.md#narrowing-a-float) for the byte table.
]=]

--[[
Declares floating-point data with optional bounds and wire precision.
]]
function Scribe.Number(default: number, meta: FloatMeta?): number
	return Marker.make("Number", default, meta :: any) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function Big
	@param default (number | string)?
	@param meta BigMeta?
	@return BigValue
	A number with unlimited range, for an idle or simulator currency that runs past
	2^53. It carries about 15 significant digits at any magnitude, so
	`1e20 + 1 == 1e20`; use [Scribe.Int] when every digit has to be exact.

	```lua
	Essence = Scribe.Big(0, { Min = 0, Max = "1e600" }), -- a bound past 1.8e308 must be a string
	data.Essence.Get():Short() --> "1.95Dc"
	```

	`Set` and every arithmetic method take a plain number, a numeric string, or
	another big value, and [Value.Multiply] and [Value.Divide] exist only here.
	Numeric strings, including defaults and bounds, are limited to 256 bytes before
	whitespace removal. Longer strings are rejected, never truncated.
	`Get()` returns a [BigValue](bigvalue.md), not a plain number, and it will not
	compare against one: `Get() < 2000` throws and `Get() == 5` is silently false.

	A big field may be a leaderboard stat, which requires non-negative values and
	refuses `Scale`. See [Big Numbers](../big-numbers.md) and
	[Leaderboards](../leaderboards.md#ranking-a-scribebig).
]=]

--[[
Declares large-range numbers; numeric strings are limited to 256 bytes.
]]
function Scribe.Big(default: (number | string)?, meta: BigMeta?): BigValue
	return Marker.make("Big", if default == nil then 0 else default, meta :: any) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function String
	@param default string
	@param meta { MaxLength: number? }?
	@return string
	Declares a string field, optionally length-capped.

	`MaxLength` is a **byte** budget and must be a non-negative integer; a template
	declaring otherwise fails to compile. Over-long values are truncated on a
	character boundary (never mid-character, which would produce invalid UTF-8 and
	fail the profile's next save), or refused outright under
	`BoundsPolicy = "Reject"`.
]=]

--[[
Declares string data with an optional byte limit.
]]
function Scribe.String(default: string, meta: StringMeta?): string
	return Marker.make("String", default, meta :: any) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function Enum
	@param default string
	@param members { string }
	@return string
	Declares a string field restricted to a fixed set of members. Writes
	outside the set are rejected, and the value packs to a single byte.
]=]

--[[
Restricts a string field to the declared members.
]]
function Scribe.Enum(default: string, members: { string }): string
	return Marker.make("Enum", default, { Members = members }) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function Flags
	@param members { string }
	@return Flags
	A fixed set of named booleans stored as one field, up to 32 members, addressed
	by name:

	```lua
	Settings = Scribe.Flags({ "Music", "Sfx", "TutorialDone" }),
	data.Settings.Enable("Music")
	data.Settings.Has("Music") --> true
	```

	The accessors are [Value.Enable], [Value.Disable], [Value.Toggle], [Value.Has],
	[Value.Count] and [Value.Clear]. Members are not accessor children, so it is
	`Settings.Enable("Music")` and not `Settings.Music.Set(true)`. Enabling an
	undeclared name is an error, and setting a flag to what it holds writes nothing.

	The stored value is the enabled member names, so reordering or removing members
	later is safe, and more than 32 is refused when the template compiles. See
	[Named booleans](../containers.md#named-booleans).
]=]

--[[
Stores up to 32 named booleans as one field.
]]
function Scribe.Flags(members: { string }): Flags
	return Marker.make("Flags", {}, { Members = members }) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function Timed
	@param default T
	@return T
	Declares a field with an expiry. Set it with `field.SetTimed(value, seconds)`;
	it auto-clears back to `default` when the timer lapses (firing `Changed`).
	Great for boosters and temporary buffs.
]=]

--[[
Declares a leaf reset to its default after SetTimed expires.
]]
function Scribe.Timed<T>(default: T): Timed<T>
	return Marker.make("Timed", default) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function Dynamic
	@param factory () -> T
	@return T
	Declares a field whose default is produced by `factory` per profile rather than
	frozen once at server start. The field types as the factory's return type, and a
	datatype result is packed for you.

	```lua
	CreatedUnix = Scribe.Dynamic(os.time),
	JoinedAt    = Scribe.Dynamic(function() return DateTime.now() end),
	```

	The factory runs only to seed a brand-new profile, or an existing profile that
	gains the field after you add it, so a returning player keeps a stored value.

	It must be pure, because Scribe also calls it once while your template module
	loads to sample its return type, so anything that yields, errors or reserves an
	id fires that effect with no profile attached. A factory takes no arguments, so
	player-specific defaults belong in `OnPlayerInit`, and `Scribe.Dynamic` inside a
	[Scribe.Session] root is a startup error.
]=]

-- Variadic typing accepts optional-argument factories such as os.time.

--[[
Seeds missing values with a pure factory, also sampled at declaration.
]]
function Scribe.Dynamic<T>(factory: (...any) -> T): T
	return Marker.make("Dynamic", factory(), { Factory = factory :: any }) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function Derived
	@param output T
	@param inputs { string }
	@param compute (...any) -> ...any
	@return T
	Declares a field Scribe computes from other declared fields instead of accepting
	writes. It is never persisted, never migrated, recomputed whenever an input
	changes, and replicated only when the receiver cannot compute it itself.

	`output` is an ordinary declarator supplying the type and bounds. `inputs` are
	dotted paths to statically declared scalar fields, passed to `compute` in the
	order written; one derived field may read another, and the compiler orders the
	graph and rejects cycles at startup. `compute` must be pure, because Scribe calls
	it once per realm at startup to seed the default.

	Reads are ordinary (`Get`, `Changed`, `Observe`) and every mutator throws. The
	field must be a root field or live inside a [Scribe.Session] root, and wrapping
	it in `Scribe.Session`, `Scribe.Timed`, `Scribe.Dynamic`, `Scribe.Optional` or a
	container is refused when the template compiles. See
	[Derived Fields](../derived.md).
]=]

--[[
Declares a read-only value computed from input paths; compute must be pure.
]]
function Scribe.Derived<T>(output: T, inputs: { string }, compute: (...any) -> ...any): Derived<T>
	return Marker.make("Derived", output, { Inputs = inputs, Compute = compute :: any }) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function Optional
	@param inner T
	@return T?
	Declares a field that may legitimately be **absent**, wrapping another
	declarator for its type and bounds:

	```lua
	Pets = Scribe.DictOf({
	    Species  = Scribe.String("", { MaxLength = 32 }),
	    Nickname = Scribe.Optional(Scribe.String("", { MaxLength = 20 })),
	}),
	```

	The inner declarator's default is dropped: an optional field has **no** default,
	so it is not seeded into a new profile and not filled in when an element write
	omits it. `Get()` returns `nil` until something writes it, and `Set(nil)` takes
	it back to absent.

	It wraps leaves only. `Scribe.Timed`, `Scribe.Dynamic` and the container
	declarators are all refused inside it, since each of the three exists to supply
	a value an optional field is defined not to have.
]=]

--[[
Allows an absent leaf value; the inner default is not seeded.
]]
function Scribe.Optional<T>(inner: T): T?
	return Marker.make("Optional", inner) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function ArrayOf
	@param shape T
	@param opts ArrayOpts?
	@return { T }
	Declares an array whose elements have a schema, so type checking, bounds and
	datatype packing all apply per element. `shape` may be a record or a single leaf
	declarator, and it nests freely.

	```lua
	PlacedFurniture = Scribe.ArrayOf({
	    Cf = Scribe.CFrame(CFrame.new()), ItemId = Scribe.String("", { MaxLength = 64 }),
	}, { MaxItems = 200, Evict = "Front" }),
	```

	`opts` takes `MaxItems` and `Evict` and nothing else. `MaxItems` refuses growth
	past the cap but leaves an already-oversized container writable, so a rolling
	deploy is safe. `Evict` requires `MaxItems` and names the end an `Insert` at the
	cap drops from, `"Front"` or `"Back"`.

	Element records are closed at every depth, and [Value.Find], [Value.Has] and
	[Value.RemoveValue] compare by value. See [Containers](../containers.md#element-rules).
]=]

--[[
Declares a typed array with optional size and eviction limits.
]]
function Scribe.ArrayOf<T>(shape: T, opts: ArrayOpts?): { T }
	if opts ~= nil then
		for key in opts :: any do
			-- A silently dropped option (MaxKeys on an ArrayOf, say) leaves the
			-- container uncapped while reading as protected; refuse it.
			if key ~= "MaxItems" and key ~= "Evict" then
				error(`Scribe.ArrayOf: unknown option "{tostring(key)}" (ArrayOf takes MaxItems and Evict)`, 2)
			end
		end
	end
	return Marker.make("ArrayOf", nil, {
		Element = shape,
		MaxItems = if opts then opts.MaxItems else nil,
		Evict = if opts then opts.Evict else nil,
	}) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function SetOf
	@param element T
	@param opts SetOpts?
	@return SetOf<T>
	A collection of unique entries: membership, not order. Use it where you would
	otherwise keep a dictionary of `true` values, such as owned items.

	```lua
	Unlocked = Scribe.SetOf(Scribe.String("", { MaxLength = 32 })),
	data.Unlocked.Add("AshfallRidge")    --> true
	data.Unlocked.Remove("AshfallRidge") --> true
	```

	The accessors are [Value.Add], [Value.Remove], [Value.Has], [Value.Find],
	[Value.Count] and [Value.Clear]. `Remove` takes the member itself and returns
	whether it was one. An `Add` of a value already present, or a `Remove` of one
	that is absent, writes nothing and fires no `Changed`.

	Entries are stored deduplicated and sorted, so `element` must be a scalar and a
	record shape is refused by the declarator. `MaxItems` caps membership and is the
	only option. See [Sets of unique values](../containers.md#sets-of-unique-values).
]=]

--[[
Declares unique scalar members with an optional size limit.
]]
function Scribe.SetOf<T>(element: T, opts: SetOpts?): SetOf<T>
	if opts ~= nil then
		for key in opts :: any do
			if key ~= "MaxItems" then
				error(`Scribe.SetOf: unknown option "{tostring(key)}" (SetOf takes MaxItems)`, 2)
			end
		end
	end
	-- A set is deduplicated and sorted, neither of which works on a record: table.sort
	-- throws a bare comparison error on the second member. Refuse it here rather than at
	-- the surprising second Add.
	if type(element) == "table" and (element :: any).__scribeMarker == nil then
		error("Scribe.SetOf takes a scalar element (Scribe.String, Scribe.Int, ...), not a record shape", 2)
	end
	return Marker.make("SetOf", nil, {
		Element = element,
		MaxItems = if opts then opts.MaxItems else nil,
		Unique = true,
	}) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function MapOf
	@param keyType MapKeyType
	@param value V
	@param opts DictOpts?
	@return MapOf<K, V>
	A dictionary whose keys have a declared type, for keys that are user ids or
	anything else you would otherwise `tostring` at every write and `tonumber` at
	every read. [Scribe.DictOf] is the string-keyed shorthand.

	```lua
	Friends = Scribe.MapOf("integer", { Name = Scribe.String("") }),
	data.Friends[ava.UserId].Name.Set("Ava") -- no tostring
	```

	`keyType` is `"integer"` or `"string"`, and anything else errors at declaration.
	Integer keys come back as numbers even though a DataStore serializes every object
	key to a string, and fractional, infinite and NaN keys are refused at the write.

	`opts` takes `MaxKeys` and `MaxKeyLength` and nothing else, and `MaxKeyLength`
	with `keyType = "integer"` is an error rather than a cap that could never fire.
	See [Maps with typed keys](../containers.md#maps-with-typed-keys).
]=]

--[[
Declares a map with integer or string keys and a value schema.
]]
function Scribe.MapOf<K, V>(keyType: K & MapKeyType, value: V, opts: DictOpts?): MapOf<K, V>
	if keyType ~= "integer" and keyType ~= "string" then
		error(`Scribe.MapOf: keyType must be "integer" or "string", got {tostring(keyType)}`, 2)
	end
	if opts ~= nil then
		for key in opts :: any do
			if key ~= "MaxKeys" and key ~= "MaxKeyLength" then
				error(`Scribe.MapOf: unknown option "{tostring(key)}" (MapOf takes MaxKeys and MaxKeyLength)`, 2)
			end
		end
	end
	if keyType == "integer" and opts ~= nil and (opts :: any).MaxKeyLength ~= nil then
		error("Scribe.MapOf: MaxKeyLength applies to string keys only", 2)
	end
	return Marker.make("MapOf", nil, {
		Element = value,
		KeyType = keyType,
		MaxKeys = if opts then opts.MaxKeys else nil,
		MaxKeyLength = if opts then opts.MaxKeyLength else nil,
	}) :: any
end

--[=[
	@within Scribe
	@tag Field Types
	@function DictOf
	@param shape V
	@param opts { MaxKeys: number?, MaxKeyLength: number? }?
	@return { [string]: V }
	Declares a string-keyed dictionary whose values have a schema, the dictionary
	counterpart of [Scribe.ArrayOf]:

	```lua
	Inventory = Scribe.DictOf({ Count = Scribe.Int(1, { Min = 1, Max = 999 }) }, { MaxKeys = 200 }),
	data.Inventory.Emberblade.Count.Get()        -- nil: nothing has written this key
	data.Inventory.Emberblade.Count.Increment(5) -- 6: starts from the declared default
	```

	A key exists only once something writes it; until then `Get()` is `nil` and
	`Count()` does not include it. Any string is a valid key, so a typo is a new key
	rather than an error. Use plain declared fields when the key set is fixed.

	`MaxKeys` caps the key count and `MaxKeyLength` caps each key's byte length. Both
	are write errors, and `MaxKeyLength` rejects rather than truncates. The element
	rules match [Scribe.ArrayOf]; see [Containers](../containers.md#element-rules).
]=]

--[[
Declares a string-keyed dictionary with a value schema and optional limits.
]]
function Scribe.DictOf<V>(shape: V, opts: DictOpts?): { [string]: V }
	if opts ~= nil then
		for key in opts :: any do
			if key ~= "MaxKeys" and key ~= "MaxKeyLength" then
				error(`Scribe.DictOf: unknown option "{tostring(key)}" (DictOf takes MaxKeys and MaxKeyLength)`, 2)
			end
		end
	end
	return Marker.make("DictOf", nil, {
		Element = shape,
		MaxKeys = if opts then opts.MaxKeys else nil,
		MaxKeyLength = if opts then opts.MaxKeyLength else nil,
	}) :: any
end

-- Roblox datatype fields (opt-in serialization): stored and replicated as a
-- compact packed buffer; Get/Set/Update/Observe convert at the boundary so
-- callers only ever see the real datatype.
local function datatypeMarker(name: string, default: any, precision: string?): any
	return Marker.make("Datatype", default, { Datatype = name, Precision = precision })
end

--[=[
	@within Scribe
	@tag Field Types
	@function Vector3
	@param default Vector3
	@return Vector3
	Declares a Roblox datatype field. The value is stored and replicated as a
	compact packed buffer; `Get`/`Set` convert at the boundary, so your code only
	ever sees the real `Vector3`.

	All 17 datatype declarators share this shape:
	`Vector3`, `Vector2`, `Vector3int16`, `Vector2int16`, `CFrame`, `Color3`,
	`BrickColor`, `UDim`, `UDim2`, `Rect`, `NumberRange`, `NumberSequence`,
	`ColorSequence`, `DateTime`, `EnumItem`, `Font`, `PhysicalProperties`.
]=]

--[[
Declares Vector3 data, packed for storage and replication.
]]
function Scribe.Vector3(default: Vector3): Vector3
	return datatypeMarker("Vector3", default)
end

--[[
Declares Vector2 data, packed for storage and replication.
]]
function Scribe.Vector2(default: Vector2): Vector2
	return datatypeMarker("Vector2", default)
end

--[[
Declares Vector3int16 data, packed for storage and replication.
]]
function Scribe.Vector3int16(default: Vector3int16): Vector3int16
	return datatypeMarker("Vector3int16", default)
end

--[[
Declares Vector2int16 data, packed for storage and replication.
]]
function Scribe.Vector2int16(default: Vector2int16): Vector2int16
	return datatypeMarker("Vector2int16", default)
end

--[=[
	@within Scribe
	@tag Field Types
	@function CFrame
	@param default CFrame
	@param meta CFrameMeta?
	@return CFrame
	Declares a `CFrame` field. An axis-aligned rotation, the common case for placed
	structures, packs to 13 bytes; any other rotation packs as a quaternion in 29
	and reads back turned by roughly `1e-7`.

	`Precision = "exact"` is the only option and it is off by default. It stores all
	twelve components as `f32` at a flat 49 bytes, so the value round-trips bit for
	bit. Reach for it when the orientation is data you compare, accumulate or replay.
	`"exact"` is its only accepted value, and `Precision` on any other datatype
	declarator is refused when the template compiles.

	```lua
	Camera = Scribe.CFrame(CFrame.identity, { Precision = "exact" }), -- 49 bytes, lossless
	```

	See [Full-precision CFrames](../datatypes.md#full-precision-cframes) for the byte
	table and for the axis snapping the 13-byte path does.
]=]

--[[
Declares packed CFrame data; Precision = "exact" preserves its f32 components.
]]
function Scribe.CFrame(default: CFrame, meta: CFrameMeta?): CFrame
	if meta ~= nil then
		for key in meta :: any do
			if key ~= "Precision" then
				error(`Scribe.CFrame: unknown option "{tostring(key)}" (CFrame takes Precision)`, 2)
			end
		end
	end
	return datatypeMarker("CFrame", default, if meta then meta.Precision else nil)
end

--[[
Declares Color3 data, packed for storage and replication.
]]
function Scribe.Color3(default: Color3): Color3
	return datatypeMarker("Color3", default)
end

--[[
Declares BrickColor data, packed for storage and replication.
]]
function Scribe.BrickColor(default: BrickColor): BrickColor
	return datatypeMarker("BrickColor", default)
end

--[[
Declares UDim data, packed for storage and replication.
]]
function Scribe.UDim(default: UDim): UDim
	return datatypeMarker("UDim", default)
end

--[[
Declares UDim2 data, packed for storage and replication.
]]
function Scribe.UDim2(default: UDim2): UDim2
	return datatypeMarker("UDim2", default)
end

--[[
Declares Rect data, packed for storage and replication.
]]
function Scribe.Rect(default: Rect): Rect
	return datatypeMarker("Rect", default)
end

--[[
Declares NumberRange data, packed for storage and replication.
]]
function Scribe.NumberRange(default: NumberRange): NumberRange
	return datatypeMarker("NumberRange", default)
end

--[[
Declares NumberSequence data, packed for storage and replication.
]]
function Scribe.NumberSequence(default: NumberSequence): NumberSequence
	return datatypeMarker("NumberSequence", default)
end

--[[
Declares ColorSequence data, packed for storage and replication.
]]
function Scribe.ColorSequence(default: ColorSequence): ColorSequence
	return datatypeMarker("ColorSequence", default)
end

--[[
Declares DateTime data, packed for storage and replication.
]]
function Scribe.DateTime(default: DateTime): DateTime
	return datatypeMarker("DateTime", default)
end

--[[
Declares EnumItem data, packed for storage and replication.
]]
function Scribe.EnumItem(default: EnumItem): EnumItem
	return datatypeMarker("EnumItem", default)
end

--[[
Declares Font data, packed for storage and replication.
]]
function Scribe.Font(default: Font): Font
	return datatypeMarker("Font", default)
end

--[[
Declares PhysicalProperties data, packed for storage and replication.
]]
function Scribe.PhysicalProperties(default: PhysicalProperties): PhysicalProperties
	return datatypeMarker("PhysicalProperties", default)
end

--[=[
	@within Scribe
	@tag Field Types
	@prop Datatypes table
	Low-level helpers for the 17 Roblox datatypes, exposed so a migration can convert
	a legacy representation into the packed form.

	| Call | Returns |
	| --- | --- |
	| `Pack(name, value, precision?)` | the packed `buffer` |
	| `Unpack(name, b)` | the datatype |
	| `IsSupported(name)` | whether Scribe has a codec for `name` |
	| `PrecisionValues(name)` | the `Precision` values `name` accepts, sorted, or `nil` |

	`Pack` and `Unpack` both throw `Scribe: unsupported datatype "<name>"` on a name
	with no codec, so ask `IsSupported` first when the name is not a literal.

	`precision` is optional and additive: omit it and every datatype packs exactly the
	bytes it always has. `PrecisionValues` reports what a datatype accepts, and today
	only [Scribe.CFrame] accepts anything (`"exact"`); any other value throws naming
	the ones it does. `Unpack` takes none, because every layout is self-describing
	from its first byte, which is what lets old data keep decoding.
]=]
-- Codec helpers for packing and unpacking Roblox datatypes.
Scribe.Datatypes = require(script.Internal.Datatypes)

--[=[
	@within Scribe
	@tag Lifecycle
	@prop Reason { [string]: LifecycleReason }
	Every value [Server.WaitForData] and the
	`SessionEnded` signal can report, as a frozen table, so you can branch on a
	constant instead of a hand-typed string:

	```lua
	local data, reason = Data.WaitForData(player)
	if not data and reason ~= Scribe.Reason.PlayerLeft then
	    warn("data unavailable:", reason)   -- PlayerLeft is routine, not an error
	end
	```

	The seven members are `LoadFailed`, `MigrationFailed`, `SessionEnded`,
	`PlayerLeft`, `Shutdown`, `StillLoading` and `Timeout`. Each one's string, what it
	means and whether it is worth retrying are in the
	[Session Lifecycle](../lifecycle.md#when-there-is-no-data) guide.

	The matching `Scribe.LifecycleReason` type is the same set as a string union,
	so a comparison against a typo fails to type-check.
]=]
--[=[
	@within Scribe
	@function Short
	@param value number | BigValue
	@param decimals number?
	@return string
	Formats quantities with suffixes such as `1.50K`, `100.00M` and `2.40B`.

	```lua
	local label = Scribe.Short(data.Coins.Get()) -- "1.50M"
	```

	Takes a plain number or a `Scribe.Big` value, so a balance label does not have to
	know which numeric type the field was declared as.

	`decimals` defaults to 2 and rounds rather than truncates, so `Scribe.Short(1500, 0)`
	gives `"2K"`. Anything past the suffix table renders in full rather than losing
	its magnitude.
]=]

--[[
Formats a number or Big value with suffixes and rounded decimal places.
]]
function Scribe.Short(value: (number | BigValue)?, decimals: number?): string
	if decimals ~= nil and (type(decimals) ~= "number" or decimals < 0 or decimals % 1 ~= 0) then
		error(`Scribe.Short: decimals must be a non-negative whole number, got {tostring(decimals)}`, 2)
	end
	local big = BigMath.from(value)
	if big == nil then
		error(`Scribe.Short: expected a number or a Scribe.Big value, got {typeof(value)}`, 2)
	end
	return BigMath.toShort(big, decimals)
end

--[=[
	@within Scribe
	@function SetShortSuffixes
	@param suffixes { string }
	Replaces the suffix table [Scribe.Short] and `BigValue:Short()` render with.

	```lua
	Scribe.SetShortSuffixes({ "", "K", "M", "B", "T", "aa", "ab", "ac" })
	```

	The defaults run `K, M, B, T, Qa, Qi, Sx` and on up. The conventions diverge past
	`T`, so this exists rather than leaving a game to write its own formatter and stop
	using this one. Index 1 is the units tier and must be empty, because it is what
	renders a small number unchanged.
]=]

--[[
Replaces suffixes used by Short; the first suffix must be empty.
]]
function Scribe.SetShortSuffixes(suffixes: { string })
	BigMath.SetSuffixes(suffixes)
end

--[=[
	@within Scribe
	@tag Configuration
	@function Configure
	@param config { AutoSaveInterval: number? }
	Sets configuration that belongs to the process rather than to one bundle. Call
	it once, before constructing any bundle:

	```lua
	Scribe.Configure({ AutoSaveInterval = 60 })
	```

	`AutoSaveInterval` is the autosave cadence, and it lives here because
	ProfileStore's `AUTO_SAVE_PERIOD` is a module-wide constant that also covers any
	direct ProfileStore use in the same game. The per-bundle `SaveInterval` option
	still wins where it is set, and two bundles asking for different cadences logs
	`SAVE_INTERVAL_CONFLICT`. Values clamp to 15â€“300 seconds. The ceiling leaves
	time for a failed save before another server considers the session dead at 630 seconds.

	Calling this twice with different values, or after a bundle exists, is an error,
	because the value may already have been applied.
]=]

--[[
Sets process-wide options before any bundle is built; conflicting calls error.
]]
function Scribe.Configure(config: { AutoSaveInterval: number? })
	if type(config) ~= "table" then
		error("Scribe.Configure: config must be a table", 2)
	end
	for key in config :: { [string]: any } do
		if key ~= "AutoSaveInterval" then
			error(`Scribe.Configure: unknown key "{tostring(key)}" (Configure takes AutoSaveInterval)`, 2)
		end
	end
	if Config.BundleConstructed then
		error("Scribe.Configure must be called before any Scribe bundle is constructed", 2)
	end
	local interval = config.AutoSaveInterval
	if interval ~= nil then
		if type(interval) ~= "number" or interval ~= interval or interval <= 0 then
			error("Scribe.Configure: AutoSaveInterval must be a positive number of seconds", 2)
		end
		if
			Config.AutoSaveSource == "Configure"
			and Config.AutoSaveInterval ~= nil
			and Config.AutoSaveInterval ~= interval
		then
			error(
				`Scribe.Configure: AutoSaveInterval was already set to {Config.AutoSaveInterval}; `
					.. "it is a process-wide setting, so configure it once",
				2
			)
		end
		Config.AutoSaveInterval = interval
		Config.AutoSaveSource = "Configure"
	end
end

Scribe.Reason = table.freeze({
	LoadFailed = "load-failed" :: Types.LifecycleReason,
	MigrationFailed = "migration-failed" :: Types.LifecycleReason,
	Erasing = "erasing" :: Types.LifecycleReason,
	SessionEnded = "session-ended" :: Types.LifecycleReason,
	PlayerLeft = "player-left" :: Types.LifecycleReason,
	Shutdown = "shutdown" :: Types.LifecycleReason,
	StillLoading = "still-loading" :: Types.LifecycleReason,
	Timeout = "timeout" :: Types.LifecycleReason,
})

--[=[
	@within Scribe
	@tag Commands
	@prop RequestReason { [string]: RequestReason }
	The reasons Scribe answers a `Client.Request` with, as named constants.

	The eleven members are `RateLimited`, `NotReady`, `UnknownCommand`, `BadArgs`,
	`BadIdempotencyKey`, `Error`, `ReplyEncodeFailed`, `Timeout`, `SendFailed`,
	`EditMode` and `MockError`. Each one's string and what provokes it are in the
	[Commands and Requests](../commands.md#what-the-caller-gets-back-on-failure)
	guide.

	A command handler may return any `(false, string)` of its own; those are
	deliberately not members, so a reason that is not in this table came from your
	handler rather than from Scribe.
]=]
-- Named framework refusals for Request; handlers may return their own reasons.
Scribe.RequestReason = table.freeze({
	RateLimited = "rate-limited" :: Types.RequestReason,
	NotReady = "not-ready" :: Types.RequestReason,
	UnknownCommand = "unknown-command" :: Types.RequestReason,
	BadArgs = "bad-args" :: Types.RequestReason,
	BadIdempotencyKey = "bad-idempotency-key" :: Types.RequestReason,
	Error = "error" :: Types.RequestReason,
	ReplyEncodeFailed = "reply-encode-failed" :: Types.RequestReason,
	Timeout = "timeout" :: Types.RequestReason,
	SendFailed = "send-failed" :: Types.RequestReason,
	EditMode = "edit-mode" :: Types.RequestReason,
	MockError = "mock-error" :: Types.RequestReason,
})

--[=[
	@within Scribe
	@tag Commands
	@prop RequestFailed table
	The marker [Client.Request] returns as a third value whenever the refusal is
	Scribe's rather than your handler's.

	`RequestReason` tells you what a reason string means, but not who said it: a
	handler may return any `(false, string)` it likes, including `false, "timeout"`,
	and those values reach the caller verbatim. Compare against this frozen table
	instead; handler values cross the wire, which carries no reference identity, so
	nothing a handler returns can ever equal it.

	```lua
	local ok, reason, failed = Data.Request("EquipItem", itemId)
	if failed == Scribe.RequestFailed then
	    retryLater(reason) -- Scribe refused; `reason` is a RequestReason
	elseif not ok then
	    showToast(reason)  -- your handler's own message, safe to show
	end
	```

	It is present on every framework refusal, including the four the client raises
	with no reply frame at all, and absent on success and on handler values.
]=]
-- Identity marker distinguishing framework request failures from handler replies.
Scribe.RequestFailed = Types.RequestFailed

--[=[
	@within Scribe
	@tag Monetization
	@prop PurchaseReason { [string]: PurchaseReason }
	The fixed refusals of [Server.Purchase]. A `Grant` that throws passes its own
	error text through instead, so a non-member reason is a failed grant.

	The nine members are `DataNotLoaded`, `InvalidCostSpec`, `InvalidCostAmount`,
	`InvalidCostPath`, `CostPathNotSpendable`, `InsufficientFunds`,
	`PaidRandomRestricted`, `PolicyPending` and `InvalidIdempotencyKey`. Each one's
	string is in the [Monetization](../monetization.md#reading-the-refusal) guide.
]=]
-- Fixed soft-currency purchase refusals; grant errors return their own text.
Scribe.PurchaseReason = table.freeze({
	DataNotLoaded = "player data not loaded" :: Types.PurchaseReason,
	InvalidCostSpec = "invalid Cost spec" :: Types.PurchaseReason,
	InvalidCostAmount = "invalid Cost amount" :: Types.PurchaseReason,
	InvalidCostPath = "invalid cost path" :: Types.PurchaseReason,
	CostPathNotSpendable = "cost path is not a spendable number" :: Types.PurchaseReason,
	InsufficientFunds = "insufficient funds" :: Types.PurchaseReason,
	PaidRandomRestricted = "paid random items are not available for this account" :: Types.PurchaseReason,
	PolicyPending = "cannot check account settings right now; try again in a moment" :: Types.PurchaseReason,
	InvalidIdempotencyKey = "invalid IdempotencyKey" :: Types.PurchaseReason,
})

--[=[
	@within Scribe
	@tag Monetization
	@prop GiftReason { [string]: GiftReason }
	The fixed refusals of [Server.PromptGift]. Two further refusals are interpolated
	with the offending value and so cannot be constants: an unknown product name, and
	a failed purchase prompt.

	The fourteen members are `BuyerDataNotLoaded`, `InvalidRecipient`,
	`CannotGiftYourself`, `GiftCooldown`, `TooManyPending`, `DataServicesDown`,
	`RecipientAlreadyOwns`, `CreditReserveFailed`, `DeliveryFailed`,
	`DeliveryUnconfirmed`, `AlreadyPending`, `IntentRecordFailed`,
	`PaidRandomRestricted` and `PolicyPending`. Each one's
	string is in the [Gifting](../gifting.md#reading-the-refusal) guide.
]=]
-- Fixed gift refusals; other failures may return diagnostic text.
Scribe.GiftReason = table.freeze({
	ProductRetired = "product retired" :: Types.GiftReason,
	BuyerDataNotLoaded = "buyer data not loaded" :: Types.GiftReason,
	InvalidRecipient = "invalid recipient" :: Types.GiftReason,
	CannotGiftYourself = "cannot gift yourself" :: Types.GiftReason,
	GiftCooldown = "gift cooldown" :: Types.GiftReason,
	TooManyPending = "too many pending gifts" :: Types.GiftReason,
	DataServicesDown = "data services are experiencing issues; try again later" :: Types.GiftReason,
	RecipientAlreadyOwns = "recipient already owns this" :: Types.GiftReason,
	CreditReserveFailed = "could not reserve gift credit; try again later" :: Types.GiftReason,
	DeliveryFailed = "could not deliver gift; try again later" :: Types.GiftReason,
	DeliveryUnconfirmed = "gift delivery could not be confirmed; do not send it again" :: Types.GiftReason,
	AlreadyPending = "a gift of this item is already pending; try again shortly" :: Types.GiftReason,
	IntentRecordFailed = "could not record gift intent; try again later" :: Types.GiftReason,
	PaidRandomRestricted = "paid random items are not available for this account" :: Types.GiftReason,
	PolicyPending = "cannot check account settings right now; try again in a moment" :: Types.GiftReason,
})

--[=[
	@type ProductState "purchasable" | "owned" | "paid-random-restricted" | "policy-pending" | "not-loaded"
	@tag Reasons
	The state of a declared pass or product for one player, from
	[Server.GetProductState] and [Client.GetProductState]. Every value but
	`"purchasable"` is also the reason [Server.PromptPurchase] refuses with, so a
	shop and the prompt cannot disagree. The names are also on [Scribe.ProductState].
]=]

--[=[
	@within Scribe
	@tag Monetization
	@prop ProductState { [string]: ProductState }
	The members are `Purchasable`, `Owned`, `PaidRandomRestricted`, `PolicyPending`
	and `NotLoaded`. Each one's string is in the
	[Monetization](../monetization.md#paid-random-items) guide.
]=]
-- Named eligibility states for product queries and purchase prompts.
Scribe.ProductState = table.freeze({
	Purchasable = "purchasable" :: Types.ProductState,
	Owned = "owned" :: Types.ProductState,
	PaidRandomRestricted = "paid-random-restricted" :: Types.ProductState,
	PolicyPending = "policy-pending" :: Types.ProductState,
	NotLoaded = "not-loaded" :: Types.ProductState,
})

--[=[
	@within Scribe
	@tag Diagnostics
	@prop OpKind { [string]: OpKind }
	The kinds of replication op, as named constants.
]=]
-- Named replication operations for diagnostics.
Scribe.OpKind = table.freeze({
	Init = "Init" :: Types.OpKind,
	Set = "Set" :: Types.OpKind,
	Insert = "Insert" :: Types.OpKind,
	Remove = "Remove" :: Types.OpKind,
	Clear = "Clear" :: Types.OpKind,
})

--[=[
	@within Scribe
	@tag Diagnostics
	@prop LogLevel { [string]: LogLevel }
	The log levels, as named constants, for [Scribe.GetRecentLogs] filters.
]=]
-- Named severity levels for logging and log filters.
Scribe.LogLevel = table.freeze({
	Debug = "Debug" :: Types.LogLevel,
	Info = "Info" :: Types.LogLevel,
	Warn = "Warn" :: Types.LogLevel,
	Error = "Error" :: Types.LogLevel,
	Fatal = "Fatal" :: Types.LogLevel,
})

--[=[
	@within Scribe
	@tag Diagnostics
	@prop LogCategory { [string]: LogCategory }
	The log categories, as named constants, for [Scribe.GetRecentLogs] filters.
]=]
-- Named subsystem categories for log filters.
Scribe.LogCategory = table.freeze({
	Persistence = "Persistence" :: Types.LogCategory,
	Replication = "Replication" :: Types.LogCategory,
	Transport = "Transport" :: Types.LogCategory,
	Commands = "Commands" :: Types.LogCategory,
	Leaderboards = "Leaderboards" :: Types.LogCategory,
	Monetization = "Monetization" :: Types.LogCategory,
	Gifting = "Gifting" :: Types.LogCategory,
	Integrity = "Integrity" :: Types.LogCategory,
	Lifecycle = "Lifecycle" :: Types.LogCategory,
	Derived = "Derived" :: Types.LogCategory,
	Exchanges = "Exchanges" :: Types.LogCategory,
})

--[=[
	@within Scribe
	@tag Diagnostics
	@prop Status { [string]: Status }
	The DataStore health states, as named constants. See [Scribe.GetStatus] and [Client.GetServiceStatus].
]=]
-- Named DataStore health states.
Scribe.Status = table.freeze({
	Healthy = "Healthy" :: Types.Status,
	Degraded = "Degraded" :: Types.Status,
	Outage = "Outage" :: Types.Status,
})

--[=[
	@within Scribe
	@tag Leaderboards
	@prop LeaderboardStatus { [string]: LeaderboardStatus }
	The per-board states returned by Server.GetLeaderboardStatus.
]=]
-- Named per-board health states, separate from DataStore health.
Scribe.LeaderboardStatus = table.freeze({
	Starting = "Starting" :: Types.LeaderboardStatus,
	Healthy = "Healthy" :: Types.LeaderboardStatus,
	Degraded = "Degraded" :: Types.LeaderboardStatus,
})

--[=[
	@within Scribe
	@tag Lifecycle
	@prop SessionState { [string]: SessionState }
	A profile's session states, as named constants. See [Server.GetState].
]=]
-- Named profile lifecycle states returned by GetState.
Scribe.SessionState = table.freeze({
	Loading = "Loading" :: Types.SessionState,
	Ready = "Ready" :: Types.SessionState,
	SessionEnded = "SessionEnded" :: Types.SessionState,
})

--[=[
	@within Scribe
	@tag Lifecycle
	@prop LoadPhase { [string]: LoadPhase }
	The loading stages returned as the second value from Server.GetState.
]=]
-- Named stages reported while a profile is loading.
Scribe.LoadPhase = table.freeze({
	WaitingForErase = "WaitingForErase" :: Types.LoadPhase,
	AcquiringSession = "AcquiringSession" :: Types.LoadPhase,
	ReadingProfile = "ReadingProfile" :: Types.LoadPhase,
	Retrying = "Retrying" :: Types.LoadPhase,
	Initializing = "Initializing" :: Types.LoadPhase,
	Importing = "Importing" :: Types.LoadPhase,
	ImportThrottled = "ImportThrottled" :: Types.LoadPhase,
})

--[=[
	@within Scribe
	@tag Visibility
	@prop Visibility { [string]: Visibility }
	The root visibilities, as named constants.
]=]
-- Named replication targets for declared fields.
Scribe.Visibility = table.freeze({
	Replicated = "Replicated" :: Types.Visibility,
	ServerOnly = "ServerOnly" :: Types.Visibility,
	Shared = "Shared" :: Types.Visibility,
})

--[=[
	@within Scribe
	@tag Reasons
	@prop LifecycleReason { [string]: LifecycleReason }
	The same table as [Scribe.Reason], under the name of the type it holds.
	`Scribe.Reason` is the older name and both stay.
]=]
-- Alias of Reason using the matching exported type name.
Scribe.LifecycleReason = Scribe.Reason

--[=[
	@within Scribe
	@tag Diagnostics
	@function GetProfileKeyPrefix
	@return string
	The `ProfileKeyPrefix` the running server bundle was started with, or `"PLAYER_"` before
	any and on the client. Add-ons use it to recognise profile keys in log text, so a custom
	prefix is redacted as the default one is.
]=]

--[[
Returns the server bundle prefix, or PLAYER_ before setup and on clients.
]]
function Scribe.GetProfileKeyPrefix(): string
	return Addons.ProfileKeyPrefix()
end

--[=[
	@within Scribe
	@tag Diagnostics
	@function GetStatus
	@return "Healthy" | "Degraded" | "Outage"
	The current data-service health, derived from ProfileStore's error signals
	with hysteresis. Also broadcast to clients via `Client:GetServiceStatus`.
]=]

--[[
Returns current DataStore health.
]]
function Scribe.GetStatus(): Status
	return Health.GetStatus()
end

--[=[
	@within Scribe
	@tag Diagnostics
	@function GetLeaderboardSnapshot
	@return { LeaderboardSnapshotEntry }
	Cached health for every board in running server bundles. Makes no DataStore
	requests. Returns fresh records sorted by process-local `BundleId`, then `Name`.
	Empty on clients and when no boards are running. Bundle IDs are not persistent.
]=]

--[[
Returns cached board health without DataStore requests; empty on clients.
]]
function Scribe.GetLeaderboardSnapshot(): { LeaderboardSnapshotEntry }
	return if RunService:IsServer() then LeaderboardDiagnostics.Snapshot() else {}
end

--[=[
	@within Scribe
	@tag Diagnostics
	@prop OnStatusChanged Signal
	Fires with the new status (`"Healthy" | "Degraded" | "Outage"`) whenever
	service health changes.

	The value is a [Signal](signal.md), where `Connect`, `Once` and `Wait` are documented.
]=]
-- Fires when DataStore health changes.
Scribe.OnStatusChanged = Health.OnStatusChanged

--[=[
	@within Scribe
	@tag Diagnostics
	@prop OnIssue Signal
	Fires for every Error/Fatal log entry: the single hook to wire up developer
	alerting (Discord webhook, PagerDuty, â€¦) from your own game code.

	The value is a [Signal](signal.md), where `Connect`, `Once` and `Wait` are documented.
]=]
-- Fires for each Error or Fatal log entry.
Scribe.OnIssue = Log.OnIssue

--[=[
	@within Scribe
	@tag Diagnostics
	@function AddLogSink
	@param fn (entry: LogEntry) -> ()
	@param options LogSinkOptions?
	@return () -> ()
	Registers an extra log sink. Scribe never sends logs anywhere itself. Add a
	sink to forward them to your own pipeline. Keep secrets in game code.

	Filters at `options.Level` or the configured `LogLevel` before dispatch.
	Each sink has one worker and a bounded queue (`MaxQueued`, default 128).
	On overflow, more severe entries replace lower-severity entries; otherwise
	the incoming entry is dropped. `LogSinkDropped` counts these losses.
	The returned function detaches the sink and clears queued entries. A callback
	already running may finish. Detaching twice is safe.
]=]

--[[
Adds a filtered, bounded log sink; returns its disconnect function.
]]
function Scribe.AddLogSink(fn: (entry: LogEntry) -> (), options: LogSinkOptions?): () -> ()
	return Log.AddSink(fn :: any, options)
end

--[=[
	@within Scribe
	@tag Diagnostics
	@function RegisterAddon
	@param name string
	@param actions { [string]: { Run: (args: any) -> any, Writes: boolean? } }
	@return () -> ()
	Registers actions an add-on offers to the Scribe Studio plugin, which lists them
	and runs one on request. An action with `Writes = true` needs the plugin's write
	toggle. Registering the same name again replaces the earlier actions.

	Returns a function that removes this registration and never a later one; keep
	it for the add-on's Stop.
]=]

--[[
Registers plugin actions; returned cleanup removes only this registration.
]]
function Scribe.RegisterAddon(name: string, actions: Addons.Actions): () -> ()
	return Addons.Register(name, actions)
end

--[=[
	@within Scribe
	@tag Diagnostics
	@function GetRecentLogs
	@param filter { Level: LogLevel?, Category: LogCategory?, Code: LogCode?, Limit: number? }?
	@return { LogEntry }
	Returns entries from the ring buffer in chronological order, so the newest is
	the LAST element. The ring holds 512 entries unless the `LogRingSize` option
	raises it. `Limit` keeps the most recent N. Optionally
	filtered by level/category/code. `Code`, `Level`, and `Category` are typed
	string unions, so editors autocomplete valid values (see the Log Code
	Reference for the full list of codes).
]=]

--[[
Returns filtered retained logs, oldest first; Limit keeps the newest entries.
]]
function Scribe.GetRecentLogs(filter: Log.LogFilter?): { LogEntry }
	return Log.GetRecent(filter)
end

--[=[
	@within Scribe
	@tag Diagnostics
	@function GetMetrics
	@return { [string]: number | { Count: number, Average: number, Max: number } }
	A snapshot of internal counters (saves, loads, receipt outcomes, queue
	depths, â€¦) for admin panels and load tests. Plain counters are numbers;
	timing and size distributions are `{ Count, Average, Max }` records.
]=]

--[[
Returns this context's counters and distribution summaries.
]]
function Scribe.GetMetrics(): { [string]: number | { Count: number, Average: number, Max: number } }
	return Metrics.Get()
end

--[=[
	@within Scribe
	@tag Diagnostics
	@function GetPercentiles
	@return { [string]: { P50: number, P90: number, P99: number, Samples: number, Age: number, Window: number } }
	Nearest-rank percentiles for every distribution [`GetMetrics`](#getmetrics)
	reports as a `{ Count, Average, Max }` record: save durations, profile sizes,
	per-frame flush costs, bytes per send.
	
	The half `GetMetrics` cannot give you: an average hides the tail, and a P99 save
	duration is what a player actually waits for on a bad key.

	From a `LocalScript` it returns the client's own distributions: the three apply
	timers, elapsed seconds per frame received, inline listeners included.

	Keyed by metric name. A name that has never been observed is **absent** rather
	than present with zeroes, so `next()` on the result tells you whether anything
	has been measured at all.

	Computed over a rolling window of the most recent 256 samples per name, bounded
	because an unbounded sample list on a metric observed once per save is a slow
	leak. So these describe recent behaviour, and `GetMetrics().<name>.Count` is the
	all-time count, which deliberately does not agree with the window. `Samples` is
	how many the window holds, `Age` the seconds since the newest, and `Window` the
	seconds the ring spans, so a caller can tell a burst from an afternoon.
]=]

--[[
Returns recent distribution percentiles with sample age and window size.
]]
function Scribe.GetPercentiles(): { [string]: Metrics.Percentiles }
	return Metrics.GetPercentiles()
end

--[=[
	@within Scribe
	@tag Diagnostics
	@function GetBudgetSnapshot
	@return BudgetSnapshot
	The DataStore request allowance the engine currently reports, by request type.

	```lua
	local budget = Scribe.GetBudgetSnapshot()
	if budget.Available and budget.Budgets.UpdateAsync < 10 then
	    warn("running low on save allowance")
	end
	```

	`Available` is `false` when the engine could not be asked at all, such as on a
	headless runner or in Studio with API access off. Treat that as *no opinion*: it
	is not the same as an allowance of zero, and code that confuses the two stalls
	forever in exactly the environments where there is nothing to conserve.

	Purely a read. Global leaderboard background requests automatically use shared
	budget pacing. [`BudgetPolicy`](../configuration.md#integrity) additionally enables
	faster backlog draining when allowance permits and budget waits during leaderboard
	erasure. These settings do not change profile saves.
]=]

--[[
Reads current DataStore allowances; Available is false if the query fails.
]]
function Scribe.GetBudgetSnapshot(): Budget.Snapshot
	return Budget.Snapshot()
end

--[=[
	@within Scribe
	@tag Setup
	@function new
	@param options ScribeOptions
	@return Bundle
	Compiles the template and builds the `{ Server, Client }` bundle. Calling the
	module directly (`Scribe(options)`) is sugar for this. Require the same
	shared module on both the server and the client and use the matching half.

	`options` is a `ScribeOptions` table. Only three fields are required; the rest
	cover persistence, monetization, gifting, behaviour limits and diagnostics.
	[Configuration](../configuration.md) documents every one of them, and
	[The three you must set](../configuration.md#the-three-you-must-set) is where
	to start on a first bundle.
]=]

--[[
Builds a Server/Client bundle; calling Scribe(options) uses the same function.
]]
Scribe.new = buildBundle

-- The metatable is attached through a cast so it stays invisible to the type
-- system; the callable type is declared explicitly below instead (the new
-- solver does not yet instantiate generic __call metamethods).
setmetatable(Scribe :: any, {
	__call = function<T, S>(_self: any, options: ScribeOptions<T, S>): Bundle<T, S>
		return buildBundle(options)
	end,
})

export type ScribeModule = typeof(Scribe) & <T, S>(options: ScribeOptions<T, S>) -> Bundle<T, S>

return (Scribe :: any) :: ScribeModule
