--!strict
-- Player schema and leaderboard metadata for Data.Describe.

local Internal = script.Parent.Parent.Internal
local Template = require(Internal.Template)
local Version = require(Internal.Version)

local Describe = {}

-- Bump for removed or redefined keys.
Describe.FORMAT = 1

local MAX_DEPTH = 32

-- Return nil if any part of the copy cannot round-trip through JSON.
local function plain(value: any, depth: number): any
	local kind = type(value)
	if kind == "boolean" then
		return value
	elseif kind == "number" then
		return if value == value and value ~= math.huge and value ~= -math.huge then value else nil
	elseif kind == "string" then
		return if utf8.len(value) ~= nil then value else nil
	elseif kind ~= "table" or depth > MAX_DEPTH then
		return nil
	end
	local count, strings = 0, 0
	for key in value do
		count += 1
		if type(key) == "string" then
			if utf8.len(key) == nil then
				return nil
			end
			strings += 1
		elseif type(key) ~= "number" or key % 1 ~= 0 or key < 1 then
			return nil
		end
	end
	local out = {}
	if strings == 0 then
		for i = 1, count do
			local item = plain(value[i], depth + 1)
			if item == nil then
				return nil
			end
			out[i] = item
		end
	elseif strings == count then
		for key, item in value do
			local copy = plain(item, depth + 1)
			if copy == nil then
				return nil
			end
			out[key] = copy
		end
	else
		return nil
	end
	return out
end

local function field(node: Template.SchemaNode): { [string]: any }
	local out: { [string]: any } = {
		Path = table.clone(node.Path),
		Kind = node.Kind,
		Type = node.ValueType,
		Datatype = node.Datatype,
		Visibility = node.Visibility,
		Persist = if node.Persist then true else nil,
		Derived = if node.Derived ~= nil then true else nil,
		Dynamic = if node.Factory ~= nil then true else nil,
		Timed = if node.Timed then true else nil,
		Nullable = if node.Nullable then true else nil,
		Packed = if node.ValueType == "datatype" or node.ValueType == "big" then true else nil,
		Min = plain(node.Min, 0),
		Max = plain(node.Max, 0),
		Precision = plain(node.Precision, 0),
		MaxLength = plain(node.MaxLength, 0),
		Members = plain(node.Members, 0),
		Container = node.Container,
		KeyType = node.KeyType,
		MaxItems = plain(node.MaxItems, 0),
		MaxKeys = plain(node.MaxKeys, 0),
		MaxKeyLength = plain(node.MaxKeyLength, 0),
		Unique = if node.Unique then true else nil,
		Evict = node.Evict,
		Closed = if node.Closed then true else nil,
	}
	local record = node.Children ~= nil and next(node.Children) ~= nil
	if not record and node.Derived == nil and not node.Nullable then
		local default = if node.Factory == nil then plain(node.Default, 0) else nil
		if default ~= nil then
			out.Default = default
		elseif node.Default ~= nil or node.Factory ~= nil then
			out.DefaultOmitted = true
		end
	end
	return out
end

local function walk(node: Template.SchemaNode, fields: { any })
	local children = node.Children
	if node.ChildOrder and children then
		for _, key in node.ChildOrder do
			local child = children[key]
			table.insert(fields, field(child))
			walk(child, fields)
		end
	end
	local element = node.AnyChild
	if element ~= nil and element.IsElement then
		table.insert(fields, field(element))
		walk(element, fields)
	end
end

function Describe.Build(ctx: any): { [string]: any }
	local compiled: Template.Compiled = ctx.Compiled
	local root = compiled.Views.Player.Root
	local fields = {}
	local children = root.Children :: { [string]: Template.SchemaNode }
	-- Skip unencodable properties individually.
	local boards = {}
	for _, board in ctx.Leaderboards.Describe() do
		local entry = {}
		for key, value in board do
			entry[key] = plain(value, 1)
		end
		table.insert(boards, entry)
	end
	for _, key in root.ChildOrder or {} do
		if key ~= Template.RESERVED_ROOT and key ~= Template.SESSION_ROOT then
			local child = children[key]
			table.insert(fields, field(child))
			walk(child, fields)
		end
	end
	return {
		Format = Describe.FORMAT,
		Scribe = Version,
		Store = {
			Name = ctx.Options.ProfileStoreIndex,
			KeyPrefix = ctx.Options.ProfileKeyPrefix,
			Mode = ctx.Persistence.Mode,
		},
		SchemaVersion = ctx.Persistence.CurrentVersion,
		TemplateHash = compiled.Hash,
		Reserved = { Template.RESERVED_ROOT, Template.SESSION_ROOT },
		Fields = fields,
		Boards = boards,
	}
end

return Describe
