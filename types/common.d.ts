import type { BigValue, Disconnect } from "./schema";

/** Arbitrary stored or external data is unknown until the caller validates it. */
export type UnknownRecord = { [key: string]: unknown };
/** One key of a `Path`: a string key, or an array index. */
export type PathSegment = string | number;
/** The keys from the root to a field, such as `{ "Inventory", 1, "Count" }`. */
export type Path = ReadonlyArray<PathSegment>;
/** What a change did: "Init", "Set", "Insert", "Remove" or "Clear". */
export type OpKind = "Init" | "Set" | "Insert" | "Remove" | "Clear";
/**
 * One replicated change, as the debug hook and the Studio plugin's change feed see it. You never
 * build one; it is the shape handed to a stream digest.
 */
export interface Op {
    /** what the change did */
    Kind: OpKind;
    /** the field it landed on, from the root */
    Path: Path;
    /** the new value, absent for Remove and Clear */
    Value?: unknown;
    /** array position, for Insert and Remove */
    Index?: number;
}

/** Transport functions are genuine colon methods; accessor/API functions are not. */
export interface ScribeTransport {
    /** shown in transport diagnostics */
    readonly Name: string;
    /** largest buffer this channel wants in one call; only ever lowers the budget */
    readonly MaxFrameBytes?: number;
    /** Sends an encoded frame to one client. */
    SendToClient(player: Player, bytes: buffer): void;
    /** Sends an encoded frame to every client. */
    SendToAllClients?(bytes: buffer): void;
    /** Registers the server callback for incoming client frames. */
    ListenServer(callback: (this: void, player: Player, bytes: buffer) => void): void;
    /** Sends an encoded frame to the server. */
    SendToServer(bytes: buffer): void;
    /** Registers the client callback for incoming server frames. */
    ListenClient(callback: (this: void, bytes: buffer) => void): void;
    /** Disconnects the client listener when Client.Stop runs. */
    Release?(): void;
}

/**
 * What [Connect](https://scribe.ericplane.dev/api/signal/#connect) and
 * [Once](https://scribe.ericplane.dev/api/signal/#once) hand back: a handle on one handler, and the
 * only way to detach it again.
 */
export interface Connection {
    /** Whether this handler is still connected. */
    readonly Connected: boolean;
    /** Stops this connection from receiving events. */
    Disconnect(): void;
}
/** Read-only event surface. Scribe owns firing and destroying these signals. */
export interface Signal<Args extends unknown[]> {
    /** Runs the callback on each event until disconnected. */
    Connect(callback: (this: void, ...args: Args) => void): Connection;
    /** Runs the callback on the next event only. */
    Once(callback: (this: void, ...args: Args) => void): Connection;
    /** Yields until the next event and returns its arguments. */
    Wait(): LuaTuple<Args>;
}

/**
 * How severe a [`LogEntry`](https://scribe.ericplane.dev/api/types/#logentry) is. `LogLevel`
 * filters the console and default sinks; `LogRingLevel` controls retained history. A sink can set
 * its own `Level`.
 */
export type LogLevel = "Debug" | "Info" | "Warn" | "Error" | "Fatal";
/** Each sink has its own severity filter and bounded callback queue. */
export interface LogSinkOptions {
    /** minimum severity; defaults to the configured LogLevel */
    Level?: LogLevel;
    /** waiting entries per sink, 1 to 4096; default 128 */
    MaxQueued?: number;
}
/**
 * Which subsystem emitted a [`LogEntry`](https://scribe.ericplane.dev/api/types/#logentry). A sink
 * added with [`Scribe.AddLogSink`](https://scribe.ericplane.dev/api/scribe/#addlogsink) usually
 * filters on this rather than on individual codes, so you can route Persistence somewhere loud and
 * Replication somewhere quiet.
 */
export type LogCategory = "Persistence" | "Replication" | "Transport" | "Commands" | "Leaderboards" | "Monetization" | "Gifting" | "Integrity" | "Lifecycle" | "Derived" | "Exchanges";
/** Public diagnostic codes, kept in sync with src/Types.luau. */
export type LogCode =
    | "DATASTORE_CRITICAL"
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
    | "INBOUND_OVERSIZE"
    | "INBOUND_OVERSIZE_LIMIT"
    | "INBOUND_RATE_LIMITED"
    | "INBOUND_WORK_LIMIT"
    | "MALFORMED_FRAME"
    | "MALFORMED_FRAME_LIMIT"
    | "SEND_FAIL"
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
    | "GIFT_AIM_CAP_REACHED"
    | "GIFT_AIM_EXPIRED"
    | "GIFT_AIM_SETTLED"
    | "GIFT_CREDIT_ISSUED"
    | "GIFT_CREDIT_REFUND_FAIL"
    | "GIFT_CREDIT_UNCONFIRMED"
    | "GIFT_CREDIT_UNKNOWN_PRODUCT"
    | "GIFT_CREDIT_USED"
    | "GIFT_DELIVERY_RETRY"
    | "GIFT_INTENT_EXPIRED"
    | "GIFT_INTENT_WRITE_FAIL"
    | "GIFT_INVALID_RECIPIENT"
    | "GIFT_NO_INTENT"
    | "GIFT_RECEIPT_GRANTED"
    | "GIFT_RECIPIENT_ALREADY_OWNS"
    | "GIFT_UNKNOWN_PRODUCT"
    | "RECEIPT_DECLINED_PENDING_CREDIT"
    | "RECEIPT_HELD"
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
    | "EXCHANGE_INIT_TAMPER"
    | "EXCHANGE_PARKED"
    | "EXCHANGE_REGISTRATION_REFUSED"
    | "EXCHANGE_RESET_REFUSED"
    | "EXCHANGE_RESOLVED"
    | "EXCHANGE_RESOLVE_ERROR"
    | "EXCHANGE_STORE_UNAVAILABLE"
    | "EXCHANGE_UNRESOLVED"
    | "DERIVED_ERROR"
    | "DERIVED_FEEDBACK"
    | "DERIVED_MISMATCH"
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
    | "UNKNOWN_OPTION";
/**
 * One record from [`Scribe.GetRecentLogs`](https://scribe.ericplane.dev/api/scribe/#getrecentlogs),
 * and the single argument every sink registered with
 * [`Scribe.AddLogSink`](https://scribe.ericplane.dev/api/scribe/#addlogsink) receives. Branch on
 * `Code`, never on `Message`. See [Diagnostics](https://scribe.ericplane.dev/diagnostics/).
 */
export interface LogEntry {
    /** Unix timestamp when the entry was recorded, in seconds */
    At: number;
    /** Debug through Fatal */
    Level: LogLevel;
    /** which subsystem emitted it */
    Category: LogCategory;
    /** the stable identifier you branch on */
    Code: LogCode;
    /** human-readable text, not stable across versions */
    Message: string;
    /** structured detail; the keys vary by Code */
    Context?: UnknownRecord;
}
/**
 * Narrows [`Scribe.GetRecentLogs`](https://scribe.ericplane.dev/api/scribe/#getrecentlogs): entries
 * at `Level` or above, of one `Category` or `Code`, and at most the newest `Limit`.
 */
export interface LogFilter { Level?: LogLevel; Category?: LogCategory; Code?: LogCode; Limit?: number; }
/**
 * Scribe's view of whether DataStores are answering, from
 * [`Scribe.GetStatus`](https://scribe.ericplane.dev/api/scribe/#getstatus),
 * [`Client.GetServiceStatus`](https://scribe.ericplane.dev/api/client/#getservicestatus) and
 * [`Scribe.OnStatusChanged`](https://scribe.ericplane.dev/api/scribe/#onstatuschanged).
 */
export type Status = "Healthy" | "Degraded" | "Outage";
/**
 * Where a player's data session is;
 * [`Server.GetState`](https://scribe.ericplane.dev/api/server/#getstate) returns it.
 */
export type SessionState = "Loading" | "Ready" | "SessionEnded";
/** The second GetState return is present only while the session is loading. */
export type LoadPhase = "WaitingForErase" | "AcquiringSession" | "ReadingProfile" | "Retrying" | "Initializing" | "Importing" | "ImportThrottled";
/** Who receives a root: "Replicated" its owner, "Shared" every player, "ServerOnly" no client. */
export type Visibility = "Replicated" | "ServerOnly" | "Shared";
/**
 * Why a data session ended, or why waiting for data produced no tree. There is one value per state
 * so you can branch exhaustively. It is the second return of
 * [`Server.WaitForData`](https://scribe.ericplane.dev/api/server/#waitfordata), the argument
 * [`Server.SessionEnded`](https://scribe.ericplane.dev/api/server/#sessionended) fires with, and
 * the reason [`Server.GetState`](https://scribe.ericplane.dev/api/server/#getstate) stores. The
 * names are also on [`Scribe.Reason`](https://scribe.ericplane.dev/api/scribe/#reason) if you would
 * rather not spell the strings. See [Session Lifecycle](https://scribe.ericplane.dev/lifecycle/).
 */
export type LifecycleReason = "load-failed" | "migration-failed" | "erasing" | "session-ended" | "player-left" | "shutdown" | "still-loading" | "timeout";
/**
 * Why Scribe itself refused a [`Client.Request`](https://scribe.ericplane.dev/api/client/#request).
 * The last four are produced on the client and never reach the server. A handler that throws yields
 * "error", and its traceback goes to the COMMAND_ERROR log rather than to the client, so an
 * exploiter learns nothing from a crash. The names are also on
 * [`Scribe.RequestReason`](https://scribe.ericplane.dev/api/scribe/#requestreason). See [Commands &
 * Requests](https://scribe.ericplane.dev/commands/).
 */
export type RequestReason = "rate-limited" | "not-ready" | "unknown-command" | "bad-args" | "bad-idempotency-key" | "error" | "reply-encode-failed" | "timeout" | "send-failed" | "edit-mode" | "mock-error";
declare const requestFailedBrand: unique symbol;
/** Identity token returned only for framework refusals, never a handler result. */
export interface RequestFailedMarker { readonly [requestFailedBrand]: true; }
export type RequestFailure = LuaTuple<[false, RequestReason, RequestFailedMarker]>;
/**
 * The state of a declared pass or product for one player, from
 * [`Server.GetProductState`](https://scribe.ericplane.dev/api/server/#getproductstate) and
 * [`Client.GetProductState`](https://scribe.ericplane.dev/api/client/#getproductstate). Every value
 * but `"purchasable"` is also the reason
 * [`Server.PromptPurchase`](https://scribe.ericplane.dev/api/server/#promptpurchase) refuses with,
 * so a shop and the prompt cannot disagree. The names are also on
 * [`Scribe.ProductState`](https://scribe.ericplane.dev/api/scribe/#productstate).
 */
export type ProductState = "purchasable" | "owned" | "paid-random-restricted" | "policy-pending" | "not-loaded";
/**
 * The fixed refusals of [`Server.Purchase`](https://scribe.ericplane.dev/api/server/#purchase).
 * They are not exhaustive over the second return: a Grant that throws passes its own error text
 * through instead. Test for `"insufficient funds"` specifically rather than assuming any other
 * string is one of these. The names are also on
 * [`Scribe.PurchaseReason`](https://scribe.ericplane.dev/api/scribe/#purchasereason).
 */
export type PurchaseReason = "player data not loaded" | "invalid Cost spec" | "invalid Cost amount" | "invalid cost path" | "cost path is not a spendable number" | "insufficient funds" | "paid random items are not available for this account" | "cannot check account settings right now; try again in a moment" | "invalid IdempotencyKey";
/**
 * The fixed refusals of [`Server.PromptGift`](https://scribe.ericplane.dev/api/server/#promptgift).
 * Each one is a finished sentence you can show a player unaltered: `"buyer data not loaded"`,
 * `"invalid recipient"`, `"cannot gift yourself"`, `"gift cooldown"`, `"product retired"`,
 * `"too many pending gifts"`, `"recipient already owns this"`,
 * `"data services are experiencing issues; try again later"`,
 * `"could not reserve gift credit; try again later"`, `"could not deliver gift; try again later"`,
 * `"gift delivery could not be confirmed; do not send it again"`,
 * `"could not record gift intent; try again later"`,
 * `"a gift of this item is already pending; try again shortly"`,
 * `"paid random items are not available for this account"` and
 * `"cannot check account settings right now; try again in a moment"`. Two further refusals
 * interpolate a value and so cannot be members. The names are also on
 * [`Scribe.GiftReason`](https://scribe.ericplane.dev/api/scribe/#giftreason). See
 * [Gifting](https://scribe.ericplane.dev/gifting/).
 */
export type GiftReason = "buyer data not loaded" | "invalid recipient" | "cannot gift yourself" | "gift cooldown" | "product retired" | "too many pending gifts" | "data services are experiencing issues; try again later" | "recipient already owns this" | "could not reserve gift credit; try again later" | "could not deliver gift; try again later" | "gift delivery could not be confirmed; do not send it again" | "a gift of this item is already pending; try again shortly" | "could not record gift intent; try again later" | "paid random items are not available for this account" | "cannot check account settings right now; try again in a moment";
export type OperationResult = LuaTuple<[boolean, string | undefined]>;

/**
 * What [`Server.GetSaveInfo`](https://scribe.ericplane.dev/api/server/#getsaveinfo) and
 * [`Client.GetSaveInfo`](https://scribe.ericplane.dev/api/client/#getsaveinfo) return. `Size` is
 * the field worth watching: a profile creeping toward the DataStore limit shows up here long before
 * a save actually starts failing. See [Diagnostics](https://scribe.ericplane.dev/diagnostics/).
 */
export interface SaveInfo {
    /** Unix timestamp of the last successful save, in seconds; nil before the first */
    LastSaveAt?: number;
    /** how the last save attempt ended */
    LastResult?: "Ok" | "Fail";
    /** true when there are writes that have not reached the DataStore */
    Dirty: boolean;
    /** approximate bytes written by the last successful save */
    Size?: number;
}
export interface SaveEvent { Player: Player; Ok: boolean; Duration?: number; At: number; }
export interface Anomaly { Player: Player; Path: Path; Value?: unknown; Reason: string; }
export interface GiftReceived { FromUserId: number; Product: string; GiftId: string; }
export interface VersionRecord { VersionId: string; CreatedAt: number; Size?: number; }
export type ViolationKind = "WrongType" | "OutOfBounds" | "OverMaxLength" | "NotAMember" | "BadEncoding" | "UnknownKey";
export interface SchemaViolation { Path: Path; Kind: ViolationKind; Detail: string; Advisory?: boolean; }
export interface FlushOptions { Force?: boolean; Timeout?: number; }
export interface UpdateOfflineOptions { Validate?: boolean; }
export interface RestoreOptions { RollBackReserved?: boolean; }
/**
 * The optional second argument to
 * [`Server.OnCooldown`](https://scribe.ericplane.dev/api/server/#oncooldown). Set
 * `IncludeOfflineTime = false` for a cooldown that only ticks while the player is in the server.
 */
export interface CooldownOptions { IncludeOfflineTime?: boolean; }
/** Passed to ImportLegacyData and OnPlayerInit for pacing legacy-store reads. */
export interface MigrationContext {
    /** Waits for request allowance; call the returned release after issuing requests. */
    readonly AwaitBudget: (this: void, requestType: string, count?: number, timeout?: number) => LuaTuple<[boolean, Disconnect]>;
}

/**
 * A [`Scribe.Big`](https://scribe.ericplane.dev/api/scribe/#big) leaderboard entry's score: a
 * mantissa `M` and an exponent `E`.
 */
export type BigScore = Pick<BigValue, "M" | "E" | "Short" | "ToNumber" | "Log10">;
/**
 * One row of the array
 * [`Server.GetLeaderboard`](https://scribe.ericplane.dev/api/server/#getleaderboard) and
 * [`Client.GetLeaderboard`](https://scribe.ericplane.dev/api/client/#getleaderboard) return. `Name`
 * is a snapshot rather than a live lookup, so a player who has since changed their username shows
 * the old one until their score is written again. See
 * [Leaderboards](https://scribe.ericplane.dev/leaderboards/).
 */
export interface LeaderboardEntry {
    /** 1 for the top entry */
    Rank: number;
    /** the player's user id */
    UserId: number;
    /** the username recorded when the score was written */
    Name: string;
    /** a big board hands back the big itself, not the packed key */
    Score: number | BigScore;
}
/** Health of one board, independent of profile persistence health. */
export type LeaderboardStatus = "Starting" | "Healthy" | "Degraded";
/** Cached board health; reading it makes no DataStore requests. */
export interface LeaderboardStatusInfo {
    /** current board health */
    Status: LeaderboardStatus;
    /** queued, in-flight and rejected scores */
    PendingWrites: number;
    /** pending scores whose last write failed */
    RetryingWrites: number;
    /** rejected scores waiting for a changed value */
    RejectedWrites: number;
    /** Unix timestamp of the last successful refresh */
    LastReadAt?: number;
    /** seconds since that refresh */
    ReadAge?: number;
    /** Unix timestamp of the last successful write */
    LastWriteAt?: number;
    /** current refresh failure */
    LastReadError?: string;
    /** latest write failure */
    LastWriteError?: string;
}
/** A process-local bundle ID identifies the board's running bundle. */
export interface LeaderboardSnapshotEntry extends LeaderboardStatusInfo {
    /** stable within this process; distinguishes bundles */
    BundleId: number;
    /** configured board name */
    Name: string;
}
/** A player field from `Data.Describe`. False metadata flags are omitted. */
export interface FieldDescription {
    /** keys from the player root, with "[]" for a container element */
    Path: string[];
    Kind: "leaf" | "table";
    Type: "number" | "int" | "boolean" | "string" | "enum" | "flags" | "big" | "buffer" | "datatype" | "table";
    /** Roblox datatype name, such as "Vector3" */
    Datatype?: string;
    Visibility: "Replicated" | "ServerOnly" | "Shared";
    /** saved with the profile */
    Persist?: boolean;
    /** computed from other fields */
    Derived?: boolean;
    /** a factory seeds new profiles */
    Dynamic?: boolean;
    /** returns to its default on expiry */
    Timed?: boolean;
    /** optional field, absent on new profiles */
    Nullable?: boolean;
    /** datatype stored as a buffer, or Big as { mantissa, exponent } */
    Packed?: boolean;
    /** lower bound, possibly a numeric string for Big */
    Min?: number | string;
    /** upper bound */
    Max?: number | string;
    /** "f32", a fixed-point step or a datatype precision name */
    Precision?: number | string;
    /** Scribe.String's byte limit */
    MaxLength?: number;
    /** enum or flag names in declared order */
    Members?: string[];
    /** "Array" for ArrayOf/SetOf, "Dict" for DictOf/MapOf */
    Container?: "Array" | "Dict";
    /** Scribe.MapOf's key type */
    KeyType?: "integer" | "string";
    MaxItems?: number;
    MaxKeys?: number;
    MaxKeyLength?: number;
    /** sorted, unique SetOf members */
    Unique?: boolean;
    /** end to drop when an array exceeds MaxItems */
    Evict?: "Front" | "Back";
    /** element record with fixed fields */
    Closed?: boolean;
    /** template default when available */
    Default?: unknown;
    /** factory or default omitted from JSON */
    DefaultOmitted?: boolean;
}
/** Leaderboard settings and the current store name for global boards. */
export interface BoardDescription {
    Name: string;
    /** the field path the board ranks */
    Stat: string[];
    /** only Global boards have store names */
    Scope: "Global" | "Server";
    Period: "AllTime" | "Daily" | "Weekly";
    /** periodic boards only */
    Mode?: "Gain" | "Peak";
    /** ranks packed Scribe.Big scores */
    Big?: boolean;
    /** significant figures in a packed Big score */
    SigFigs?: number;
    /** plain scores are stored as floor(score * Scale + 0.5) */
    Scale: number;
    /** number of top entries to read (1 to 100) */
    Limit: number;
    /** base store name before the period suffix */
    StoreName?: string;
    /** current global board store name, including any period suffix */
    Store?: string;
    /** current day or week under PeriodReset */
    PeriodIndex?: number;
}
/** Bundle metadata returned by `Data.Describe`. */
export interface BundleDescription {
    /** 1. Increases when a key is removed or changes meaning */
    Format: number;
    /** Scribe version */
    Scribe: string;
    /** the profile key is KeyPrefix followed by the user ID */
    Store: { Name: string; KeyPrefix: string; Mode: "Live" | "Mock" | "NoSave" };
    /** highest migration step, or 1 */
    SchemaVersion: number;
    /** hash of the compiled layout, including ServerStore */
    TemplateHash: number;
    /** library-owned roots excluded from Fields */
    Reserved: string[];
    /** player fields, parents first and siblings sorted by name */
    Fields: FieldDescription[];
    /** leaderboards sorted by name */
    Boards: BoardDescription[];
}
/**
 * One entry in the `Passes` table. The pass name is its own ownership key, so
 * [`Server.Owns`](https://scribe.ericplane.dev/api/server/#owns) answers for it with no extra
 * declaration.
 */
export interface PassConfig {
    /** the game pass id */
    Id: number;
    /**
     * purchase-log category, for
     * [`Server.GetPurchases`](https://scribe.ericplane.dev/api/server/#getpurchases)
     */
    Category?: string;
}
/**
 * The optional filter you pass
 * [`Server.GetPurchases`](https://scribe.ericplane.dev/api/server/#getpurchases) or
 * [`Client.GetPurchases`](https://scribe.ericplane.dev/api/client/#getpurchases). The fields
 * combine with AND, so omitting all of them returns the whole retained log, which is itself capped.
 * See [Monetization](https://scribe.ericplane.dev/monetization/).
 */
export interface PurchaseFilter {
    /** Robux receipts, soft-currency purchases, or both when omitted */
    Kind?: "Robux" | "InGame";
    /** match the Category recorded on the purchase */
    Category?: string;
    /** match a single item id */
    ItemId?: string;
    /** only entries at or after this Unix timestamp, in seconds */
    Since?: number;
    /** the most recent N matches */
    Limit?: number;
}
/** Expected trial end in Unix seconds, absent if unknown. */
export interface PassTrial {
    /** expected end in Unix seconds, nil if unknown */
    EndsAt?: number;
}
/** RecordPurchase accepts game-defined fields, so only Kind is universally present. */
export interface PurchaseEntry extends UnknownRecord {
    Kind: "Robux" | "InGame";
    Ts?: number;
    Category?: string;
    ItemId?: string;
    Product?: string;
    PurchaseId?: string;
    PriceInRobux?: number;
    Currency?: string;
    /** Big currencies use [mantissa, exponent]. */
    Amount?: number | [number, number];
    Meta?: UnknownRecord;
}
export interface PurchaseLogOptions { RobuxCap?: number; InGameCap?: number; ReplicateRobux?: boolean; ReplicateInGame?: boolean; PurchaseLogCategories?: ReadonlyArray<string>; }
export interface ProductInfo extends UnknownRecord {
    Name?: string;
    Description?: string;
    ProductId?: number;
    AssetId?: number;
    IconImageAssetId?: number;
    IsForSale?: boolean;
    PriceInRobux?: number;
    UserBasePriceInRobux?: number;
    PriceDiscountDetails?: UnknownRecord;
}
export interface PolicyInfo extends UnknownRecord { ArePaidRandomItemsRestricted?: boolean; }
export interface ReceiptInfo {
    PlayerId: number;
    ProductId: number;
    PurchaseId: string;
    CurrencySpent?: number;
    PlaceIdWherePurchased?: number;
}

/**
 * The tag you pass [`Value.Increment`](https://scribe.ericplane.dev/api/value/#increment) or
 * [`Value.Decrement`](https://scribe.ericplane.dev/api/value/#decrement) to have Scribe emit a
 * Roblox economy event alongside the write. Every field is optional and an untagged Increment emits
 * nothing, so you opt in per call rather than per field. `Source` and `Item` are still accepted as
 * aliases of TransactionType and ItemSku. See [Economy
 * Analytics](https://scribe.ericplane.dev/economy/).
 */
export interface EconomyMeta {
    /** default: Increment is a Source, Decrement is a Sink */
    Flow?: "Source" | "Sink";
    /** default "Gameplay" */
    TransactionType?: Enum.AnalyticsEconomyTransactionType | string;
    /** what was bought or awarded */
    ItemSku?: string;
    /** override the logged currency label; defaults to the field's name */
    Currency?: string;
    /** values for the custom fields you declared in Economy */
    Fields?: UnknownRecord;
    /** the pre-1.1 name for TransactionType, still accepted */
    Source?: string;
    /** the pre-1.1 name for ItemSku, still accepted */
    Item?: string;
}
/**
 * One custom-field dimension in
 * [`EconomyCurrencyConfig`](https://scribe.ericplane.dev/api/types/#economycurrencyconfig). A bare
 * string names the field; the table form also turns the "Label - Value" prefix off for that field.
 */
export type EconomyFieldSpec = string | { Name: string; Prefix?: boolean };
/**
 * One entry in [`EconomyConfig`](https://scribe.ericplane.dev/api/types/#economyconfig)'s
 * `Currencies` table.
 */
export interface EconomyCurrencyConfig {
    /** logged currency name (default: the field's name) */
    Label?: string;
    /** up to three dimensions, mapped to CustomField01/02/03 in order */
    Fields?: ReadonlyArray<EconomyFieldSpec>;
    /** ambient values for this currency, merged over the global Resolve */
    Resolve?: (this: void, player: Player) => UnknownRecord;
}
/**
 * The seam [`EconomyConfig`](https://scribe.ericplane.dev/api/types/#economyconfig) uses to reach
 * `AnalyticsService:LogEconomyEvent`. Replace it in tests; leave it alone in a live game.
 */
export type EconomyLogFn = (this: void, player: Player, flowType: Enum.AnalyticsEconomyFlowType, currencyType: string, amount: number, endingBalance: number, transactionType: string, itemSku?: string, customFields?: UnknownRecord) => void;
/**
 * The `Economy` option. Declares how a tagged
 * [`Value.Increment`](https://scribe.ericplane.dev/api/value/#increment) reaches Roblox's economy
 * dashboard. See [Economy Analytics](https://scribe.ericplane.dev/economy/).
 */
export interface EconomyConfig {
    /** ambient values shared across every currency */
    Resolve?: (this: void, player: Player) => UnknownRecord;
    /** format custom-field values as "Team - Red" (default true) */
    Prefix?: boolean;
    /** per-currency overrides */
    Currencies?: { [currency: string]: EconomyCurrencyConfig };
    /** advanced/test seam; defaults to AnalyticsService */
    LogEconomyEvent?: EconomyLogFn;
}

/** One entry of the `Exchangeable` allowlist. See the Exchange guide for the rules. */
export interface ExchangeableSpec {
    /** the container or balance a leg may move */
    Path: ReadonlyArray<string>;
    /** whole entry, an amount off a balance, or part of a stack */
    Kind: "Key" | "Qty" | "Stack";
    /** Stack only: the field holding the count */
    Count?: string;
    /** fields that decide whether two stack entries are the same item */
    Identity?: ReadonlyArray<string>;
    /** fields excluded from that identity check */
    Ignore?: ReadonlyArray<string>;
}
/**
 * One item in a basket handed to
 * [`Server.Exchange.Attempt`](https://scribe.ericplane.dev/api/server/#exchange-attempt), naming
 * what that player GIVES. Every `Path` must be declared in the `Exchangeable` option, and a leg is
 * checked against that list by path AND by kind before any value moves. See
 * [Exchange](https://scribe.ericplane.dev/exchange/).
 */
export type ExchangeLeg =
    | {
        /** the exchangeable path, a top-level field or container */
        Path: Path;
        /** whole entry, an amount, or part of a stacked entry */
        Kind: "Key";
        /** Key and Stack: the container key, set member or array value */
        Key: unknown;
        /** Qty and Stack: how much to move */
        Amount?: never;
        Value?: unknown
    }
    | {
        /** the exchangeable path, a top-level field or container */
        Path: Path;
        /** whole entry, an amount, or part of a stacked entry */
        Kind: "Qty";
        /** Key and Stack: the container key, set member or array value */
        Key?: never;
        /** Qty and Stack: how much to move */
        Amount: number;
        Value?: unknown
    }
    | {
        /** the exchangeable path, a top-level field or container */
        Path: Path;
        /** whole entry, an amount, or part of a stacked entry */
        Kind: "Stack";
        /** Key and Stack: the container key, set member or array value */
        Key: unknown;
        /** Qty and Stack: how much to move */
        Amount: number;
        Value?: unknown
    };
/** One leg, in the shape something player-facing needs and nothing more. */
export interface OpenLeg {
    /** the path the value came from, or is going to */
    Path: Path;
    /** "Key", "Qty" or "Stack" */
    Kind: "Key" | "Qty" | "Stack";
    /** the container key, where the leg has one */
    Key?: unknown;
    /** how much, for a Qty or Stack leg */
    Amount?: number;
}
/** What a profile still has in flight, and what it is holding while it does. */
export interface OpenExchange {
    /** the exchange id, which the operator verbs take */
    Id: string;
    /** how far this exchange got */
    State: "Claimed" | "Staked" | "Delivering";
    /** the counterparty's UserId */
    Partner?: number;
    /** what this player handed over */
    Staked: OpenLeg[];
    /** what this player is owed */
    Owed: OpenLeg[];
    /** Unix timestamp the exchange reached its current state */
    Since?: number;
}
export interface ExchangeAPI {
    /** Trades baskets between loaded players; a verdict can precede delivery. */
    readonly Attempt: (this: void, playerA: Player, basketA: ReadonlyArray<ExchangeLeg>, playerB: Player, basketB: ReadonlyArray<ExchangeLeg>) => LuaTuple<["Committed" | "Aborted" | undefined, string | undefined]>;
    /** Lists the player's unfinished exchanges and held value. */
    readonly Open: (this: void, player: Player) => OpenExchange[];
    /** Drops an unstaked claim only when no verdict exists. */
    readonly Discard: (this: void, exchangeId: string) => OperationResult;
    /** Settles a stalled exchange; an existing verdict wins. */
    readonly Settle: (this: void, exchangeId: string, verdict: "Commit" | "Abort") => OperationResult;
    /** Moves a parked delivery to another key in the same container. */
    readonly Redirect: (this: void, exchangeId: string, userId: number, newKey: string) => OperationResult;
}

/**
 * What [`Scribe.GetBudgetSnapshot`](https://scribe.ericplane.dev/api/scribe/#getbudgetsnapshot)
 * returns. It is resolved per call and never cached, and a server with no DataStoreService at all,
 * such as a simulated one, reports Available false rather than raising. See
 * [Diagnostics](https://scribe.ericplane.dev/diagnostics/).
 */
export interface BudgetSnapshot {
    /** false when the engine could not be asked at all */
    Available: boolean;
    /** why not, when Available is false */
    Reason?: string;
    /** remaining requests, keyed by DataStoreRequestType name */
    Budgets: { [requestType: string]: number };
    /** Unix timestamp when the snapshot was taken, in seconds */
    At: number;
}
export interface MetricObservation { Count: number; Average: number; Max: number; }
export type Metrics = { [name: string]: number | MetricObservation };
/**
 * One metric's percentiles, as
 * [`Scribe.GetPercentiles`](https://scribe.ericplane.dev/api/scribe/#getpercentiles) reports them.
 */
export interface Percentiles { P50: number; P90: number; P99: number; Samples: number; Age: number; Window: number; }
export type PercentileSnapshot = { [name: string]: Percentiles };
/**
 * One action an add-on offers the Studio plugin; `Writes = true` needs the plugin's write toggle.
 */
export interface AddonAction {
    /** Runs the action with arguments from the Studio plugin. */
    Run: (this: void, args: unknown) => unknown;
    Writes?: boolean;
}
/**
 * An add-on's actions by name, as
 * [`Scribe.RegisterAddon`](https://scribe.ericplane.dev/api/scribe/#registeraddon) takes them.
 */
export type AddonActions = { [name: string]: AddonAction };
export interface ConfigureOptions { AutoSaveInterval?: number; }
export interface StatusThresholds { FailWindow?: number; FailCount?: number; RecoverStreak?: number; }
export interface PeriodResetOptions { UtcOffset?: number; WeekStart?: "Monday" | "Tuesday" | "Wednesday" | "Thursday" | "Friday" | "Saturday" | "Sunday"; }

export interface MockState {
    Perks?: ReadonlyArray<string>;
    Trials?: { [pass: string]: number };
    GiftCredits?: { [product: string]: number };
    PurchaseLogs?: { Robux?: ReadonlyArray<UnknownRecord>; InGame?: ReadonlyArray<UnknownRecord> };
    Leaderboards?: { [name: string]: ReadonlyArray<LeaderboardEntry> };
}

