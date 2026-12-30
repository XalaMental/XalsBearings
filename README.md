# Xal's Bearings

A route planner for WoW: Forever. Pick a spot and it leads you there on foot.

[Discord](https://discord.gg/9SwrQDJeCe)

## What it does

- Click the world map to set a destination and follow the route there
- Draws the route on the world map and the minimap, in your colors
- Follows guides like Polestar and Rested XP
- Uses your Hearthstone and teleport spells, and can prefer roads or stay out of dangerous areas
- Keeps a list of the flight masters you have and have not learned, and offers a route to collect the ones you are missing
- Saves the places you name, even by right-clicking them on the world map, and takes you back with one click
- The Wayfinder: a box of icons that routes you to the nearest inn, repair, flight and more
- Works with Waypoint UI and TomTom if you have them

## Commands

| Command | Action |
|---|---|
| `/bearings` | Settings |
| `/bearings save [name]` | Save the spot you are standing on |
| `/bearings go [name]` | Go to a saved spot |
| `/bearings clear` | Clear the route |
| `/bearings inn` | Go to the nearest inn |
| `/bearings wayfinder` | Show or hide the Wayfinder |
| `/bearings help` | List the commands |

## For addon authors

`BearingsAPI` lets your addon send people somewhere: `SetGoal(uiMap, x, y, title)`, `ClearGoal()`, `GetGoal()`, `HasRoute()`, `GetRoute()` and `Subscribe(callback)`.

## Installing from source

Put the folder, named `XalsBearings`, in your WoW: Forever AddOns folder and restart the game.

## License

By **XalaMental**. GPL-3.0-or-later. See [LICENSE.md](LICENSE.md), including the parts under their own terms.
