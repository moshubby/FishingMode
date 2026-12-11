# FishingMode

A small fishing addon for **WoW Forever** (interface 16001).

Type `/fishingmode` (or left-click the minimap button) to enter fishing mode. One key then does everything:

1. Press it to cast Fishing.
2. Press it again when the bobber splashes to reel in. No need to hover the bobber.
3. The catch is looted automatically.

## Features

- Equips your fishing pole when fishing mode starts, and your weapons when it ends.
- Lowers music, ambience and dialog while fishing so you can hear the splash. Your normal volumes come back afterwards.
- Leaves fishing mode automatically when you enter combat.
- Minimap button: left-click turns fishing mode on/off, right-click opens the FishingMode window (Settings and Stats tabs). Drag it to move it.
- Settings are also under Esc > Options > AddOns > FishingMode.
- Fishing stats: what you caught in each zone, and what each school of fish or wreck gave you.

## Commands

| Command | What it does |
| --- | --- |
| `/fishingmode` | Turn fishing mode on or off |
| `/fishingmode stats` | Open the Stats tab |
| `/fishingmode stats reset` | Clear all fishing stats (asks first) |
| `/fishingmode options` | Open the Settings tab |
| `/fishingmode key <KEY>` | Set the fishing key, e.g. `/fishingmode key G` or `/fishingmode key BUTTON3` |

The default key is `X`. It only takes effect while fishing mode is on.

## Install

Copy the `FishingMode` folder into:

```
World of Warcraft/forever/Interface/AddOns/
```

Restart the game, then enable **FishingMode** in the AddOns list on the character select screen.
