# Open Cloud Tasks

Use an Open Cloud Luau task to check a player's saved coins, correct a profile, or inspect a template without joining the game. Your tool submits a Luau script for a published place, then asks Roblox for the result. See [Roblox's Luau execution reference](https://create.roblox.com/docs/cloud/reference/features/luau-execution).

## Reading a profile from a task

Require the same shared data module as the game. This example uses the `GameData` path and `Coins` field from [Getting Started](./intro).

```lua
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Data = require(ReplicatedStorage.Shared.GameData).Server

local snapshot = Data.GetOffline(123456) -- replace with the user's Roblox ID
return if snapshot then snapshot.Coins else nil
```

The tutorial uses `Mode = "Mock"`, so its store exists only in memory. To inspect an existing profile, the published module must point to the game's store and key prefix. Both `"Live"` and `"NoSave"` read saved data. `"NoSave"` refuses Scribe's write operations. See [persistence modes](./configuration#persistence-mode).

A task reads the last saved copy. If the player is still in the game, their current balance may have changed since that save. For a correction, have the player leave first and use `UpdateOffline(userId, fn, { Validate = true })`. Scribe refuses the edit while a live server holds the profile. See [Offline Profiles](./profiles).

## What a task can call

These members on `.Server` take the same arguments and return the same results as on a live server.

| To | Use |
| --- | --- |
| Read or edit a profile | [`GetOffline`](/api/Server#GetOffline), [`UpdateOffline`](/api/Server#UpdateOffline) |
| Inspect or restore a saved version | [`ListVersions`](/api/Server#ListVersions), [`GetVersion`](/api/Server#GetVersion), [`RestoreVersion`](/api/Server#RestoreVersion) |
| Export or erase a player's data | [`Export`](/api/Server#Export), [`Erase`](/api/Server#Erase) |
| Queue a message for the player's current or next session | [`SendMessage`](/api/Server#SendMessage). Handle it on the live server with [`OnMessage`](/api/Server#OnMessage). |
| Read a periodic leaderboard's reset countdown | [`GetLeaderboardResetIn`](/api/Server#GetLeaderboardResetIn) |
| Inspect the template and board configuration | [`Describe`](/api/Server#Describe) |
| Access the underlying store | [`ProfileStore`](/api/Server#ProfileStore). Direct calls bypass Scribe's write checks. |

Reading a live-only member such as `Data.WaitForData`, `Data[player]` or `Data.OnMessage` throws an error that lists the available operations. If a tool checks for optional members, wrap the lookup itself in `pcall`.

## Describing a bundle

`Data.Describe()` returns a fresh table on both a live server and a task. A support tool can use it to find the store, show valid fields for an edit, or look up a leaderboard's current store name. This reads the configuration without loading a player's profile.

```lua
local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Data = require(ReplicatedStorage.Shared.GameData).Server

return HttpService:JSONEncode(Data.Describe())
```

- **`Store`** gives the store name, key prefix and mode. **`SchemaVersion`** is the highest configured migration step, or `1` with no migrations. **`TemplateHash`** identifies the compiled layout. Compare `Fields` if you need to detect a changed default.
- **`Fields`** describes the player template, including session and server-only fields. Scribe lists its own root keys separately under `Reserved`. Fields from a separate `ServerStore` are outside the player template.
- **`Boards`** lists each board's name, stat path, scope and period. For global boards, `Store` names the OrderedDataStore the board would use in Live mode for the current period. Mock and NoSave use in-memory boards. Server-scoped boards have no backing store.
- **`Scribe`** gives the library version. **`Format`** is the description format, currently `1`. New keys can appear in the same format. Removing a key or changing its meaning raises the format number.

For example, declaring `Coins = Scribe.Int(0, { Min = 0 })` adds this entry to `Fields`:

```json
{
  "Path": ["Coins"],
  "Kind": "leaf",
  "Type": "int",
  "Visibility": "Replicated",
  "Persist": true,
  "Min": 0,
  "Default": 0
}
```

In a path, `["Inventory", "[]", "Count"]` means the `Count` field of each inventory entry. Read field properties by name. An omitted `Persist` means the field is unsaved. A dynamic default, or one JSON cannot represent, has `DefaultOmitted = true`. For records, look at the child fields for their defaults. Empty Luau tables encode as `[]` for both arrays and dictionaries.

The API reference lists every key in [BundleDescription](/api/Types#BundleDescription), [FieldDescription](/api/Types#FieldDescription) and [BoardDescription](/api/Types#BoardDescription). Output size depends on paths, constraints and defaults. Scribe's test with 2,000 bounded integer fields checks that the JSON averages under 130 bytes per field.

## Which half a bundle builds

With `IsRunning` unset, Scribe chooses the API when your data module first calls `Scribe(options)`.

| Where the module runs | API to use |
| --- | --- |
| Running server, including a Studio play-test | `.Server` for the live server API |
| Server outside Studio with `RunService:IsRunning() == false` | `.Server` for the offline operations |
| Studio edit mode | `.Client` for the template preview |
| Client | `.Client` for client data |

On a server, setting the [`IsRunning` test option](./configuration#diagnostics) to `true` selects the live server API. Setting it to `false` selects the edit-mode client API. Leave it unset for Open Cloud tasks.

## How a task differs from a live server

- Scribe starts the offline API without waiting for a player, creating RemoteEvents or starting its workers. The bundled ProfileStore still registers its own heartbeat and shutdown handlers. With no open sessions, it has no profiles to autosave.
- The task logs [`OFFLINE_SERVER_STARTED`](./log-codes#lifecycle). The offline API is frozen. `Scribe.Version` and `Scribe.GetProfileKeyPrefix()` work as usual. `Scribe.GetLeaderboardSnapshot()` is empty because a task runs no boards.
- A task skips the live monetization and exchange setup. Test those settings in a running server.

!!! warning "Check the saved result after a task times out"
    Roblox limits a task to five minutes. The bundled ProfileStore retries failed reads in `GetOffline` and the initial read in `UpdateOffline`. If a write times out, read the profile back before retrying. The write may already have reached the store.

## Where to next

- [Offline Profiles](./profiles) explains each operation and its refusal reasons.
- [Testing](./testing#edit-mode-and-storybooks) covers the client preview in Studio edit mode.
