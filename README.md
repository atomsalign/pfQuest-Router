# pfQuest-Router

pfQuest-Router plans a loop past the herbs, ore or mobs on your pfQuest map and guides you around it. It works in every zone. In zones with a terrain map, it also leads you around mountains and houses. Winterspring is the first. Built for the 1.12.1 client.

![A loop over all herbs in Winterspring, first version and now](images/route-planner.png)

*All herbs in Winterspring. Left: the first terrain planner walked up to every herb. Right: the loop now passes them within sight. Blue dots are herbs, light ground is walkable.*

## The route planner

A straight line to the next herb often ends at a cliff. This planner works out where you walk first, then builds the loop.

- **You walk where the line goes.** The loop, the minimap and the arrow follow walkable ground.
- **You walk less.** The loop passes every spawn within about 80 yards. A herb or vein shows on your minimap before you reach it. You pick it up or walk on.
- **The line stays calm.** It runs straight where the ground allows and avoids sharp turns.
- **You choose the distance.** `/pfr sight 100` gives a shorter loop. `/pfr sight 0` leads you to every spawn.
- **You get back on track.** Step off for a herb and the arrow leads you back to the line.
- **It plans every search.** Herbs, ore, mobs and chests all use the same planner.

Loop lengths in Winterspring, measured in a simulation:

| Loop | To every spawn (`/pfr sight 0`) | Within 80 yards (default) | Shorter |
|---|---|---|---|
| All herbs | 25,507 yards | 17,657 yards | 31% |
| Black Lotus | 18,568 yards | 13,839 yards | 25% |
| Mountain Silversage | 17,109 yards | 13,558 yards | 21% |
| Icecap | 16,126 yards | 13,807 yards | 14% |

The planner needs a terrain map for each zone:

- **Ready:** Winterspring
- **All other zones:** straight lines between the spawns, until their terrain map is ready

## Best with MinimapHUD

Each addon works on its own. Together you follow your route without looking at the map.

- [MinimapHUD](https://github.com/atomsalign/MinimapHUD) puts your minimap dots around your character, in the middle of your screen. Your route shows there too.
- `/pfr line` turns on line mode. It hides the arrow and the extra rings. You keep the line, your herb dots and the ring for the next waypoint.

![pfQuest-Router route on the MinimapHUD overlay](images/pfquest-router.png)

## What it does

Search with pfQuest, then build a route from what is on the map:

```
/db Forest Boar
/pfr start
```

Or do both in one step, with the exact name:

```
/pfr Forest Boar
```

- The arrow points at the next waypoint and shows its number and distance.
- After the last waypoint, the loop starts again.
- The window opens with `/pfr`. Start, reverse and stop your route there, or save it under a name.
- Click a saved route to load it. Click the x twice to delete it.

<img width="797" alt="Route on the world map" src="https://github.com/user-attachments/assets/b8826262-2743-4e2d-9116-1d65685ca13c" />
<img width="345" alt="Route window" src="https://github.com/user-attachments/assets/1d8ae619-d24e-478d-85c2-556c1b219472" />

## Other changes in this fork

- In zones with a terrain map, spawns from neighbouring zones stay out of your route.
- Waypoints count as reached within 40 yards instead of about 1 map unit. On loops planned by sight, 20 yards.
- On the minimap, waypoints show as dotted rings, so your herb and ore dots stay visible. The ring around your next waypoint shows the real arrival range.
- `/pfr line` shows only the loop and the arrival ring. You follow it or not, as you like.
- `/pfr arrow` hides the arrow during routes.
- When you pick a waypoint on the map, the route continues away from where you stand.
- Key bindings for reversing the route and skipping a waypoint.
- The route follows the round shape of MinimapHUD.

## Requires

- [pfQuest](https://github.com/brues-code/pfQuest)

## Mouse

| Action on the zone map | What it does |
|---|---|
| Left-click a waypoint | Go there next, then continue away from you |
| Shift + left-click a waypoint | Go there next, in the other direction |
| Right-click a waypoint | Remove it from the route. It turns red |
| Right-click a red waypoint | Add it back |

## Commands

| Command | What it does |
|---|---|
| `/pfr` | Open or close the window |
| `/pfr help` | List all commands and show the active route |
| `/pfr start` | Route over the search results on the current zone map |
| `/pfr <name>` | Search a unit or object by exact name and route it |
| `/pfr stop` | Remove the route |
| `/pfr next` or `prev` | Skip to the next or previous waypoint |
| `/pfr reverse` | Walk the loop in the other direction |
| `/pfr save <name>` | Save the active route |
| `/pfr load <name>` or `delete <name>` | Load or delete a saved route |
| `/pfr line` | Line mode on or off. Off by default |
| `/pfr arrow` | Arrow during routes on or off. On by default |
| `/pfr terrain` | Planning around mountains on or off, in zones with a terrain map. On by default |
| `/pfr sight <yards>` | How close the loop passes every spawn, in zones with a terrain map, default 80. A higher number gives a shorter loop. 0 leads you to every spawn |
| `/pfr minimap` | Route on the minimap on or off. On by default |
| `/pfr autodir` | Automatic direction after a map click on or off. On by default |
| `/pfr arrive <yards>` | How close you get before the route moves on, default 40, or 20 on loops planned by sight |
| `/pfr radius <n>` | Merge spawns closer than this into one waypoint, default 2 map units. 0 keeps every spawn. Not used on loops planned by sight |
| `/pfr debug` | Explain every waypoint change in chat. Off by default |

## Good to know

- `/router` works too. Set keys under Key Bindings, pfQuest Router.
- On the map, your next leg is gold, the rest of the loop is teal and removed waypoints are red.
- The loop runs strictly in order. Coming near a later waypoint skips nothing.
- `/reload` and logging out clear the active route. Save it to keep it. All your characters share saved routes.
- A saved route brings back the loop, not the pfQuest pins. Search with `/db` again to see those.
- `/pfr start` uses every search result on the map except quests. Run `/db clean` first when old searches still show.
- Planning takes 20 to 30 seconds. A straight route shows until then. Wait for the message in chat before you remove waypoints.
- A waypoint covers all spawns near it. Remove it and you miss those too.
- On routes not planned by sight, removing or adding a waypoint plans the loop again, so the order changes. Your current target stays.
- `/pfr sight` plans your active route again. Saved routes keep their loop. Start and save again to get the shorter one.
- `/pfr radius` rebuilds the route and brings removed waypoints back.

## Credits

- Original addon by [akzkak](https://github.com/akzkak/pfQuest-Router)
