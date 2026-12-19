-- Names the Scribe guides use without defining them (what a gloss config's `example.prelude` would hold).
-- gloss injects a statement only into blocks that use one of its names without defining it, plus the
-- statements it depends on.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Scribe = require(ReplicatedStorage.Packages.Scribe)
-- the running example's shared module (placed by a block's header comment or path= attribute)
local _Emberfall = require(ReplicatedStorage.Shared.EmberfallData)
-- `Data` is the server API in most blocks and the client API in others, and few blocks say which:
-- the intersection accepts either realm's calls.
local Data = (nil :: any) :: typeof(_Emberfall.Server) & typeof(_Emberfall.Client)
-- game values the prose takes as given
local player: Player = nil :: any
local data = _Emberfall.Server[player]
