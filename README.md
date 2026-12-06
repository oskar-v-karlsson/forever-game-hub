# Forever Game Hub

A party-games addon for **World of Warcraft: Forever**. The first game is **Death Roll**. Party and raid members watching a game see a live duel-card popup, banners and sound effects, and each player keeps local stats. The hub is built so that more games can be added later.

> **Wagers are honour-based. The addon never moves gold.** It only agrees on the stake, records who owes whom and reminds you. Debts are settled by trade or mail, and the addon never fills in a trade amount.

## Install

Download the newest zip from [Releases](https://github.com/oskar-v-karlsson/forever-game-hub/releases/latest) (the asset `ForeverGameHub-v<version>.zip`). Unzip it into your Forever client's `Interface/AddOns/` folder: it holds the `ForeverGameHub/` folder at the top level. Then restart the game or `/reload`. From a checkout, copy the `ForeverGameHub/` folder there instead.

The TOC targets Forever only, with `## Interface: 16001` and `## AllowLoadGameType: forever`.

## Death Roll

1. Challenge a player with `/fgh dr <name> <number>`, e.g. `/fgh dr Percy Fawcett 1000`, or target them and type `/fgh dr 1000`. You can also use the hub window (`/fgh`). Full two-word names work; a typed name is capitalized per word, and names of group members or your target are used exactly as the game reports them.
2. They accept or decline from the popup or with `/fgh accept` / `/fgh decline`.
3. Players take turns rolling `1-N`, starting with the challenger. Each roll becomes the next `N`. Whoever rolls a **1** loses.
4. Roll with the big **Roll** button in the game popup, `/fgh roll`, or a plain `/roll N`. A roll with the wrong range or out of turn doesn't count.
5. When the game ends, `/fgh rematch` starts a new one.

Add a gold wager with a trailing `g`: `/fgh dr Percy Fawcett 1000 50g`, or `/fgh dr 50g` for your target and your last starting number. The hub's Death Roll tab also has a **Wager (g)** field. Your opponent sees the stake before accepting ("Percy Fawcett challenges you to a Death Roll: 1-1000 for 50g"), and so do spectators. Leave it empty or `0` for a normal game.

If your opponent doesn't have the addon, use a **manual game** (`/fgh manual <name> <number>`). Your client tracks both players' `/roll` results.

### The game popup (duel card)

Both players and party/raid spectators with the addon get a movable popup for the current game:

- **Face-off:** both players' portraits and names, with "VS" between them. The player whose turn it is glows.
- **The current max** is a big number in the middle. On each roll it quickly counts down (0.1 s) from the old max to the new one. Its colour runs from green through yellow to red as the range shrinks, on a log scale relative to the starting number. The bar below uses the same colour.
- **Roll history** is a chain like `1000 > 523 > 88 > 12 > 1`, coloured the same way. Long games keep the start and the latest rolls (`1000 > ... > 88 > 12 > 1`). A `*` marks an unverified roll.
- **Roll button:** players get a big **ROLL 1-N** button. It glows and pulses on your turn and is dimmed otherwise. Spectators don't get one, and the hub window has none.
- **Low rolls** (10 or less, or 5% of the range or less) flash the screen and shake the popup. The camera is never touched.
- **The end:** the loser's portrait gets a skull, and a big banner shows **VICTORY!** for the winner, **DEFEAT!** with a skull for the loser, and "X wins / Y loses" for spectators.
- **Collapse:** the **-** button shrinks the popup to a slim one-line tracker showing the names, the current max, whose turn it is and the last roll, with a small Roll button for players. **+** expands it again. The choice is saved (`compactSpectator`).
- **Closing and reopening:** the close button hides the popup for the current game. Bring it back with **Show game popup** in the hub's Death Roll tab or `/fgh show`. Your own game's popup ignores the `spectate` setting, so you always keep your Roll button.

Every effect can be turned off (see Settings below).

### Wagers and double or nothing

- **The stake** shows on the duel card as a gold coin and amount under "VS", in the slim tracker, and on the end banners ("VICTORY! Percy owes you 50g", "DEFEAT! You owe Percy 50g").
- **Double or nothing.** Within 60 seconds of losing a wagered game, the loser can click **Double or nothing (100g)** on the end card, or type `/fgh double`. The winner gets an Accept/Decline popup, and spectators see the offer too.
  - Accepting starts a linked game from the same starting number for twice the stake. The winner rolls first.
  - If the original loser wins the linked game, the debt is cancelled. If they lose again, they owe the doubled stake, and they can offer double or nothing again. The chain has no limit.
  - Only the chain's final game counts: earlier debts in the chain are replaced, not added up.
  - An offer that isn't answered within 60 seconds counts as a decline.
  - If an accepted linked game is declined, cancelled (even mid-game) or never starts, the earlier result stands.
- **The ledger** (the hub's **Wagers** tab, or `/fgh wagers`) lists open debts and a settled history. It is stored per character. Each side records its own entry once the chain is settled, meaning the result is confirmed and double or nothing was declined, timed out or not offered in time. Logging out or `/reload` settles open wagers right away with the current result, since games aren't saved; an accepted double or nothing that finishes afterwards still replaces it. Unverified results are marked. Mark a debt paid with **Paid** or `/fgh paid <n>`.
- **Pay now** (on the loser's end card, in the Wagers tab, or `/fgh pay`) opens a trade window with the winner when they are in your group and nearby. Enter the gold yourself; the addon prints the amount but never sets it. If trading isn't possible, it tells you to use the mail.

## Minimap button

A dice button on the minimap ring opens and closes the hub, like `/fgh`. Drag it around the ring to move it; its position is saved account-wide. Its tooltip shows your current Death Roll game, if any: the opponent and whose turn it is. Hide it with `/fgh minimap off` or the Settings tab. The hub is also listed in the minimap's addon compartment menu, when the client has one; that entry stays even when the button is hidden.

## Commands

| Command | What it does |
| --- | --- |
| `/fgh` (or `/gamehub`) | Open or close the hub window |
| `/fgh show` | Reopen your game's popup after closing it (opens the hub when you have no game) |
| `/fgh dr [name] [number] [wager]g` | Challenge a player, or your target. The name can be two words (`/fgh dr Percy Fawcett 1000 50g`); leave out the number to use your last starting number, and the wager for a normal game |
| `/fgh manual [name] [number] [wager]g` | Track a game against someone without the addon |
| `/fgh accept`, `/fgh decline` | Answer a challenge, or a double-or-nothing offer when there is no pending challenge |
| `/fgh double` | After losing a wager, offer double or nothing |
| `/fgh wagers`, `/fgh paid <n>`, `/fgh pay` | List open wagers, mark one paid, or open a trade with whoever you owe |
| `/fgh roll`, `/fgh cancel`, `/fgh rematch` | In-game actions |
| `/fgh stats`, `/fgh lb` | Your stats and leaderboard |
| `/fgh set <option> on\|off` | Change a setting |
| `/fgh settings` | Show current settings |
| `/fgh minimap on\|off` | Show or hide the minimap button |
| `/fgh status` | Compatibility, messaging and name diagnostics |
| `/fgh debug names` | Print the raw player, realm, target and group names as the client reports them, plus the last addon sender and `/roll` message and the names they resolved to |
| `/fgh resetstats confirm` | Wipe this character's stats |
| `/fgh help` | Show help |

### Settings

| Option | What it controls |
| --- | --- |
| `effects` | Screen flashes, count-down and pulsing animations |
| `shake` | Shake the game popup on low rolls |
| `popups` | Banners |
| `sounds` | Sounds |
| `spectate` | Show the game popup for other players' games (your own game always has one) |
| `hideInCombat` | Suppress effects and the game popup while you're in combat |
| `compactSpectator` | Collapse the game popup to a slim tracker (also the **-**/**+** button on the popup) |
| `minimap` | Minimap button (on by default; same as `/fgh minimap on\|off`) |

The same settings are in the hub's Settings tab.

## How results are verified

- **Blizzard's `/roll` is the only source of outcomes.** The addon never generates or picks numbers. The Roll button just calls the client's `RandomRoll(1, N)`.
- Each client reads roll results from `CHAT_MSG_SYSTEM`. It parses them with the client's own localized `RANDOM_ROLL_RESULT` format string, so this works in any language and doesn't depend on English text.
- Addon messages (prefix `FGHub`) only coordinate the game: challenges, accept/decline/cancel, and "I saw this roll" reports. Messages from anyone who isn't playing that game are ignored, and players can only report their own rolls (in manual games the host also reports the guest's). Your client never accepts a report about your own rolls.
- After you accept a challenge, the game starts only once the challenger confirms. If that confirmation doesn't arrive, the acceptance is resent once and then the game is called off cleanly.
- A `/roll` your client sees before it knows about the game (for example, before the start confirmation arrives) is held for up to 60 seconds and applied once the game catches up. Once the game is known to have started, a locally seen roll takes priority over a reported value.
- If a roll report is what tells your client the game started (the start confirmation or invite was lost, or you joined as a spectator late), only a held `/roll` with exactly the reported value is used for that step; otherwise the report is used. Older held rolls are then discarded, so a stray `/roll` made before the game started can't put clients out of step.
- Sometimes a client can't see a roll, for example because the player is out of range, missed the invite, or the game is hiding system text. In that case a player's addon report is held for a short grace period and then applied, marked **unverified**.
  - A later matching `/roll` result confirms or corrects the report.
  - Unverified games are labelled in the UI, in chat and in stats.
  - A result that depends on an unconfirmed report is saved to stats only once it can no longer be corrected (30 seconds).
- Messaging problems are handled explicitly:
  - throttled, restricted or failed sends
  - malformed, duplicate or late messages
  - peers running a newer protocol version
  - secret (hidden) values
- If messaging is unavailable altogether, manual games still work. `/fgh status` shows the messaging counters.

## Compatibility notes

Forever (Patch 1.60.1, interface `16001`) runs on the modern Mainline client and API family. That includes Midnight-era addon restrictions such as secret values and restrictions on addon messaging during encounters. The addon:

- checks the client APIs at login and warns about anything missing (`/fgh status`)
- doesn't send addon messages while chat messaging is locked down (`C_ChatInfo.InChatMessagingLockdown`)
- understands both the boolean and the `Enum.SendAddonMessageResult` return values of `C_ChatInfo.SendAddonMessage`
- treats secret system or addon-message values as unreadable rather than erroring

References:
- [Patch 1.60.1/API changes](https://warcraft.wiki.gg/wiki/Patch_1.60.1/API_changes) and [notes](https://warcraft.wiki.gg/wiki/Patch_1.60.1/API_changes/notes)
- [C_ChatInfo.SendAddonMessage](https://warcraft.wiki.gg/wiki/API:C_ChatInfo.SendAddonMessage)
- [CHAT_MSG_SYSTEM](https://warcraft.wiki.gg/wiki/Event:CHAT_MSG_SYSTEM)

## Adding a game

Games live in `ForeverGameHub/Games/<Name>/` and register with the hub:

```lua
local _, ns = ...
local MyGame = { id = "TRIV", name = "Trivia", description = "..." } -- id: 1-6 alphanumeric chars

function MyGame:OnMessage(msg, sender, channel) end -- msg = { game, type, args = {...} }
function MyGame:OnSystemRoll(name, value, min, max) end -- optional
function MyGame:OnTick(now) end -- optional, ~2x per second
function MyGame:OnShutdown(now) end -- optional, on logout or /reload
function MyGame:CreatePanel(parent) end -- optional hub pane; return a frame with :Refresh()

ns.Hub:RegisterGame(MyGame)
```

- Send messages with `ns.Comm:SendTo(MyGame.id, "TYPE", otherPlayer, ...)`. Fields must not contain `^`, `|` or control characters.
- Shared UI and effects are available as `ns.UI` and `ns.Effects`.
- Add the new files to `ForeverGameHub.toc`.

## Development

Tests are plain Lua 5.1, the same version WoW uses, and need no game client. Run them from the repository root:

```sh
lua5.1 tests/run.lua
# or, as CI does (pip install lupa, which bundles Lua 5.1): TOC checks + the tests
make check
make zip            # dist/ForeverGameHub-v<version>.zip
```

The tests cover:
- the Death Roll state machine
- message validation and the send queue
- localized roll parsing
- stats
- slash commands
- a multi-client simulation with spectators, lost messages and late joiners
- a smoke test that loads the whole TOC against a mocked frame API

## Releases

Every push to `main` (a merged PR) makes a release automatically (`.github/workflows/release.yml`). The workflow runs `make check`, builds the zip and publishes it as a GitHub Release marked **Latest**. If the checks fail, no release is made.

- **Version numbers:** each release bumps the patch: `v0.1.1`, `v0.1.2`, ... (`tools/release_version.py` takes the higher of the newest `vX.Y.Z` tag and the `.toc` `## Version`, plus one).
- **The zip carries the real version.** Nothing is committed back to `main`, so the repo's `.toc` keeps its base version. The zipped `.toc` gets the release version, which the AddOns list and the addon's compatibility report show.
- **Minor or major bump:** raise `## Version` in `ForeverGameHub/ForeverGameHub.toc` in a PR (e.g. `0.2.0`). When it is above the newest tag, the next release uses it as is.
- Re-running the workflow for a commit that already has a release does nothing.

## Limitations

- **Not yet tested in the live Forever client.** API assumptions come from current documentation and are guarded at runtime, but these still need in-game checks:
  - roll text visibility in instances
  - the exact `SendAddonMessage` result values
  - sound IDs
  - StaticPopup behaviour
- Stats and wagers are saved per character (`ForeverGameHubCharDB`) and only count games your client saw end. Settings are account-wide.
- Wagers are honour-based. Each player records their own ledger entry, and nothing stops someone from not paying. Pay now relies on `InitiateTrade`, which only works with a nearby group member.
- The game popup drops a spectated game when either player leaves your group, or after 5 minutes without activity.
- Players outside your group are messaged by whisper, which may not reach every realm or faction. Spectating only works within your party or raid.

## License

GPL-2.0. See [LICENSE](LICENSE).
