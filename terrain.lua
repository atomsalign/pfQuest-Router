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

  local grid = { data = data, w = data.w, h = data.h, code = {}, inside = {}, dist = {}, seen = {}, from = {}, run = 0 }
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

-- targets[cell] = true for the cells to reach; stops after `count` of them
function T.Start(grid, source, targets, count)
  grid.run = grid.run + 1
  local search = { grid = grid, run = grid.run, source = source, targets = targets, left = count, d = 0, open = 1, lists = { [0] = { source } }, found = {} }
  grid.dist[source], grid.seen[source], grid.from[source] = 0, grid.run, nil
  return search
end

-- returns the unused part of the budget, and true when the search is over
function T.Run(search, budget)
  local grid, lists, targets, found = search.grid, search.lists, search.targets, search.found
  local code, dist, seen, from, run, w = grid.code, grid.dist, grid.seen, grid.from, grid.run, grid.w
  local d, open = search.d, search.open
  if search.run ~= run then
    return budget, true -- a newer search took over the grid
  end

  while open > 0 do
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

-- the way to `target` after a finished search, as { x1, y1, x2, y2, .. } in
-- map units, with corners only where the ground needs them
function T.Path(search, target, ax, ay, bx, by)
  local grid = search.grid
  if search.run ~= grid.run or grid.seen[target] ~= grid.run then return nil end
  local cells, cell = {}, target
  while cell do
    insert(cells, cell)
    if cell == search.source then break end
    cell = grid.from[cell]
  end

  -- cells run from target to source: walk them backwards
  local path, n = { ax, ay }, getn(cells)
  local anchor = n
  while anchor > 1 do
    local reach = anchor - 1
    local step = 16
    -- look far ahead first, in shrinking steps
    while step >= 1 do
      while reach - step >= 1 and Clear(grid, cells[anchor], cells[reach - step]) do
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

local STAGES = { measure = Measure, connect = Connect, order = Order, legs = Legs }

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
