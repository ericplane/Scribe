-- The guides' running example as the whole guide set uses it: the Emberfall module from emberfall.md plus
-- every field a page adds "to the Emberfall template". A gloss project would keep this beside its prelude
-- (an `example.support` entry) and mount it where the guides require the module, so a block on one page can
-- use a field another page introduced. A page that changes an existing field is merged only as far as the
-- other pages still check: exchange.md's `Locked` inventory flag is optional here, so writes of an entry
-- without it stay valid.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Scribe = require(ReplicatedStorage.Packages.Scribe)

local RARITIES = { "Common", "Rare", "Epic", "Legendary" }

local function levelForXp(xp: number): number
	return math.min(100, math.floor(xp / 1000) + 1)
end

local template = {
	-- emberfall.md
	Coins = Scribe.Int(0, { Min = 0 }),
	Gems = Scribe.Int(0, { Min = 0 }),
	Xp = Scribe.Int(0, { Min = 0 }),
	Level = Scribe.Derived(Scribe.Int(1, { Min = 1, Max = 100 }), { "Xp" }, levelForXp),
	Inventory = Scribe.DictOf({
		Qty = Scribe.Int(1, { Min = 1, Max = 999 }),
		Rarity = Scribe.Enum("Common", RARITIES),
		-- exchange.md ("extend Emberfall's inventory with a `Locked` flag"; `false` there, optional here)
		Locked = Scribe.Optional(false),
	}, { MaxKeys = 200 }),
	Settings = Scribe.Flags({ "Music", "Sfx", "TutorialDone" }),
	LastDaily = Scribe.Timed(false),
	Stats = {
		Deaths = Scribe.Int(0, { Min = 0 }),
		Playtime = Scribe.Int(0, { Min = 0 }),
	},

	-- big-numbers.md, values.md, leaderboards.md
	Essence = Scribe.Big(0, { Min = 0 }),
	Banked = Scribe.Big(0, { Min = 0 }),
	-- containers.md
	RecentRuns = Scribe.ArrayOf({
		Zone = Scribe.String("", { MaxLength = 32 }),
		Score = Scribe.Int(0, { Min = 0 }),
	}, { MaxItems = 10, Evict = "Front" }),
	-- containers.md, values.md
	Unlocked = Scribe.SetOf(Scribe.String("", { MaxLength = 32 }), { MaxItems = 64 }),
	-- datatypes.md
	Checkpoint = Scribe.Vector3(Vector3.zero),
	Placed = Scribe.ArrayOf({
		Cf = Scribe.CFrame(CFrame.identity),
		ItemId = Scribe.String("", { MaxLength = 64 }),
	}, { MaxItems = 200 }),
	-- exchange.md
	Reagents = Scribe.DictOf(Scribe.Int(0, { Min = 0, Max = 999 }), { MaxKeys = 64 }),
	-- time.md
	XpBoost = Scribe.Timed(false),
	-- transactions.md
	Outbox = Scribe.ServerOnly(Scribe.DictOf({
		ToUserId = Scribe.Int(0, { Min = 0 }),
		Coins = Scribe.Int(0, { Min = 0 }),
		SentAt = Scribe.Int(0, { Min = 0 }),
	}, { MaxKeys = 16, MaxKeyLength = 40 })),
	Credited = Scribe.ServerOnly(Scribe.DictOf(Scribe.Int(0, { Min = 0 }), { MaxKeys = 256, MaxKeyLength = 40 })),
	-- visibility.md
	Nameplate = Scribe.Shared({
		Title = Scribe.String("Wanderer", { MaxLength = 24 }),
	}),
	-- monetization.md ("with Sigils = Scribe.Int(0) in the template")
	Sigils = Scribe.Int(0),
	-- server-store.md (used, never declared)
	Tickets = Scribe.Int(0, { Min = 0 }),
	-- ui-frameworks.md ("a Scribe.Optional field")
	Score = Scribe.Optional(Scribe.Int(0, { Min = 0 })),
}

return Scribe({
	Template = template,
	ProfileStoreIndex = "EmberfallPlayerData",
	ProfileKeyPrefix = "PLAYER_",
	Mode = "Mock",
})
