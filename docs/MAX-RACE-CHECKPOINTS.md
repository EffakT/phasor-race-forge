# Why Race maxes at 32 checkpoints

Ghidra analysis of retail PC `haloded.exe`.

Race progress is a 32-bit DWORD bitmask, not a list length. Each race-track netgame flag's `usage_id` (flag `+0x12`, HEK "team index") is a bit position `0..31`. The same index is a slot in a fixed 32-entry waypoint table packed against the gametype blob.

A 33rd checkpoint cannot exist at runtime without patching code and moving BSS. That is not a Lua data edit.

The HEK documentation describes the same engine cap: the game supports up to 32 race track points.

Lua already uses the matching constants (`0x639FA0`, player mask `+0x44`, locations `0x670F40`, `MAX_CHECKPOINT_INDEX = 0x20`).

## What the cap is not

- Not the HEK netgame-flags block max (200). A map can have many flags; only 32 unique race `usage_id` values `0..31` count.
- Not a uint16 width limit. The tag field can store values above 31; the dedicated server ignores those flags.
- Not Halopedia's "15 checkpoints" figure, which is a default / UI number rather than the engine cap.
- Not printed by `haloded.exe` during play. Strings such as `NETGAME MAP FAILURE: duplicate race track flag` exist in the binary but have no xrefs in this dedicated build.

## Call chain

Round start, `InitializeRaceEngine` (`0x0048d590`) zeros `g_dwRaceCheckpointMask`, then:

1. `ProcessRaceTrackFlagIndices` (`0x0048d500`) walks scenario netgame flags (`scnr+0x378`, stride `0x94`). For `type == 3` (race track) it keeps only `checkpoint_index` in `[0, 32)`. Duplicates try to steal a free bit `0..31` and rewrite `+0x12`. Negative or `>= 32` indices are skipped.
2. A second pass ORs `1 << index` into `dwRequired_checkpoint_mask` and writes position into `g_abGameWaypoint[index]` (z += 0.63).

During play:

3. `HandleRacePlayerUpdate` (`0x0048dee0`) finds the nearest type-3 flag and calls `HandleRaceCheckpointTouch`.
4. Touch loads `+0x12` into EDI and calls `CheckRaceCheckpointIsNext` (`0x0048dcb0`): returns false if `EDI >= 32` before any shift. Remaining checkpoints are `~player_mask & required_mask` (both uint32).
   - `g_nRaceType == 0` (sequential): must be the lowest remaining bit.
   - `== 1` (any order): any remaining bit.
   - `== 2` (rally): must equal `nRally_current_checkpoint`.
5. A legal hit ORs that bit into `aPlayer_checkpoint_mask[player]`. Mask equal to the required dword is a lap. Rally completes a lap per flag and rolls `GetRandomRaceCheckpoint`.

Scoring and netcode use the same width:

- `GetRacePlayerScore`: `laps * 33 + popcount(mask)`. `33 = 32+1`, so a full 32-bit mask cannot collide with the next lap.
- Network message `0x14` copies the required dword, both 16-player arrays, and the rally target. Clients only ever see 32 bits.

HUD/nav walks `g_abGameWaypoint` until the pointer hits `0x671340` — `0x670F40 + 32 * 0x20`. That table sits immediately before the gametype variant at `0x671340`. Growing it would collide with live gametype memory.

## Memory layout

| Address | Ghidra name | Layout |
|---|---|---|
| `0x639FA0` | `g_dwRaceCheckpointMask` (`RaceGlobals`, `0x148`) | `+0x00` required mask; `+0x04` lap anchors; `+0x44` per-player hit masks; `+0x84` rally checkpoint; `+0x88` team scores |
| `0x670F40` | `g_abGameWaypoint` (`GameWaypoint[32]`, stride `0x20`) | Shared waypoint table through `0x671340`. Race checkpoint *i* is slot *i*. Lua `DEFAULT_RACE_LOCATIONS`. |
| `0x75ED80` | `g_abRaceGlobalsNet` | Network replica of `RaceGlobals`. |
| `0x6713BC` | `g_nRaceType` | `0` sequential / `1` any-order / `2` rally. |
| `0x6151E8` | `g_pRaceEngineVtable` | `"race"` string pointer, engine id 5. |

`GameWaypoint` (`0x20`): `float x,y,z`; `byte valid` at `+0x0C`; then include/exclude player and team fields; `ushort navpoint_handle` at `+0x1C`.

## Named functions

| Address | Name | Role vs the cap |
|---|---|---|
| `0x0048d500` | `ProcessRaceTrackFlagIndices` | Claims bits `0..31`; skips `>= 32`. |
| `0x0048d590` | `InitializeRaceEngine` | Builds required mask + waypoint slots. |
| `0x0048d7c0` | `HandleRacePlayerInitialize` | Zeros that player's 32-bit hit mask. |
| `0x0048dcb0` | `CheckRaceCheckpointIsNext` | Rejects index `>= 32`. |
| `0x0048dd60` | `GetRandomRaceCheckpoint` | Counts set bits with a `0..31` loop. |
| `0x0048de00` | `HandleRaceCheckpointTouch` | ORs `1 << index` into the player mask. |
| `0x0048dee0` | `HandleRacePlayerUpdate` | Proximity to touch. |
| `0x0048e7e0` | `GetRacePlayerScore` | `laps * 33 + popcount`. |
| `0x0048e9f0` | `HandleRaceEngineNetwork` | Snapshots both DWORD masks. |
| `0x0048eb10` | `HandleRaceEngineNetworkApply` | Copies replica <-> live `RaceGlobals`. |

`CheckRaceCheckpointIsNext` is `__fastcall`: `ECX` = player index, `EDI` = checkpoint index from flag `+0x12`.

## Duplicate-index behaviour

On a colliding `usage_id`, `ProcessRaceTrackFlagIndices` finds a free bit and writes it to `+0x12`, but ORs the **old** bit into the local mask again. It does not claim the new bit. Dedicated does not print the duplicate-flag failure string.

## Implications for Lua

`race-checkpoints.lua` and `checkpoint-progress.lua` treating 32 as a hard engine limit is correct. Promoting a 33rd type-3 flag cannot create a 33rd engine checkpoint: it never enters the required mask, never gets a waypoint slot, and never counts as "next."

Raising the cap would mean patching every `0x20` / `0x1F` check, widening both masks, moving or growing `g_abGameWaypoint` (packed against the gametype variant at `0x671340`), changing the `* 33` score stride, and changing network message `0x14`. That is a code patch, not a data edit — the line this library does not cross.
