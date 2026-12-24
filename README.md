# Coin puller

The loader opens a draggable [WindUI](https://github.com/Footagesus/WindUI/tree/1.6.66) window and starts collecting when you're in a round.

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/sxoulz/coin-puller/refs/heads/main/coins.luau", true))()
```

Drag the title bar to move the window. Press **Right Shift** to hide or reopen it. The minus button minimizes it to a draggable button. Closing with **X** and confirming stops everything.

## Farm

- **Collect coins** starts or pauses movement. The status shows the bag once the game reports a pickup.
- **Speed** adjusts movement from 10 to 40 studs per second. The default is 22.
- **Avoid rivals** uses recent movement to estimate who will reach a coin first. It sticks to a target unless it becomes unavailable, looks unsafe, a nearby pickup appears or another player has a clear lead. With no clear route it may still compete for a coin.
- **Under the floor** glides 2.5 studs below the coins. It's off by default. Both modes temporarily disable character collisions during travel. Very high speeds and moving below the floor can cause kicks or position corrections.
- **Avoid murderer** filters routes passing within 5–10 studs of a known murderer. The default is 8. This does not actively flee.

## Rewards

Both switches start off. They work independently of the farm.

- **Auto prestige** requests prestige when the game shows the prestige prompt. Prestiging resets your level.
- **Christmas rewards** requests earned Christmas pass tiers and gifting rewards. It does not buy tiers, boxes or the final reward. Requests depend on the current event and game data. The game decides whether they succeed.

## Startup settings

Put this above the loader to change the defaults. Use `AutoStart = false` to start paused or `MurdererDistance = 0` to disable the distance check.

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
