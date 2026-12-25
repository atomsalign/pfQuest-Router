# pfQuest-Router

![pfQuest-Router route on the MinimapHUD overlay](images/pfquest-router.png)

## Changes in this fork

- Routes go around mountains in Winterspring. The router measures the walk between waypoints, not the straight line. The loop on the map, minimap and arrow follows ground you are able to walk on. A loop over all herbs gets 16 percent shorter on foot. More zones follow. Turn it off with `/pfr terrain`.
- In zones with terrain support, spawns from neighbouring zones stay out of your route.
- Waypoints count as reached within 40 yards instead of about 1 map unit. Set it with `/pfr arrive <yards>`. Debug mode shows the distance in yards.
- On the minimap, waypoints show as dotted rings instead of filled dots, so the yellow herb and ore tracking dots stay visible. The ring around your next waypoint shows the real arrival range.
- Works with the round shape of MinimapHUD.
- `/pfr line` shows only the loop and the yellow arrival ring around the next waypoint: no arrow, no other rings and no highlighted next leg. You follow it or not, as you like.
- `/pfr arrow` hides the arrow while you follow a route. The route on the map and minimap stays. Outside a route, pfQuest shows its arrow as usual.
- Picking a waypoint on the map now keeps you walking away from where you stand. Shift-left-click takes the other direction. Turn the automatic choice off with `/pfr autodir`.
- Key bindings for reversing the route and skipping to the next waypoint (Key Bindings, pfQuest Router).


An extension for [pfQuest](https://github.com/brues-code/pfQuest) that turns the spawn points of a database search into a closed loop and guides you around it with the pfQuest arrow, over and over. Made for grinding mobs, herbs, ore or anything else pfQuest can put on the map.

<img width="797" height="439" alt="WoW_Modernized_09-10-26 (2)" src="https://github.com/user-attachments/assets/b8826262-2743-4e2d-9116-1d65685ca13c" />
<img width="345" height="414" alt="WoW_Modernized_09-10-26" src="https://github.com/user-attachments/assets/1d8ae619-d24e-478d-85c2-556c1b219472" />

## Requirements

- [pfQuest](https://github.com/brues-code/pfQuest) (required)
- pfQuest-octo (optional, loaded first if present)

## Usage

Search as usual with pfQuest, then build a route from what is on the map:

```
/db Forest Boar
/pfr start
```

Or search and route in one step (exact unit or object name):

```
/pfr Forest Boar
```

The arrow points at the next waypoint and shows the route name, waypoint number and distance. Reaching the last waypoint continues with the first, so the loop never ends.

### Window

`/pfr` opens and closes a small window:

- **Start / Reverse / Stop** act on the active route, like the commands below.
- **Save** stores the active route under the name you type (or its current name if left empty). Removed waypoints and the loop order are saved with it.
- **Saved routes** are listed below; click one to load it, click the `x` twice to delete it. Scroll with the mouse wheel.

Saved routes are shared by all characters on the account. Loading a route draws the loop and waypoints, but not pfQuest's own spawn pins; search with `/db` again if you want those too.

### Commands

| Command | Description |
| --- | --- |
| `/pfr` | Open or close the route window |
| `/pfr help` | List the commands and show the active route |
| `/pfr save [name]` | Save the active route |
| `/pfr load <name>` / `/pfr delete <name>` | Load or delete a saved route |
| `/pfr start` | Route over the database search results on the current zone map |
| `/pfr <name>` | Search a unit or object by exact name and route it |
| `/pfr stop` | Remove the route |
| `/pfr next` / `/pfr prev` | Skip to the next / previous waypoint |
| `/pfr reverse` | Walk the loop in the other direction |
| `/pfr minimap` | Toggle drawing the route on the minimap (default on) |
| `/pfr debug` | Toggle debug mode: explain every waypoint change in chat (default off) |
| `/pfr arrive <yards>` | How close you must get before the route moves on (default 40) |
| `/pfr autodir` | Toggle the automatic direction after a map click (default on) |
| `/pfr line` | Toggle line mode: only the loop and the arrival ring, no arrow or highlight (default off) |
| `/pfr arrow` | Toggle the arrow while you follow a route (default on) |
| `/pfr terrain` | Toggle planning around mountains, in zones with terrain support (default on) |
| `/pfr radius <n>` | Merge spawns closer than `<n>` map units into one waypoint (default 2) |

`/router` is an alias for `/pfr`.

### World map

The loop is drawn on the zone map. The leg and waypoint you are heading for are gold, the rest of the loop is teal, and waypoints removed from the route are red. In line mode the whole loop is teal.

| Action | Result |
| --- | --- |
| Right-click a waypoint | Remove it from the route; the marker stays on the map |
| Right-click a red waypoint | Add it back to the route |
| Left-click a waypoint | Head there next, walking on away from you |
| Shift-left-click a waypoint | Head there next, in the other direction |

### Minimap

The part of the loop that is in view is drawn on the minimap in the same colours, so you can see where the route continues while moving. Removed waypoints are not shown there. Toggle it with `/pfr minimap`.

Every change to the route prints a summary to chat:

```
pfQuest Router: Waypoint removed - Forest Boar in Hillsbrad Foothills: 11 spawns, 11 waypoints (1 removed), loop length 172.
```

## How it works

- **Waypoints:** spawn points within the merge radius of each other are combined into a single waypoint. Use `/pfr radius 0` for one waypoint per spawn.
- **Loop:** waypoints are ordered into a short closed loop (nearest neighbour, then 2-opt), starting at the one nearest to you.
- **Advancing:** a waypoint counts as done when you are within the arrival range of it (40 yards by default, `/pfr arrive <yards>`). Coming near it, or near a later waypoint on the way, never skips ahead, so the loop is walked strictly in order. Use `/pfr next` or left-click a waypoint to skip manually.
- **Direction:** the loop is walked in the order it was planned. Use `/pfr reverse` to go the other way round; it continues with the next waypoint in the new direction rather than the one you just left.
- **Arrow:** the route takes over pfQuest's own arrow, so its position and scale are unchanged. pfQuest gets the arrow back while you are dead or looking at another zone's map. `/pfr arrow` hides it during routes.
- **Line mode:** `/pfr line` shows the loop in one colour with only the arrival ring around the next waypoint. No arrow, no other rings and no gold leg. Waypoints still advance in the background.

## Notes

- The active route lasts for the session only; `/reload` or relogging clears it, like `/db` search results. Save it to keep it. All settings are saved per character.
- Removing or adding a waypoint re-plans the whole loop for the shortest path, so the order of the remaining waypoints can change. Your current target is kept.
- `/pfr start` uses every database result on the map except quest nodes. Run `/db clean` first if old searches are still showing.
- `/pfr radius <n>` rebuilds the route, which brings removed waypoints back.
- A waypoint marker sits on top of the pfQuest pin at the same spot and blocks that pin's tooltip and clicks while a route is active.
