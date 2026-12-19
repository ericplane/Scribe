import type { Accessor, PlayerData, ValueOf, InputOf, ClientSchema, SharedSchema, ReadonlyAccessor, NumericPaths, Disconnect, Datatype, BigValue, BigOperand } from "./schema";
import type { UnknownRecord, ScribeTransport, Signal, LifecycleReason, SessionState, LoadPhase, Status, ProductState, RequestFailure, RequestFailedMarker, OperationResult, SaveInfo, SaveEvent, Anomaly, GiftReceived, VersionRecord, SchemaViolation, FlushOptions, UpdateOfflineOptions, RestoreOptions, CooldownOptions, MigrationContext, LeaderboardEntry, LeaderboardStatusInfo, BundleDescription, PassConfig, PassTrial, PurchaseFilter, PurchaseEntry, PurchaseLogOptions, ProductInfo, PolicyInfo, ReceiptInfo, EconomyConfig, ExchangeableSpec, ExchangeAPI, LogLevel, StatusThresholds, PeriodResetOptions, MockState } from "./common";

/**
 * One entry in the `Leaderboards` table. See
 * [Leaderboards](https://scribe.ericplane.dev/leaderboards/).
 */
export interface LeaderboardConfig<T = unknown> {
    /** dotted path to the field being ranked */
    Stat: NumericPaths<T, true>;
    /** entries to keep (default 100) */
    Limit?: number;
    /** multiplier applied before the score is stored as an integer */
    Scale?: number;
    /** Scribe.Big stats only: ranking-key significant figures, 1 to 15 (default 12) */
    SigFigs?: number;
    /** default false (server-only); true streams the board to clients */
    Replicate?: boolean;
    /** approximate seconds between reads (default 60, floor 60, jittered) */
    RefreshInterval?: number;
    /** Minimum seconds between changed-score writes per player/store (default 30, minimum 1). Ignored for Server scope. */
    WriteInterval?: number;
    /**
     * override the OrderedDataStore name (default "LB_<board>"); a periodic board appends the
     * period
     */
    StoreName?: string;
    /** a board that resets on the bundle's `PeriodReset` clock; nil is lifetime */
    Period?: "Daily" | "Weekly";
    /** with Period: rank the gain since it began (default) or the peak seen in it */
    Mode?: "Gain" | "Peak";
    /**
     * "Server" ranks the players on this server only, with no store, no request cost, and a 5
     * second default refresh
     */
    Scope?: "Global" | "Server";
}
/**
 * One entry in the `Products` table. See
 * [Monetization](https://scribe.ericplane.dev/monetization/).
 */
export interface ProductConfig<T = unknown> {
    /** the developer product id */
    Id: number;
    /**
     * purchase-log category, for
     * [`Server.GetPurchases`](https://scribe.ericplane.dev/api/server/#getpurchases)
     */
    Category?: string;
    /** Runs on the buyer's data, or the recipient's for gifts. */
    Grant?: (this: void, data: PlayerData<T>, player: Player) => void;
    /** name of a perk to set instead of, or as well as, running Grant */
    Grants?: string;
    /**
     * a paid random item, refused on every purchase path for a player whose policy restricts them
     */
    PaidRandom?: boolean;
}
/**
 * The table you hand [`Server.Purchase`](https://scribe.ericplane.dev/api/server/#purchase) for a
 * soft-currency purchase. The debit and the Grant either both happen or neither does, so a Grant
 * that throws leaves the balance exactly where it was. A refused purchase claims nothing, which is
 * why retrying after one still works even with a key.
 */
export interface PurchaseSpec<T = unknown> {
    /** Strings and BigValue amounts require a Big currency. */
    Cost: { Path: NumericPaths<T, true>; Amount: BigOperand };
    /** a grouping label of your choosing, for filtering later */
    Category?: string;
    /** what is being bought; recorded on the log entry */
    ItemId: string;
    /** Runs on the buyer's data. */
    Grant?: (this: void, data: PlayerData<T>, player: Player) => void;
    /** extra fields stored with the log entry */
    Meta?: UnknownRecord;
    /** max 64 bytes; two calls carrying the same key apply once */
    IdempotencyKey?: string;
    /** applies paid-random policy checks */
    PaidRandom?: boolean;
}

/** A shared command contract maps each command name to its arguments and LuaTuple result. */
export type CommandArguments<F> = F extends (this: void, ...args: infer A) => unknown ? A : never;
export type CommandReturn<F> = F extends (this: void, ...args: never[]) => infer R ? R extends LuaTuple<unknown[]> ? R : never : never;
export type CommandHandler<F> = (this: void, player: Player, ...args: CommandArguments<F>) => CommandReturn<F>;
export interface CommandSpec { Args?: ReadonlyArray<unknown>; Idempotent?: boolean; }

/** Uncontracted commands deliberately expose unknown results instead of claiming inferred safety. */
export type RequestFunction<C> = keyof C extends never
    ? (this: void, name: string, ...args: unknown[]) => LuaTuple<unknown[]>
    : <K extends keyof C & string>(this: void, name: K, ...args: CommandArguments<C[K]>) => CommandReturn<C[K]> | RequestFailure;
export type RequestOnceFunction<C> = keyof C extends never
    ? (this: void, name: string, key: string, ...args: unknown[]) => LuaTuple<unknown[]>
    : <K extends keyof C & string>(this: void, name: K, key: string, ...args: CommandArguments<C[K]>) => CommandReturn<C[K]> | RequestFailure;
export type RegisterCommand<C> = keyof C extends never ? {
    <A extends unknown[], R>(this: void, name: string, handler: (this: void, player: Player, ...args: A) => R): void;
    <A extends unknown[], R>(this: void, name: string, spec: CommandSpec, handler: (this: void, player: Player, ...args: A) => R): void;
} : {
    <K extends keyof C & string>(this: void, name: K, handler: CommandHandler<C[K]>): void;
    <K extends keyof C & string>(this: void, name: K, spec: CommandSpec, handler: CommandHandler<C[K]>): void;
};
export type MockCommand<C> = keyof C extends never
    ? <A extends unknown[], R>(this: void, name: string, handler: (this: void, ...args: A) => R) => void
    : <K extends keyof C & string>(this: void, name: K, handler: C[K]) => void;

export type ServerStore<S> = { readonly [K in keyof S]: Accessor<S[K]> };
export type ClientServerStore<S> = { readonly [K in keyof ClientSchema<S>]: ReadonlyAccessor<ClientSchema<S>[K]> };
type ServerStoreMember<S> = keyof S extends never ? {
    /**
     * The server-owned tree, one per server rather than per player, present only when the bundle
     * declares `ServerStore`. Each declared root is an accessor reached with no player argument, as
     * in `Data.ServerStore.Wave.Set(3)`.
     */
    readonly ServerStore?: never
} : {
    /**
     * The server-owned tree, one per server rather than per player, present only when the bundle
     * declares `ServerStore`. Each declared root is an accessor reached with no player argument, as
     * in `Data.ServerStore.Wave.Set(3)`.
     */
    readonly ServerStore: ServerStore<S>
};
type ClientStoreMember<S> = keyof S extends never ? {
    /**
     * The server-owned tree as this client mirrors it, present only when the bundle declares
     * `ServerStore`. Read and observe it like any other root, with no player argument; writes
     * belong on the server.
     */
    readonly ServerStore?: never
} : {
    /**
     * The server-owned tree as this client mirrors it, present only when the bundle declares
     * `ServerStore`. Read and observe it like any other root, with no player argument; writes
     * belong on the server.
     */
    readonly ServerStore: ClientServerStore<S>
};
export type SharedData<T> = ValueOf<SharedSchema<ClientSchema<T>>>;

export interface ServerAPI<T, C = {}> {
    /** Returns the player's accessor tree; errors unless the profile is Ready. */
    readonly Get: (this: void, player: Player) => PlayerData<T>;
    /** Waits for a Ready profile, returning `undefined` and a reason on failure. */
    readonly WaitForData: (this: void, player: Player, timeout?: number) => LuaTuple<[PlayerData<T> | undefined, LifecycleReason | undefined]>;
    /** Reads session state and loading phase without yielding. */
    readonly GetState: (this: void, player: Player) => LuaTuple<[SessionState, LoadPhase | undefined]>;
    /** Groups writes into one replication flush and container notification pass. */
    readonly Batch: (this: void, player: Player, callback: (this: void) => void) => void;
    /** Runs non-yielding writes atomically in memory; does not save them. */
    readonly Transaction: (this: void, player: Player, callback: (this: void) => void) => OperationResult;
    /** Waits for pending changes to save; requires a Ready profile. */
    readonly Flush: (this: void, player: Player, options?: FlushOptions) => boolean;
    /** Reads the player's last save result and pending-change state. */
    readonly GetSaveInfo: (this: void, player: Player) => SaveInfo;
    /** Returns a raw profile snapshot; packed values may use an older schema. */
    readonly GetOffline: (this: void, userId: number) => UnknownRecord | undefined;
    /** Updates an offline profile, with optional template validation. */
    readonly UpdateOffline: (this: void, userId: number, callback: (this: void, rawData: UnknownRecord) => void, options?: UpdateOfflineOptions) => LuaTuple<[boolean, string | undefined, SchemaViolation[] | undefined]>;
    /** Lists saved profile versions for support tools. */
    readonly ListVersions: (this: void, userId: number, limit?: number) => VersionRecord[];
    /** Reads a historical raw snapshot, which may use an older schema. */
    readonly GetVersion: (this: void, userId: number, versionId: string) => UnknownRecord | undefined;
    /** Restores an existing offline profile while preserving reserved data by default. */
    readonly RestoreVersion: (this: void, userId: number, versionId: string, options?: RestoreOptions) => OperationResult;
    /** Deletes the profile and leaderboard records while blocking this user's joins. */
    readonly Erase: (this: void, userId: number) => OperationResult;
    /** Serializes a profile to JSON, or returns `undefined` when absent. */
    readonly Export: (this: void, userId: number) => string | undefined;
    /** Registers a validated, rate-limited command for Ready players. */
    readonly Command: RegisterCommand<C>;
    /** Reads cached board results without a live DataStore request. */
    readonly GetLeaderboard: (this: void, name: string, limit?: number, offset?: number) => LeaderboardEntry[];
    /** Reads the player's rank from the leaderboard cache. */
    readonly GetMyRank: (this: void, player: Player, name: string) => number | undefined;
    /** Reads the next scheduled refresh delay; `undefined` until scheduled. */
    readonly GetLeaderboardRefreshIn: (this: void, name: string) => number | undefined;
    /** Reads board health without a DataStore request. */
    readonly GetLeaderboardStatus: (this: void, name: string) => LeaderboardStatusInfo | undefined;
    /** Reads the time remaining in a periodic board's current period. */
    readonly GetLeaderboardResetIn: (this: void, name: string) => number | undefined;
    /** Opens a validated product or pass prompt; success does not mean the purchase completed. */
    readonly PromptPurchase: (this: void, player: Player, name: string) => OperationResult;
    /** Reads the ownership and policy state used by purchase prompts. */
    readonly GetProductState: (this: void, player: Player, name: string) => ProductState;
    /** Gifts a product perk using a credit or a paid prompt with a saved recipient. */
    readonly PromptGift: (this: void, buyer: Player, productName: string, recipientUserId: number) => OperationResult;
    /** Reads the player's unassigned gift credits. */
    readonly GetGiftCredits: (this: void, player: Player) => { [product: string]: number };
    /** Processes a Scribe receipt with persisted deduplication. */
    readonly HandleReceipt: (this: void, receiptInfo: ReceiptInfo) => Enum.ProductPurchaseDecision;
    /** Processes known products and returns `undefined` for another receipt handler. */
    readonly TryHandleReceipt: (this: void, receiptInfo: ReceiptInfo) => Enum.ProductPurchaseDecision | undefined;
    /** Reads cached pass, perk, or Roblox Plus ownership without yielding. */
    readonly Owns: (this: void, player: Player, key: string) => boolean;
    /** Verifies uncached pass ownership with Roblox before returning. */
    readonly OwnsAsync: (this: void, player: Player, key: string, timeout?: number) => boolean;
    /** Returns the cached trial if it alone grants access, otherwise `undefined`. */
    readonly GetTrial: (this: void, player: Player, key: string) => PassTrial | undefined;
    /** Reports ownership now and on changes; returns a disconnect function. */
    readonly ObserveOwned: (this: void, player: Player, key: string, callback: (this: void, owned: boolean, trial: boolean) => void) => Disconnect;
    /** Grants a perk through Scribe's ownership state. */
    readonly GrantPerk: (this: void, player: Player, key: string) => void;
    /** Removes a granted perk from Scribe's ownership state. */
    readonly RevokePerk: (this: void, player: Player, key: string) => void;
    /** Debits, grants, and logs atomically; failures roll back the purchase. */
    readonly Purchase: (this: void, player: Player, spec: PurchaseSpec<T>) => OperationResult;
    /** Adds a game-defined entry to the in-game purchase log. */
    readonly RecordPurchase: (this: void, player: Player, entry: UnknownRecord) => void;
    /** Reads filtered purchase history, newest first. */
    readonly GetPurchases: (this: void, player: Player, filter?: PurchaseFilter) => PurchaseEntry[];
    /** Starts an inactive cooldown; returns its previous state and seconds left. */
    readonly OnCooldown: (this: void, player: Player, key: string, seconds: number, options?: CooldownOptions) => LuaTuple<[boolean, number]>;
    /** Reads cooldown state without starting or extending it. */
    readonly PeekCooldown: (this: void, player: Player, key: string) => LuaTuple<[boolean, number]>;
    /** Clears a stored cooldown. */
    readonly ClearCooldown: (this: void, player: Player, key: string) => void;
    /** Queues a durable message; receiving handlers must tolerate repeats. */
    readonly SendMessage: (this: void, userId: number, message: unknown) => boolean;
    /** Trades declared value between players and recovers unfinished exchanges. */
    readonly Exchange: ExchangeAPI;
    /** Fires after each save attempt, including failures. */
    readonly OnSave: Signal<[SaveEvent]>;
    /** Fires when a player's session ends. */
    readonly SessionEnded: Signal<[Player, LifecycleReason]>;
    /** Fires when data validation or integrity checks detect an anomaly. */
    readonly OnAnomaly: Signal<[Anomaly]>;
    /** Fires when a player receives a gift. */
    readonly OnGiftReceived: Signal<[Player, GiftReceived]>;
    /** Fires when a player receives an unassigned gift credit. */
    readonly OnGiftCredit: Signal<[Player, string]>;
    /** Fires when effective ownership changes after load. */
    readonly OnOwnershipChanged: Signal<[Player, string, boolean, boolean]>;
    /** Fires when a cooldown expires during an active session. */
    readonly OnCooldownEnded: Signal<[Player, string]>;
    /** Fires when cached board contents change. */
    readonly OnLeaderboard: Signal<[string, LeaderboardEntry[]]>;
    /** Delivers durable messages; handlers must be idempotent. */
    readonly OnMessage: Signal<[Player, unknown]>;
    /** External ProfileStore implementation; narrow to its own public package type before use. */
    readonly ProfileStore: unknown;
    /** Returns the store configuration, player schema and leaderboards. */
    readonly Describe: (this: void) => BundleDescription;
    /** Escape hatch requiring explicit validation/assertion at its boundary. */
    readonly Raw: unknown;
    /** Stops this bundle's workers and releases its listeners. */
    readonly Stop: (this: void) => void;
}
/**
 * The type of the `.Server` half of [`Bundle`](https://scribe.ericplane.dev/api/types/#bundle), for
 * annotating a variable that holds it. Pass the server-store template as `S` to type its accessors
 * too.
 */
export type ServerData<T, S = {}, C = {}> = ServerAPI<T, C> & ServerStoreMember<S>;

/** Mock merges records, dictionaries and maps by key. Arrays, sets, Flags and engine datatypes replace whole values. */
export type MockValues<T> = T extends Datatype | buffer | BigValue | ReadonlyArray<unknown> | ReadonlyMap<unknown, unknown> ? T : T extends object ? { [K in keyof T]?: MockValues<T[K]> } : T;
export interface ClientAPI<T, C = {}> {
    /** Reads snapshot readiness without yielding. */
    readonly IsReady: (this: void) => boolean;
    /** Waits for the first snapshot, returning false on timeout. */
    readonly WaitForData: (this: void, timeout?: number) => boolean;
    /** Coalesces local container notifications; writes stay on this client. */
    readonly Batch: (this: void, callback: (this: void) => void) => void;
    /** Sends a command to the server and waits for its reply. */
    readonly Request: RequestFunction<C>;
    /** Sends a keyed command so retries reuse a retained server result. */
    readonly RequestOnce: RequestOnceFunction<C>;
    /** Reads the replicated leaderboard cache without requesting a refresh. */
    readonly GetLeaderboard: (this: void, name: string, limit?: number) => LeaderboardEntry[];
    /** Finds the local player's rank in the replicated board. */
    readonly GetMyRank: (this: void, name: string) => number | undefined;
    /** Fires when a replicated leaderboard changes. */
    readonly OnLeaderboard: Signal<[string, LeaderboardEntry[]]>;
    /** Reads the replicated data-service health. */
    readonly GetServiceStatus: (this: void) => Status;
    /** Fires when the replicated service health changes. */
    readonly OnServiceStatus: Signal<[Status]>;
    /** Reads another player's replicated Shared roots. */
    readonly GetShared: (this: void, playerOrUserId: Player | number) => SharedData<T> | undefined;
    /** Fires when another player's Shared roots change or are removed. */
    readonly OnSharedChanged: Signal<[number, SharedData<T> | undefined]>;
    /** Reads mirrored ownership after the profile loads. */
    readonly Owns: (this: void, key: string) => boolean;
    /** Waits for the server's initial ownership sync before reading the mirror. */
    readonly OwnsAsync: (this: void, key: string, timeout?: number) => boolean;
    /** Reads trial-only access from the local mirror after load. */
    readonly GetTrial: (this: void, key: string) => PassTrial | undefined;
    /** Returns a disconnect immediately. Reports current ownership once loaded and on changes. */
    readonly ObserveOwned: (this: void, key: string, callback: (this: void, owned: boolean, trial: boolean) => void) => Disconnect;
    /** Fires for ownership changes after the initial baseline. */
    readonly OnOwnershipChanged: Signal<[string, boolean, boolean]>;
    /** Reads cached player-specific marketplace info, fetching on demand. */
    readonly GetProductInfo: (this: void, name: string) => ProductInfo | undefined;
    /** Reads the local player's cached Robux price, or `undefined` while loading. */
    readonly GetPrice: (this: void, name: string) => number | undefined;
    /** Waits for marketplace info, returning `undefined` on timeout or failure. */
    readonly GetProductInfoAsync: (this: void, name: string, timeout?: number) => ProductInfo | undefined;
    /** Waits for the local player's Robux price. */
    readonly GetPriceAsync: (this: void, name: string, timeout?: number) => number | undefined;
    /** Reports cached product info and updates; returns a disconnect function. */
    readonly ObserveProductInfo: (this: void, name: string, callback: (this: void, info: ProductInfo | undefined) => void) => Disconnect;
    /** Warms selected product info in one batch. */
    readonly PrefetchProductInfo: (this: void, names?: ReadonlyArray<string>) => void;
    /** Invalidates cached marketplace info and starts fresh reads. */
    readonly RefreshProductInfo: (this: void, name?: string) => void;
    /** Asks the server to validate and prompt for the local player. Success is not a completed purchase; a timeout may occur after the prompt opens. No automatic retry. */
    readonly PromptPurchase: (this: void, name: string) => LuaTuple<[boolean, string | undefined, RequestFailedMarker | undefined]>;
    /** Reads the mirrored ownership and policy state for shop UI. */
    readonly GetProductState: (this: void, name: string) => ProductState;
    /** Reports shop state now and on changes; returns a disconnect function. */
    readonly ObserveProductState: (this: void, name: string, callback: (this: void, state: ProductState) => void) => Disconnect;
    /** Waits for load, then reads the owner's replicated save status. */
    readonly GetSaveInfo: (this: void) => SaveInfo;
    /** Waits for load, then reads unassigned gift credits. */
    readonly GetGiftCredits: (this: void) => { [product: string]: number };
    /** Waits for load, then reads the enabled purchase logs. */
    readonly GetPurchases: (this: void, filter?: PurchaseFilter) => PurchaseEntry[];
    /** Seeds local mirror data in edit mode only. */
    readonly Mock: (this: void, values?: MockValues<InputOf<ClientSchema<T>>>, scribeState?: MockState) => void;
    /** Registers an edit-mode command handler without a server. */
    readonly MockCommand: MockCommand<C>;
    /** Exposes the raw API; validate or assert its type before use. */
    readonly Raw: unknown;
    /** Releases this bundle's listeners, retry loop, and mirror. */
    readonly Stop: (this: void) => void;
}
type ClientTree<T> = Accessor<ClientSchema<T>, true, false, false, false, true>;
/** Client writes are local; server-owned roots and timer deadlines are read-only. */
export type ClientData<T, S = {}, C = {}> = Omit<ClientTree<T>, Extract<keyof ClientTree<T>, keyof ClientAPI<T, C> | "ServerStore">> & ClientAPI<T, C> & ClientStoreMember<S>;
/**
 * What `Scribe(options)` returns. The same shared module is required on both sides; use `.Server`
 * on the server and `.Client` on the client.
 */
export interface Bundle<T, S = {}, C = {}> {
    /**
     * The server-side data API: `bundle.Server`. Index it with a `Player` to get that player's
     * typed accessor tree (`Data[player].Coins.Increment(50)`), and call its methods to drive
     * persistence, monetization, leaderboards, and administration.
     */
    readonly Server: ServerData<T, S, C>;
    /**
     * The client-side data API: `bundle.Client`. Read the local player's data through the same
     * accessor tree as the server (`Data.Coins.Get()`, `Data.Coins.Observe(fn)`); those methods are
     * documented on the [`Value`](https://scribe.ericplane.dev/api/value/) class. Writes are
     * **local-only** (optimistic UI). Server ops always win. To change data authoritatively, call a
     * server command via [`Client.Request`](https://scribe.ericplane.dev/api/client/#request).
     */
    readonly Client: ClientData<T, S, C>;
}

/** Both templates share root field IDs. Broad dictionaries are validated at runtime. */
type DisjointStoreRoots<T, S> = string extends keyof T | keyof S ? unknown : { [K in keyof T & keyof S]?: never };
/**
 * The table you hand `Scribe(options)`. Only the three fields above are required, and every other
 * option has a working default, so the smallest real configuration is three lines long.
 */
export interface ScribeOptions<T, S = {}, C = {}> {
    /** your data shape, built from plain values and declarators */
    Template: T;
    /** One unsaved tree per server, replicated to everyone. */
    ServerStore?: S & DisjointStoreRoots<NoInfer<T>, NoInfer<S>>;
    Transport?: ScribeTransport | "Default";
    Migrations?: { [version: number]: (this: void, data: UnknownRecord) => void };
    UserOwnsGamePassAsync?: (this: void, userId: number, passId: number) => boolean;
    GetPassOwnershipAsync?: (this: void, player: Player, passId: number) => UnknownRecord;
    GetProductInfoAsync?: (this: void, assetId: number, infoType: Enum.InfoType) => ProductInfo | undefined;
    GetPolicyInfoAsync?: (this: void, player: Player) => PolicyInfo | undefined;
    DevMode?: boolean;
    IsRunning?: boolean;
    MigrationShadow?: boolean;
    /**
     * Adopt data from another library, once, before Scribe has ever saved for this player. The
     * third argument paces reads on the DataStore budget.
     */
    ImportLegacyData?: (this: void, player: Player, userId: number, migration: MigrationContext) => UnknownRecord | undefined;
    MigrationConcurrency?: number;
    /**
     * Runs once per player after their profile loads and before they are Ready, with the raw data.
     * The fourth argument is the same MigrationContext: ImportLegacyData only fires for a player
     * who has never saved, so a game already on Scribe finishes moving here.
     */
    OnPlayerInit?: (this: void, player: Player, rawData: UnknownRecord, isNewProfile: boolean, migration: MigrationContext) => void;
    OnPlayerLeaving?: (this: void, player: Player, data: PlayerData<T>, reason: LifecycleReason) => void;
    /** the DataStore name, which has no default */
    ProfileStoreIndex: string;
    /** per-player key prefix such as "PLAYER_"; "" means bare user-id keys */
    ProfileKeyPrefix: string;
    SaveInterval?: number;
    /** A supplied ProfileStore module/module script is an external integration boundary. */
    ProfileStore?: unknown;
    Mode?: "Live" | "Mock" | "NoSave";
    TargetUserId?: number;
    /** legacy: `Mode = "Mock"` replaces it */
    UseMock?: boolean;
    ViewedUserId?: number;
    OverriddenUserId?: number;
    DontSave?: boolean;
    ResetData?: boolean;
    LoadFailurePolicy?: "Kick" | "Wait";
    LoadTimeout?: number;
    EraseJoinTimeout?: number;
    VersionAheadPolicy?: "Kick" | "Allow";
    KickOnSessionEnd?: boolean;
    LoadFailureMessage?: string;
    /** kick text when `ImportLegacyData` threw, so the load failed closed */
    LegacyImportFailureMessage?: string;
    MigrationFailureMessage?: string;
    VersionAheadMessage?: string;
    SchemaFailureMessage?: string;
    RateLimitedMessage?: string;
    ErasingMessage?: string;
    SessionEndMessage?: string;
    /** session-end kick text when another server took the profile */
    SessionStolenMessage?: string;
    SessionInterruptedMessage?: string;
    Leaderboards?: { [name: string]: LeaderboardConfig<T> };
    PeriodReset?: PeriodResetOptions;
    Products?: { [name: string]: ProductConfig<T> };
    /** Historical products still settle receipts and existing gifts, without offering new sales. */
    RetiredProducts?: { [name: string]: ProductConfig<T> };
    Passes?: { [name: string]: PassConfig };
    Perks?: ReadonlyArray<string>;
    OwnReceipts?: boolean;
    Exchangeable?: { [name: string]: ExchangeableSpec };
    PurchaseLog?: PurchaseLogOptions;
    GiftCooldown?: number;
    GiftMaxPending?: number;
    GiftIntentTTL?: number;
    /** Legacy default for purchase-claim and gift-aim retention; receipt history remains fixed at 30 days. */
    PurchaseIdTTL?: number;
    /** @deprecated Ignored. Completed receipt IDs are no longer evicted to meet a count cap. */
    MaxProcessedPurchaseIds?: number;
    /** Receipt-history admission budget, from 1 to 2097152 bytes (default 1048576). */
    MaxReceiptHistoryBytes?: number;
    PurchaseClaimTTL?: number;
    MaxPurchaseClaims?: number;
    AllowDuplicateGifts?: boolean;
    NoGiftIntentPolicy?: "GrantOrCredit" | "Hold";
    Economy?: EconomyConfig;
    CommandRateLimit?: number;
    RequestTimeout?: number;
    MaxInboundBytes?: number;
    MaxInboundRetainedBytes?: number;
    MaxOutboundBytes?: number;
    MaxInboundFrameRate?: number;
    TransportChannel?: string;
    BoundsPolicy?: "Clamp" | "Reject";
    WipeGuardPolicy?: "Warn" | "Block";
    SchemaPolicy?: "Warn" | "Reject";
    BudgetPolicy?: "Defer";
    WipeGuardShrinkRatio?: number;
    LogLevel?: LogLevel;
    /** Severity retained by GetRecentLogs, independently of console and sink filters. */
    LogRingLevel?: LogLevel;
    LogRingSize?: number;
    StatusThresholds?: StatusThresholds;
    Banner?: boolean;
    StudioHook?: boolean;
}
