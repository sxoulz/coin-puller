# Coin puller

The loader starts with a compact bar. It shows the current state, combined bag progress and coins per active minute. Collection starts automatically on first use.

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/sxoulz/coin-puller/refs/heads/main/coins.luau", true))()
```

Drag anywhere on the bar outside the buttons. **Start** and **Pause** work without the full menu. **Menu** or **Right Shift** loads [WindUI](https://github.com/Footagesus/WindUI/tree/1.6.66) on demand. Minimize to return to the bar. If the menu download fails, the bar stays active and **Retry** tries again. Closing the window with **X** and confirming stops everything.

## Round stats

**Farm** shows the current round, or the last completed round while waiting. **Copy round stats** includes the totals and current settings when clipboard access is available.

- **Coins** come from increases reported by the game. The first positive bag report counts as one pickup so joining mid-round doesn't credit coins already in the bag.
- **Coins/min** divides those gains by active minutes. Time spent waiting for coins or a safe route counts. Paused time, lobby waits, death and time with a full bag do not.
- **Estimated losses** count untouched targets that disappear or become collected while another live player is within 5 studs and closer than you. The game doesn't identify the winner, so these estimates can miss races or count an unrelated disappearance.

## Farm and settings

- **Collect coins** starts or pauses movement. The status shows the bag once the game reports a pickup.
- **Speed** adjusts movement from 10 to 40 studs per second. The default is 22.
- **Nearby pickups** take priority within 3.25 studs, even when a rival looks closer. The script checks after moving 1.25 studs and when a new coin appears. Bag limits, recent attempts and the murderer distance still apply.
- **Avoid rivals** uses recent movement to estimate who will reach farther coins first. It normally keeps the current target, but can switch for a substantially closer coin within 6 studs. The planner considers up to 32 coins for its forecast.
- **Pickup timing** allows movement toward the next safe coin after 0.1 seconds while waiting for confirmation. A pickup that remains available after another 0.5 seconds can be retried.
- **Under the floor** glides 2.5 studs below the coins. It's off by default. Both modes temporarily disable character collisions during travel. On stopping, the script checks for clearance and tries nearby space or a previously clear position before restoring the original collision flags. Very high speeds and moving below the floor can cause kicks or position corrections.
- **Avoid murderer** filters routes passing within 5–10 studs of a known murderer. The default is 8. This does not actively flee.

## Rewards

Both switches start off on first use. Your choices persist, including auto prestige. They work independently of the farm.

- **Auto prestige** requests prestige when the game shows the prestige prompt. Prestiging resets your level.
- **Christmas rewards** requests earned Christmas pass tiers and gifting rewards. It does not buy tiers, boxes or the final reward. Requests depend on the current event and game data. The game decides whether they succeed.

## Startup settings

The script saves changes and bar position in a per-player JSON file when local file access works. Otherwise it keeps preferences for the current session. Round stats stay in memory and reset on reload.

Optional values above the loader override saved preferences each time you run it. Use `AutoStart = false` to start paused or `MurdererDistance = 0` to disable the distance check.

```lua
getgenv().CoinPullerConfig = {
    Speed = 22,
    AvoidRivals = true,
    MurdererDistance = 8,
    Under = false,
    AutoStart = true,
}
```

## Planner comparison

Run `lune run tests/races.luau` for route checks and 60 seeded races per mode. Each race lasts 10 seconds with 42 coins and four players at speed 22. The simulation compares the old nearest-coin rule with one or four smart collectors. It uses exact positions and directions without map obstacles, server delays or missed pickups. A lead means strictly more coins than all three rivals.

The menu loads the bundled WindUI and Lucide build from this repository. See [vendor notices](vendor/NOTICE.txt).
