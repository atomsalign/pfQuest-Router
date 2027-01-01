-- pfQuest-Router terrain: walking distances and paths around mountains.
--
-- terrain\<zone>.lua holds a grid of the zone. Each cell stores whether you
-- can walk from it to the next cell east, south, south-east and south-west:
-- 0 no, 1 yes, 2 yes but steep, tight or through water. The grid comes from
-- the ground heights and buildings in the game's own map files. Trees, fences
-- and caves are not in it.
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
local function Decode(data)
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

  return grid
end

-- A zone made of lands with water between them has one map per land, in
-- `parts`. T.Choose picks the one to use.
local chosen = {}

function T.Grid(zone)
  local data = pfQuestRouter_terrain[zone]
  if data and data.parts then
    data = data.parts[chosen[zone] or 1]
  end
  if not data then
    return nil
  end
  if not grids[zone] or grids[zone].data ~= data then
    grids = { [zone] = Decode(data) } -- keep one zone in memory
  end
  return grids[zone]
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

-- pick the land the player stands on, or without a position (x, y) the land
-- with most of the spawns
function T.Choose(zone, x, y, raw)
  local data = pfQuestRouter_terrain[zone]
  if not data or not data.parts then
    return
  end
  local best, most
  for id, part in ipairs(data.parts) do
    local grid, score = Decode(part), nil
    if x then
      local cell = Closest(grid, grid.code, x, y, 8) or Closest(grid, grid.code, x, y, 60)
      if cell then
        local cx, cy = PositionOf(grid, cell)
        local dx, dy = (cx - x) / part.sx, (cy - y) / part.sy
        score = -(dx * dx + dy * dy)
      end
    else
      score = 0
      for _, p in ipairs(raw) do
        if T.InZone(grid, p[1], p[2]) then
          score = score + 1
        end
      end
    end
    if score and (not most or score > most) then
      best, most = id, score
    end
  end
  if not best and x then
    return T.Choose(zone, nil, nil, raw)
  end
  chosen[zone] = best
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
-- them all. The loop is a list of cells with a straight, walkable line from
-- each to the next. It starts with three spawns far apart, and the farthest
-- spawn that is not in sight yet gets added where that costs the least. Then
-- it is improved: take a piece out, close the gap in the cheapest way, pull
-- the lines straight, and keep the result when the loop got better. Sharp
-- turns count as extra yards, so the loop flows. So does coming back to an
-- area, so the loop finishes one before it leaves. This happens for three
-- different loops, and the best of them goes on.

local TURN = 10            -- what a full turn-around costs, in cells
local CORNER = 0.4       -- what every corner costs, in cells
local STARTS = 3           -- loops to build, the best one goes on
local TRY = 300            -- rounds for each of them
local ROUNDS = 1200       -- pieces to take out and close again
local HEAT = 3            -- how much worse a step may be at first, in cells
local DETOUR = 1500       -- cells to search for a way around, when there is a choice
local WIDE = 12           -- how far around a changed piece to look again, in cells
local ROUND = 2000        -- give a round up after this much work, for smooth frames
local MARKS = 5           -- spawns with a known walking distance to every cell
local MAX_SPAWNS = 700
local SPLIT = 2           -- what it costs to pick up two close spawns far apart in time, in cells
local REACH = 20          -- spawns this close belong together, in cells
local MOST = 4            -- a spawn belongs with this many others
local NEAR, FULL = 20, 60 -- picked up within NEAR cells of walking: free, from FULL: the full cost
local AROUND = 3          -- a spawn only counts when the walk there is at most this many times `sight`
local BUCKET = 8          -- spawns are looked up in squares of this many cells

-- raw: every spawn { x, y }. Returns nil when there is too little to plan.
function T.PlanSight(grid, raw, sight)
  local n = getn(raw)
  if n < 4 or n > MAX_SPAWNS then return nil end
  return {
    grid = grid, all = {}, id = {}, cell = {}, at = {}, walk = {}, legs = {},
    sight = sight / grid.data.yards, raw = raw, spawns = {}, seed = 778,
    lines = {}, segs = {}, ways = {}, buckets = {}, marks = {}, reach = 0,
    dist = {}, from = {}, known = {}, shut = {}, run = 0,
    stage = "ready", n = 0,
  }
end

-- the same search always gives the same loop
local function Random(plan, n)
  plan.seed = math.mod(plan.seed * 16807, 2147483647)
  return math.mod(floor(plan.seed / 64), n) + 1
end

local function Ready(plan, budget)
  local grid, y = plan.grid, plan.n
  if not grid.cx then grid.cx, grid.cy, grid.ready = {}, {}, nil end
  if y >= grid.h or grid.ready then
    grid.ready = true
    plan.stage, plan.n = "near", 1
    return budget
  end
  local cx, cy, code, base = grid.cx, grid.cy, grid.code, y * grid.w + 1
  for x = 0, grid.w - 1 do
    if code[base + x] then cx[base + x], cy[base + x] = x, y end
  end
  plan.n = y + 1
  return budget - 100
end

-- the cells around a spawn from where it is close on foot too, or nil when
-- that goes for all of them. A spawn below a bridge or a cliff looks close on
-- the map, but the way there is long.
local function Around(plan, spawn)
  local grid, need = plan.grid, spawn.need
  local code, w, cx, cy = grid.code, grid.w, grid.cx, grid.cy
  local limit = floor(need * AROUND * 10)
  local dist, done, lists = { [spawn.cell] = 0 }, {}, { [0] = { spawn.cell } }
  for d = 0, limit do
    local list, i = lists[d], 1
    while list and list[i] do
      local cell = list[i]
      i = i + 1
      if not done[cell] then
        done[cell] = true
        plan.work = plan.work + 1
        local c = code[cell]
        for k = 1, 8 do
          local to, step
          if k == 1 then to, step = cell + 1, EAST[c]
          elseif k == 2 then to, step = cell + w, SOUTH[c]
          elseif k == 3 then to, step = cell + w + 1, SEAST[c]
          elseif k == 4 then to, step = cell + w - 1, SWEST[c]
          elseif k == 5 then to = cell - 1 step = code[to] and EAST[code[to]]
          elseif k == 6 then to = cell - w step = code[to] and SOUTH[code[to]]
          elseif k == 7 then to = cell - w - 1 step = code[to] and SEAST[code[to]]
          else to = cell - w + 1 step = code[to] and SWEST[code[to]] end
          if step and step > 0 and code[to] then
            local nd = d + step
            if nd <= limit and (not dist[to] or nd < dist[to]) then
              dist[to] = nd
              if lists[nd] then insert(lists[nd], to) else lists[nd] = { to } end
            end
          end
        end
      end
    end
    lists[d] = nil
  end
  for y = math.max(0, floor(spawn.y - need)), math.min(grid.h - 1, floor(spawn.y + need) + 1) do
    for x = math.max(0, floor(spawn.x - need)), math.min(w - 1, floor(spawn.x + need) + 1) do
      local cell, dx, dy = y * w + x + 1, x - spawn.x, y - spawn.y
      if code[cell] and not done[cell] and dx * dx + dy * dy <= need * need then return done end
    end
  end
end

-- does the line between two cells pass a spot with a short walk to the spawn?
local function Meets(plan, s, a, b)
  if a > b then a, b = b, a end
  local cx, cy, w, near, need = plan.grid.cx, plan.grid.cy, plan.grid.w, s.near, s.need * s.need
  local ax, ay = cx[a], cy[a]
  local dx, dy = cx[b] - ax, cy[b] - ay
  local steps = math.max(abs(dx), dy, 1)
  for n = 0, steps do
    local x, y = floor(ax + dx / steps * n + 0.5), floor(ay + dy / steps * n + 0.5)
    local ex, ey = x - s.x, y - s.y
    if ex * ex + ey * ey <= need and near[y * w + x + 1] then return true end
  end
  plan.work = plan.work + steps / 4
  return false
end

local function Near(plan, budget)
  local p = plan.raw[plan.n]
  if not p then
    plan.stage, plan.n = "marks", 1
    return budget
  end
  local grid, id = plan.grid, plan.n
  local d = grid.data
  local spawn = { x = (p[1] - d.x) / d.sx, y = (p[2] - d.y) / d.sy }
  spawn.cell = T.Snap(grid, p[1], p[2])
  plan.spawns[id] = spawn
  if spawn.cell then
    local dx, dy = grid.cx[spawn.cell] - spawn.x, grid.cy[spawn.cell] - spawn.y
    -- a spawn on a ledge: come as close as the ground allows
    spawn.need = math.max(plan.sight, sqrt(dx * dx + dy * dy) + 0.1)
    spawn.near = Around(plan, spawn)
    plan.reach = math.max(plan.reach, spawn.need)
    local key = floor(spawn.y / BUCKET) * 1000 + floor(spawn.x / BUCKET)
    plan.buckets[key] = plan.buckets[key] or {}
    insert(plan.buckets[key], id)
  end
  plan.n = id + 1
  return budget - 40
end

local function Straight(plan, a, b)
  local cx, cy = plan.grid.cx, plan.grid.cy
  local dx, dy = cx[a] - cx[b], cy[a] - cy[b]
  return sqrt(dx * dx + dy * dy)
end

-- at least this far on foot, in cells. Seen from a spawn with known walking
-- distances, two cells are never closer than the difference between theirs.
local function Apart(plan, a, b)
  local far = 0
  for i = 1, MARKS do
    local dist = plan.marks[i]
    local d = dist[a] - dist[b]
    if d < 0 then d = -d end
    if d > far then far = d end
  end
  far = far / 10.8
  local air = Straight(plan, a, b)
  return far > air and far or air
end

-- what it costs to walk the straight line between two cells, in cells, or
-- false when something is in the way. Hard ground counts double.
local function Line(plan, a, b)
  if a > b then a, b = b, a end
  local key = a * 100000 + b
  local cost = plan.lines[key]
  if cost ~= nil then return cost end
  if a == b then return 0 end
  local grid = plan.grid
  local code, w = grid.code, grid.w
  local ax, ay = grid.cx[a], grid.cy[a]
  local dx, dy = grid.cx[b] - ax, grid.cy[b] - ay
  local steps = math.max(abs(dx), dy)
  local mx, my, x, cell, hard, len = dx / steps, dy / steps, ax, a, 0, 0
  local y = ay
  plan.work = plan.work + steps / 2 + 3
  for n = 1, steps do
    local nx, ny = floor(ax + mx * n + 0.5), floor(ay + my * n + 0.5)
    local c, step
    if ny == y then
      c, step = code[nx < x and cell - 1 or cell], 10
      c = c and EAST[c]
    elseif nx == x then
      c, step = code[cell], 10
      c = c and SOUTH[c]
    else
      c, step = code[cell], 14
      c = c and (nx > x and SEAST[c] or SWEST[c])
    end
    if not c or c == 0 then
      plan.lines[key] = false
      return false
    end
    hard, len = hard + c, len + step
    cell, x, y = cell + (ny - y) * w + nx - x, nx, ny
  end
  cost = sqrt(dx * dx + dy * dy) * hard / len
  plan.lines[key] = cost
  return cost
end

-- which spawns are in sight from the line between two cells?
local function Seen(plan, a, b)
  if a > b then a, b = b, a end
  local key = a * 100000 + b
  local list = plan.segs[key]
  if list then return list end
  list = {}
  local cx, cy, spawns, buckets, reach = plan.grid.cx, plan.grid.cy, plan.spawns, plan.buckets, plan.reach
  local ax, ay = cx[a], cy[a]
  local dx, dy = cx[b] - ax, cy[b] - ay
  local len = dx * dx + dy * dy
  local x0, x1 = floor((math.min(ax, ax + dx) - reach) / BUCKET), floor((math.max(ax, ax + dx) + reach) / BUCKET)
  for by = floor((ay - reach) / BUCKET), floor((ay + dy + reach) / BUCKET) do
    for bx = x0, x1 do
      local bucket = buckets[by * 1000 + bx]
      if bucket then
        for i = 1, getn(bucket) do
          local s = spawns[bucket[i]]
          local px, py = s.x - ax, s.y - ay
          local t = len > 0 and (px * dx + py * dy) / len or 0
          if t > 1 then t = 1 elseif t < 0 then t = 0 end
          px, py = px - dx * t, py - dy * t
          if px * px + py * py <= s.need * s.need and (not s.near or Meets(plan, s, a, b)) then
            insert(list, bucket[i])
          end
        end
      end
    end
  end
  plan.work = plan.work + 15
  plan.segs[key] = list
  return list
end

-- the corners of the way from a to b, an empty list for a straight line.
-- nil: too far around. must: search until there is a way.
local function Way(plan, a, b, must)
  local key = a * 100000 + b
  local way = plan.ways[key]
  if way or way == false and not must then return way or nil end
  local direct, air = Line(plan, a, b), Straight(plan, a, b)
  if direct and direct <= 1.1 * air + 0.01 then
    plan.ways[key] = {}
    return plan.ways[key]
  end

  -- this round takes too long already
  if not must and plan.work > ROUND then return nil end

  -- search towards b, one list of cells per estimated length
  local grid = plan.grid
  local code, w, cx, cy = grid.code, grid.w, grid.cx, grid.cy
  local tx, ty = cx[b], cy[b]
  -- known[cell] = run: dist and from are of this search, shut[cell] = run: done
  local dist, from, known, shut, lists = plan.dist, plan.from, plan.known, plan.shut, {}
  local run = plan.run + 1
  plan.run = run
  dist[a], from[a], known[a] = 0, nil, run
  local marks, goal = plan.marks, {}
  for k = 1, MARKS do goal[k] = marks[k][b] end
  local f = floor(Apart(plan, a, b) * 9.8)
  local open, visited = 1, 0
  lists[f] = { a }
  while open > 0 and shut[b] ~= run do
    local list = lists[f]
    local i = 1
    while list and list[i] and shut[b] ~= run do
      local cell = list[i]
      i, open = i + 1, open - 1
      if shut[cell] ~= run then
        shut[cell] = run
        visited = visited + 1
        local d, c = dist[cell], code[cell]
        local n1, n2, n3, n4 = cell + 1, cell + w, cell + w + 1, cell + w - 1
        local p1, p2, p3, p4 = cell - 1, cell - w, cell - w - 1, cell - w + 1
        for k = 1, 8 do
          local to, step
          if k == 1 then to, step = n1, EAST[c]
          elseif k == 2 then to, step = n2, SOUTH[c]
          elseif k == 3 then to, step = n3, SEAST[c]
          elseif k == 4 then to, step = n4, SWEST[c]
          elseif k == 5 then to = p1 step = code[to] and EAST[code[to]]
          elseif k == 6 then to = p2 step = code[to] and SOUTH[code[to]]
          elseif k == 7 then to = p3 step = code[to] and SEAST[code[to]]
          else to = p4 step = code[to] and SWEST[code[to]] end
          if step and step > 0 and shut[to] ~= run and code[to] then
            local nd = d + step
            if known[to] ~= run or nd < dist[to] then
              dist[to], from[to], known[to] = nd, cell, run
              local ex, ey = cx[to] - tx, cy[to] - ty
              ex = sqrt(ex * ex + ey * ey) * 9.8
              for k = 1, MARKS do
                local d = marks[k][to] - goal[k]
                if d < 0 then d = -d end
                if d > ex then ex = d end
              end
              local e = floor(nd + ex)
              if e < f then e = f end
              if lists[e] then insert(lists[e], to) else lists[e] = { to } end
              open = open + 1
            end
          end
        end
      end
    end
    lists[f] = nil
    f = f + 1
    if visited > DETOUR and not must then break end
  end
  plan.work = plan.work + visited * 1.5 + 10
  if shut[b] ~= run then
    plan.ways[key] = false
    return nil
  end

  -- pull it straight
  local cells, cell, n = {}, b, 0
  while cell do
    n = n + 1
    cells[n] = cell
    cell = from[cell]
  end
  way = {}
  local at, total = n, 0
  while at > 1 do
    local reach, step = at - 1, 32
    while step >= 1 do
      while reach - step >= 1 do
        local line = Line(plan, cells[at], cells[reach - step])
        if not line or line > (dist[cells[reach - step]] - dist[cells[at]]) / 10 + 0.1 then break end
        reach = reach - step
      end
      step = floor(step / 2)
    end
    total = total + Line(plan, cells[at], cells[reach])
    at = reach
    if at > 1 then insert(way, cells[at]) end
  end
  if direct and direct <= total + 0.3 then way = {} end
  plan.ways[key] = way
  return way
end

local function WayCost(plan, a, b, must)
  local way = Way(plan, a, b, must)
  if not way then return nil end
  local cost = 0
  for i = 1, getn(way) do
    cost = cost + Line(plan, a, way[i]) + CORNER
    a = way[i]
  end
  return cost + Line(plan, a, b)
end

local function Turn(plan, a, b, c)
  local cx, cy = plan.grid.cx, plan.grid.cy
  local x, y = cx[b], cy[b]
  local x1, y1, x2, y2 = x - cx[a], y - cy[a], cx[c] - x, cy[c] - y
  local len = (x1 * x1 + y1 * y1) * (x2 * x2 + y2 * y2)
  if len == 0 then return 0 end
  local q = (1 - (x1 * x2 + y1 * y2) / sqrt(len)) / 2
  return TURN * q * q + CORNER
end

-- which spawns belong together: close on foot, so the loop should finish one
-- area before it leaves for the next
local function Links(plan, budget)
  local id = plan.n
  local s = plan.spawns[id]
  if not s then
    plan.stage, plan.n = "grow", 0
    return budget
  end
  plan.links = plan.links or {}
  if s.cell then
    local near = {}
    for by = floor((s.y - REACH) / BUCKET), floor((s.y + REACH) / BUCKET) do
      for bx = floor((s.x - REACH) / BUCKET), floor((s.x + REACH) / BUCKET) do
        for _, o in ipairs(plan.buckets[by * 1000 + bx] or {}) do
          local t = plan.spawns[o]
          if o ~= id and t.cell then
            local dx, dy = s.x - t.x, s.y - t.y
            if dx * dx + dy * dy <= REACH * REACH then
              local d = Apart(plan, s.cell, t.cell)
              if d <= REACH then insert(near, { o, d }) end
            end
          end
        end
      end
    end
    table.sort(near, function(a, b) if a[2] ~= b[2] then return a[2] < b[2] end return a[1] < b[1] end)
    for k = 1, math.min(MOST, getn(near)) do
      local o, d = near[k][1], near[k][2]
      local key = math.min(id, o) * 1000 + math.max(id, o)
      if not plan.links[key] then
        plan.links[key] = true
        insert(plan.links, { id, o, 1 - d / REACH / 2 })
      end
    end
  end
  plan.n = id + 1
  return budget - 50
end

-- what it costs when spawns close together are collected far apart in time
local V = { {}, {}, {} } -- where on the loop each spawn is in sight, up to three times
local function Splits(plan, loop)
  local cx, cy, spawns, links = plan.grid.cx, plan.grid.cy, plan.spawns, plan.links
  local V1, V2, V3 = V[1], V[2], V[3]
  for id = 1, getn(spawns) do V1[id], V2[id], V3[id] = nil, nil, nil end
  local n, len = getn(loop), 0
  for i = 1, n do
    local a, b = loop[i], loop[i == n and 1 or i + 1]
    local ax, ay = cx[a], cy[a]
    local dx, dy = cx[b] - ax, cy[b] - ay
    local l = dx * dx + dy * dy
    local list, d = Seen(plan, a, b), sqrt(l)
    for k = 1, getn(list) do
      local id = list[k]
      local s = spawns[id]
      local t = l > 0 and ((s.x - ax) * dx + (s.y - ay) * dy) / l or 0
      if t > 1 then t = 1 elseif t < 0 then t = 0 end
      t = len + t * d
      if not V1[id] then V1[id] = t
      elseif t - V1[id] >= NEAR then
        if not V2[id] then V2[id] = t
        elseif t - V2[id] >= NEAR then V3[id] = t end
      end
    end
    len = len + d
  end
  local cost = 0
  for k = 1, getn(links) do
    local link = links[k]
    local a, b = link[1], link[2]
    local gap = len
    for i = 1, 3 do
      local p = V[i][a]
      if not p then break end
      for j = 1, 3 do
        local q = V[j][b]
        if not q then break end
        local d = abs(p - q)
        if len - d < d then d = len - d end
        if d < gap then gap = d end
      end
    end
    if gap > NEAR and gap < len then
      cost = cost + link[3] * (gap < FULL and (gap - NEAR) / (FULL - NEAR) or 1)
    end
  end
  plan.work = plan.work + getn(links) / 3
  return cost * SPLIT
end

-- limit: no need to look further above this cost
local function Cost(plan, loop, limit)
  local n, cost = getn(loop), 0
  local a, b = loop[n - 1], loop[n]
  for i = 1, n do
    local c = loop[i]
    cost = cost + Line(plan, b, c) + Turn(plan, a, b, c)
    a, b = b, c
  end
  plan.work = plan.work + n / 3
  if not limit or cost < limit then cost = cost + Splits(plan, loop) end
  return cost
end

-- seen[id]: from how many lines of the loop is this spawn in sight?
local function Look(plan, seen, a, b, by)
  local list = Seen(plan, a, b)
  for i = 1, getn(list) do
    seen[list[i]] = seen[list[i]] + by
  end
end

local function Count(plan, loop)
  local seen, n = {}, getn(loop)
  for id = 1, getn(plan.spawns) do seen[id] = 0 end
  for i = 1, n do Look(plan, seen, loop[i], loop[i == n and 1 or i + 1], 1) end
  plan.work = plan.work + n / 2 + 10
  return seen
end

-- a loop through these cells, with the ways between them. fresh: collects
-- the cells next to a gap that got closed.
local function Close(plan, cells, fresh, must)
  local loop, n = {}, getn(cells)
  for i = 1, n do
    local a, b = cells[i], cells[i == n and 1 or i + 1]
    if a ~= b then
      insert(loop, a)
      if not Line(plan, a, b) or fresh and fresh[a] and fresh[b] then
        local way = Way(plan, a, b, must)
        if not way then return nil end
        for k = 1, getn(way) do
          insert(loop, way[k])
          if fresh then fresh[way[k]] = true end
        end
      end
    end
  end
  return getn(loop) > 2 and loop or nil
end

-- add spawn `id` to the loop where it costs the least
local function Add(plan, loop, seen, fresh, id, must)
  local grid, s, n = plan.grid, plan.spawns[id], getn(loop)
  local cx, cy, code, w = grid.cx, grid.cy, grid.code, grid.w
  local picks = {}
  for i = 1, n do
    local a, b = loop[i], loop[i == n and 1 or i + 1]
    local ax, ay = cx[a], cy[a]
    local dx, dy = cx[b] - ax, cy[b] - ay
    local len = dx * dx + dy * dy
    local t = len > 0 and ((s.x - ax) * dx + (s.y - ay) * dy) / len or 0
    if t > 1 then t = 1 elseif t < 0 then t = 0 end
    -- from the closest point of this line, walk until the spawn is in sight
    local px, py = ax + dx * t - s.x, ay + dy * t - s.y
    local d = sqrt(px * px + py * py)
    local f = d > 0 and math.min(1, (s.need - 0.4) / d) or 0
    px, py = s.x + px * f, s.y + py * f
    local ex, ey, gx, gy = px - ax, py - ay, px - ax - dx, py - ay - dy
    local there, back = sqrt(ex * ex + ey * ey), sqrt(gx * gx + gy * gy)
    if d > s.need or s.near then
      there = math.max(there, Apart(plan, a, s.cell) - s.need)
      back = math.max(back, Apart(plan, s.cell, b) - s.need)
    end
    local cost = there + back - sqrt(len)
    -- keep the best three
    local k = getn(picks)
    if k < 3 or cost < picks[3].cost then
      picks[k < 3 and k + 1 or 3] = { cost = cost, i = i, x = px, y = py }
      k = getn(picks)
      while k > 1 and picks[k].cost < picks[k - 1].cost do
        picks[k], picks[k - 1] = picks[k - 1], picks[k]
        k = k - 1
      end
    end
  end
  plan.work = plan.work + n * 0.7

  local best
  for round = 1, must and 2 or 1 do
    for _, pick in ipairs(picks) do
      if not best or pick.cost < best.cost then
        local cell = s.cell
        local x, y = floor(pick.x + 0.5), floor(pick.y + 0.5)
        for k = 0, 24 do
          -- the cell there, or one close to it, in sight of the spawn
          local dx, dy = math.mod(k + 2, 5) - 2, math.mod(floor(k / 5) + 2, 5) - 2
          dx = dx > 2 and dx - 5 or dx
          local c = (y + dy) * w + x + dx + 1
          if code[c] and cx[c] == x + dx then
            local ex, ey = x + dx - s.x, y + dy - s.y
            if ex * ex + ey * ey <= s.need * s.need and (not s.near or s.near[c]) then cell = c break end
          end
        end
        local a, b = loop[pick.i], loop[pick.i == n and 1 or pick.i + 1]
        if a ~= cell and b ~= cell then
          local there = WayCost(plan, a, cell, round == 2)
          local back = there and WayCost(plan, cell, b, round == 2)
          if back then
            local cost = there + back - Line(plan, a, b)
            if not best or cost < best.cost then best = { cost = cost, i = pick.i, cell = cell } end
          end
        end
      end
    end
    if best then break end
  end
  if not best then return false end

  local i, cell = best.i, best.cell
  local a, b = loop[i], loop[i == n and 1 or i + 1]
  Look(plan, seen, a, b, -1)
  fresh[a], fresh[b], fresh[cell] = true, true, true
  local at, last = i, a
  local function Put(c)
    Look(plan, seen, last, c, 1)
    at, last = at + 1, c
    insert(loop, at, c)
    fresh[c] = true
  end
  for _, c in ipairs(Way(plan, a, cell)) do Put(c) end
  Put(cell)
  for _, c in ipairs(Way(plan, cell, b)) do Put(c) end
  Look(plan, seen, last, b, 1)
  return true
end

-- add everything that is out of sight, the farthest from the loop first
local function Fill(plan, loop, seen, fresh, must, limit)
  local cx, cy, spawns = plan.grid.cx, plan.grid.cy, plan.spawns
  local rounds = 0
  while true do
    local far, id, start = -1, nil, not must and Random(plan, getn(spawns)) or 0
    -- now and then any of them, for other loops than the obvious one
    local hasty = not must and Random(plan, 2) == 1
    for j = 1, getn(spawns) do
      local k = math.mod(j + start, getn(spawns)) + 1
      local s = spawns[k]
      if s.cell and seen[k] == 0 then
        local d = 1e9
        for i = 1, getn(loop) do
          local dx, dy = cx[loop[i]] - s.x, cy[loop[i]] - s.y
          local e = dx * dx + dy * dy
          if e < d then d = e end
        end
        plan.work = plan.work + getn(loop) / 6
        if d > far then far, id = d, k end
        if hasty then break end
      end
    end
    if not id then return true end
    if rounds == limit then return false end
    if not Add(plan, loop, seen, fresh, id, must) then
      if not must then return false end
      spawns[id].cell = nil -- no way there on foot
    end
    rounds = rounds + 1
  end
end

-- drop or move the corners in `fresh`, as long as the loop gets better and
-- nothing gets out of sight
local STEPS = { 4, 2, 1 }
local function Tidy(plan, loop, seen, fresh)
  local grid, spawns = plan.grid, plan.spawns
  local cx, cy, code, w, h = grid.cx, grid.cy, grid.code, grid.w, grid.h
  local i, idle = 1, 0
  while idle < getn(loop) and getn(loop) > 4 do
    local n = getn(loop)
    if i > n then i = 1 end
    local o = loop[i]
    if not fresh[o] then
      idle = idle + 1
      i = i + 1
    else
      fresh[o] = nil
      idle = 0
      local z, a = loop[i > 2 and i - 2 or i - 2 + n], loop[i > 1 and i - 1 or n]
      local b, y = loop[i < n and i + 1 or 1], loop[i < n - 1 and i + 2 or i + 2 - n]
      -- what only these two lines see
      Look(plan, seen, a, o, -1)
      Look(plan, seen, o, b, -1)
      local open, mark = {}, {}
      for k = 1, 2 do
        local list = Seen(plan, k == 1 and a or b, o)
        for j = 1, getn(list) do
          local id = list[j]
          if seen[id] == 0 and not mark[id] then
            mark[id] = true
            insert(open, spawns[id])
          end
        end
      end
      local function Sees(p, c, q)
        local x, y = cx[c], cy[c]
        for j = 1, getn(open) do
          local s, hit = open[j], false
          for k = 1, 2 do
            local e = k == 1 and p or q
            local dx, dy, px, py = cx[e] - x, cy[e] - y, s.x - x, s.y - y
            local len = dx * dx + dy * dy
            local t = len > 0 and (px * dx + py * dy) / len or 0
            if t > 1 then t = 1 elseif t < 0 then t = 0 end
            px, py = px - dx * t, py - dy * t
            if px * px + py * py <= s.need * s.need and (not s.near or Meets(plan, s, c, e)) then hit = true break end
          end
          if not hit then return false end
        end
        return true
      end

      local now = Line(plan, a, o) + Line(plan, o, b) + Turn(plan, z, a, o) + Turn(plan, a, o, b) + Turn(plan, o, b, y)
      local drop = a ~= b and Line(plan, a, b)
      if a == b and Sees(a, a, a) then
        -- there and back for nothing
        table.remove(loop, i)
        table.remove(loop, i > getn(loop) and 1 or i)
        fresh[a] = true
        i = math.max(1, i - 2)
      elseif drop and drop + Turn(plan, z, a, b) + Turn(plan, a, b, y) < now and Sees(a, a, b) then
        table.remove(loop, i)
        fresh[a], fresh[b] = true, true
        Look(plan, seen, a, b, 1)
        i = math.max(1, i - 1)
      else
        local best = o
        for k = 1, 3 do
          local step, more = STEPS[k], true
          while more do
            more = false
            local x, y0 = cx[best], cy[best]
            for dy = -step, step, step do
              for dx = -step, step, step do
                local nx, ny = x + dx, y0 + dy
                local c = ny * w + nx + 1
                if nx >= 0 and ny >= 0 and nx < w and ny < h and code[c] and c ~= a and c ~= b then
                  local ex, ey, gx, gy = cx[a] - nx, cy[a] - ny, cx[b] - nx, cy[b] - ny
                  if sqrt(ex * ex + ey * ey) + sqrt(gx * gx + gy * gy) < now then
                    local l1 = Line(plan, a, c)
                    local l2 = l1 and l1 < now and Line(plan, c, b)
                    if l2 and l1 + l2 < now then
                      local cost = l1 + l2 + Turn(plan, z, a, c) + Turn(plan, a, c, b) + Turn(plan, c, b, y)
                      if cost < now - 0.001 and Sees(a, c, b) then
                        now, best, more = cost, c, true
                      end
                    end
                  end
                end
              end
            end
            plan.work = plan.work + 12
          end
        end
        loop[i] = best
        Look(plan, seen, a, best, 1)
        Look(plan, seen, best, b, 1)
        if best ~= o then fresh[a], fresh[b], fresh[best] = true, true, true end
        i = i + 1
      end
    end
  end
end

-- walking distances from a few spawns far apart, three of them are the
-- first loop
local function Marks(plan, budget)
  local grid, spawns, marks = plan.grid, plan.spawns, plan.marks
  if not plan.search then
    local best, far = nil, -1
    for _, s in ipairs(spawns) do
      if s.cell then
        local d = 1e9
        for i = 1, getn(marks) do
          -- the first search only finds the edge to start from
          if marks[i][s.cell] then d = math.min(d, marks[i][s.cell]) else s.cell = nil break end
        end
        if s.cell and d > far then best, far = s.cell, d end
      end
    end
    if not best then
      plan.failed, plan.stage = true, "done"
      return budget
    end
    plan.start = best
    plan.search = T.Start(grid, best, {}, 1, 9)
    grid.field[9] = nil
  end
  local left, done = T.Run(plan.search, budget)
  if not done then return left end
  local dist = plan.search.field.dist
  plan.search = nil
  if plan.edge then
    insert(marks, dist)
    insert(plan.edge, plan.start)
  else
    plan.edge, plan.marks = {}, { dist }
    -- start again from the farthest spawn
    local best, far = plan.start, 0
    for _, s in ipairs(spawns) do
      if s.cell and dist[s.cell] and dist[s.cell] > far then best, far = s.cell, dist[s.cell] end
    end
    plan.marks = {}
    plan.start = best
    plan.edge = {}
    plan.search = T.Start(grid, best, {}, 1, 9)
    grid.field[9] = nil
    return left
  end
  if getn(marks) < MARKS then return left end
  local a, b, c = plan.edge[1], plan.edge[2], plan.edge[3]
  plan.loop = a ~= b and b ~= c and a ~= c and Close(plan, { a, b, c }, nil, true)
  if not plan.loop then
    plan.failed, plan.stage = true, "done"
    return left
  end
  plan.seen = Count(plan, plan.loop)
  plan.stage, plan.n = "links", 1
  return left - 500
end

local function Grow(plan, budget)
  if Fill(plan, plan.loop, plan.seen, {}, true, 1) then
    plan.stage, plan.n, plan.fresh = "settle", 1, {}
    for _, c in ipairs(plan.loop) do plan.fresh[c] = true end
  end
  return budget
end

local function Settle(plan, budget)
  -- a few corners at a time
  local some, k = {}, 0
  for c in pairs(plan.fresh) do
    some[c], k = true, k + 1
    if k == 6 then break end
  end
  if k == 0 then
    plan.cost = Cost(plan, plan.loop)
    plan.stage, plan.n, plan.fresh = "uncross", 1, nil
    return budget
  end
  for c in pairs(some) do plan.fresh[c] = nil end
  Tidy(plan, plan.loop, plan.seen, some)
  return budget
end

-- where two lines swap their ends for a shorter loop, turn the part between
local function Uncross(plan, budget)
  local loop, i = plan.loop, plan.n
  local n = getn(loop)
  if i > n - 2 then
    if plan.turned and (plan.again or 0) < 3 then
      plan.turned, plan.n, plan.again = nil, 1, (plan.again or 0) + 1
      return budget
    end
    plan.turned, plan.again = nil, nil
    plan.best, plan.bestcost = plan.loop, plan.cost
    plan.stage, plan.n = plan.round == ROUNDS and "corners" or "improve", 1
    return budget
  end
  plan.n = i + 1
  local cx, cy = plan.grid.cx, plan.grid.cy
  local a, b = loop[i], loop[i + 1]
  local ax, ay, bx, by, ab = cx[a], cy[a], cx[b], cy[b], Line(plan, a, b)
  for j = i + 2, i == 1 and n - 1 or n do
    local c, d = loop[j], loop[j == n and 1 or j + 1]
    local ex, ey, gx, gy = ax - cx[c], ay - cy[c], bx - cx[d], by - cy[d]
    if sqrt(ex * ex + ey * ey) + sqrt(gx * gx + gy * gy) < ab + Line(plan, c, d) - 0.01 then
      local cells = {}
      for k = 1, i do insert(cells, loop[k]) end
      for k = j, i + 1, -1 do insert(cells, loop[k]) end
      for k = j + 1, n do insert(cells, loop[k]) end
      local fresh = { [a] = true, [b] = true, [c] = true, [d] = true }
      local new = Close(plan, cells, fresh)
      if new then
        local seen = Count(plan, new)
        if Fill(plan, new, seen, fresh, false, 8) then
          Tidy(plan, new, seen, fresh)
          local cost = Cost(plan, new)
          if cost < plan.cost - 0.01 then
            plan.loop, plan.cost, plan.seen, plan.turned = new, cost, seen, true
            plan.n = math.max(1, i - 5)
            return budget
          end
        end
      end
    end
  end
  plan.work = plan.work + (n - i) / 2
  return budget
end

-- take a piece out and close the loop again
local function Improve(plan, budget)
  plan.round = (plan.round or 0) + 1
  local loop, cells, fresh = plan.loop, {}, {}
  local n = getn(loop)
  local cx, cy = plan.grid.cx, plan.grid.cy
  if Random(plan, 2) == 1 then
    -- a few corners in a row
    local count, start = math.max(0, math.min(Random(plan, 8), n - 4)), Random(plan, n)
    for i = count, n - 1 do insert(cells, loop[math.mod(start + i - 1, n) + 1]) end
    fresh[cells[1]], fresh[cells[getn(cells)]] = true, true
  else
    -- everything around a spawn
    local s, r = plan.spawns[Random(plan, getn(plan.spawns))], 7 + Random(plan, 16)
    local gap
    for i = 1, n do
      local c = loop[i]
      local dx, dy = cx[c] - s.x, cy[c] - s.y
      if dx * dx + dy * dy > r * r then
        insert(cells, c)
        if gap then fresh[c], gap = true, nil end
      else
        gap = true
        if getn(cells) > 0 then fresh[cells[getn(cells)]] = true end
      end
    end
    if gap and cells[1] then fresh[cells[1]] = true end
  end
  local new = getn(cells) > 3 and getn(cells) < n and Close(plan, cells, fresh)
  if new then
    local seen = Count(plan, new)
    if Fill(plan, new, seen, fresh, false, 12) and getn(new) > 4 then
      -- what lies around the piece may have less to see now: look at it too
      local x0, x1, y0, y1 = 1e9, -1e9, 1e9, -1e9
      for c in pairs(fresh) do
        x0, x1 = math.min(x0, cx[c]), math.max(x1, cx[c])
        y0, y1 = math.min(y0, cy[c]), math.max(y1, cy[c])
      end
      for i = 1, getn(new) do
        local x, y = cx[new[i]], cy[new[i]]
        if x > x0 - WIDE and x < x1 + WIDE and y > y0 - WIDE and y < y1 + WIDE then fresh[new[i]] = true end
      end
      Tidy(plan, new, seen, fresh)
      local done = plan.round <= TRY * STARTS and math.mod(plan.round, TRY) / TRY * 0.7 or plan.round / ROUNDS
      local heat = HEAT * (1 - done) + 0.02
      local limit = plan.cost - heat * math.log(Random(plan, 10000) / 10001)
      local cost = Cost(plan, new, limit)
      if cost < limit then
        plan.loop, plan.cost, plan.seen = new, cost, seen
        if cost < plan.bestcost - 0.001 then
          plan.best, plan.bestcost = new, cost
        end
      end
    end
  end
  local try = plan.round / TRY
  if try < STARTS and try == floor(try) then
    -- build another loop, from other spawns
    if not plan.kept or plan.bestcost < plan.keptcost then plan.kept, plan.keptcost = plan.best, plan.bestcost end
    local e = plan.edge
    local other = Close(plan, { e[try + 1], e[try + 2], e[try + 3] }, nil, true)
    if other then
      plan.loop, plan.seen = other, Count(plan, other)
      plan.stage = "grow"
    end
    return budget
  elseif try == STARTS and plan.kept and plan.keptcost < plan.bestcost then
    plan.best, plan.bestcost = plan.kept, plan.keptcost
  end
  if plan.round == ROUNDS or try == STARTS or math.mod(plan.round, 150) == 0 then
    plan.loop, plan.cost = plan.best, plan.bestcost
    plan.seen = Count(plan, plan.loop)
    plan.stage, plan.fresh = "settle", {}
    for _, c in ipairs(plan.loop) do plan.fresh[c] = true end
  end
  return budget
end

-- turn the loop into waypoints with a drawn path in between. Not every corner
-- is a waypoint: only the sharp ones, and one at least every LONG cells. The
-- arrow would cut across a sharp corner without one, and miss a spawn there.
local LONG, SHORT = 30, 8
local function MakeCorners(plan, budget)
  local grid, loop, seen = plan.grid, plan.best, {}
  local n, cx, cy = getn(loop), grid.cx, grid.cy
  local function Point(cell)
    local x, y = PositionOf(grid, cell)
    return { x, y, 0 }
  end
  local stops, gone = {}, LONG
  for i = 1, n do
    local a, b, c = loop[i == 1 and n or i - 1], loop[i], loop[i == n and 1 or i + 1]
    local x1, y1, x2, y2 = cx[b] - cx[a], cy[b] - cy[a], cx[c] - cx[b], cy[c] - cy[b]
    local l1, l2 = sqrt(x1 * x1 + y1 * y1), sqrt(x2 * x2 + y2 * y2)
    gone = gone + l1
    if gone >= LONG or (x1 * x2 + y1 * y2) < (gone >= SHORT and 0.5 or 0) * l1 * l2 or n <= 6 then
      insert(stops, i)
      gone = 0
    end
  end
  local tour, d, count = {}, grid.data, getn(stops)
  for k = 1, count do
    local p = Point(loop[stops[k]])
    tour[k], plan.cell[p] = p, loop[stops[k]]
  end
  -- each spawn counts for the waypoint you walk to when you first see it
  for k = 1, count do
    local a, b = tour[k], tour[k == count and 1 or k + 1]
    local path, at, last = { a[1], a[2] }, stops[k], k == count and stops[1] + n or stops[k + 1]
    while at < last do
      local from, to = loop[math.mod(at - 1, n) + 1], loop[math.mod(at, n) + 1]
      for _, id in ipairs(Seen(plan, from, to)) do
        if not seen[id] then
          seen[id], plan.spawns[id].counted = true, true
          b[3] = b[3] + 1
        end
      end
      at = at + 1
      local x, y = PositionOf(grid, to)
      insert(path, x)
      insert(path, y)
    end
    plan.legs[a] = plan.legs[a] or {}
    plan.legs[a][b] = path
  end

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
  plan.spawns, plan.raw, plan.best, plan.loop, plan.seen = nil, nil, nil, nil, nil
  plan.lines, plan.segs, plan.ways, plan.buckets, plan.marks = nil, nil, nil, nil, nil
  plan.dist, plan.from, plan.known, plan.shut = nil, nil, nil, nil
  grid.field = { grid.field[1] }
  plan.stage, plan.n = "done", 1
  return budget - 200
end

function T.SetLeg(plan, a, b, path)
  plan.legs[a] = plan.legs[a] or {}
  plan.legs[a][b] = path
end

local STAGES = {
  measure = Measure, links = Links, connect = Connect, order = Order, legs = Legs,
  ready = Ready, near = Near, marks = Marks, grow = Grow, settle = Settle, uncross = Uncross,
  improve = Improve, corners = MakeCorners,
}

-- work on a plan for one frame; budget: roughly the number of cells to visit.
-- Returns true when the plan is ready: plan.tour, T.Leg and T.Walk
function T.Work(plan, budget)
  -- a step that took longer than a frame should pays for it in the next ones
  budget = budget - (plan.debt or 0)
  while budget > 0 and plan.stage ~= "done" do
    plan.work = 0
    budget = STAGES[plan.stage](plan, budget) - plan.work
  end
  plan.debt = budget < 0 and -budget or nil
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
