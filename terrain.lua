-- pfQuest-Router terrain: walking distances and paths around mountains.
--
-- terrain\<zone>.lua holds a grid of the zone. Each cell stores whether you
-- can walk from it to the next cell east, south, south-east and south-west:
-- 0 no, 1 yes, 2 yes but steep, tight or through water. The grid comes from
-- the ground heights in the game's own map files. Buildings, fences and
-- caves are not in it.
--
-- Nothing here blocks the game: long searches run a limited number of cells
-- per frame (see Work).

pfQuestRouter_terrain = pfQuestRouter_terrain or {}

local floor, sqrt, abs = math.floor, math.sqrt, math.abs
local getn, insert = table.getn, table.insert
local strbyte, strsub, strlen, strfind = string.byte, string.sub, string.len, string.find

local T = {}
pfQuestRouterTerrain = T

-- code character -> value 0..80: from "#" upward, without the backslash
local VALUE, CHARS = {}, 81
do
  local value = 0
  for byte = 35, 125 do
    if byte ~= 92 and value < CHARS then
      VALUE[byte] = value
      value = value + 1
    end
  end
end

-- step costs per code value: 10 per cell straight, 14 diagonal, double if hard
local EAST, SOUTH, SEAST, SWEST = {}, {}, {}, {}
for value = 0, CHARS - 1 do
  local rest = value
  EAST[value] = (rest - floor(rest / 3) * 3) * 10
  rest = floor(rest / 3)
  SOUTH[value] = (rest - floor(rest / 3) * 3) * 10
  rest = floor(rest / 3)
  SEAST[value] = (rest - floor(rest / 3) * 3) * 14
  SWEST[value] = floor(rest / 3) * 14
end

-- grid ------------------------------------------------------------------------

local grids = {}

-- code[i]: walkable cell, inside[i]: cell belongs to the zone
function T.Grid(zone)
  local data = pfQuestRouter_terrain[zone]
  if not data then
    return nil
  end
  if grids[zone] then
    return grids[zone]
  end

  local grid = { data = data, w = data.w, h = data.h, code = {}, inside = {}, field = {} }
  local code, inside = grid.code, grid.inside
  for y = 1, data.h do
    local row, i, pos = data.rows[y], (y - 1) * data.w + 1, 1
    local len = strlen(row)
    while pos <= len do
      local byte, count = strbyte(row, pos), 1
      if byte == 126 then -- "~", length, character
        count = VALUE[strbyte(row, pos + 1)] + 4
        byte = strbyte(row, pos + 2)
        pos = pos + 2
      end
      if byte ~= 32 then
        local value = byte ~= 33 and VALUE[byte] or nil
        for k = i, i + count - 1 do
          inside[k] = true
          code[k] = value
        end
      end
      i, pos = i + count, pos + 1
    end
  end

  grids = { [zone] = grid } -- keep one zone in memory
  return grid
end

local function CellOf(grid, x, y)
  local d = grid.data
  local cx, cy = floor((x - d.x) / d.sx + 0.5), floor((y - d.y) / d.sy + 0.5)
  if cx < 0 or cy < 0 or cx >= grid.w or cy >= grid.h then
    return nil, cx, cy
  end
  return cy * grid.w + cx + 1, cx, cy
end

local function PositionOf(grid, cell)
  local d, cy = grid.data, floor((cell - 1) / grid.w)
  return d.x + (cell - 1 - cy * grid.w) * d.sx, d.y + cy * d.sy
end

-- closest cell within `reach` cells for which has[cell] is set
local function Closest(grid, has, x, y, reach)
  local cell, cx, cy = CellOf(grid, x, y)
  if cell and has[cell] then
    return cell
  end
  local best, bestdist
  for dy = -reach, reach do
    for dx = -reach, reach do
      local nx, ny = cx + dx, cy + dy
      if nx >= 0 and ny >= 0 and nx < grid.w and ny < grid.h then
        local i, d = ny * grid.w + nx + 1, dx * dx + dy * dy
        if has[i] and d <= reach * reach and (not bestdist or d < bestdist) then
          best, bestdist = i, d
        end
      end
    end
  end
  return best
end

-- walkable cell for a map position, up to 100 yards away
function T.Snap(grid, x, y)
  return Closest(grid, grid.code, x, y, 8)
end

-- does this map position belong to the zone? Zone maps show corners of the
-- neighbouring zones, and pfQuest lists the spawns there too.
function T.InZone(grid, x, y)
  return Closest(grid, grid.inside, x, y, 2) ~= nil
end

-- search -------------------------------------------------------------------------
-- Dijkstra with one list of cells per distance. Runs in slices.

-- targets[cell] = true for the cells to reach; stops after `count` of them.
-- source: a cell, or a list of cells. slot: which of the distance fields to
-- fill (1 if left out). keep: add this source to what the field holds already.
function T.Start(grid, source, targets, count, slot, keep)
  slot = slot or 1
  local field = grid.field[slot]
  if not field then
    field = { dist = {}, seen = {}, from = {}, run = 0 }
    grid.field[slot] = field
  end
  if not keep then
    field.run = field.run + 1
  end
  local sources = type(source) == "table" and source or { source }
  for _, cell in ipairs(sources) do
    field.dist[cell], field.seen[cell], field.from[cell] = 0, field.run, nil
  end
  return { grid = grid, field = field, run = field.run, targets = targets, left = count, d = 0, open = getn(sources), lists = { [0] = sources }, found = {} }
end

-- returns the unused part of the budget, and true when the search is over
function T.Run(search, budget)
  local grid, lists, targets, found = search.grid, search.lists, search.targets, search.found
  local field = search.field
  local code, dist, seen, from, run, w = grid.code, field.dist, field.seen, field.from, field.run, grid.w
  local d, open = search.d, search.open
  if search.run ~= run then
    return budget, true -- a newer search took over the grid
  end

  while open > 0 do
    if search.limit and d > search.limit then
      return budget, true
    end
    local list = lists[d]
    if list then
      for n = 1, getn(list) do
        local cell = list[n]
        open = open - 1
        if dist[cell] == d and seen[cell] == run then
          -- settle once: later copies of this cell have a larger distance
          if targets[cell] and not found[cell] then
            found[cell] = d
            search.left = search.left - 1
            if search.margin and not search.limit then
              search.limit = d * search.margin + 60
            end
          end
          budget = budget - 1

          local c, here = code[cell], nil
          for dir = 1, 8 do
            local to, cost
            if dir == 1 then to, cost = cell + 1, EAST[c]
            elseif dir == 2 then to, cost = cell + w, SOUTH[c]
            elseif dir == 3 then to, cost = cell + w + 1, SEAST[c]
            elseif dir == 4 then to, cost = cell + w - 1, SWEST[c]
            else
              if dir == 5 then to = cell - 1
              elseif dir == 6 then to = cell - w
              elseif dir == 7 then to = cell - w - 1
              else to = cell - w + 1 end
              here = code[to]
              if not here then cost = 0
              elseif dir == 5 then cost = EAST[here]
              elseif dir == 6 then cost = SOUTH[here]
              elseif dir == 7 then cost = SEAST[here]
              else cost = SWEST[here] end
            end
            if cost > 0 then
              local nd = d + cost
              if seen[to] ~= run or nd < dist[to] then
                seen[to], dist[to], from[to] = run, nd, cell
                local bucket = lists[nd]
                if not bucket then
                  bucket = {}
                  lists[nd] = bucket
                end
                insert(bucket, to)
                open = open + 1
              end
            end
          end
        end
      end
      lists[d] = nil
      if search.left <= 0 then
        return budget, true
      end
      if budget <= 0 then
        search.d, search.open = d + 1, open
        return budget, open <= 0
      end
    end
    d = d + 1
  end
  return budget, true
end

-- path ----------------------------------------------------------------------------

-- cost class of the step from cell by (dx, dy): 0 none, 1 easy, 2 hard
local function StepClass(grid, cell, dx, dy)
  local code, w = grid.code, grid.w
  if dy < 0 or (dy == 0 and dx < 0) then
    cell, dx, dy = cell + dy * w + dx, -dx, -dy
  end
  local c = code[cell]
  if not c then return 0 end
  if dy == 0 then return EAST[c] / 10 end
  if dx == 0 then return SOUTH[c] / 10 end
  return (dx > 0 and SEAST[c] or SWEST[c]) / 14
end

-- can you walk the straight line between two cells on easy ground?
local function Clear(grid, a, b)
  local w = grid.w
  local ay, by = floor((a - 1) / w), floor((b - 1) / w)
  local ax, bx = a - 1 - ay * w, b - 1 - by * w
  local dx, dy = bx - ax, by - ay
  local steps = math.max(abs(dx), abs(dy))
  if steps > 80 then return false end
  local x, y = ax, ay
  for n = 1, steps do
    local nx, ny = floor(ax + dx * n / steps + 0.5), floor(ay + dy * n / steps + 0.5)
    if StepClass(grid, y * w + x + 1, nx - x, ny - y) ~= 1 then
      return false
    end
    x, y = nx, ny
  end
  return true
end

-- cells from `cell` back to the source of a finished search
local function Chain(field, cell)
  local cells, from = {}, field.from
  while cell do
    insert(cells, cell)
    cell = from[cell]
  end
  return cells
end

-- cells from target to source, as { x1, y1, x2, y2, .. } in map units from
-- source to target, with corners only where the ground needs them
-- close: never cut a corner by more than this many cells
local function Corners(grid, cells, ax, ay, bx, by, close)
  local function Straight(from, to)
    if not Clear(grid, cells[from], cells[to]) then return false end
    if close then
      local w = grid.w
      local a, b = cells[from] - 1, cells[to] - 1
      local fy, ty = floor(a / w), floor(b / w)
      local fx, dx, dy = a - fy * w, b - ty * w - a + fy * w, ty - fy
      local len = sqrt(dx * dx + dy * dy)
      for k = to + 1, from - 1 do
        local c = cells[k] - 1
        local cy = floor(c / w)
        if abs(dx * (cy - fy) - dy * (c - cy * w - fx)) > close * len then return false end
      end
    end
    return true
  end
  local path, n = { ax, ay }, getn(cells)
  local anchor = n
  while anchor > 1 do
    local reach = anchor - 1
    local step = 16
    -- look far ahead first, in shrinking steps
    while step >= 1 do
      while reach - step >= 1 and Straight(anchor, reach - step) do
        reach = reach - step
      end
      step = floor(step / 2)
    end
    anchor = reach
    if anchor > 1 then
      local x, y = PositionOf(grid, cells[anchor])
      insert(path, x)
      insert(path, y)
    end
  end
  insert(path, bx)
  insert(path, by)
  return path
end

-- the way to `target` after a finished search
function T.Path(search, target, ax, ay, bx, by)
  local field = search.field
  if search.run ~= field.run or field.seen[target] ~= field.run then return nil end
  return Corners(search.grid, Chain(field, target), ax, ay, bx, by)
end

-- length of a path in yards
function T.Length(grid, path)
  local d, len = grid.data, 0
  for i = 3, getn(path), 2 do
    local dx, dy = (path[i] - path[i - 2]) / d.sx, (path[i + 1] - path[i - 1]) / d.sy
    len = len + sqrt(dx * dx + dy * dy)
  end
  return len * d.yards
end

-- planner ---------------------------------------------------------------------------
-- Measures the walk between waypoints, orders the loop by it and finds the
-- path of each leg. A plan is a list of small jobs, see Work.

local NEIGHBOURS = 10     -- waypoints to measure from each waypoint
local PASSES = 20

local function Key(plan, a, b)
  return plan.id[a] * 1000 + plan.id[b]
end

-- walking distance between two waypoints, in cell costs
function T.Walk(plan, a, b)
  return plan.walk[Key(plan, a, b)]
end

local function SetWalk(plan, a, b, d)
  local k = Key(plan, a, b)
  if not plan.walk[k] or d < plan.walk[k] then
    plan.walk[k] = d
    plan.walk[Key(plan, b, a)] = d
  end
end

-- all: every waypoint { x, y }, active(): the ones in the loop, order: loop to
-- keep as it is, or nil to find the shortest one
function T.Plan(grid, all, order)
  local plan = { grid = grid, all = all, order = order, id = {}, cell = {}, at = {}, walk = {}, legs = {}, stage = "measure", n = 1, reachable = 0 }
  for id, p in ipairs(all) do
    plan.id[p] = id
    local cell = T.Snap(grid, p[1], p[2])
    if cell then
      plan.cell[p] = cell
      plan.reachable = plan.reachable + 1
      plan.at[cell] = plan.at[cell] or {}
      insert(plan.at[cell], p)
    end
  end
  return plan
end

local function StraightCost(grid, a, b)
  local dx, dy = (a[1] - b[1]) / grid.data.sx, (a[2] - b[2]) / grid.data.sy
  return sqrt(dx * dx + dy * dy) * 15
end

local function Measure(plan, budget)
  local p = plan.all[plan.n]
  if not p then
    plan.stage, plan.n = "connect", 1
    return budget
  end
  if not plan.cell[p] then
    -- not on known ground (a cave, for example): straight lines, but dearer
    for _, q in ipairs(plan.all) do
      if q ~= p then SetWalk(plan, p, q, StraightCost(plan.grid, p, q)) end
    end
    plan.n = plan.n + 1
    return budget - 50
  end

  if not plan.search then
    -- the first search reaches every waypoint, so nothing stays unconnected
    plan.search = T.Start(plan.grid, plan.cell[p], plan.at, plan.linked and NEIGHBOURS or 100000)
  end
  local left, done = T.Run(plan.search, budget)
  if done then
    for cell, d in pairs(plan.search.found) do
      for _, q in ipairs(plan.at[cell]) do
        if q ~= p then SetWalk(plan, p, q, d) end
      end
    end
    plan.linked, plan.search, plan.n = true, nil, plan.n + 1
  end
  return left
end

-- distances that were not measured go over the waypoints in between
local function Connect(plan, budget)
  local all, walk = plan.all, plan.walk
  local n = getn(all)
  if plan.n > n then
    plan.stage, plan.n = "order", 1
    return budget
  end
  local k = plan.n
  for i = 1, n do
    local ik = i ~= k and walk[i * 1000 + k]
    if ik then
      for j = i + 1, n do
        local kj = walk[k * 1000 + j]
        if kj and j ~= k then
          local d, key = ik + kj, i * 1000 + j
          if not walk[key] or d < walk[key] then
            walk[key], walk[j * 1000 + i] = d, d
          end
        end
      end
    end
  end
  plan.n = k + 1
  return budget - n * n / 30
end

-- shortest loop: nearest neighbour first, then 2-opt and moving single points
local function Order(plan, budget)
  local function W(a, b)
    if a == b then return 0 end
    return plan.walk[plan.id[a] * 1000 + plan.id[b]] or StraightCost(plan.grid, a, b)
  end

  local tour = plan.tour
  if not tour then
    tour = plan.order
    if not tour then
      local used
      tour, used = {}, {}
      for _, p in ipairs(plan.all) do
        if not p.off then tour[1] = p; used[p] = true; break end
      end
      while tour[1] do
        local last, best, bestdist = tour[getn(tour)], nil, nil
        for _, p in ipairs(plan.all) do
          if not p.off and not used[p] then
            local d = W(last, p)
            if not bestdist or d < bestdist then best, bestdist = p, d end
          end
        end
        if not best then break end
        used[best] = true
        insert(tour, best)
      end
    else
      plan.pass = PASSES
    end
    plan.tour, plan.n, plan.pass = tour, 1, plan.pass or 1
    return budget - 400
  end

  local n, i = getn(tour), plan.n
  if n < 4 or plan.pass >= PASSES then
    plan.stage, plan.n = "legs", 1
    return budget
  end
  if i > n then
    if plan.improved then
      plan.pass, plan.n, plan.improved = plan.pass + 1, 1, nil
    else
      plan.pass = PASSES
    end
    return budget
  end

  -- 2-opt: turn a stretch of the loop around
  for j = i + 1, n do
    if not (i == 1 and j == n) then
      local a, b, c, d = tour[i], tour[i + 1], tour[j], tour[j == n and 1 or j + 1]
      if W(a, c) + W(b, d) - W(a, b) - W(c, d) < -0.01 then
        local lo, hi = i + 1, j
        while lo < hi do
          tour[lo], tour[hi] = tour[hi], tour[lo]
          lo, hi = lo + 1, hi - 1
        end
        plan.improved = true
      end
    end
  end

  -- move waypoint i to a better place in the loop
  local before, p, after = tour[i == 1 and n or i - 1], tour[i], tour[i == n and 1 or i + 1]
  local gain, best = W(before, p) + W(p, after) - W(before, after), nil
  if gain > 0.01 then
    for j = 1, n do
      local a, b = tour[j], tour[j == n and 1 or j + 1]
      if a ~= p and b ~= p then
        local cost = W(a, p) + W(p, b) - W(a, b)
        if cost < gain - 0.01 then gain, best = cost, a end
      end
    end
    if best then
      table.remove(tour, i)
      for j = 1, getn(tour) do
        if tour[j] == best then table.insert(tour, j + 1, p); break end
      end
      plan.improved = true
    end
  end

  plan.n = i + 1
  return budget - n / 2
end

local function Legs(plan, budget)
  local tour = plan.tour
  local n = getn(tour)
  local i = plan.n
  if i > n or n < 2 then
    plan.stage, plan.n = "done", 1
    return budget
  end
  local a, b = tour[i], tour[i == n and 1 or i + 1]
  local from, to = plan.cell[a], plan.cell[b]
  if T.Leg(plan, a, b) or not from or not to then
    plan.n = i + 1
    return budget - 1
  end
  if not plan.search then
    plan.search = T.Start(plan.grid, from, { [to] = true }, 1)
  end
  local left, done = T.Run(plan.search, budget)
  if done then
    local path = T.Path(plan.search, to, a[1], a[2], b[1], b[2])
    if path then
      plan.legs[a] = plan.legs[a] or {}
      plan.legs[a][b] = path
    end
    plan.search, plan.n = nil, i + 1
    left = left - 30
  end
  return left
end

-- path between two waypoints in either direction, or nil: straight line
function T.Leg(plan, a, b)
  return plan.legs[a] and plan.legs[a][b] or plan.legs[b] and plan.legs[b][a]
end

-- sight --------------------------------------------------------------------------------
-- A loop that passes every spawn within `sight` yards, instead of touching
-- them all. It starts with three stops far apart. Then the farthest spawn
-- that is not in sight yet gets a stop, where that costs the least, until
-- the loop sees everything. After that each stop is dropped or moved as long
-- as the loop gets shorter and nothing gets out of sight.

local NEARBY = 1.5        -- how much further to look than the nearest part of the loop
local WINDOW = 7          -- cells a stop moves in one go
local TRIMS = 2           -- rounds of dropping and moving
local MAX_SPAWNS = 700

-- raw: every spawn { x, y }. Returns nil when there is too little to plan.
function T.PlanSight(grid, raw, sight)
  local n = getn(raw)
  if n < 4 or n > MAX_SPAWNS then return nil end
  local plan = { grid = grid, all = {}, id = {}, cell = {}, at = {}, walk = {}, legs = {}, sight = sight / grid.data.yards, raw = raw, spawns = {}, near = {}, stops = {}, stage = "near", n = 1 }
  return plan
end

-- calls fn(cell) for every walkable cell from which the spawn is in sight
local function EachInSight(grid, spawn, fn)
  local reach, w, h, code = spawn.need, grid.w, grid.h, grid.code
  local x0, y0 = math.max(0, math.ceil(spawn.x - reach)), math.max(0, math.ceil(spawn.y - reach))
  local x1, y1 = math.min(w - 1, floor(spawn.x + reach)), math.min(h - 1, floor(spawn.y + reach))
  for y = y0, y1 do
    local dy = y - spawn.y
    for x = x0, x1 do
      local dx, cell = x - spawn.x, y * w + x + 1
      if code[cell] and dx * dx + dy * dy <= reach * reach then
        fn(cell)
      end
    end
  end
end

local function Near(plan, budget)
  local p = plan.raw[plan.n]
  if not p then
    plan.stage, plan.n = "span", 1
    return budget
  end
  local grid, id = plan.grid, plan.n
  local d = grid.data
  local spawn = { x = (p[1] - d.x) / d.sx, y = (p[2] - d.y) / d.sy, seen = 0 }
  spawn.cell = T.Snap(grid, p[1], p[2])
  plan.spawns[id] = spawn
  if spawn.cell then
    local cy = floor((spawn.cell - 1) / grid.w)
    local dx, dy = spawn.cell - 1 - cy * grid.w - spawn.x, cy - spawn.y
    -- a spawn on a ledge: come as close as the ground allows
    spawn.need = math.max(plan.sight, sqrt(dx * dx + dy * dy) + 0.1)
    local near = plan.near
    EachInSight(grid, spawn, function(cell)
      local list = near[cell]
      if list then insert(list, id) else near[cell] = { id } end
    end)
  end
  plan.n = id + 1
  return budget - 150
end

-- the way from a stop to the next one. cells: from the next stop back to it
local function AddLeg(plan, stop, cells, d)
  local near, spawns, sees, mark = plan.near, plan.spawns, {}, {}
  stop.changed = true
  for _, cell in ipairs(cells) do
    local list = near[cell]
    if list then
      for i = 1, getn(list) do
        local id = list[i]
        if not mark[id] then
          mark[id] = true
          insert(sees, id)
          spawns[id].seen = spawns[id].seen + 1
        end
      end
    end
  end
  stop.cells, stop.d, stop.sees = cells, d, sees
end

-- look: -1 the spawns lose sight of this leg, 1 they get it back
local function Look(plan, stop, look)
  for _, id in ipairs(stop.sees) do
    plan.spawns[id].seen = plan.spawns[id].seen + look
  end
end

local function Reversed(cells)
  local list, n = {}, getn(cells)
  for i = 1, n do list[i] = cells[n + 1 - i] end
  return list
end

-- three spawns far apart: the first loop
local function Span(plan, budget)
  local grid, spawns, n = plan.grid, plan.spawns, plan.n
  if not plan.search then
    local from
    if n == 1 then
      for _, s in ipairs(spawns) do
        if s.cell then from = s.cell; break end
      end
    elseif n < 4 then
      from = plan.stops[n - 1].cell
    else
      from = {}
      for _, stop in ipairs(plan.stops) do insert(from, stop.cell) end
    end
    if not from then
      plan.failed, plan.stage = true, "done"
      return budget
    end
    -- field 2: from the first stop, 3: from the second, 4: from all stops
    plan.search = T.Start(grid, from, {}, 1, n)
  end
  local left, done = T.Run(plan.search, budget)
  if not done then return left end
  plan.search = nil

  if n < 4 then
    local a, b = grid.field[n], n == 3 and grid.field[2]
    local best, far
    for _, s in ipairs(spawns) do
      if s.cell then
        if a.seen[s.cell] ~= a.run then
          s.cell = nil -- no way there on foot
        else
          local d = a.dist[s.cell]
          if b then d = math.min(d, b.dist[s.cell]) end
          if not best or d > far then best, far = s.cell, d end
        end
      end
    end
    if not best or far == 0 then
      plan.failed, plan.stage = true, "done"
      return left
    end
    insert(plan.stops, { cell = best })
  else
    local a, b, c = plan.stops[1], plan.stops[2], plan.stops[3]
    local fa, fb = grid.field[2], grid.field[3]
    AddLeg(plan, a, Chain(fa, b.cell), fa.dist[b.cell])
    AddLeg(plan, b, Chain(fb, c.cell), fb.dist[c.cell])
    AddLeg(plan, c, Reversed(Chain(fa, c.cell)), fa.dist[c.cell])
    plan.stage = "pick"
  end
  plan.n = n + 1
  return left
end

-- the farthest spawn that is not in sight gets the next stop
local function Pick(plan, budget)
  local grid, all = plan.grid, plan.grid.field[4]
  local best, far
  for _, s in ipairs(plan.spawns) do
    if s.cell and s.seen == 0 and (not best or all.dist[s.cell] > far) then
      best, far = s, all.dist[s.cell]
    end
  end
  if not best then
    plan.stage, plan.n, plan.pass = "trim", 1, 1
    return budget
  end

  local disc, targets = {}, {}
  EachInSight(grid, best, function(cell)
    if all.seen[cell] == all.run then insert(disc, cell) end
  end)
  -- search from there until it meets the loop, and a bit further
  for _, stop in ipairs(plan.stops) do
    for _, cell in ipairs(stop.cells) do targets[cell] = true end
  end
  plan.search = T.Start(grid, disc, targets, 100000, 1)
  plan.search.margin = NEARBY
  plan.stage = "reach"
  return budget - 300
end

local function StepCost(grid, from, to)
  local w = grid.w
  local fy, ty = floor((from - 1) / w), floor((to - 1) / w)
  local dx, dy = to - ty * w - from + fy * w, ty - fy
  return StepClass(grid, from, dx, dy) * (dx ~= 0 and dy ~= 0 and 14 or 10)
end

-- which leg is the cheapest to bend towards it? Leave the leg at one cell,
-- go in sight of the spawn, and come back to the leg at a later cell.
local function Reach(plan, budget)
  local grid, stops = plan.grid, plan.stops
  local left, done = T.Run(plan.search, budget)
  if not done then return left end
  local found, best = plan.search.found, nil
  for i, stop in ipairs(stops) do
    local cells, t, off, offat, offt = stop.cells, 0, nil, nil, nil
    for k = getn(cells), 1, -1 do
      local cell = cells[k]
      if k < getn(cells) then t = t + StepCost(grid, cells[k + 1], cell) end
      local e = found[cell]
      if e then
        if not off or e + t < off then off, offat, offt = e + t, k, t end
        local cost = off + e - t
        if not best or cost < best.cost then
          best = { cost = cost, i = i, off = offat, offt = offt, on = k, ont = t }
        end
      end
    end
  end
  local cells, field = stops[best.i].cells, plan.search.field
  best.to, best.back = Reversed(Chain(field, cells[best.off])), Chain(field, cells[best.on])
  best.da, best.db = found[cells[best.off]], found[cells[best.on]]
  plan.best = best
  local hop = best.back[getn(best.back)]
  plan.search = T.Start(grid, best.to[1], { [hop] = true }, 1, 2)
  plan.stage = "bend"
  return left - 200
end

-- put a stop there
local function Bend(plan, budget)
  local grid, stops, best = plan.grid, plan.stops, plan.best
  local left, done = T.Run(plan.search, budget)
  if not done then return left end
  if not best.added then
    local a, stop = stops[best.i], { cell = best.to[1] }
    local cells, back, to, on = a.cells, best.back, {}, {}
    local hop = Chain(grid.field[2], back[getn(back)])
    -- to the stop: the leg up to where it leaves it, and on from there
    for _, cell in ipairs(best.to) do insert(to, cell) end
    for k = best.off + 1, getn(cells) do insert(to, cells[k]) end
    -- from the stop: the hop inside sight, back to the leg, and its rest
    for k = 1, best.on do insert(on, cells[k]) end
    for k = 2, getn(back) do insert(on, back[k]) end
    for k = 2, getn(hop) do insert(on, hop[k]) end
    local rest = a.d - best.ont
    Look(plan, a, -1)
    AddLeg(plan, stop, on, rest + best.db + grid.field[2].dist[hop[1]])
    AddLeg(plan, a, to, best.offt + best.da)
    insert(stops, best.i + 1, stop)
    best.added = true
    plan.search = T.Start(grid, stop.cell, {}, 1, 4, true)
    return left - 100
  end
  plan.search, plan.stage = nil, "pick"
  return left
end

-- do these stretches see everything in `open`?
local function Sees(plan, open, count, one, two)
  local near, mark = plan.near, {}
  for k = 1, 2 do
    local field, cell = one, nil
    if k == 2 then field = two end
    cell = field and field[1]
    local from = field and field[2]
    while cell do
      local list = near[cell]
      if list then
        for i = 1, getn(list) do
          local id = list[i]
          if open[id] and not mark[id] then
            mark[id] = true
            count = count - 1
            if count == 0 then return true end
          end
        end
      end
      cell = from[cell]
    end
  end
  return count <= 0
end

-- drop or move one stop at a time
local function Trim(plan, budget)
  local grid, stops = plan.grid, plan.stops
  local n, i = getn(stops), plan.n
  local job = plan.job
  if not job then
    if i > n or n <= 3 then
      if n > 3 and plan.changed and plan.pass < TRIMS then
        plan.pass, plan.n, plan.changed = plan.pass + 1, 1, nil
      else
        plan.stage, plan.n = "corners", 1
      end
      return budget
    end
    local a, o, b = stops[i == 1 and n or i - 1], stops[i], stops[i == n and 1 or i + 1]
    if plan.pass > 1 and not a.changed and not o.changed then
      plan.n = i + 1
      return budget - 1
    end
    job = { a = a, o = o, b = b, open = {}, count = 0, cells = {}, targets = {}, side = 2 }
    -- what goes out of sight without the two legs of this stop?
    Look(plan, a, -1)
    Look(plan, o, -1)
    for k = 1, 2 do
      for _, id in ipairs(k == 1 and a.sees or o.sees) do
        if plan.spawns[id].seen == 0 and not job.open[id] then
          job.open[id] = true
          job.count = job.count + 1
        end
      end
    end
    local w, all = grid.w, grid.field[4]
    local cy = floor((o.cell - 1) / w)
    local cx = o.cell - 1 - cy * w
    for y = math.max(0, cy - WINDOW), math.min(grid.h - 1, cy + WINDOW) do
      for x = math.max(0, cx - WINDOW), math.min(w - 1, cx + WINDOW) do
        local cell = y * w + x + 1
        if grid.code[cell] and all.seen[cell] == all.run then
          insert(job.cells, cell)
          job.targets[cell] = true
        end
      end
    end
    job.want = getn(job.cells)
    if not job.targets[b.cell] then
      job.targets[b.cell] = true
      job.want = job.want + 1
    end
    if not job.targets[a.cell] then
      job.targets[a.cell] = true -- same count for the way back
      job.want = job.want + 1
    end
    plan.job = job
    return budget - 150
  end

  local a, o, b = job.a, job.o, job.b
  local fa, fb = grid.field[2], grid.field[3]
  if job.side then
    if not plan.search then
      plan.search = T.Start(grid, job.side == 2 and a.cell or b.cell, job.targets, job.want, job.side)
      plan.search.limit = a.d + o.d - (job.least or 0)
    end
    local left, done = T.Run(plan.search, budget)
    if not done then return left end
    local reached = plan.search.found
    plan.search = nil
    if job.side == 2 then
      if reached[b.cell] and Sees(plan, job.open, job.count, { b.cell, grid.field[2].from }) then
        AddLeg(plan, a, Chain(grid.field[2], b.cell), grid.field[2].dist[b.cell])
        table.remove(stops, i)
        plan.job, plan.changed = nil, true
        return left - 50
      end
      -- no use looking further than the way it is now
      job.first, job.least = reached, 1e9
      for _, cell in ipairs(job.cells) do
        local d = job.first[cell]
        if d and d < job.least then job.least = d end
      end
      job.side = 3
      return left
    end
    job.side = nil
    local now, list = a.d + o.d, {}
    fa, fb = grid.field[2], grid.field[3]
    for _, cell in ipairs(job.cells) do
      local d = job.first[cell] and reached[cell] and job.first[cell] + reached[cell]
      if d and d < now then insert(list, d * 1000000 + cell) end
    end
    table.sort(list)
    job.list, job.k = list, 1
    return left - 300
  end

  local packed = job.list[job.k]
  if not packed then
    Look(plan, a, 1)
    Look(plan, o, 1)
    o.changed = nil
    plan.job, plan.n = nil, i + 1
    return budget
  end
  local cell = packed - floor(packed / 1000000) * 1000000
  if Sees(plan, job.open, job.count, { cell, fa.from }, { cell, fb.from }) then
    o.cell = cell
    AddLeg(plan, a, Chain(fa, cell), fa.dist[cell])
    AddLeg(plan, o, Reversed(Chain(fb, cell)), fb.dist[cell])
    plan.job, plan.n, plan.changed = nil, i + 1, true
    return budget - 50
  end
  job.k = job.k + 1
  return budget - 25
end

-- turn the stops into waypoints with a drawn path in between
local function MakeCorners(plan, budget)
  local grid, stops, i = plan.grid, plan.stops, plan.n
  local n = getn(stops)
  if i == 1 then
    for _, stop in ipairs(stops) do
      local x, y = PositionOf(grid, stop.cell)
      stop.p = { x, y, 0 }
      plan.cell[stop.p] = stop.cell
    end
    -- each spawn counts for the stop you walk to when you first see it
    for k, stop in ipairs(stops) do
      local p = stops[k == n and 1 or k + 1].p
      for _, id in ipairs(stop.sees) do
        local s = plan.spawns[id]
        if not s.counted then
          s.counted = true
          p[3] = p[3] + 1
        end
      end
    end
  end
  -- first with straight lines wherever the ground allows. A line that takes a
  -- spawn out of sight follows the measured way more closely after all.
  if i <= 2 * n then
    local stop, close = stops[i > n and i - n or i], i > n and 0.8 or nil
    local a, b = stop.p, stops[i == n and 1 or i == 2 * n and 1 or (i > n and i - n or i) + 1].p
    plan.n = i + 1
    if close then
      local lost
      for _, id in ipairs(stop.sees) do
        if not plan.spawns[id].kept then lost = true end
      end
      if not lost then return budget - 5 end
    end
    local path = Corners(grid, stop.cells, a[1], a[2], b[1], b[2], close)
    plan.legs[a] = plan.legs[a] or {}
    plan.legs[a][b] = path
    local d = grid.data
    for _, id in ipairs(stop.sees) do
      local s = plan.spawns[id]
      for k = 1, getn(path) - 3, 2 do
        if s.kept then break end
        local x, y = (path[k] - d.x) / d.sx, (path[k + 1] - d.y) / d.sy
        local dx, dy = (path[k + 2] - d.x) / d.sx - x, (path[k + 3] - d.y) / d.sy - y
        local len = dx * dx + dy * dy
        local t = len > 0 and math.max(0, math.min(1, ((s.x - x) * dx + (s.y - y) * dy) / len)) or 0
        local ex, ey = x + dx * t - s.x, y + dy * t - s.y
        s.kept = ex * ex + ey * ey <= (s.need + 0.5) * (s.need + 0.5)
      end
    end
    return budget - 80
  end

  local tour, d = {}, grid.data
  for k, stop in ipairs(stops) do tour[k] = stop.p end
  -- spawns without a known way there (caves): stops of their own, in a
  -- straight line, close ones together
  local extra = {}
  for id, s in ipairs(plan.spawns) do
    if not s.counted then
      local p, joined = plan.raw[id], nil
      for _, e in ipairs(extra) do
        local dx, dy = (e[1] - p[1]) / d.sx, (e[2] - p[2]) / d.sy
        if sqrt(dx * dx + dy * dy) <= plan.sight then
          e[3], joined = e[3] + 1, true
          break
        end
      end
      if not joined then insert(extra, { p[1], p[2], 1 }) end
    end
  end
  local function Far(a, b)
    local dx, dy = (a[1] - b[1]) / d.sx, (a[2] - b[2]) / d.sy
    return sqrt(dx * dx + dy * dy)
  end
  for _, e in ipairs(extra) do
    local at, cost
    for k = 1, getn(tour) do
      local a, b = tour[k], tour[k == getn(tour) and 1 or k + 1]
      local c = Far(a, e) + Far(e, b) - Far(a, b)
      if not cost or c < cost then at, cost = k, c end
    end
    insert(tour, at + 1, e)
  end

  for id, p in ipairs(tour) do
    plan.all[id], plan.id[p] = p, id
    local cell = plan.cell[p]
    if cell then
      plan.at[cell] = plan.at[cell] or {}
      insert(plan.at[cell], p)
    end
  end
  plan.tour, plan.new = tour, true
  -- free what is not needed any more
  plan.spawns, plan.near, plan.stops, plan.raw, plan.best = nil, nil, nil, nil, nil
  grid.field = { grid.field[1] }
  plan.stage, plan.n = "done", 1
  return budget - 200
end

function T.SetLeg(plan, a, b, path)
  plan.legs[a] = plan.legs[a] or {}
  plan.legs[a][b] = path
end

local STAGES = {
  measure = Measure, connect = Connect, order = Order, legs = Legs,
  near = Near, span = Span, pick = Pick, reach = Reach, bend = Bend, trim = Trim, corners = MakeCorners,
}

-- work on a plan for one frame; budget: roughly the number of cells to visit.
-- Returns true when the plan is ready: plan.tour, T.Leg and T.Walk
function T.Work(plan, budget)
  while budget > 0 and plan.stage ~= "done" do
    budget = STAGES[plan.stage](plan, budget)
  end
  return plan.stage == "done"
end

-- a new loop order after waypoints were removed or added, distances are known
function T.Reorder(plan, order)
  plan.order, plan.tour, plan.pass, plan.improved, plan.search = order, nil, nil, nil, nil
  plan.stage, plan.n, plan.length = "order", 1, nil
end

function T.Free()
  grids = {}
end
