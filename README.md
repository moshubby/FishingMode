# FishingMode

![A fisher with a scoped fishing rod and a fish on the line](images/fishingmode.png)

A small fishing addon for **WoW Forever** (interface 16001).

Type `/fishingmode` (or left-click the minimap button) to enter fishing mode. One key then does everything:

1. Press it to cast Fishing.
2. Press it again when the bobber splashes to reel in. No need to hover the bobber.
3. The catch is looted automatically.

## Features

- Equips your fishing pole when fishing mode starts, and your weapons when it ends.
- Lowers music, ambience and dialog while fishing so you can hear the splash. Your normal volumes come back afterwards.
- Asks before casting again if there is still loot left from your last catch, for example when your bags are full. You can turn this warning off in the settings.
- Opens clams and fished-up chests with your fishing key before the next cast (two options, on by default). WoW only lets addons open bag items on a key press, so it never happens by itself. Locked chests are left alone.
- Leaves fishing mode automatically when you enter combat or die.
- Minimap button: left-click turns fishing mode on/off, right-click opens the FishingMode window (Settings and Stats tabs). Drag it to move it, or hide it in the settings.
- Optional key to turn fishing mode on/off (unbound by default). Set it in the Settings tab or under Esc > Key Bindings > AddOns.
- Settings are also under Esc > Options > AddOns > FishingMode.
- Fishing stats in two categories, with percentages: Open water (by Zone > Subzone) and Pools & wrecks (by type of school or wreck, all zones). Click a zone, subzone or pool type to fold it up. Keep your mouse on a pool while fishing it, so the addon knows which pool the catch came from.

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
