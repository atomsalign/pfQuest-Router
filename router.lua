-- pfQuest-Router
-- Turns the spawn points pfQuest draws for a database search (/db <name>)
-- into a closed loop and drives the pfQuest arrow along it, waypoint by
-- waypoint, forever.

local floor, ceil, sqrt, abs, pi = math.floor, math.ceil, math.sqrt, math.abs, math.pi
local min, max = math.min, math.max
local getn, insert = table.getn, table.insert
local strlower, strfind, format = string.lower, string.find, string.format
local GetTime = GetTime

pfQuestRouter_data = pfQuestRouter_data or {}
pfQuestRouter_routes = pfQuestRouter_routes or {} -- saved routes, shared by all characters

local DEFAULT_RADIUS = 2 -- map units; spawns closer than this share a waypoint
-- how close (in yards) you must get to a waypoint before the route moves on.
-- ~40 yards is about where you can see a herb/ore/mob there, or that it's gone.
local DEFAULT_ARRIVE = 40
-- the waypoints of a loop planned by sight are its corners: turning early
-- there would take spawns out of sight again
local SIGHT_ARRIVE = 20
-- a route around mountains passes every spawn within this many yards, close
-- enough to see its dot on the minimap. Dots show up from about 115 yards.
local DEFAULT_SIGHT = 80
local TWO_OPT_PASSES = 20
-- cells the route planner visits per frame, see terrain.lua
local PLAN_BUDGET = 1400
-- while a new loop is planned: about 6 ms per frame
local SIGHT_BUDGET = 4000

-- active route: { name, zone, raw = { {x,y}, .. }, points = { {x,y}, .. }, cur }
local route

local router = CreateFrame("Frame", "pfQuestRouter", UIParent)
pfQuestRouter = router

local function Print(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cff33ffccpf|cffffffffQuest Router|r: " .. msg)
end

-- /pfr debug: explain every waypoint change and arrow hand-over in chat
local function Debug(msg)
  if pfQuestRouter_data.debug then
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ffccpfR|cffaaaaaa debug:|r " .. msg)
  end
end

local function modulo(val, by)
  return val - floor(val / by) * by
end

-- pfQuest-octo's corpse arrow calls a global `modulo` that no addon defines.
-- Without a route the arrow is rarely visible while dead, so it went
-- unnoticed; with one it errors every frame after releasing the spirit.
local _G = getfenv(0)
if not _G.modulo then
  _G.modulo = modulo
end

-- same metric as pfQuest: zone maps are 3:2, so x counts 1.5 times
local function Dist(ax, ay, bx, by)
  local dx, dy = (ax - bx) * 1.5, ay - by
  return sqrt(dx * dx + dy * dy)
end

local function Radius()
  return tonumber(pfQuestRouter_data.radius) or DEFAULT_RADIUS
end

local function Sight()
  return tonumber(pfQuestRouter_data.sight) or DEFAULT_SIGHT
end

local function ArrivalYards()
  return tonumber(pfQuestRouter_data.arrive) or route and route.sight and SIGHT_ARRIVE or DEFAULT_ARRIVE
end

-- distance in yards when pfQuest knows the zone size, else nil
local function Yards(zone, ax, ay, bx, by)
  local sizes = pfMap.minimap_sizes and pfMap.minimap_sizes[zone]
  if not sizes or not sizes[1] or not sizes[2] then
    return nil
  end
  local dx, dy = (ax - bx) / 100 * sizes[1], (ay - by) / 100 * sizes[2]
  return sqrt(dx * dx + dy * dy)
end

-- has the player reached waypoint p? returns reached, distance, unit
local function Arrived(zone, px, py, p)
  local yards = Yards(zone, px, py, p[1], p[2])
  if yards then
    return yards <= ArrivalYards(), yards, "yd"
  end
  -- fallback for zones without size data: old map-unit check, but roomier
  local d = Dist(px, py, p[1], p[2])
  return d <= max(1.5, ArrivalYards() / 20), d, "map units"
end

local function CurrentMap()
  return pfMap:GetMapID(GetCurrentMapContinent(), GetCurrentMapZone())
end

-- player position in map units, only while the displayed map is `zone`
local function PlayerPos(zone)
  local x, y = GetPlayerMapPosition("player")
  if (x == 0 and y == 0) or CurrentMap() ~= zone then
    return nil
  end
  return x * 100, y * 100
end

-- gather the spawn points pfQuest currently has on `zone`
-- filter: optional lowercase name, matched against node title and spawn
local function Collect(zone, filter)
  local raw, names = {}, {}

  for addon, maps in pairs(pfMap.nodes) do
    if addon ~= "PFQUEST" and maps[zone] then
      for coords, node in pairs(maps[zone]) do
        local match
        for title, meta in pairs(node) do
          if
            not meta.cluster
            and (not filter or strlower(title) == filter or (meta.spawn and strlower(meta.spawn) == filter))
          then
            match = title
            break
          end
        end

        if match then
          local _, _, x, y = strfind(coords, "(.*)|(.*)")
          x, y = tonumber(x), tonumber(y)
          if x and y then
            insert(raw, { x, y })
            names[match] = true
          end
        end
      end
    end
  end

  return raw, names
end

-- merge spawns that sit within `radius` of each other into one waypoint
local function Cluster(raw, radius)
  local clusters = {}

  for _, p in ipairs(raw) do
    local best, bestdist
    for id, c in ipairs(clusters) do
      local d = Dist(p[1], p[2], c[1], c[2])
      if d <= radius and (not bestdist or d < bestdist) then
        best, bestdist = id, d
      end
    end

    if best then
      local c = clusters[best]
      c[1] = (c[1] * c[3] + p[1]) / (c[3] + 1)
      c[2] = (c[2] * c[3] + p[2]) / (c[3] + 1)
      c[3] = c[3] + 1
    else
      insert(clusters, { p[1], p[2], 1 })
    end
  end

  return clusters
end

-- closed tour: nearest neighbour, then 2-opt to remove crossings
local function Tour(points)
  local n = getn(points)
  if n < 3 then
    return points
  end

  local tour, used = { points[1] }, { [1] = true }
  for i = 2, n do
    local last, best, bestdist = tour[i - 1], nil, nil
    for id, p in ipairs(points) do
      if not used[id] then
        local d = Dist(last[1], last[2], p[1], p[2])
        if not bestdist or d < bestdist then
          best, bestdist = id, d
        end
      end
    end
    used[best] = true
    tour[i] = points[best]
  end

  for pass = 1, TWO_OPT_PASSES do
    local improved = nil
    for i = 1, n - 1 do
      for j = i + 1, n do
        if not (i == 1 and j == n) then
          local a, b = tour[i], tour[i + 1]
          local c, d = tour[j], tour[j == n and 1 or j + 1]
          local delta = Dist(a[1], a[2], c[1], c[2]) + Dist(b[1], b[2], d[1], d[2])
            - Dist(a[1], a[2], b[1], b[2]) - Dist(c[1], c[2], d[1], d[2])

          if delta < -0.0001 then
            local lo, hi = i + 1, j
            while lo < hi do
              tour[lo], tour[hi] = tour[hi], tour[lo]
              lo, hi = lo + 1, hi - 1
            end
            improved = true
          end
        end
      end
    end
    if not improved then
      break
    end
  end

  return tour
end

-- loop length in yards on foot, once the route is planned around the mountains
local function WalkLength(points)
  local plan = route and route.plan
  if not plan or plan.stage ~= "done" then
    return nil
  end
  if plan.length then
    return plan.length
  end
  local n, len = getn(points), 0
  for i = 1, n do
    local a, b = points[i], points[i == n and 1 or i + 1]
    local leg = pfQuestRouterTerrain.Leg(plan, a, b)
    len = len + (leg and pfQuestRouterTerrain.Length(plan.grid, leg) or Yards(route.zone, a[1], a[2], b[1], b[2]) or 0)
  end
  plan.length = len
  return len
end

local function Length(points)
  local n, len = getn(points), 0
  for i = 1, n do
    local a, b = points[i], points[i == n and 1 or i + 1]
    len = len + Dist(a[1], a[2], b[1], b[2])
  end
  return len
end

local function Nearest(points, x, y)
  local best, bestdist
  for id, p in ipairs(points) do
    local d = Dist(x, y, p[1], p[2])
    if not bestdist or d < bestdist then
      best, bestdist = id, d
    end
  end
  return best
end

-- waypoints that were not removed from the route via right-click
local function Active(all)
  local active = {}
  for _, p in ipairs(all) do
    if not p.off then
      insert(active, p)
    end
  end
  return active
end

-- one-line summary of the route as it is right now
local function Summary()
  local spawns = 0
  for _, p in ipairs(route.points) do
    spawns = spawns + p[3]
  end

  local removed = getn(route.all) - getn(route.points)
  local walk = WalkLength(route.points)
  return format(
    "|cffffcc00%s|r in %s: %d spawns, %d waypoints%s, loop length %s.",
    route.name,
    pfMap:GetMapNameByID(route.zone) or route.zone,
    spawns,
    getn(route.points),
    removed > 0 and " (" .. removed .. " removed)" or "",
    walk and format("%.0f yards on foot", walk) or format("%.0f", Length(route.points))
  )
end

-- change: optional note on what was just done to the route
local function Report(change)
  Print((change and change .. " - " or "") .. Summary())
end

-- walkability grid of a zone, or nil when there is none or it is switched off
local function Terrain(zone)
  return pfQuestRouter_data.terrain ~= false and pfQuestRouterTerrain.Grid(zone) or nil
end

-- plan the route around mountains; the straight route stays until it is ready
-- order: keep this loop order (saved routes), or nil for the shortest one
-- touch: visit every waypoint, even when a loop past them is set
local function StartPlan(order, touch)
  local grid = Terrain(route.zone)
  route.plan, route.guide = nil, nil
  if not grid then
    return
  end
  if not order and not touch and Sight() > 0 then
    route.plan = pfQuestRouterTerrain.PlanSight(grid, route.raw, Sight())
  end
  if not route.plan and getn(route.all) < 1000 then
    route.plan = pfQuestRouterTerrain.Plan(grid, route.all, order)
  end
end

-- again: the same route once more, so stay on the same land
local function Build(name, zone, raw, again)
  local sx, sy
  if not again then
    sx, sy = PlayerPos(zone)
  end
  pfQuestRouterTerrain.Choose(zone, sx, sy, raw)

  -- zone maps show corners of the neighbouring zones: leave those spawns out
  local grid, skipped = Terrain(zone), 0
  if grid then
    local inside = {}
    for _, p in ipairs(raw) do
      if pfQuestRouterTerrain.InZone(grid, p[1], p[2]) then
        insert(inside, p)
      else
        skipped = skipped + 1
      end
    end
    if getn(inside) == 0 then
      Print("No way on foot to these spawns, or they are in a neighbouring zone. Try that zone's map.")
      if route then -- the old route goes on, on its own land
        pfQuestRouterTerrain.Choose(route.zone, nil, nil, route.raw)
      end
      return nil
    end
    raw = inside
  end

  local all = Cluster(raw, Radius())
  if getn(all) == 0 then
    return nil
  end

  -- all: every waypoint, points: the loop over the ones still in use
  local points = Tour(Active(all))
  route = { name = name, zone = zone, raw = raw, all = all, points = points, cur = 1 }

  local px, py = PlayerPos(zone)
  if px then
    route.cur = Nearest(points, px, py)
  end

  router.valid = nil
  router.tick = nil
  router.redraw, router.miniredraw = true, true

  StartPlan()
  if skipped > 0 then
    Print(skipped .. (skipped == 1 and " spawn" or " spawns") .. " left out: in a neighbouring zone, or no way there on foot.")
  end
  if route.plan then
    Print("Planning the way around the mountains...")
  else
    Report()
  end
  return true
end

local function Stop()
  route = nil
  pfQuestRouterTerrain.Free()
  router.valid = nil
  router.redraw, router.miniredraw = true, true
end

local function Trim(text)
  return (string.gsub(text or "", "^%s*(.-)%s*$", "%1"))
end

-- store the active route, including removed waypoints and the loop order
local function Save(name)
  if not route then
    Print("No active route to save.")
    return
  end

  name = Trim(name)
  if name == "" then
    name = route.name
  end

  local index, all, order = {}, {}, {}
  for id, p in ipairs(route.all) do
    index[p] = id
    all[id] = { p[1], p[2], p[3], off = p.off }
  end
  for id, p in ipairs(route.points) do
    order[id] = index[p]
  end

  -- a loop planned by sight depends on the exact way between its waypoints
  local legs
  if route.sight and route.plan and route.plan.stage == "done" then
    legs = {}
    for id, a in ipairs(route.points) do
      local b = route.points[id == getn(route.points) and 1 or id + 1]
      legs[id] = pfQuestRouterTerrain.Leg(route.plan, a, b) or false
    end
  end

  local overwrite = pfQuestRouter_routes[name]
  pfQuestRouter_routes[name] = { zone = route.zone, raw = route.raw, all = all, order = order, sight = route.sight, legs = legs }
  route.name = name
  Report(overwrite and "Saved (replaced)" or "Saved")
  return true
end

local function Load(name)
  local saved = pfQuestRouter_routes[name]
  if not saved or not saved.all or not saved.order or not saved.order[1] then
    Print("No saved route named |cffffcc00" .. tostring(name) .. "|r.")
    return
  end

  -- work on copies, so changes only reach the saved route when saved again
  local all, points = {}, {}
  for id, p in ipairs(saved.all) do
    all[id] = { p[1], p[2], p[3], off = p.off }
  end
  for id, from in ipairs(saved.order) do
    points[id] = all[from]
  end

  route = { name = name, zone = saved.zone, raw = saved.raw, all = all, points = points, cur = 1, sight = saved.sight }

  pfQuestRouterTerrain.Choose(saved.zone, nil, nil, saved.raw or saved.all)

  local px, py = PlayerPos(saved.zone)
  if px then
    route.cur = Nearest(points, px, py)
  end

  router.valid = nil
  router.tick = nil
  router.redraw, router.miniredraw = true, true

  StartPlan(points)
  if route.plan and saved.legs then
    for id, a in ipairs(points) do
      if saved.legs[id] then
        pfQuestRouterTerrain.SetLeg(route.plan, a, points[id == getn(points) and 1 or id + 1], saved.legs[id])
      end
    end
  end
  Report("Loaded")
  return true
end

local function Delete(name)
  if not pfQuestRouter_routes[name] then
    Print("No saved route named |cffffcc00" .. tostring(name) .. "|r.")
    return
  end

  pfQuestRouter_routes[name] = nil
  Print("Deleted saved route |cffffcc00" .. name .. "|r.")
  return true
end

-- /pfr start: route over everything the database search put on this map
local function StartFromMap()
  local zone = CurrentMap()
  if not zone then
    Print("Open the zone map that shows your search results first.")
    return
  end

  local raw, names = Collect(zone)
  if getn(raw) == 0 then
    Print("No database spawn points on this map. Pick something via |cff33ffcc/db <name>|r first, or use |cff33ffcc/pfr <name>|r.")
    return
  end

  local name, count = nil, 0
  for title in pairs(names) do
    count = count + 1
    if count <= 2 then
      name = (name and name .. ", " or "") .. title
    end
  end
  if count > 2 then
    name = name .. ", ..."
  end

  Build(name, zone, raw)
end

-- /pfr <name>: search the database ourselves, then route
local function StartFromSearch(name)
  local maps = pfDatabase:SearchMob(name, { ["addon"] = "PFDB" }, "LOWER")
  if not next(maps or {}) then
    maps = pfDatabase:SearchObject(name, { ["addon"] = "PFDB" }, "LOWER")
  end
  if not next(maps or {}) then
    Print("Nothing found for |cffffcc00" .. name .. "|r.")
    return
  end

  -- prefer the zone we are looking at, otherwise the one with most spawns
  local zone = CurrentMap()
  if not zone or not maps[zone] then
    zone = pfDatabase:GetBestMap(maps)
  end

  local raw, names = Collect(zone, strlower(name))
  if getn(raw) == 0 then
    Print("Nothing found for |cffffcc00" .. name .. "|r.")
    return
  end

  Build(next(names) or name, zone, raw)
end

local function Wrap(id)
  return modulo(id - 1, getn(route.points)) + 1
end

local function Step(by)
  route.cur = Wrap(route.cur + by)
  router.redraw, router.miniredraw = true, true
  Debug(format("manual %s, heading for waypoint %d/%d", by > 0 and "next" or "prev", route.cur, getn(route.points)))
end

local function ReverseList(points)
  local lo, hi = 1, getn(points)
  while lo < hi do
    points[lo], points[hi] = points[hi], points[lo]
    lo, hi = lo + 1, hi - 1
  end
end

local function Reverse()
  ReverseList(route.points)
  -- we were heading to cur, so now head back to the waypoint before it
  route.cur = Wrap(getn(route.points) - route.cur + 2)
  -- that one was just visited: don't send the player back to it
  if route.points[route.cur] == router.visited then
    route.cur = Wrap(route.cur + 1)
  end
  router.redraw, router.miniredraw = true, true
  Debug(format("manual reverse, heading for waypoint %d/%d", route.cur, getn(route.points)))

  Report("Direction reversed")
end

-- signed area of the loop; the sign tells which way round it runs
local function Area(points)
  local n, area = getn(points), 0
  for i = 1, n do
    local a, b = points[i], points[i == n and 1 or i + 1]
    area = area + a[1] * b[2] - b[1] * a[2]
  end
  return area
end

-- take a waypoint out of the loop, or put it back in
local function Toggle(p)
  if route.plan and route.plan.raw then
    Print("Still planning. Try again in a moment.")
    return
  end
  if not p.off and getn(route.points) <= 1 then
    Print("Can't remove the last waypoint, use |cff33ffcc/pfr stop|r instead.")
    return
  end

  local target, follow = route.points[route.cur], route.points[Wrap(route.cur + 1)]
  local area = Area(route.points)

  p.off = not p.off or nil

  -- keep walking the same way round
  -- a loop planned by sight keeps its order: all is in that order
  local points = Active(route.all)
  if not route.sight then
    points = Tour(points)
  end
  if area * Area(points) < 0 then
    ReverseList(points)
  end

  -- keep heading for the same waypoint, or the one after it if it was removed
  local cur
  for id, q in ipairs(points) do
    if q == target or (not cur and q == follow) then
      cur = id
    end
  end

  -- the new loop may start anywhere: rotate it so the target keeps its number
  cur = cur or 1
  local n, want = getn(points), min(route.cur, getn(points))
  local rotated = {}
  for i = 1, n do
    rotated[i] = points[modulo(i - 1 + cur - want, n) + 1]
  end

  route.points = rotated
  route.cur = want
  router.redraw, router.miniredraw = true, true
  route.guide = nil
  local plan = route.plan
  if plan and plan.stage ~= "measure" and plan.stage ~= "connect" then
    -- walking distances are known: only the order and new legs are missing
    pfQuestRouterTerrain.Reorder(plan, route.sight and rotated or nil)
  end

  Debug(
    format(
      "route re-planned, heading for waypoint %d/%d (%s)",
      want,
      n,
      rotated[want] == target and "same target as before" or "target was removed, taking the one after it"
    )
  )
  local note = p.off and "Waypoint removed" or "Waypoint added"
  if plan then
    route.note = note -- reported once the new loop is planned
  else
    Report(note)
  end
end

local function IndexOf(p)
  for id, q in ipairs(route.points) do
    if q == p then
      return id
    end
  end
end

-- flip the loop but keep heading for waypoint p
local function FlipKeeping(p)
  ReverseList(route.points)
  route.cur = IndexOf(p) or route.cur
  router.redraw, router.miniredraw = true, true
end

-- after a map click, walk on away from where you are now: the waypoint
-- after the clicked one should be the farther of its two neighbours
local function AutoDirection(p)
  local n = getn(route.points)
  if n < 3 then return end
  local px, py = PlayerPos(route.zone)
  if not px then return end
  local id = IndexOf(p)
  local nextp = route.points[Wrap(id + 1)]
  local prevp = route.points[Wrap(id - 1)]
  if Dist(px, py, nextp[1], nextp[2]) < Dist(px, py, prevp[1], prevp[2]) then
    FlipKeeping(p)
    Debug("direction flipped so the loop continues away from you")
  end
end

-- flip: true = Shift-click, take the other direction than the automatic one
local function SetTarget(p, flip)
  local id = IndexOf(p)
  if not id then return end
  route.cur = id
  if pfQuestRouter_data.autodir ~= false then
    AutoDirection(p)
  end
  if flip then
    FlipKeeping(p)
  end
  router.redraw, router.miniredraw = true, true
  Debug(format("map click, heading for waypoint %d/%d", route.cur, getn(route.points)))
end

-- the plan is ready: take over its order, keep the target and the direction
local function UsePlan()
  local plan = route.plan
  if plan.failed then
    StartPlan(nil, true)
    return
  end
  local target = route.points[route.cur]
  local area = Area(route.points)
  local points = {}
  for id, p in ipairs(plan.tour) do
    points[id] = p
  end
  if not plan.order and area * Area(points) < 0 then
    ReverseList(points)
  end
  route.points = points
  if plan.new then
    -- new waypoints: go on with the closest one
    plan.new = nil
    route.all, route.sight = plan.all, true
    router.visited = nil
    local px, py = PlayerPos(route.zone)
    route.cur = px and Nearest(points, px, py) or Nearest(points, target[1], target[2])
  else
    route.cur = IndexOf(target) or 1
  end
  router.redraw, router.miniredraw = true, true
  Report(route.note or "Route planned around the mountains")
  route.note = nil
end

-- a loop planned by sight only works on its own line: lead back to the closest
-- point of the leg to the target, and along the leg from there
local function Rejoin(plan, guide, px, py)
  local n = getn(route.points)
  local from, target = route.points[Wrap(route.cur - 1)], guide.target
  local leg = n > 1 and pfQuestRouterTerrain.Leg(plan, from, target)
  if not leg then
    return
  end

  -- legs are stored one way round
  local path, count = {}, getn(leg)
  local back = leg[1] ~= from[1] or leg[2] ~= from[2]
  for i = 1, count - 1, 2 do
    local k = back and count - i or i
    insert(path, leg[k])
    insert(path, leg[k + 1])
  end

  local best, bestdist, jx, jy
  for i = 1, count - 3, 2 do
    local ax, ay = path[i], path[i + 1]
    local dx, dy = (path[i + 2] - ax) * 1.5, path[i + 3] - ay
    local len = dx * dx + dy * dy
    local t = len > 0 and max(0, min(1, ((px - ax) * 1.5 * dx + (py - ay) * dy) / len)) or 0
    local x, y = ax + (path[i + 2] - ax) * t, ay + (path[i + 3] - ay) * t
    local d = Dist(px, py, x, y)
    if not bestdist or d <= bestdist then
      best, bestdist, jx, jy = i, d, x, y
    end
  end
  if bestdist < 0.8 then
    guide.path = path
    return
  end
  local cell = pfQuestRouterTerrain.Snap(plan.grid, jx, jy)
  if cell then
    guide.cell, guide.jx, guide.jy, guide.after = cell, jx, jy, {}
    for i = best + 2, count do
      insert(guide.after, path[i])
    end
  end
end

-- the way from the player to the target, for the arrow. Found again for a new
-- target, and after straying from it.
local function Guide(px, py)
  local plan, target = route.plan, route.points[route.cur]
  if not plan or plan.stage ~= "done" then
    return nil
  end

  local guide = route.guide
  if guide and guide.target ~= target then
    guide = nil
    route.guide = nil
  end
  if guide and guide.search then
    local _, done = pfQuestRouterTerrain.Run(guide.search, PLAN_BUDGET)
    if done then
      guide.path = pfQuestRouterTerrain.Path(guide.search, guide.cell, guide.x, guide.y, guide.jx, guide.jy)
      if guide.path and guide.after then
        for _, v in ipairs(guide.after) do
          insert(guide.path, v)
        end
      end
      guide.search = nil
    end
  end

  if guide and guide.path then
    -- head for the corner after the closest stretch of the path
    local path, best, bestdist = guide.path, 1, nil
    for i = 1, getn(path) - 3, 2 do
      local ax, ay = path[i], path[i + 1]
      local dx, dy = (path[i + 2] - ax) * 1.5, path[i + 3] - ay
      local vx, vy = (px - ax) * 1.5, py - ay
      local len = dx * dx + dy * dy
      local t = len > 0 and max(0, min(1, (vx * dx + vy * dy) / len)) or 0
      local ex, ey = vx - dx * t, vy - dy * t
      local d = ex * ex + ey * ey
      if not bestdist or d <= bestdist then
        best, bestdist = i, d
      end
    end
    local i = best + 2
    -- close to a corner: look at the next one already
    if i < getn(path) - 1 and Dist(px, py, path[i], path[i + 1]) < 0.35 then
      i = i + 2
    end
    local rest = Dist(px, py, path[i], path[i + 1])
    for k = i, getn(path) - 3, 2 do
      rest = rest + Dist(path[k], path[k + 1], path[k + 2], path[k + 3])
    end
    guide.lost = bestdist > 0.8 * 0.8
    guide.tx, guide.ty, guide.rest = path[i], path[i + 1], rest
  end

  if not guide or (not guide.search and guide.lost and guide.time + 2 < GetTime()) then
    local from = pfQuestRouterTerrain.Snap(plan.grid, px, py)
    local cell = plan.cell[target]
    local fresh = { target = target, cell = cell, x = px, y = py, jx = target[1], jy = target[2], time = GetTime() }
    if route.sight then
      Rejoin(plan, fresh, px, py)
      cell = fresh.cell
    end
    if from and cell and not fresh.path then
      fresh.search = pfQuestRouterTerrain.Start(plan.grid, from, { [cell] = true }, 1)
    end
    -- keep showing the old way until the new one is there
    if guide then
      fresh.tx, fresh.ty, fresh.rest = guide.tx, guide.ty, guide.rest
    end
    route.guide = fresh
    guide = fresh
  end
  return guide.tx and guide or nil
end

-- waypoint progress
router:SetScript("OnUpdate", function()
  if not route then
    return
  end

  if route.plan and route.plan.stage ~= "done" and pfQuestRouterTerrain.Work(route.plan, route.plan.raw and SIGHT_BUDGET or PLAN_BUDGET) then
    UsePlan()
  end

  if (this.tick or 0) > GetTime() then
    return
  end
  this.tick = GetTime() + 0.1

  local px, py = PlayerPos(route.zone)
  if not px then
    if this.valid then
      local x, y = GetPlayerMapPosition("player")
      local reason = "no player position on this map"
      if x ~= 0 or y ~= 0 then
        reason = "map shows zone " .. tostring(CurrentMap()) .. ", route is in " .. tostring(route.zone)
      end
      Debug("paused, arrow back to pfQuest (" .. reason .. ")")
    end
    this.valid = nil
    return
  end

  if not this.valid then
    Debug(format("following route, heading for waypoint %d/%d", route.cur, getn(route.points)))
  end

  -- advance on arrival only. Coming near a waypoint, or near a later one on
  -- the way, never skips ahead: spawns need time to come back, so the loop
  -- is walked strictly in order.
  local p = route.points[route.cur]
  local reached, d, unit = Arrived(route.zone, px, py, p)
  if reached then
    local from = route.cur
    route.cur = Wrap(route.cur + 1)
    this.visited = p
    this.redraw, this.miniredraw = true, true

    local q = route.points[route.cur]
    Debug(
      format(
        "waypoint %d reached (%.1f %s) -> %d/%d, %.1f away",
        from,
        d,
        unit,
        route.cur,
        getn(route.points),
        Dist(px, py, q[1], q[2])
      )
    )
  end

  this.valid = true

  -- while dead the arrow belongs to pfQuest (corpse arrow, or hidden when it
  -- has nothing to show); forcing it visible here would fight pfQuest hiding
  -- it again and make it flicker until the spirit is released
  if not pfQuest.route.arrow:IsShown() and not UnitIsDead("player") and not UnitIsGhost("player") then
    pfQuest.route.arrow:Show()
  end
end)

-- routes are session-only, like /db search results; drop ones saved by
-- earlier versions
router:RegisterEvent("VARIABLES_LOADED")
router:SetScript("OnEvent", function()
  pfQuestRouter_data.route = nil
end)

-- arrow: take over pfQuest's arrow while a route is being followed
local arrow = pfQuest.route.arrow
local original = arrow:GetScript("OnUpdate")
local owned, lasttext, lastdist

arrow:SetScript("OnUpdate", function()
  if not route or not router.valid or UnitIsDead("player") or UnitIsGhost("player") then
    if owned then
      -- hand the arrow back and make pfQuest rewrite its texts
      owned, lasttext, lastdist = nil, nil, nil
      Debug(
        "arrow handed back to pfQuest ("
          .. (not route and "route stopped" or not router.valid and "route paused" or "dead")
          .. ")"
      )
      this.distance.number = nil
      pfMap.queue_update = GetTime()
    end
    -- the arrow may have been hidden for the route: pfQuest gets it back visible
    if this.routeHidden then
      this.routeHidden = nil
      this:SetAlpha(1)
    end
    if original then
      original()
    end
    return
  end

  local x, y = GetPlayerMapPosition("player")
  if x == 0 and y == 0 then
    return
  end

  local target = route.points[route.cur]
  local tx, ty, rest = target[1], target[2], nil
  local guide = not pfQuestRouter_data.line and pfQuestRouter_data.arrow ~= false and Guide(x * 100, y * 100)
  if guide then
    tx, ty, rest = guide.tx, guide.ty, guide.rest
  end
  local dx, dy = (tx - x * 100) * 1.5, ty - y * 100
  local angle = math.atan2(-dx, -dy) - pfQuestCompat.GetPlayerFacing()

  local perc = abs((pi - abs(angle)) / pi)
  local r, g, b = pfUI.api.GetColorGradient(floor(perc * 100) / 100)
  local cell = modulo(floor(angle / (pi * 2) * 108 + 0.5), 108)
  local column, row = modulo(cell, 9), floor(cell / 9)

  this.model:SetTexCoord((column * 56) / 512, ((column + 1) * 56) / 512, (row * 42) / 512, ((row + 1) * 42) / 512)
  this.model:SetVertexColor(r, g, b)
  this.model:SetAlpha(1)
  this.texture:SetAlpha(0)

  local text = route.cur .. "/" .. getn(route.points)
  if text ~= lasttext or not owned then
    this.title:SetText("|cff33ffcc" .. route.name .. "|r")
    this.description:SetText("|cffffffffWaypoint " .. text .. "|r")
    lasttext = text
  end

  local distance = floor((rest or sqrt(dx * dx + dy * dy)) * 10) / 10
  if distance ~= lastdist or not owned then
    this.distance:SetText("|cffaaaaaa" .. pfQuest_Loc["Distance"] .. ": " .. format("%.1f", distance))
    lastdist = distance
  end

  -- /pfr arrow: hide the arrow while a route runs (alpha only, so this
  -- handler keeps running and can hand the arrow back later)
  if pfQuestRouter_data.arrow == false or pfQuestRouter_data.line then
    if not this.routeHidden then
      this.routeHidden = true
      this:SetAlpha(0)
    end
  elseif this.routeHidden then
    this.routeHidden = nil
    this:SetAlpha(1)
  end

  owned = true
end)

-- worldmap: draw the loop
local overlay = CreateFrame("Frame", "pfQuestRouterOverlay", WorldMapButton)
overlay:SetAllPoints(WorldMapButton)
overlay:SetFrameLevel(113)

local dots, used = {}, 0

local function Dot(x, y, size, r, g, b, a)
  used = used + 1
  local tex = dots[used]
  if not tex then
    tex = overlay:CreateTexture(nil, "OVERLAY")
    tex:SetTexture(pfQuestConfig.path .. "\\img\\route")
    dots[used] = tex
  end

  tex:SetWidth(size)
  tex:SetHeight(size)
  tex:SetVertexColor(r, g, b, a)
  tex:ClearAllPoints()
  tex:SetPoint("CENTER", WorldMapButton, "TOPLEFT", x / 100 * WorldMapButton:GetWidth(), -y / 100 * WorldMapButton:GetHeight())
  tex:Show()
end

-- waypoint markers are buttons: right-click takes a waypoint out of the loop
-- (the marker stays, so it can be right-clicked back in), left-click heads
-- for it next
local markers, usedmarkers = {}, 0

local function MarkerEnter()
  local p = this.point
  local tooltip = WorldMapTooltip or GameTooltip
  tooltip:SetOwner(this, "ANCHOR_RIGHT")
  tooltip:SetText(route and route.name or "", 0.2, 1, 0.8)
  if p.off then
    tooltip:AddLine("Removed from route", 1, 0.3, 0.3)
    tooltip:AddLine("Right-click: add back", 1, 1, 1)
  else
    tooltip:AddLine("Waypoint " .. (p.order or "?") .. "/" .. (route and getn(route.points) or "?"), 1, 1, 1)
    tooltip:AddLine("Left-click: go here next", 1, 1, 1)
    tooltip:AddLine("Shift-left-click: go here, other direction", 1, 1, 1)
    tooltip:AddLine("Right-click: remove from route", 1, 1, 1)
  end
  tooltip:Show()
end

local function MarkerLeave()
  local tooltip = WorldMapTooltip or GameTooltip
  tooltip:Hide()
end

local function MarkerClick()
  if not route then
    return
  end

  if arg1 == "RightButton" then
    Toggle(this.point)
  elseif not this.point.off then
    SetTarget(this.point, IsShiftKeyDown())
  end
end

local function Marker(p, size, r, g, b, a)
  usedmarkers = usedmarkers + 1
  local marker = markers[usedmarkers]
  if not marker then
    marker = CreateFrame("Button", nil, overlay)
    marker:SetFrameLevel(overlay:GetFrameLevel() + 1)
    marker:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    marker:SetScript("OnClick", MarkerClick)
    marker:SetScript("OnEnter", MarkerEnter)
    marker:SetScript("OnLeave", MarkerLeave)
    marker.tex = marker:CreateTexture(nil, "OVERLAY")
    marker.tex:SetTexture(pfQuestConfig.path .. "\\img\\route")
    marker.tex:SetAllPoints(marker)
    markers[usedmarkers] = marker
  end

  marker.point = p
  marker:SetWidth(size)
  marker:SetHeight(size)
  marker.tex:SetVertexColor(r, g, b, a)
  marker:ClearAllPoints()
  marker:SetPoint(
    "CENTER",
    WorldMapButton,
    "TOPLEFT",
    p[1] / 100 * WorldMapButton:GetWidth(),
    -p[2] / 100 * WorldMapButton:GetHeight()
  )
  marker:Show()
end

-- corners of the leg between two waypoints: the planned path, or straight
local function LegOf(a, b)
  local leg = route.plan and route.plan.stage == "done" and pfQuestRouterTerrain.Leg(route.plan, a, b)
  return leg or nil, leg and getn(leg) / 2 or 2
end

local function LegCorner(leg, k, a, b)
  if leg then
    return leg[k * 2 - 1], leg[k * 2]
  elseif k == 1 then
    return a[1], a[2]
  end
  return b[1], b[2]
end

local function Draw()
  used, usedmarkers = 0, 0

  if route and CurrentMap() == route.zone then
    local points, n = route.points, getn(route.points)
    for i = 1, n do
      local a, b = points[i], points[i == n and 1 or i + 1]
      -- the leg leading to the current waypoint is highlighted, except in
      -- line mode, which shows the loop alone
      local hl = not pfQuestRouter_data.line and (i == n and 1 or i + 1) == route.cur
      a.order = i

      if n > 1 then
        -- one dot per map unit along the leg, corners included
        local leg, corners = LegOf(a, b)
        local left = 1
        for k = 1, corners - 1 do
          local ax, ay = LegCorner(leg, k, a, b)
          local bx, by = LegCorner(leg, k + 1, a, b)
          local len = Dist(ax, ay, bx, by)
          while left < len do
            local x, y = ax + (bx - ax) * left / len, ay + (by - ay) * left / len
            if Dist(x, y, a[1], a[2]) > 0.6 and Dist(x, y, b[1], b[2]) > 0.6 then
              if hl then
                Dot(x, y, 4, 1, 0.8, 0.4, 1)
              else
                Dot(x, y, 4, 0.2, 1, 0.8, 0.8)
              end
            end
            left = left + 1
          end
          left = left - len
        end
      end
    end

    local target = points[route.cur]
    for _, p in ipairs(route.all) do
      if p.off then
        Marker(p, 10, 1, 0.2, 0.2, 0.8)
      elseif p == target and not pfQuestRouter_data.line then
        Marker(p, 14, 1, 0.8, 0.2, 1)
      else
        Marker(p, 10, 0.2, 1, 0.8, 1)
      end
    end
  end

  for i = used + 1, getn(dots) do
    dots[i]:Hide()
  end
  for i = usedmarkers + 1, getn(markers) do
    markers[i]:Hide()
  end
end

-- only runs while the worldmap is visible
overlay:SetScript("OnUpdate", function()
  local zone, width = CurrentMap(), WorldMapButton:GetWidth()
  if not router.redraw and zone == this.zone and width == this.width then
    return
  end

  router.redraw = nil
  this.zone, this.width = zone, width
  Draw()
end)

-- minimap: draw the part of the loop that is in view
local minimap = CreateFrame("Frame", "pfQuestRouterMinimap", pfMap.drawlayer)
minimap:SetAllPoints(pfMap.drawlayer)
minimap:SetFrameLevel(pfMap.drawlayer:GetFrameLevel() + 1)

local MINIMAP_SPACING = 6 -- pixels between two dots of a leg

local mdots, mused = {}, 0

local function MiniDot(x, y, size, r, g, b, a)
  mused = mused + 1
  local tex = mdots[mused]
  if not tex then
    tex = minimap:CreateTexture(nil, "OVERLAY")
    tex:SetTexture(pfQuestConfig.path .. "\\img\\route")
    mdots[mused] = tex
  end

  tex:SetWidth(size)
  tex:SetHeight(size)
  tex:SetVertexColor(r, g, b, a)
  tex:ClearAllPoints()
  tex:SetPoint("CENTER", minimap, "CENTER", x, -y)
  tex:Show()
end

-- x, y: pixel offset from the minimap center; square minimaps come with pfUI
local function MiniVisible(x, y, pad, w, h, square)
  if square then
    return abs(x) + pad < w / 2 and abs(y) + pad < h / 2
  end
  return sqrt(x * x + y * y) + pad < w / 2
end

-- dotted ring instead of a filled dot, so pfQuest's own markers (e.g. the
-- yellow "respawned" dot) stay visible in the middle
local function MiniRing(cx, cy, radius, dotsize, r, g, b, a, w, h, square)
  local count = max(8, min(36, floor(2 * pi * radius / 4)))
  for i = 1, count do
    local t = (i - 1) / count * 2 * pi
    local x, y = cx + radius * math.cos(t), cy + radius * math.sin(t)
    if MiniVisible(x, y, 1, w, h, square) then
      MiniDot(x, y, dotsize, r, g, b, a)
    end
  end
end

local function DrawMini()
  mused = 0

  local px, py, sizes
  if route and pfQuestRouter_data.minimap ~= false and pfMap:GetMapIDByName(GetRealZoneText()) == route.zone then
    px, py = PlayerPos(route.zone)
    sizes = pfMap.minimap_sizes[route.zone]
  end

  if px and sizes and pfMap:HasMinimap(route.zone) then
    local layer = pfMap.drawlayer
    local zoom = pfMap.minimap_zoom[pfMap.minimap_indoor()][layer:GetZoom()]
    local w, h = layer:GetWidth(), layer:GetHeight()
    -- pixels per map unit
    local xdraw, ydraw = w / (zoom / sizes[1]) / 100, h / (zoom / sizes[2]) / 100
    local square = pfUI.minimap
    -- MinimapHUD can turn the minimap round while it is active
    if MinimapHUD_IsActive and MinimapHUD_IsActive() and MinimapHUD_DB then
      square = not MinimapHUD_DB.round
    end
    local reach = sqrt(w * w + h * h) / 2
    -- pixels per yard (zoom = yards across the minimap); the current target's
    -- ring shows the real arrival range, other waypoints get a small ring
    local ppy = w / zoom
    local line = pfQuestRouter_data.line
    local targetRing = max(6, ArrivalYards() * ppy)
    local otherRing = line and 0 or 5

    local points, n = route.points, getn(route.points)
    for i = 1, n do
      local a, b = points[i], points[i == n and 1 or i + 1]
      local ax, ay = (a[1] - px) * xdraw, (a[2] - py) * ydraw
      local bx, by = (b[1] - px) * xdraw, (b[2] - py) * ydraw
      -- the leg leading to the current waypoint is highlighted
      local nb = (i == n and 1 or i + 1)
      local hl = not line and nb == route.cur
      -- leave the inside of both end rings empty
      local ra = (i == route.cur) and targetRing or otherRing
      local rb = (nb == route.cur) and targetRing or otherRing

      local leg, corners = LegOf(a, b)
      local x1, y1 = ax, ay
      local offset = MINIMAP_SPACING -- pixels to the next dot, carried over corners
      for k = 2, corners do
        local mx, my = LegCorner(leg, k, a, b)
        if leg and leg[1] ~= a[1] then
          -- stored for the other direction: walk it backwards
          mx, my = LegCorner(leg, corners + 1 - k, a, b)
        end
        local x2, y2 = (mx - px) * xdraw, (my - py) * ydraw
        local dx, dy = x2 - x1, y2 - y1
        local len = sqrt(dx * dx + dy * dy)
        if len > 0 then
          -- only walk the stretch that can be in view: around its closest
          -- approach to the player
          local nearest = -(x1 * dx + y1 * dy) / len
          local first = max(0, ceil((nearest - reach - offset) / MINIMAP_SPACING))
          local at = offset + first * MINIMAP_SPACING
          local last = min(len, nearest + reach)
          while at < last do
            local x, y = x1 + dx * at / len, y1 + dy * at / len
            if
              MiniVisible(x, y, 2, w, h, square)
              and (x - ax) * (x - ax) + (y - ay) * (y - ay) > ra * ra
              and (x - bx) * (x - bx) + (y - by) * (y - by) > rb * rb
            then
              if hl then
                MiniDot(x, y, 3, 1, 0.8, 0.4, 1)
              else
                MiniDot(x, y, 3, 0.2, 1, 0.8, 0.8)
              end
            end
            at = at + MINIMAP_SPACING
          end
          offset = offset + ceil((len - offset) / MINIMAP_SPACING) * MINIMAP_SPACING - len
          if offset <= 0 then
            offset = offset + MINIMAP_SPACING
          end
        end
        x1, y1 = x2, y2
      end

      if i == route.cur then
        -- the arrival ring stays in line mode: it shows where the waypoint counts
        MiniRing(ax, ay, targetRing, 3, 1, 0.8, 0.2, 1, w, h, square)
      elseif line then
        -- line mode: no small rings on the other waypoints
      elseif MiniVisible(ax, ay, otherRing, w, h, square) then
        MiniRing(ax, ay, otherRing, 2, 0.2, 1, 0.8, 0.9, w, h, square)
      end
    end
  end

  for i = mused + 1, getn(mdots) do
    mdots[i]:Hide()
  end
end

minimap:SetScript("OnUpdate", function()
  if not route then
    if mused > 0 then
      DrawMini()
    end
    return
  end

  if (this.throttle or 0) > GetTime() then
    return
  end
  this.throttle = GetTime() + 0.05

  -- redraw on movement, zoom and route changes, and once per second anyway
  local x, y = GetPlayerMapPosition("player")
  local zoom = pfMap.drawlayer:GetZoom()
  if
    not router.miniredraw
    and x == this.x
    and y == this.y
    and zoom == this.zoom
    and (this.tick or 0) > GetTime()
  then
    return
  end

  router.miniredraw = nil
  this.tick = GetTime() + 1
  this.x, this.y, this.zoom = x, y, zoom
  DrawMini()
end)

-- interface for gui.lua
router.Start = function()
  StartFromMap()
end
router.Stop = function()
  if route then
    Stop()
    Print("Route removed.")
  end
end
router.Reverse = function()
  if route then
    Reverse()
  end
end
router.Save, router.Load, router.Delete = Save, Load, Delete
router.Active = function()
  return route and route.name, route and Summary()
end

BINDING_HEADER_PFQUESTROUTER = "pfQuest Router"
BINDING_NAME_PFQUESTROUTER_REVERSE = "Reverse route direction"
BINDING_NAME_PFQUESTROUTER_NEXT = "Skip to next waypoint"
function pfQuestRouter_KeyReverse()
  if route then Reverse() end
end
function pfQuestRouter_KeyNext()
  if route then Step(1) end
end

SLASH_PFQUESTROUTER1, SLASH_PFQUESTROUTER2 = "/pfr", "/router"
SlashCmdList["PFQUESTROUTER"] = function(input)
  input = string.gsub(input or "", "^%s*(.-)%s*$", "%1")
  local _, _, cmd, rest = strfind(input, "^(%S*)%s*(.-)$")
  cmd = strlower(cmd or "")

  if cmd == "" and pfQuestRouterGUI then
    if pfQuestRouterGUI:IsShown() then
      pfQuestRouterGUI:Hide()
    else
      pfQuestRouterGUI:Show()
    end
    return
  end

  if cmd == "" or cmd == "help" then
    Print("grind routes from database spawn points")
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ffcc/pfr|cffffffff |cffcccccc - Open or close the route window")
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ffcc/pfr|cffffffff start |cffcccccc - Route over the |cff33ffcc/db|cffcccccc search results on the current map")
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ffcc/pfr|cffffffff <name> |cffcccccc - Search a unit or object by exact name and route it")
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ffcc/pfr|cffffffff stop |cffcccccc - Remove the route")
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ffcc/pfr|cffffffff next|cffcccccc / |cffffffffprev |cffcccccc - Skip to the next / previous waypoint")
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ffcc/pfr|cffffffff reverse |cffcccccc - Walk the loop in the other direction")
    DEFAULT_CHAT_FRAME:AddMessage(
      "|cff33ffcc/pfr|cffffffff radius <n> |cffcccccc - Merge spawns closer than <n> into one waypoint (current: " .. Radius() .. ")"
    )
    DEFAULT_CHAT_FRAME:AddMessage(
      "|cff33ffcc/pfr|cffffffff arrive <yards> |cffcccccc - How close you must get before moving to the next waypoint (current: " .. ArrivalYards() .. ")"
    )
    DEFAULT_CHAT_FRAME:AddMessage(
      "|cff33ffcc/pfr|cffffffff autodir |cffcccccc - After a map click, continue away from you (current: "
        .. (pfQuestRouter_data.autodir == false and "off" or "on")
        .. ")"
    )
    DEFAULT_CHAT_FRAME:AddMessage(
      "|cff33ffcc/pfr|cffffffff line |cffcccccc - Show only the loop and the arrival ring (current: "
        .. (pfQuestRouter_data.line and "on" or "off")
        .. ")"
    )
    DEFAULT_CHAT_FRAME:AddMessage(
      "|cff33ffcc/pfr|cffffffff arrow |cffcccccc - Show the arrow while you follow a route (current: "
        .. (pfQuestRouter_data.arrow == false and "off" or "on")
        .. ")"
    )
    DEFAULT_CHAT_FRAME:AddMessage(
      "|cff33ffcc/pfr|cffffffff terrain |cffcccccc - Plan routes around mountains, where the zone supports it (current: "
        .. (pfQuestRouter_data.terrain == false and "off" or "on")
        .. ")"
    )
    DEFAULT_CHAT_FRAME:AddMessage(
      "|cff33ffcc/pfr|cffffffff sight <yards> |cffcccccc - Pass every spawn within this distance, 0 to walk up to all of them (current: "
        .. Sight() .. ")"
    )
    DEFAULT_CHAT_FRAME:AddMessage(
      "|cff33ffcc/pfr|cffffffff minimap |cffcccccc - Draw the route on the minimap (current: "
        .. (pfQuestRouter_data.minimap == false and "off" or "on")
        .. ")"
    )
    DEFAULT_CHAT_FRAME:AddMessage(
      "|cff33ffcc/pfr|cffffffff debug |cffcccccc - Explain waypoint changes in chat (current: "
        .. (pfQuestRouter_data.debug and "on" or "off")
        .. ")"
    )
    DEFAULT_CHAT_FRAME:AddMessage(
      "|cff33ffcc/pfr|cffffffff save|cffcccccc / |cffffffffload|cffcccccc / |cffffffffdelete <name> |cffcccccc - Manage saved routes"
    )
    if route then
      Print(format("active: |cffffcc00%s|r, waypoint %d/%d.", route.name, route.cur, getn(route.points)))
    end
    return
  end

  if cmd == "minimap" then
    -- nil means on, so the default needs no saved value
    if pfQuestRouter_data.minimap == false then
      pfQuestRouter_data.minimap = nil
    else
      pfQuestRouter_data.minimap = false
    end
    router.miniredraw = true
    Print("Minimap route " .. (pfQuestRouter_data.minimap == false and "|cffff3333OFF" or "|cff33ff33ON"))
    return
  end

  if cmd == "line" then
    pfQuestRouter_data.line = not pfQuestRouter_data.line or nil
    router.redraw, router.miniredraw = true, true
    Print("Line mode " .. (pfQuestRouter_data.line and "|cff33ff33ON|r: only the loop and the arrival ring" or "|cffff3333OFF"))
    return
  end

  if cmd == "terrain" then
    if pfQuestRouter_data.terrain == false then
      pfQuestRouter_data.terrain = nil
    else
      pfQuestRouter_data.terrain = false
    end
    Print("Routes around mountains " .. (pfQuestRouter_data.terrain ~= false and "|cff33ff33ON|r" or "|cffff3333OFF|r")
      .. ". Start the route again to see the difference.")
    return
  end

  if cmd == "arrow" then
    if pfQuestRouter_data.arrow == false then
      pfQuestRouter_data.arrow = nil
    else
      pfQuestRouter_data.arrow = false
    end
    Print("Arrow while following a route " .. (pfQuestRouter_data.arrow == false and "|cffff3333OFF" or "|cff33ff33ON"))
    return
  end

  if cmd == "autodir" then
    if pfQuestRouter_data.autodir == false then
      pfQuestRouter_data.autodir = nil
    else
      pfQuestRouter_data.autodir = false
    end
    Print("Auto direction after map clicks " .. (pfQuestRouter_data.autodir == false and "|cffff3333OFF" or "|cff33ff33ON"))
    return
  end

  if cmd == "debug" then
    pfQuestRouter_data.debug = not pfQuestRouter_data.debug or nil
    Print("Debug mode " .. (pfQuestRouter_data.debug and "|cff33ff33ON" or "|cffff3333OFF"))
    return
  end

  if cmd == "start" or cmd == "go" then
    StartFromMap()
    return
  end

  if cmd == "save" then
    Save(rest)
    return
  end

  if cmd == "load" or cmd == "delete" then
    if rest == "" then
      Print("Usage: |cff33ffcc/pfr " .. cmd .. " <name>|r")
    elseif cmd == "load" then
      Load(rest)
    else
      Delete(rest)
    end
    return
  end

  if cmd == "arrive" then
    local value = tonumber(rest)
    if not value or value <= 0 then
      Print("Usage: |cff33ffcc/pfr arrive <yards>|r (current: " .. ArrivalYards() .. ")")
      return
    end
    pfQuestRouter_data.arrive = value
    Print("Waypoints now count as reached within " .. value .. " yards.")
    return
  end

  if cmd == "sight" then
    local value = tonumber(rest)
    if not value or value < 0 or value > 200 then
      Print("Usage: |cff33ffcc/pfr sight <yards>|r, 0 to 200 (current: " .. Sight() .. ")")
      return
    end
    pfQuestRouter_data.sight = value ~= DEFAULT_SIGHT and value or nil
    Print(value > 0 and "Routes around mountains now pass every spawn within " .. value .. " yards."
      or "Routes around mountains now walk up to every spawn.")
    if route and Terrain(route.zone) then
      Build(route.name, route.zone, route.raw, true)
    end
    return
  end

  if cmd == "radius" then
    local value = tonumber(rest)
    if not value or value < 0 then
      Print("Usage: |cff33ffcc/pfr radius <n>|r (current: " .. Radius() .. ")")
      return
    end

    pfQuestRouter_data.radius = value
    Print("Radius set to " .. value .. ".")
    if route then
      Build(route.name, route.zone, route.raw, true)
    end
    return
  end

  if cmd == "stop" or cmd == "next" or cmd == "skip" or cmd == "prev" or cmd == "reverse" then
    if not route then
      Print("No active route.")
    elseif cmd == "stop" then
      Stop()
      Print("Route removed.")
    elseif cmd == "prev" then
      Step(-1)
    elseif cmd == "reverse" then
      Reverse()
    else
      Step(1)
    end
    return
  end

  StartFromSearch(input)
end
