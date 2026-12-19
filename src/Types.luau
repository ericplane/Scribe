--!strict
-- Shared type definitions for Scribe.

--- One key of a `Path`: a string key, or an array index.
export type PathSegment = string | number
--- The keys from the root to a field, such as `{ "Inventory", 1, "Count" }`.
export type Path = { PathSegment }

--- What a change did: "Init", "Set", "Insert", "Remove" or "Clear".
export type OpKind = "Init" | "Set" | "Insert" | "Remove" | "Clear"

export type Op = {
	--- what the change did
	Kind: OpKind,
	--- the field it landed on, from the root
	Path: Path,
	--- the new value, absent for Remove and Clear
	Value: unknown?,
	--- array position, for Insert and Remove
	Index: number?,
}

export type ScribeTransport = {
	--- shown in transport diagnostics
	Name: string,
	-- The largest buffer this channel wants handed to it in one call. Read once at
	-- construction, and it wins over MaxOutboundBytes only when it is smaller, so it
	-- can never raise a game's configured budget. Declare it when the adapter's own
	-- framing changes the arithmetic, such as base64 inflating by 4/3.
	MaxFrameBytes: number?,
	-- Server
	--[[
	Sends a frame to one client.
	]]
	SendToClient: (self: any, player: Player, bytes: buffer) -> (),
	--[[
	Sends a frame to every client, when supported.
	]]
	SendToAllClients: ((self: any, bytes: buffer) -> ())?,
	--[[
	Registers the server callback for incoming client frames.
	]]
	ListenServer: (self: any, callback: (player: Player, bytes: buffer) -> ()) -> (),
	-- Client
	--[[
	Sends a frame to the server.
	]]
	SendToServer: (self: any, bytes: buffer) -> (),
	--[[
	Registers the client callback for incoming server frames.
	]]
	ListenClient: (self: any, callback: (bytes: buffer) -> ()) -> (),
	--[[
	Disconnects the client listener when Client.Stop runs.
	]]
	Release: ((self: any) -> ())?,
}

export type LogLevel = "Debug" | "Info" | "Warn" | "Error" | "Fatal"
export type LogSinkOptions = {
	--- minimum severity; defaults to the configured LogLevel
	Level: LogLevel?,
	--- waiting entries per sink, 1 to 4096; default 128
	MaxQueued: number?,
}
export type LogCategory =
	"Persistence"
	| "Replication"
	| "Transport"
	| "Commands"
	| "Leaderboards"
	| "Monetization"
	| "Gifting"
	| "Integrity"
	| "Lifecycle"
	| "Derived"
	| "Exchanges"

export type LogCode =
	-- Persistence
	"DATASTORE_CRITICAL"
	| "DATASTORE_RECOVERED"
	| "EXPORT_ENCODE_FAIL"
	| "LEGACY_IMPORTED"
	| "LEGACY_IMPORT_FAIL"
	| "MIGRATED"
	| "MESSAGE_SEND_FAIL"
	| "MESSAGE_QUEUE_FULL"
	| "MESSAGE_NO_LISTENER"
	| "MESSAGE_HANDLER_ERROR"
	| "MESSAGE_HANDLER_STALLED"
	| "MIGRATION_FAIL"
	| "MIGRATION_RECONCILE_DEPENDENT"
	| "MIGRATION_RESERVED_DISCARDED"
	| "MODE_OVERRIDES_LEGACY"
	| "OFFLINE_READ_FAIL"
	| "OFFLINE_WRITE_FAIL"
	| "NOSAVE_WRITE_REFUSED"
	| "PROFILE_ERASED"
	| "PROFILE_ERASE_FAIL"
	| "PROFILE_ERASE_PROGRESS_FAIL"
	| "PROFILE_ERASE_RESUMED"
	| "PROFILE_LOADED"
	| "PROFILE_LOAD_FAIL"
	| "PROFILE_RESET"
	| "PROFILE_RESTORED"
	| "PROFILE_RESTORE_FAIL"
	| "RESTORE_RESERVED_PRESERVED"
	| "PROFILE_SIZE"
	| "SLOW_LOAD"
	| "SLOW_IMPORT"
	| "SAVE_WAIT_TIMEOUT"
	| "PROFILE_STORE_ERROR"
	| "PROFILE_STORE_SIGNAL_MISSING"
	| "PROFILE_TOO_LARGE"
	| "PROFILE_UNPERSISTABLE"
	| "PROFILE_VERSION_AHEAD"
	| "SAVE_INTERVAL_CLAMPED"
	| "WIPE_GUARD_RATIO_CLAMPED"
	| "HEALTH_THRESHOLDS_CONFLICT"
	| "SAVE_INTERVAL_CONFLICT"
	| "SAVE_INTERVAL_FAIL"
	| "SAVE_INTERVAL_SET"
	| "SHUTDOWN_DONE"
	| "SHUTDOWN_FLUSH"
	| "SIM_LOAD_FAILURE"
	| "SIM_SESSION_STEAL"
	| "STATUS_CHANGED"
	| "UNKNOWN_ROOT_KEYS"
	| "VERSION_QUERY_FAIL"
	| "VERSION_READ_FAIL"
	-- Integrity
	| "ANALYTICS_FAIL"
	| "ANOMALY"
	| "ECONOMY_FIELDS_OVERFLOW"
	| "ECONOMY_FIELD_UNDECLARED"
	| "PROFILE_OVERWRITTEN"
	| "PROFILE_TOO_DEEP"
	| "PROFILE_SCHEMA_VIOLATION"
	| "TIMED_SWEEP_FAIL"
	| "WIPE_GUARD_BLOCKED"
	| "WIPE_GUARD_CLEARED"
	| "WIPE_GUARD_FORCED"
	| "WIPE_GUARD_TRIPPED"
	-- Replication
	| "CLIENT_HANDSHAKE_TIMEOUT"
	| "FRAGMENT_REFUSED"
	| "INIT_APPLIED"
	| "INIT_SEND_FAIL"
	| "MIRROR_RESYNC"
	| "INIT_SENT"
	| "INIT_UNDELIVERED"
	| "OP_BEFORE_INIT"
	| "OUTBOUND_OVERSIZE"
	| "PROTOCOL_MISMATCH"
	| "SCHEMA_MISMATCH"
	| "SERIALIZE_FAIL"
	| "SNAPSHOT_ROOT_DROPPED"
	-- Transport
	| "INBOUND_OVERSIZE"
	| "INBOUND_OVERSIZE_LIMIT"
	| "INBOUND_RATE_LIMITED"
	| "INBOUND_WORK_LIMIT"
	| "MALFORMED_FRAME"
	| "MALFORMED_FRAME_LIMIT"
	| "SEND_FAIL"
	-- Commands
	| "COMMAND_BAD_ARGS"
	| "COMMAND_BAD_IDEMPOTENCY_KEY"
	| "COMMAND_ERROR"
	| "COMMAND_IDEM_EVICTED"
	| "COMMAND_IDEM_SATURATED"
	| "COMMAND_RATE_LIMITED"
	| "COMMAND_REPLY_ENCODE_FAIL"
	| "COMMAND_REPLY_TRUNCATED"
	| "COMMAND_UNKNOWN"
	| "SIM_COMMAND"
	-- Monetization
	| "GRANT_FAIL"
	| "GRANT_PARTIAL"
	| "GRANT_SEEDED_ELEMENT"
	| "RECEIPT_IN_FLIGHT"
	| "RECEIPT_HISTORY_FULL"
	| "OWNERSHIP_CHECK_FAIL"
	| "PASS_PURCHASE_UNCONFIRMED"
	| "PASS_TRIAL_STARTED"
	| "PASS_TRIAL_ENDED"
	| "PASS_TRIAL_READ_FAIL"
	| "PERK_GRANTED"
	| "PERK_REVOKED"
	| "PRODUCT_INFO_FAIL"
	| "POLICY_READ_FAIL"
	| "PAID_RANDOM_RECEIPT"
	| "PRODUCT_INFO_THROTTLED"
	| "PURCHASE_DUPLICATE"
	| "PURCHASE_CLAIM_EVICTED"
	| "PURCHASE_ID_EVICTED"
	| "RECEIPT_DUPLICATE"
	| "RECEIPT_GRANTED"
	| "RECEIPT_HANDLER_BOUND"
	| "RECEIPT_OFFLINE_RETRY"
	| "RECEIPT_RETRY"
	| "RECEIPT_UNKNOWN_PRODUCT"
	| "SIM_RECEIPT"
	| "UNDECLARED_CATEGORY"
	| "UNDECLARED_PERK"
	| "UNKNOWN_OWNS_KEY"
	-- Gifting
	| "GIFT_AIM_CAP_REACHED"
	| "GIFT_AIM_EXPIRED"
	| "GIFT_AIM_SETTLED"
	| "GIFT_CREDIT_ISSUED"
	| "GIFT_CREDIT_REFUND_FAIL"
	| "GIFT_CREDIT_UNCONFIRMED"
	| "GIFT_CREDIT_UNKNOWN_PRODUCT"
	| "GIFT_CREDIT_USED"
	| "GIFT_DELIVERY_RETRY"
	| "GIFT_INVALID_RECIPIENT"
	| "GIFT_INTENT_EXPIRED"
	| "GIFT_INTENT_WRITE_FAIL"
	| "GIFT_NO_INTENT"
	| "GIFT_RECEIPT_GRANTED"
	| "GIFT_RECIPIENT_ALREADY_OWNS"
	| "GIFT_UNKNOWN_PRODUCT"
	| "RECEIPT_DECLINED_PENDING_CREDIT"
	| "RECEIPT_HELD"
	-- Leaderboards
	| "LB_ERASE_FAIL"
	| "LB_INTERVAL_CLAMPED"
	| "LB_QUEUE_OVERFLOW"
	| "LB_READ_FAIL"
	| "LB_SCORE_OUT_OF_RANGE"
	| "LB_SHUTDOWN_FLUSH"
	| "LB_STAT_RESOLVE_FAIL"
	| "LB_UNKNOWN_BOARD"
	| "LB_BUDGET_DEFERRED"
	| "LB_WRITE_DROPPED"
	| "LB_WRITE_FAIL"
	| "SIM_LB_FLUSH"
	-- Exchanges
	| "EXCHANGE_INIT_TAMPER"
	| "EXCHANGE_PARKED"
	| "EXCHANGE_REGISTRATION_REFUSED"
	| "EXCHANGE_RESET_REFUSED"
	| "EXCHANGE_RESOLVED"
	| "EXCHANGE_RESOLVE_ERROR"
	| "EXCHANGE_STORE_UNAVAILABLE"
	| "EXCHANGE_UNRESOLVED"
	-- Derived
	| "DERIVED_ERROR"
	| "DERIVED_FEEDBACK"
	| "DERIVED_MISMATCH"
	-- Lifecycle
	| "API_NAME_COLLISION"
	| "DEBUG_HOOK_ATTACHED"
	| "DEBUG_HOOK_ATTRIBUTION"
	| "DEBUG_HOOK_DUPLICATE"
	| "DEBUG_HOOK_ERROR"
	| "DEBUG_HOOK_FAIL"
	| "DEBUG_HOOK_WRITES"
	| "DEV_WARNING"
	| "DYNAMIC_DEFAULT_FAILED"
	| "LISTENER_ERROR"
	| "OFFLINE_SERVER_STARTED"
	| "ON_PLAYER_INIT_ERROR"
	| "ON_PLAYER_INIT_LEDGER"
	| "ON_PLAYER_INIT_SESSION"
	| "PLAYER_LEAVING_HOOK_SLOW"
	| "SANDBOXED"
	| "SERVER_STARTED"
	| "SIM_STATUS"
	| "SUBSYSTEM_HOOK_ERROR"
	| "UNKNOWN_OPTION"

export type LogEntry = {
	--- Unix timestamp when the entry was recorded, in seconds
	At: number,
	--- Debug through Fatal
	Level: LogLevel,
	--- which subsystem emitted it
	Category: LogCategory,
	--- the stable identifier you branch on
	Code: LogCode,
	--- human-readable text, not stable across versions
	Message: string,
	--- structured detail; the keys vary by Code
	Context: { [string]: any }?,
}

export type Status = "Healthy" | "Degraded" | "Outage"

--- Where a player's data session is; [Server.GetState] returns it.
export type SessionState = "Loading" | "Ready" | "SessionEnded"
export type LoadPhase =
	"WaitingForErase"
	| "AcquiringSession"
	| "ReadingProfile"
	| "Retrying"
	| "Initializing"
	| "Importing"
	| "ImportThrottled"

-- Why a data session ended, or why waiting for data did not produce a tree.
-- `WaitForData`'s second return, the `SessionEnded` signal and `GetState`'s stored
-- reason all use this exact set, so a caller can branch exhaustively.
export type LifecycleReason =
	"load-failed" -- the profile could not be loaded (DataStore failure, or the session could not be acquired)
	| "migration-failed" -- a migration step errored, so the profile was released unmigrated (fail-closed)
	| "erasing" -- the profile is being erased, so the join was refused to let the erase finish
	| "session-ended" -- the session ended while the player was still in the game (usually stolen by another server)
	| "player-left" -- the player left; the most common reason by far
	| "shutdown" -- the server is closing
	| "still-loading" -- the wait elapsed while the load was still in flight, and may yet succeed
	| "timeout" -- the wait elapsed and Scribe has no session for this player at all

-- The fixed reasons Scribe itself answers a Client.Request with. A handler may
-- return any (false, string) of its own, so a caller types the second return as
-- `string?` and treats a non-member as a handler message. Membership is not proof of
-- a framework refusal either: a handler can return `false, "timeout"`
-- byte-identically. RequestFailed at the bottom of this file, appended as a third
-- value to every refusal here, is the attribution; this union is only the vocabulary.
export type RequestReason =
	"rate-limited" -- over CommandRateLimit; the handler never ran
	| "not-ready" -- the caller's profile is not Ready
	| "unknown-command" -- nothing is registered under that name
	| "bad-args" -- arity or Args-spec mismatch
	| "bad-idempotency-key" -- a key was sent to a command that is not Idempotent, or omitted from one that is
	| "error" -- the handler threw; the traceback goes to COMMAND_ERROR, never to the client
	| "reply-encode-failed" -- the handler succeeded but its return value could not be encoded
	| "timeout" -- client-side: no reply within RequestTimeout
	| "send-failed" -- client-side: the transport raised while sending
	| "edit-mode" -- client-side: not running, and no MockCommand is registered
	| "mock-error" -- client-side: edit mode, and the MockCommand handler threw

-- What PromptPurchase refuses with, or "purchasable".
export type ProductState = "purchasable" | "owned" | "paid-random-restricted" | "policy-pending" | "not-loaded"

-- The fixed refusals of Data.Purchase. A Grant that throws passes the transaction's
-- own error text through instead, so this is not exhaustive over the second return.
export type PurchaseReason =
	"player data not loaded"
	| "invalid Cost spec"
	| "invalid Cost amount"
	| "invalid cost path"
	| "cost path is not a spendable number"
	| "insufficient funds"
	| "paid random items are not available for this account"
	| "cannot check account settings right now; try again in a moment"
	| "invalid IdempotencyKey"

-- The fixed refusals of Data.PromptGift. Two more are interpolated (`unknown
-- product "<name>"` and `purchase prompt failed: <err>`) and cannot be members.
--
-- "could not deliver gift" and "gift delivery could not be confirmed" must not be
-- collapsed in a UI: the first means the gift did not go out and the buyer's credit
-- is back, the second means the write may have committed with its answer lost, so a
-- retry would mint a fresh gift id the recipient's dedupe cannot recognise and grant
-- twice off one payment.
export type GiftReason =
	"buyer data not loaded"
	| "invalid recipient"
	| "cannot gift yourself"
	| "gift cooldown"
	| "product retired"
	| "too many pending gifts"
	| "data services are experiencing issues; try again later"
	| "recipient already owns this"
	| "could not reserve gift credit; try again later"
	| "could not deliver gift; try again later"
	| "gift delivery could not be confirmed; do not send it again"
	| "a gift of this item is already pending; try again shortly"
	| "could not record gift intent; try again later"
	| "paid random items are not available for this account"
	| "cannot check account settings right now; try again in a moment"

export type SaveInfo = {
	--- Unix timestamp of the last successful save, in seconds; nil before the first
	LastSaveAt: number?,
	--- how the last save attempt ended
	LastResult: ("Ok" | "Fail")?,
	--- true when there are writes that have not reached the DataStore
	Dirty: boolean,
	--- approximate bytes written by the last successful save
	Size: number?, -- approx bytes of the last successful save (nil before the first)
}

--- Who receives a root: "Replicated" its owner, "Shared" every player, "ServerOnly" no client.
export type Visibility = "Replicated" | "ServerOnly" | "Shared"

-- The read shape of a Scribe.Big, spelled out here rather than imported so Types
-- stays dependency-free. Kept in sync with Internal.Big.
--- A [Scribe.Big] leaderboard entry's score: a mantissa `M` and an exponent `E`.
export type BigScore = {
	M: number,
	E: number,
	--[=[
	Formats the value with a compact suffix.
	]=]
	Short: (self: any, decimals: number?) -> string,
	--[=[
	Converts to a Luau number; large values may overflow.
	]=]
	ToNumber: (self: any) -> number,
	--[=[
	Returns the base-10 logarithm of a positive value.
	]=]
	Log10: (self: any) -> number,
}

export type LeaderboardEntry = {
	--- 1 for the top entry
	Rank: number,
	--- the player's user id
	UserId: number,
	--- the username recorded when the score was written
	Name: string,
	-- A big board hands back the big itself, not the packed OrderedDataStore key,
	-- so this is not always a number.
	Score: number | BigScore,
}

export type LeaderboardStatus = "Starting" | "Healthy" | "Degraded"
export type LeaderboardStatusInfo = {
	--- Starting before a refresh succeeds or a failure is reported
	Status: LeaderboardStatus,
	--- latest scores waiting to be written, including rejected scores
	PendingWrites: number,
	--- pending scores whose last write failed
	RetryingWrites: number,
	--- permanently rejected scores waiting for a new value
	RejectedWrites: number,
	--- Unix timestamp of the last successful refresh
	LastReadAt: number?,
	--- seconds since the last successful refresh
	ReadAge: number?,
	--- Unix timestamp of the last successful write
	LastWriteAt: number?,
	--- current refresh failure
	LastReadError: string?,
	--- latest write failure
	LastWriteError: string?,
}
export type LeaderboardSnapshotEntry = LeaderboardStatusInfo & { BundleId: number, Name: string }

-- Data.Describe omits false metadata flags.
export type FieldDescription = {
	--- keys from the player root, with "[]" for a container element
	Path: { string },
	Kind: "leaf" | "table",
	Type: "number" | "int" | "boolean" | "string" | "enum" | "flags" | "big" | "buffer" | "datatype" | "table",
	--- Roblox datatype name, such as "Vector3"
	Datatype: string?,
	Visibility: "Replicated" | "ServerOnly" | "Shared",
	--- saved with the profile
	Persist: boolean?,
	--- computed from other fields
	Derived: boolean?,
	--- a factory seeds new profiles
	Dynamic: boolean?,
	--- returns to its default on expiry
	Timed: boolean?,
	--- optional field, absent on new profiles
	Nullable: boolean?,
	--- datatype stored as a buffer, or Big as { mantissa, exponent }
	Packed: boolean?,
	--- lower bound, possibly a numeric string for Big
	Min: (number | string)?,
	--- upper bound
	Max: (number | string)?,
	--- "f32", a fixed-point step or a datatype precision name
	Precision: (number | string)?,
	--- Scribe.String's byte limit
	MaxLength: number?,
	--- enum or flag names in declared order
	Members: { string }?,
	--- "Array" for ArrayOf/SetOf, "Dict" for DictOf/MapOf
	Container: ("Array" | "Dict")?,
	--- Scribe.MapOf's key type
	KeyType: ("integer" | "string")?,
	MaxItems: number?,
	MaxKeys: number?,
	MaxKeyLength: number?,
	--- sorted, unique SetOf members
	Unique: boolean?,
	--- end to drop when an array exceeds MaxItems
	Evict: ("Front" | "Back")?,
	--- element record with fixed fields
	Closed: boolean?,
	--- template default when available
	Default: any,
	--- factory or default omitted from JSON
	DefaultOmitted: boolean?,
}
export type BoardDescription = {
	Name: string,
	--- the field path the board ranks
	Stat: { string },
	--- only Global boards have store names
	Scope: "Global" | "Server",
	Period: "AllTime" | "Daily" | "Weekly",
	--- periodic boards only
	Mode: ("Gain" | "Peak")?,
	--- ranks packed Scribe.Big scores
	Big: boolean?,
	--- significant figures in a packed Big score
	SigFigs: number?,
	--- plain scores are stored as floor(score * Scale + 0.5)
	Scale: number,
	--- number of top entries to read (1 to 100)
	Limit: number,
	--- base store name before the period suffix
	StoreName: string?,
	--- current global board store name, including any period suffix
	Store: string?,
	--- current day or week under PeriodReset
	PeriodIndex: number?,
}
export type BundleDescription = {
	--- 1. Increases when a key is removed or changes meaning
	Format: number,
	--- Scribe version
	Scribe: string,
	--- the profile key is KeyPrefix followed by the user ID
	Store: { Name: string, KeyPrefix: string, Mode: "Live" | "Mock" | "NoSave" },
	--- highest migration step, or 1
	SchemaVersion: number,
	--- hash of the compiled layout, including ServerStore
	TemplateHash: number,
	--- library-owned roots excluded from Fields
	Reserved: { string },
	--- player fields, parents first and siblings sorted by name
	Fields: { FieldDescription },
	--- leaderboards sorted by name
	Boards: { BoardDescription },
}

export type LeaderboardConfig = {
	Stat: string,
	Limit: number?,
	Scale: number?,
	SigFigs: number?, -- Scribe.Big stats only: ranking-key significant figures, 1 to 15 (default 12)
	Replicate: boolean?, -- default false: server-only (Data.GetLeaderboard on the server); true streams the board to clients
	Period: ("Daily" | "Weekly")?, -- a board that resets; nil is lifetime
	Mode: ("Gain" | "Peak")?, -- with Period: rank the gain since it began (default) or the peak seen in it
	Scope: ("Global" | "Server")?, -- "Server" ranks the players on this server, with no store behind it
}

export type ProductConfig = {
	Id: number,
	Category: string?,
	Grant: ((data: any, player: Player) -> ())?,
	Grants: string?,
	PaidRandom: boolean?,
}

export type PassConfig = {
	--- the game pass id
	Id: number,
	Category: string?,
}

export type PurchaseSpec = {
	-- Strings and Big amounts require a Big currency.
	Cost: { Path: string, Amount: number | string | { M: number, E: number } },
	Category: string?,
	ItemId: string,
	Grant: ((data: any, player: Player) -> ())?,
	Meta: { [string]: any }?,
	-- Optional. Two calls carrying the same key apply once: the repeat returns the
	-- original outcome without debiting or granting again. A FAILED purchase claims
	-- nothing, so retrying after a refusal still works. Max 64 bytes, valid UTF-8.
	IdempotencyKey: string?,
	-- A paid random item: refused for a player whose policy restricts them.
	PaidRandom: boolean?,
}

export type PurchaseFilter = {
	--- Robux receipts, soft-currency purchases, or both when omitted
	Kind: ("Robux" | "InGame")?,
	--- match the Category recorded on the purchase
	Category: string?,
	--- match a single item id
	ItemId: string?,
	--- only entries at or after this Unix timestamp, in seconds
	Since: number?,
	--- the most recent N matches
	Limit: number?,
}

-- Expected trial end in Unix seconds, nil if unknown.
export type PassTrial = {
	--- expected end in Unix seconds, nil if unknown
	EndsAt: number?,
}

-- Economy analytics -----------------------------------------------------------

-- The tag passed to Increment/Decrement to auto-emit LogEconomyEvent. All
-- fields are optional: an untagged Increment writes the value without emitting.
export type EconomyMeta = {
	--- default: Increment is a Source, Decrement is a Sink
	Flow: ("Source" | "Sink")?, -- default: Increment -> Source, Decrement -> Sink
	--- default "Gameplay"
	TransactionType: (Enum.AnalyticsEconomyTransactionType | string)?, -- default "Gameplay"; an EnumItem's .Name is used
	--- what was bought or awarded
	ItemSku: string?,
	--- override the logged currency label; defaults to the field's name
	Currency: string?, -- override the logged currency label (default: the field's name)
	--- values for the custom fields you declared in Economy
	Fields: { [string]: any }?, -- per-event custom-field values, keyed by declared field name
	--- the pre-1.1 name for TransactionType, still accepted
	Source: string?, -- alias of TransactionType
	--- the pre-1.1 name for ItemSku, still accepted
	Item: string?, -- alias of ItemSku
}

-- One declared custom-field slot: a plain name (uses the currency/global Prefix
-- default) or a name with its own Prefix override.
export type EconomyFieldSpec = string | { Name: string, Prefix: boolean? }

export type EconomyCurrencyConfig = {
	--- logged currency name (default: the field's name)
	Label: string?, -- logged currency name (default: the field's name)
	--- up to three dimensions, mapped to CustomField01/02/03 in order
	Fields: { EconomyFieldSpec }?, -- up to 3 dimensions -> CustomField01/02/03, in order
	--- ambient values for this currency, merged over the global Resolve
	Resolve: ((player: Player) -> { [string]: any })?, -- ambient values for THIS currency, merged over the global Resolve
}

-- The seam Analytics.Economy calls; defaults to AnalyticsService:LogEconomyEvent.
-- Override it (e.g. in tests) to capture emitted events.
export type EconomyLogFn = (
	player: Player,
	flowType: Enum.AnalyticsEconomyFlowType,
	currencyType: string,
	amount: number,
	endingBalance: number,
	transactionType: string,
	itemSku: string?,
	customFields: { [string]: any }?
) -> ()

export type EconomyConfig = {
	--- ambient values shared across every currency
	Resolve: ((player: Player) -> { [string]: any })?, -- ambient values shared across every currency
	--- format custom-field values as "Team - Red" (default true)
	Prefix: boolean?, -- format custom-field values as "Team - Red" (default true)
	--- per-currency overrides
	Currencies: { [string]: EconomyCurrencyConfig }?,
	--- advanced/test seam; defaults to AnalyticsService
	LogEconomyEvent: EconomyLogFn?, -- advanced/test seam; defaults to AnalyticsService:LogEconomyEvent
}

--- Stops the listener or subscription that returned it.
export type Disconnect = () -> ()

-- The marker Client.Request appends to every refusal that is Scribe's rather than a
-- handler's. Declared here so both realms share one identity: src/init.luau
-- re-exports it as Scribe.RequestFailed, and src/Client/init.luau returns this exact
-- table.
--
-- Identity rather than a string is the mechanism: Wire.EncodeGeneric serialises
-- tables by value and has no representation for a reference, so nothing a handler
-- returns can decode to this table, where a boolean or a string in the same slot
-- would be forgeable in one line of game code. Frozen because it is a module
-- singleton shared by every bundle in the process.
local RequestFailed = table.freeze({})

-- This module is otherwise types only; RequestFailed is the one runtime value.
return { RequestFailed = RequestFailed }
