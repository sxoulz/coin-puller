# Coin puller

Collects coins in Murder Mystery 2. Run the loader once. The panel opens in the top right and collection starts automatically when you're in a round.

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/sxoulz/coin-puller/refs/heads/main/coins.luau", true))()
```

Use **Pause** or **Start** to control collection. **Settings** opens the controls. **Done** collapses them without stopping collection.

- **Speed** adjusts movement from 10 to 40 studs per second. The default is 22.
- **Avoid rivals** favors coins you can reach first. If every coin looks contested, the planner tries to leave other players their likely next pickups. This is a prediction based on their movement.
- **Avoid murderer** filters out routes that would pass too close to a known murderer. The default is 8 studs. Choose 5 to 10, or press minus below 5 to turn it off. This doesn't move you away if you're standing still.
- **Reset settings** restores the three defaults. **Unload** stops the script and removes the panel.

Changes last until you reload. To set your own startup defaults, put this above the loader. Set `AutoStart` to `false` to start paused or `MurdererDistance` to `0` to turn off the distance check.

```lua
getgenv().CoinPullerConfig = {
    Speed = 22,
    AvoidRivals = true,
    MurdererDistance = 8,
    AutoStart = true,
}
```

## Planner comparison

Run `lune run tests/races.luau` to compare nearest-coin targeting with one or four smart collectors. Each seeded race lasts 10 seconds with 42 coins. The simulation assumes exact positions, equal speeds and no obstacles, collection delay or network lag.
