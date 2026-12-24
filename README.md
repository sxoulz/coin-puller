# Coin puller

The loader starts with a compact bar. It shows the current state, combined bag progress and coins per active minute. Collection starts automatically on first use.

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/sxoulz/coin-puller/refs/heads/main/coins.luau", true))()
```

Drag anywhere on the bar outside the buttons. **Start** and **Pause** work without the full menu. **Menu** or **Right Shift** loads [WindUI](https://github.com/Footagesus/WindUI/tree/1.6.66) on demand. Minimize to return to the bar. If the menu download fails, the bar stays active and **Retry** tries again. Closing the window with **X** and confirming stops everything.

While collection is enabled, each account resets its character once per round if it is the Murderer and all tracked bags are full. Other roles stay alive. This reset does not count toward early-death server changes.

## Round stats

**Farm** shows the current round, or the last completed round while waiting. **Copy round stats** includes the totals and current settings when clipboard access is available.

- **Coins** come from increases reported by the game. The first positive bag report counts as one pickup so joining mid-round doesn't credit coins already in the bag.
- **Avg/min** on the bar covers every saved round plus the current one. The menu shows this round separately.
- **Coins/min** divides those gains by active minutes. Time spent waiting for coins or a safe route counts. Paused time, lobby waits, death and time with a full bag do not.
- **Estimated losses** count untouched targets that disappear or become collected while another live player is within 5 studs and closer than you. The game doesn't identify the winner, so these estimates can miss races or count an unrelated disappearance.
- **Targets dropped** counts coins it was heading to and then left for a better one or because the murderer was close.
- **All time** adds up every finished round of at least 10 active seconds, up to the latest 500, and compares it with your last 20. It is stored in `CoinPuller-history-<user id>.json` with the map, player count and settings. Other players can use better or worse systems and maps differ, so compare many rounds.

## Detailed session log

Recording starts when the script loads and continues across rounds. After a few rounds, go to **Menu → Logs → Save full log to a file**. Attach the resulting `CoinPuller-session-<timestamp>.json` from your executor's workspace. Saving again updates the same file for this session. **Copy log** copies a short text version that fits in one message: totals, each map's average and what happened to every target in the newest rounds. These buttons appear only when the corresponding function is available. If WindUI fails, `getgenv().CoinPullerLog()` returns the JSON string.

The full log is also saved after every round to `CoinPuller-latest-<user id>.json`, which is overwritten each time. The log stays local and is never uploaded. Export before reloading or leaving. The recording holds the latest 16,000 events in memory. The Logs tab and `droppedEvents` show whether the beginning was trimmed.

- Each event has a round number and elapsed milliseconds. Coin numbers are local to the session. The recorder includes in-game positions, timing and farm settings. It omits player names, account IDs and chat.
- Plans record target choice, route reason, alternatives scored, rival arrival estimates and planning time. Nearby skips record the reason when it changes. Target changes include distance, direction and time spent on the previous target.
- Pickup attempts and bag updates are separate. A single compatible attempt in the previous two seconds can produce a possible coin and estimated delay. Multiple candidates remain unattributed. A disappearance is evidence about timing, not proof of who collected the coin.
- Samples every two active seconds and round totals include travel, waiting, pickup time, distance, observed speed, coins/min, retries and estimated losses. Position gaps, stalls and clearance recovery have separate events.

Run `lune run tests/session.luau` to check the recorder and export format offline.

## Farm and settings

- **Collect coins** starts or pauses movement. The status shows the bag once the game reports a pickup.
- **Speed** adjusts movement from 10 to 40 studs per second. The default is 22.
- **Nearby pickups** take priority within 3.25 studs, even when a rival looks closer. The script checks after moving 1.25 studs and when a new coin appears. Bag limits, recent attempts and the murderer distance still apply.
- **Early grab** touches a coin from up to 4 studs away and carries on to the next one. If it isn't confirmed within 0.35 seconds, the coin is collected up close instead. After 4 refusals in a row it stays off for the rest of the round. It's on by default and doesn't change the speed.
- **On the way** takes a free coin near the route first when it adds at most 20 studs, or half the remaining distance on short trips.
- **Avoid rivals** uses recent movement to estimate who will reach farther coins first. It normally keeps the current target, but can switch for a substantially closer coin within 6 studs. The planner considers up to 32 coins for its forecast.
- **Pickup timing** allows movement toward the next safe coin after 0.1 seconds while waiting for confirmation. A pickup that remains available after another 0.5 seconds can be retried.
- **Under the floor** glides 2.5 studs below the coins. It's on by default. While it waits for the next coin it stays just below the floor, and it comes back up when the bag is full, the round ends or you pause. Both modes temporarily disable character collisions during travel. On stopping, the script checks for clearance and tries nearby space or a previously clear position before restoring the original collision flags. Very high speeds and moving below the floor can cause kicks or position corrections.
- **Avoid murderer** filters routes passing within 5–10 studs of a known murderer. For the coin it's already going to, it only checks the next 25 studs. The default is 8. This does not actively flee.

## Rewards

All switches start off on first use. Your choices persist, including auto prestige. They work independently of the farm.

- **Auto prestige** requests prestige when the game shows the prestige prompt. Prestiging resets your level.
- **Auto-buy tiers** spends event tokens on Christmas pass tiers and claims what they unlock. When the pass is complete it saves up and buys the final reward once. It never uses Robux and won't buy a tier that costs more than 600 tokens.
- **Repeat final reward** keeps buying the final reward again at its listed price.
- **Close reward popups** presses Claim on item popups. It's on by default.
- **Keep tokens** is the balance that buying never goes below.
- **Claim Christmas rewards** claims unlocked tiers and gifting rewards without buying anything.

A purchase is only sent again after the previous one is settled. After three refused purchases, buying pauses until you switch it off and on. Everything depends on the current event and game data, and the game decides whether a request succeeds.

## Startup settings

The script saves changes and bar position in a per-player JSON file when local file access works. Otherwise it keeps preferences for the current session. Finished rounds are saved separately.

**Settings → Low power** defaults on for dashboard launches and off for manual launches. While collecting is enabled, it tries to hide the 3D world and cap the client at 30 FPS. The menu stays visible. Pause, stop, or turn the setting off to restore the view and previous cap. Each feature depends on client support. A lower cap stays unchanged. This does not edit emulator settings.

Optional values above the loader override saved preferences each time you run it. Use `AutoStart = false` to start paused or `MurdererDistance = 0` to disable the distance check.

```lua
getgenv().CoinPullerConfig = {
    Speed = 22,
    AvoidRivals = true,
    EarlyGrab = true,
    MurdererDistance = 8,
    Under = true,
    AutoStart = true,
    AutoBuyTiers = false,
    AutoBuyFinal = false,
    KeepTokens = 0,
}
```

## Dashboard (optional)

Off unless you set it up. With a `CoinPuller-dashboard.json` file containing `url` and `key` in your executor's workspace, the script sends its status, finished rounds, tier purchases and disconnects to that address. It also sends the farm settings, and applies the ones in `CoinPuller-settings.json` when the launcher puts that file in the workspace. It never sends your name, user ID or server. Accounts are only numbered. If the address can't be reached, collecting carries on and rounds are sent later.

A launcher can supply `CoinPullerConfig.OnServerTrouble`. It receives `fling` for a strong velocity spike with matching movement or spin, `early_deaths` after three consecutive played rounds with deaths in the first 30 seconds, `few_coins` after three rounds in a row with under 15 coins, or `no_rounds` after 5 minutes without a round to play. The script skips round cleanup and logs the evidence locally. The launcher decides whether to rejoin.

Managed launches can set `DashboardSlot` to keep each instance’s reports separate. A local `CollectionWatch` table tracks active collection time across rounds and resets when a pickup is confirmed.

## Tests

Run `lune run tests/trouble.luau` for fling and early death checks, `lune run tests/start.luau` for the round start, `lune run tests/safety.luau` for murderer checks and saved history, `lune run tests/christmas.luau` for pass purchases and `lune run tests/session.luau` for session logs.

## Planner comparison

Run `lune run tests/races.luau` for route checks and 60 seeded races per mode. Each race lasts 10 seconds with 42 coins and four players at speed 22. The simulation compares the old nearest-coin rule with one or four smart collectors. It uses exact positions and directions without map obstacles, server delays or missed pickups. A lead means strictly more coins than all three rivals.

The menu loads the bundled WindUI and Lucide build from this repository. See [vendor notices](vendor/NOTICE.txt).
