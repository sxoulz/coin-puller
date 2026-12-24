# coin-puller

Collects coins in Murder Mystery 2 private servers. It predicts which coins the other players will reach first and goes for different ones.

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/sxoulz/coin-puller/refs/heads/main/coins.luau", true))()
```

It only runs in private servers. To change the speed (10 to 40, default 22), put this line above it:

```lua
getgenv().CoinPullerConfig = { Speed = 22 }
```
