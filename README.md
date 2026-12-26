# pfQuest-Router

pfQuest-Router turns the spawns on your pfQuest map into a closed loop and guides you around it. Use it for herbs, ore, mobs or anything else pfQuest shows. Built for the 1.12.1 client.

![pfQuest-Router route on the MinimapHUD overlay](images/pfquest-router.png)

## Changes in this fork

- Routes go around mountains and houses in Winterspring. The loop, the minimap and the arrow follow ground you are able to walk on. More zones follow.
- The loop passes every spawn within about 80 yards instead of walking up to each one. You see the dot, then you decide to pick it up or walk on. In a simulation, the Winterspring loop over all herbs is 26 percent shorter this way, and 13 percent shorter for Icecap. Works in zones with terrain support.
- In zones with terrain support, spawns from neighbouring zones stay out of your route.
- Waypoints count as reached within 40 yards instead of about 1 map unit. On loops planned by sight, 20 yards.
- On the minimap, waypoints show as dotted rings, so your herb and ore dots stay visible. The ring around your next waypoint shows the real arrival range.
- `/pfr line` shows only the loop and the arrival ring. You follow it or not, as you like.
- `/pfr arrow` hides the arrow during routes.
- When you pick a waypoint on the map, the route continues away from where you stand.
- Key bindings for reversing the route and skipping a waypoint.
- Works with the round shape of [MinimapHUD](https://github.com/atomsalign/MinimapHUD).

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
| `/pfr terrain` | Planning around mountains on or off, in zones with terrain support. On by default |
| `/pfr sight <yards>` | How close the loop passes every spawn, in zones with terrain support, default 80. A higher number gives a shorter loop. 0 leads you to every spawn |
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
- Planning takes about 15 seconds. A straight route shows until then. Wait for the message in chat before you remove waypoints.
- A waypoint covers all spawns near it. Remove it and you miss those too.
- On all other routes, removing or adding a waypoint plans the loop again, so the order changes. Your current target stays.
- `/pfr sight` applies to new routes. Saved routes keep their loop. Start and save again to get the shorter one.
- `/pfr radius` rebuilds the route and brings removed waypoints back.

## Credits

- Original addon by [akzkak](https://github.com/akzkak/pfQuest-Router)
