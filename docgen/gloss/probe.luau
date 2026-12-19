--!strict
-- Probe fixture for Scribe: a typed bundle with one template field of each node kind, so every
-- accessor method the `BuildNodes` type function can produce appears on some field. A gloss project
-- would keep a file like this next to its docs (`[probe] fixture = ...`) and mount it in the place.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Scribe = require(ReplicatedStorage.Packages.Scribe)

local template = {
	Coins = Scribe.Int(0, { Min = 0 }), -- number
	Essence = Scribe.Big(0, { Min = 0 }), -- big number
	Music = true, -- boolean
	Title = Scribe.String("Wanderer", { MaxLength = 24 }), -- string
	Settings = Scribe.Flags({ "Music", "Sfx" }), -- flags
	XpBoost = Scribe.Timed(false), -- timed
	RecentRuns = Scribe.ArrayOf({ -- array of records
		Zone = Scribe.String("", { MaxLength = 32 }),
		Score = Scribe.Int(0, { Min = 0 }),
	}, { MaxItems = 10 }),
	Inventory = Scribe.DictOf({ Qty = Scribe.Int(1, { Min = 1 }) }, { MaxKeys = 200 }), -- dictionary
	Unlocked = Scribe.SetOf(Scribe.String("", { MaxLength = 32 }), { MaxItems = 64 }), -- set
	Friends = Scribe.MapOf("integer", { Since = Scribe.Int(0) }, { MaxKeys = 50 }), -- map
	Stats = { Deaths = Scribe.Int(0, { Min = 0 }) }, -- static record
}

-- The docs write `PurchaseSpec` for this template's spec; see gloss.toml's placeholders.
export type Template = typeof(template)

return Scribe({
	Template = template,
	ProfileStoreIndex = "Probe",
	ProfileKeyPrefix = "P_",
	Mode = "Mock",
})
