local el = tern.kit.el
local roles = require("roles")
local harnesses = require("harnesses")
local controls = require("controls")
local draw_svg = require("svg")

local outcomes = { always = "Always", pass = "Pass", fail = "Fail", exhausted = "Out of tries" }
local grades = { any = "Any", easy = "Easy", medium = "Medium", hard = "Hard" }

local function options(names, ids)
    local rows = {}
    for i, id in ipairs(ids) do rows[i] = { id = id, label = names[id] } end
    return rows
end

local repeats = { limited = "Up to a limit", unlimited = "Until it passes" }
local repeat_rows = options(repeats, { "limited", "unlimited" })
local outcome_rows = options(outcomes, { "always", "pass", "fail", "exhausted" })
local grade_rows = options(grades, { "any", "easy", "medium", "hard" })
local builder_grades = { any = "Not set", easy = "Easy", medium = "Medium", hard = "Hard" }
local builder_grade_rows = options(builder_grades, { "any", "easy", "medium", "hard" })

local role_rows = {}
for i, id in ipairs(roles.order) do
    if i == 4 then role_rows[#role_rows + 1] = "-" end
    local preset = roles.presets[id]
    role_rows[#role_rows + 1] = { id = id, label = preset.label }
end

local button, field, dispatch, short_key = controls.button, controls.field, controls.send, controls.short_key

local function choice(parent, action, label, shown, rows, disabled)
    local group = el(parent, action .. "-field", "div", { class = "pa-field" })
    el(group, "label", "label", { ["for"] = "pa-" .. action, text = label })
    el(group, action, "button", {
        id = "pa-" .. action, class = "pa-button pa-choice", text = shown,
        ["aria-label"] = label .. ": " .. shown, ["aria-haspopup"] = "menu",
        disabled = if disabled then "" else nil,
        on = {
            click = function(ui, ev) ui.menu(ev.key, rows) end,
            menu = function(ui, ev)
                if ev.value ~= "" then ui.send(ev.key, action, ev.value) end
            end,
        },
    })
end

local function short_model(selector)
    if type(selector) ~= "string" or selector == "" then return "" end
    return selector:match("([^/]+)$") or selector
end

-- A model on one line; omp is the default harness and goes without saying.
local function model_line(model, name)
    return name .. (if model.effort and model.effort ~= "" then " · " .. model.effort else "")
        .. (if model.harness then " · " .. harnesses.labels[model.harness] else "")
end

-- The same for a flowchart card, shortened so that most fit on one of its lines.
local function card_line(model)
    local name = short_model(model.selector)
    if model.harness == "claude-code" then name = name:gsub("^claude%-", "") end
    return (if model.harness then harnesses.labels[model.harness] .. " · " else "") .. name
        .. (if model.effort ~= "" then " · " .. model.effort else "")
end

local function truncate(str, max_chars)
    if #str <= max_chars then return str end
    return str:sub(1, max_chars - 1) .. "…"
end

-- The condition on a link. Rules on a model only come from older files.
local function edge_rule(edge)
    if edge.grade then return grades[edge.grade] .. " complexity" end
    if edge.when then return (if edge.when == "with" then "With " else "Without ") .. (edge.author or "no model") end
    return nil
end

local function tries_label(edge)
    return if edge.maxRounds == "unlimited" then "Until pass"
        else tostring(edge.maxRounds) .. (if edge.maxRounds == 1 then " retry" else " retries")
end

local function edge_caption(edge)
    local label = outcomes[edge.outcome] or edge.outcome
    local rule = edge_rule(edge)
    if rule then label ..= " · " .. rule end
    if edge.maxRounds then label ..= " · " .. tries_label(edge) end
    return label
end

local function flow_edge_label(edge)
    local parts = {}
    if edge.outcome and edge.outcome ~= "always" then
        parts[#parts + 1] = outcomes[edge.outcome] or edge.outcome
    end
    if edge.grade then parts[#parts + 1] = grades[edge.grade] end
    if edge.when then
        local model = short_model(edge.author)
        if model == "" then model = "model" end
        parts[#parts + 1] = (if edge.when == "with" then "With " else "Without ") .. truncate(model, 14)
    end
    if edge.maxRounds then
        parts[#parts + 1] = tries_label(edge)
    end
    if #parts == 0 then return nil end
    return truncate(table.concat(parts, " · "), 24)
end

local function step_name(step)
    return if step.title == "" then step.id else step.title
end

local function index(graph)
    local nodes, outgoing, review_groups = {}, {}, {}
    for _, step in ipairs(graph.steps) do
        nodes[step.id], outgoing[step.id] = step, {}
    end
    for _, edge in ipairs(graph.edges) do
        if nodes[edge.from] and nodes[edge.to] then
            table.insert(outgoing[edge.from], edge)
            if nodes[edge.to].kind == "review" then
                review_groups[edge.from .. ":" .. edge.outcome] = true
            end
        end
    end
    local routes = {}
    for _, edge in ipairs(graph.edges) do
        if review_groups[edge.from .. ":" .. edge.outcome] then table.insert(routes, edge) end
    end
    return nodes, outgoing, routes
end

-- Exact pixel metrics mirrored in pane.css so cards, SVG wires/arrowheads, and canvas pills align 1:1.
-- A card holds its head, two title lines and the step ID, then one line for each piece of its model line.
local CARD_H = 81
local LINE_H = 12
local CARD_PAD_Y = 26
local CARD_PAD_X = 10
local CARD_TEXT_X = 11
-- The model text is 9.5px mono: most faces advance 0.6 of that, and 0.62 leaves room for wider ones.
local CELL_W = 9.5 * 0.62
local HALF_COL = { 128, 112, 104, 98, 94, 90 }
local LANE_W = { [0] = 14, [1] = 110, [2] = 144, [3] = 178 }

local function estimate_text_width(str)
    local w = 0
    for _, code in utf8.codes(str) do
        if code == 32 or code == 46 or code == 44 or code == 183 or code == 105 or code == 108 or code == 106
            or code == 116 or code == 73 or code == 49 or code == 102 or code == 114 then
            w += 4.1
        elseif code == 109 or code == 119 or code == 77 or code == 87 then
            w += 8.2
        elseif code >= 65 and code <= 90 then
            w += 6.7
        else
            w += 5.9
        end
    end
    return w
end

-- Characters beyond Latin, Greek, Cyrillic and punctuation can be drawn twice as wide.
local function cells(char)
    local code = utf8.codepoint(char)
    return if code < 0x530 or (code >= 0x2010 and code < 0x2070) then 1 else 2
end

-- Lines of at most `limit` cells that keep every character: joined, they are the text again.
-- A line ends after " · " if it can, else after "-", ".", "/" or a space, else inside a word.
local function wrap(text, limit)
    if not utf8.len(text) then return { text } end
    local chars = {}
    for char in text:gmatch(utf8.charpattern) do chars[#chars + 1] = char end
    local lines, first = {}, 1
    while first <= #chars do
        local past, used = first, 0
        while past <= #chars and used + cells(chars[past]) <= limit do
            used += cells(chars[past])
            past += 1
        end
        local stop = past
        if past <= #chars then
            local part, word
            -- A trailing space takes no room, so it may sit one past the limit.
            for at = past + 1, first + 1, -1 do
                local last = chars[at - 1]
                if last == " " and chars[at - 2] == "·" and chars[at - 3] == " " and at - 2 >= first then
                    part = at
                    break
                end
                if not word and (last == " " or (at <= past and (last == "-" or last == "." or last == "/"))) then word = at end
            end
            stop = part or word or past
        end
        lines[#lines + 1] = table.concat(chars, "", first, stop - 1)
        first = stop
    end
    return lines
end

local function spread(i, total, half)
    if total <= 1 then return 0 end
    return (i - (total + 1) / 2) / ((total - 1) / 2) * half
end

local function branch_bias(edge)
    if not edge then return 0 end
    if edge.outcome == "pass" then return -0.35 end
    if edge.outcome == "fail" then return 0.25 end
    if edge.outcome == "exhausted" then return 0.4 end
    if edge.grade == "easy" then return -0.4 end
    if edge.grade == "medium" or edge.when == "without" then return -0.25 end
    if edge.grade == "hard" or edge.when == "with" then return 0.25 end
    return 0
end

local function arrow_polygon(tx, ty, dir)
    -- dir: "down" (into top), "right" (into left), "left" (into right)
    if dir == "down" then
        return string.format("%.1f,%.1f %.1f,%.1f %.1f,%.1f", tx, ty, tx - 5, ty - 9, tx + 5, ty - 9)
    elseif dir == "right" then
        return string.format("%.1f,%.1f %.1f,%.1f %.1f,%.1f", tx, ty, tx - 9, ty - 5, tx - 9, ty + 5)
    else
        return string.format("%.1f,%.1f %.1f,%.1f %.1f,%.1f", tx, ty, tx + 9, ty - 5, tx + 9, ty + 5)
    end
end

local function rounded_back_path(x1, y1, lx, x2, y2)
    local dy = y1 - y2
    local r = math.min(16, math.abs(x1 - lx) * 0.45, math.abs(dy) * 0.35)
    local s = if dy >= 0 then -1 else 1
    return string.format(
        "M %.1f %.1f L %.1f %.1f Q %.1f %.1f %.1f %.1f L %.1f %.1f Q %.1f %.1f %.1f %.1f L %.1f %.1f",
        x1, y1, lx + r, y1, lx, y1, lx, y1 + s * r,
        lx, y2 - s * r, lx, y2, lx + r, y2, x2, y2
    )
end

local function rounded_right_path(x1, y1, lx, x2, y2)
    local dy = y2 - y1
    local r = math.min(16, math.abs(lx - x1) * 0.45, math.abs(dy) * 0.35)
    local s = if dy >= 0 then 1 else -1
    return string.format(
        "M %.1f %.1f L %.1f %.1f Q %.1f %.1f %.1f %.1f L %.1f %.1f Q %.1f %.1f %.1f %.1f L %.1f %.1f",
        x1, y1, lx - r, y1, lx, y1, lx, y1 + s * r,
        lx, y2 - s * r, lx, y2, lx - r, y2, x2, y2
    )
end

local function cubic_chain(points)
    local parts = { string.format("M %.1f %.1f", points[1].x, points[1].y) }
    for i = 1, #points - 1 do
        local a, b = points[i], points[i + 1]
        local my = (a.y + b.y) * 0.5
        parts[#parts + 1] = string.format("C %.1f %.1f %.1f %.1f %.1f %.1f", a.x, my, b.x, my, b.x, b.y)
    end
    return table.concat(parts, " ")
end

local function layout_graph(graph, nodes, outgoing)
    local declared = {}
    for i, step in ipairs(graph.steps) do declared[step.id] = i end

    -- 1. Reachability from entry (over all edges) + unbounded-first DFS so bounded retry/correction
    -- loops (maxRounds) never invert the forward execution order of the DAG.
    local reachable = {}
    if nodes[graph.entry] then
        local rq, rh = { graph.entry }, 1
        reachable[graph.entry] = true
        while rh <= #rq do
            local cur = rq[rh]
            rh += 1
            for _, edge in ipairs(outgoing[cur]) do
                if not reachable[edge.to] then
                    reachable[edge.to] = true
                    rq[#rq + 1] = edge.to
                end
            end
        end
    end

    local color, back_edge = {}, {}
    local function dfs(id, allow_bounded)
        color[id] = 1
        for _, edge in ipairs(outgoing[id]) do
            if not allow_bounded and edge.maxRounds then continue end
            local to = edge.to
            if color[to] == 1 then
                back_edge[edge.id] = true
            elseif not color[to] then
                dfs(to, allow_bounded)
            end
        end
        color[id] = 2
    end
    -- Pass A: unbounded edges first (guaranteed acyclic on valid workflows).
    if nodes[graph.entry] then dfs(graph.entry, false) end
    for _, step in ipairs(graph.steps) do
        if reachable[step.id] and not color[step.id] then dfs(step.id, false) end
    end
    -- Pass B: any step only reachable through a bounded edge, plus remaining unreachable components.
    for _, step in ipairs(graph.steps) do
        if not color[step.id] then dfs(step.id, true) end
    end

    -- 2. Longest-path topological rank on the reachable forward DAG (excluding bounded retry edges
    -- unless a target has no unbounded incoming path).
    local unbounded_in = {}
    for _, edge in ipairs(graph.edges) do
        if not back_edge[edge.id] and not edge.maxRounds and nodes[edge.from] and nodes[edge.to]
            and reachable[edge.from] and reachable[edge.to] then
            unbounded_in[edge.to] = true
        end
    end

    local rank, indeg, fwd_out = {}, {}, {}
    for _, step in ipairs(graph.steps) do
        indeg[step.id] = 0
        fwd_out[step.id] = {}
    end
    for _, edge in ipairs(graph.edges) do
        if not back_edge[edge.id] and nodes[edge.from] and nodes[edge.to]
            and reachable[edge.from] and reachable[edge.to] then
            if edge.maxRounds and (edge.to == graph.entry or unbounded_in[edge.to]) then
                back_edge[edge.id] = true
            else
                table.insert(fwd_out[edge.from], edge.to)
                indeg[edge.to] += 1
            end
        end
    end
    local q, head, max_rank = {}, 1, 0
    for _, step in ipairs(graph.steps) do
        if reachable[step.id] and indeg[step.id] == 0 then
            rank[step.id] = 1
            q[#q + 1] = step.id
        end
    end
    while head <= #q do
        local u = q[head]
        head += 1
        if rank[u] > max_rank then max_rank = rank[u] end
        for _, v in ipairs(fwd_out[u]) do
            if (rank[v] or 0) < rank[u] + 1 then rank[v] = rank[u] + 1 end
            indeg[v] -= 1
            if indeg[v] == 0 then q[#q + 1] = v end
        end
    end

    -- Split any rank with > 6 reachable steps so the column grid stays bounded.
    local by_rank = {}
    for r = 1, max_rank do by_rank[r] = {} end
    for _, step in ipairs(graph.steps) do
        if reachable[step.id] then
            local r = rank[step.id] or 1
            by_rank[r] = by_rank[r] or {}
            table.insert(by_rank[r], step.id)
        end
    end
    local expanded_rows = {}
    for r = 1, max_rank do
        local list = by_rank[r] or {}
        if #list <= 6 then
            if #list > 0 then expanded_rows[#expanded_rows + 1] = list end
        else
            for i = 1, #list, 4 do
                local chunk = {}
                for j = i, math.min(i + 3, #list) do chunk[#chunk + 1] = list[j] end
                expanded_rows[#expanded_rows + 1] = chunk
            end
        end
    end
    for r, list in ipairs(expanded_rows) do
        for _, id in ipairs(list) do rank[id] = r end
    end
    max_rank = #expanded_rows

    -- Unreachable steps sit cleanly below the main flow, up to 4 per row.
    local orphans = {}
    for _, step in ipairs(graph.steps) do
        if not reachable[step.id] then orphans[#orphans + 1] = step.id end
    end
    for idx, id in ipairs(orphans) do
        local r = max_rank + 1 + math.floor((idx - 1) / 4)
        rank[id] = r
        expanded_rows[r] = expanded_rows[r] or {}
        table.insert(expanded_rows[r], id)
    end
    local total_rows = math.max(1, #expanded_rows)

    -- Build row items (real steps + virtual dummy waypoints for multi-rank forward edges).
    local rows = {}
    for r = 1, total_rows do
        rows[r] = {}
        for _, id in ipairs(expanded_rows[r] or {}) do
            rows[r][#rows[r] + 1] = { key = "s:" .. id, kind = "step", id = id, order = declared[id] }
        end
    end

    -- 3. Classify every edge and insert virtual pass-through slots where intermediate rows have room.
    local edge_mode = {}
    local edge_dummies = {}
    local back_edges, skip_edges, self_loops = {}, {}, {}
    local edge_index = {}
    for idx, edge in ipairs(graph.edges) do
        edge_index[edge.id] = idx
        local a, b = rank[edge.from], rank[edge.to]
        if a and b then
            if edge.from == edge.to then
                edge_mode[edge.id] = "loop"
                self_loops[#self_loops + 1] = edge
            elseif back_edge[edge.id] or b <= a then
                edge_mode[edge.id] = "back"
                back_edges[#back_edges + 1] = edge
            elseif b == a + 1 then
                edge_mode[edge.id] = "direct"
            else
                local fits = (b - a) <= 5
                if fits then
                    for r = a + 1, b - 1 do
                        if #(rows[r] or {}) >= 4 then
                            fits = false
                            break
                        end
                    end
                end
                if fits then
                    edge_mode[edge.id] = "threaded"
                    local chain = {}
                    for r = a + 1, b - 1 do
                        local item = {
                            key = "d:" .. edge.id .. ":" .. r,
                            kind = "dummy",
                            edge = edge,
                            order = declared[edge.from] + 0.01 * idx,
                        }
                        rows[r][#rows[r] + 1] = item
                        chain[#chain + 1] = item
                    end
                    edge_dummies[edge.id] = chain
                else
                    edge_mode[edge.id] = "skip"
                    skip_edges[#skip_edges + 1] = edge
                end
            end
        end
    end

    -- 4. Crossing minimization (barycenter sweep across adjacent ranks).
    local parents, children = {}, {}
    local function link_keys(p, c, edge)
        parents[c] = parents[c] or {}
        children[p] = children[p] or {}
        table.insert(parents[c], { key = p, bias = branch_bias(edge), order = edge_index[edge.id] or 0 })
        table.insert(children[p], { key = c, bias = 0, order = edge_index[edge.id] or 0 })
    end
    for _, edge in ipairs(graph.edges) do
        local mode = edge_mode[edge.id]
        if mode == "direct" then
            link_keys("s:" .. edge.from, "s:" .. edge.to, edge)
        elseif mode == "threaded" then
            local chain = edge_dummies[edge.id]
            link_keys("s:" .. edge.from, chain[1].key, edge)
            for i = 1, #chain - 1 do link_keys(chain[i].key, chain[i + 1].key, edge) end
            link_keys(chain[#chain].key, "s:" .. edge.to, edge)
        end
    end

    local pos = {}
    local function refresh_pos(r)
        local list = rows[r]
        local n = #list
        for i, item in ipairs(list) do
            pos[item.key] = if n <= 1 then 0 else (i - (n + 1) / 2)
        end
    end
    for r = 1, total_rows do refresh_pos(r) end

    local function sort_row(r, neighbors)
        local list = rows[r]
        if #list <= 1 then return end
        local score = {}
        for idx, item in ipairs(list) do
            local nb = neighbors[item.key]
            if nb and #nb > 0 then
                local sum, bias = 0, 0
                for _, ref in ipairs(nb) do
                    sum += (pos[ref.key] or 0)
                    bias += ref.bias
                end
                score[item.key] = (sum / #nb) + (bias / #nb) * 0.25
            else
                score[item.key] = pos[item.key] or idx
            end
        end
        table.sort(list, function(a, b)
            local sa, sb = score[a.key], score[b.key]
            if math.abs(sa - sb) > 1e-4 then return sa < sb end
            return a.order < b.order
        end)
        refresh_pos(r)
    end

    for _ = 1, 3 do
        for r = 2, total_rows do sort_row(r, parents) end
        for r = total_rows - 1, 1, -1 do sort_row(r, children) end
    end

    -- 5. Compute sub-column slots first so side-aware retry lanes never pass behind sibling cards.
    local cols = 1
    for r = 1, total_rows do
        if #rows[r] > cols then cols = #rows[r] end
    end
    cols = math.min(6, cols)
    local half_col = HALF_COL[cols]
    local card_w = 2 * half_col - 2 * CARD_PAD_X

    local sub_of, row_steps = {}, {}
    for r = 1, total_rows do
        local list = rows[r]
        local base = cols - #list
        row_steps[r] = {}
        for i, item in ipairs(list) do
            local sub = base + (i - 1) * 2
            sub_of[item.key] = sub
            if item.kind == "step" then
                table.insert(row_steps[r], { id = item.id, sub = sub })
            end
        end
    end

    local function has_card_left(step_id)
        local r = rank[step_id]
        local sub = sub_of["s:" .. step_id]
        for _, other in ipairs(row_steps[r] or {}) do
            if other.sub < sub then return true end
        end
        return false
    end
    local function has_card_right(step_id)
        local r = rank[step_id]
        local sub = sub_of["s:" .. step_id]
        for _, other in ipairs(row_steps[r] or {}) do
            if other.sub > sub then return true end
        end
        return false
    end

    -- Route each back-edge around the side closest to its endpoints (avoiding cutting behind cards).
    local left_backs, right_side_edges = {}, {}
    local back_side = {}
    local center_sub = cols - 1
    for _, edge in ipairs(back_edges) do
        local blocked_left = has_card_left(edge.from) or has_card_left(edge.to)
        local blocked_right = has_card_right(edge.from) or has_card_right(edge.to)
        local sa, sb = sub_of["s:" .. edge.from] or 0, sub_of["s:" .. edge.to] or 0
        local on_right = (blocked_left and not blocked_right)
            or (not blocked_right and cols >= 2 and sa > center_sub and sb > center_sub)
        if on_right then
            back_side[edge.id] = "right"
            right_side_edges[#right_side_edges + 1] = edge
        else
            back_side[edge.id] = "left"
            left_backs[#left_backs + 1] = edge
        end
    end
    for _, edge in ipairs(skip_edges) do
        right_side_edges[#right_side_edges + 1] = edge
    end

    -- Interval-pack nested lanes shortest-span-first so short retries sit inner and never cross long loops.
    local function pack_lanes(list)
        local sorted = table.clone(list)
        table.sort(sorted, function(a, b)
            local span_a = math.abs((rank[a.from] or 0) - (rank[a.to] or 0))
            local span_b = math.abs((rank[b.from] or 0) - (rank[b.to] or 0))
            if span_a ~= span_b then return span_a < span_b end
            return edge_index[a.id] < edge_index[b.id]
        end)
        local lanes, assigned = {}, {}
        for _, edge in ipairs(sorted) do
            local r1, r2 = rank[edge.from] or 0, rank[edge.to] or 0
            local lo, hi = math.min(r1, r2), math.max(r1, r2)
            local chosen
            for li, intervals in ipairs(lanes) do
                local free = true
                for _, iv in ipairs(intervals) do
                    if not (hi < iv[1] or lo > iv[2]) then
                        free = false
                        break
                    end
                end
                if free then
                    chosen = li
                    intervals[#intervals + 1] = { lo, hi }
                    break
                end
            end
            if not chosen then
                chosen = #lanes + 1
                lanes[chosen] = { { lo, hi } }
            end
            assigned[edge.id] = chosen
        end
        return assigned, #lanes
    end

    local left_lane_idx, left_lanes_total = pack_lanes(left_backs)
    local right_lane_idx, right_lanes_total = pack_lanes(right_side_edges)
    local back_lane_count = math.min(3, left_lanes_total)
    local right_lane_count = math.min(3, math.max(right_lanes_total, if #self_loops > 0 then 1 else 0))
    local left_w = LANE_W[back_lane_count]
    local right_w = LANE_W[right_lane_count]
    local width = left_w + 2 * cols * half_col + right_w

    -- Final exact pixel boxes & virtual waypoints using the packed lane widths.
    -- A row is as tall as its longest model line needs, and its cards share that height.
    local limit = math.floor((card_w - 2 * CARD_TEXT_X) / CELL_W)
    local boxes, waypoints, card_slots = {}, {}, {}
    local height = 0
    for r = 1, total_rows do
        local lines, most = {}, 0
        for _, item in ipairs(rows[r]) do
            if item.kind == "step" then
                local model = nodes[item.id].model
                lines[item.id] = if model and model.selector ~= "" then wrap(card_line(model), limit) else {}
                most = math.max(most, #lines[item.id])
            end
        end
        local card_h = CARD_H + most * LINE_H
        local top = height + CARD_PAD_Y
        height = top + card_h + CARD_PAD_Y
        for _, item in ipairs(rows[r]) do
            local sub = sub_of[item.key]
            local cx = left_w + (sub + 1) * half_col
            if item.kind == "step" then
                local box = {
                    row = r,
                    col_class = "pa-c" .. tostring(sub + 1),
                    left = left_w + sub * half_col + CARD_PAD_X,
                    right = left_w + sub * half_col + CARD_PAD_X + card_w,
                    top = top,
                    bottom = top + card_h,
                    cx = cx,
                    cy = top + card_h * 0.5,
                    lines = lines[item.id],
                }
                boxes[item.id] = box
                card_slots[item.id] = box
            else
                waypoints[item.key] = { x = cx, top = top, bottom = top + card_h }
            end
        end
    end

    -- 6. Order ports on each card so outgoing/incoming wires never cross at the card edge.
    local fwd_out_list, fwd_in_list, pair_edges = {}, {}, {}
    local left_out_list, left_in_list, right_out_list, right_in_list, loop_list = {}, {}, {}, {}, {}
    local function push(map, k, v)
        local t = map[k]
        if not t then
            t = {}
            map[k] = t
        end
        t[#t + 1] = v
    end

    local function first_target_x(edge)
        local chain = edge_dummies[edge.id]
        if chain then return waypoints[chain[1].key].x end
        return boxes[edge.to].cx
    end
    local function last_source_x(edge)
        local chain = edge_dummies[edge.id]
        if chain then return waypoints[chain[#chain].key].x end
        return boxes[edge.from].cx
    end

    for _, edge in ipairs(graph.edges) do
        local mode = edge_mode[edge.id]
        if mode == "direct" or mode == "threaded" then
            push(fwd_out_list, edge.from, edge)
            push(fwd_in_list, edge.to, edge)
            if mode == "direct" then push(pair_edges, edge.from .. "\0" .. edge.to, edge) end
        elseif mode == "back" and back_side[edge.id] == "left" then
            push(left_out_list, edge.from, edge)
            push(left_in_list, edge.to, edge)
        elseif mode == "back" or mode == "skip" then
            push(right_out_list, edge.from, edge)
            push(right_in_list, edge.to, edge)
        elseif mode == "loop" then
            push(loop_list, edge.from, edge)
        end
    end

    local out_port, in_port, pair_pos = {}, {}, {}
    for _, list in pairs(fwd_out_list) do
        table.sort(list, function(a, b)
            local xa, xb = first_target_x(a), first_target_x(b)
            if math.abs(xa - xb) > 1e-3 then return xa < xb end
            local ba, bb = branch_bias(a), branch_bias(b)
            if ba ~= bb then return ba < bb end
            return edge_index[a.id] < edge_index[b.id]
        end)
        for i, edge in ipairs(list) do out_port[edge.id] = spread(i, #list, math.min(54, card_w * 0.28)) end
    end
    for _, list in pairs(fwd_in_list) do
        table.sort(list, function(a, b)
            local xa, xb = last_source_x(a), last_source_x(b)
            if math.abs(xa - xb) > 1e-3 then return xa < xb end
            return edge_index[a.id] < edge_index[b.id]
        end)
        for i, edge in ipairs(list) do in_port[edge.id] = spread(i, #list, math.min(54, card_w * 0.28)) end
    end
    for _, list in pairs(pair_edges) do
        if #list > 1 then
            for i, edge in ipairs(list) do pair_pos[edge.id] = spread(i, #list, 26) end
        end
    end

    local function assign_side_offsets(groups, half, descending_from)
        local map = {}
        for _, list in pairs(groups) do
            table.sort(list, function(a, b)
                local ra, rb = rank[a.from] or 0, rank[b.from] or 0
                if ra ~= rb then
                    if descending_from then return ra > rb else return ra < rb end
                end
                return edge_index[a.id] < edge_index[b.id]
            end)
            for i, edge in ipairs(list) do map[edge.id] = spread(i, #list, half) end
        end
        return map
    end
    -- For incoming side ports, longer/deeper loops enter higher (above shorter inner loops) so lanes never cross.
    local left_oy = assign_side_offsets(left_out_list, 20, false)
    local left_iy = assign_side_offsets(left_in_list, 20, true)
    local right_oy = assign_side_offsets(right_out_list, 20, false)
    local right_iy = assign_side_offsets(right_in_list, 20, true)
    local loop_seq = {}
    for _, list in pairs(loop_list) do
        for i, edge in ipairs(list) do loop_seq[edge.id] = i end
    end

    -- Lane 1 sits closest to the cards; higher lanes nest cleanly outward.
    local left_lane_x, right_lane_x = {}, {}
    for _, edge in ipairs(left_backs) do
        local li = left_lane_idx[edge.id] or 1
        if left_lanes_total <= 1 then
            left_lane_x[edge.id] = left_w * 0.5
        else
            local inner = left_w - 28
            local outer = 34
            left_lane_x[edge.id] = inner - (li - 1) * ((inner - outer) / (left_lanes_total - 1))
        end
    end
    for _, edge in ipairs(right_side_edges) do
        local li = right_lane_idx[edge.id] or 1
        if right_lanes_total <= 1 then
            right_lane_x[edge.id] = width - right_w * 0.5
        else
            local inner = width - right_w + 28
            local outer = width - 34
            right_lane_x[edge.id] = inner + (li - 1) * ((outer - inner) / (right_lanes_total - 1))
        end
    end

    -- 7. Build final SVG paths, arrowhead polygons, port dots, and collision-free label anchors.
    local paths, placed_pills = {}, {}
    local function rect_overlaps(a, b, pad)
        return not (a.x + a.w + pad <= b.x or b.x + b.w + pad <= a.x
            or a.y + a.h + pad <= b.y or b.y + b.h + pad <= a.y)
    end

    local function place_pill(cx, cy, label)
        local pw = math.max(44, math.min(164, math.ceil(25 + estimate_text_width(label))))
        local ph = 22
        local function clamp(x, y)
            return math.max(6, math.min(width - pw - 6, x)), math.max(6, math.min(height - ph - 6, y))
        end
        local cand_x, cand_y = clamp(cx - pw * 0.5, cy - ph * 0.5)
        local offsets = {
            { 0, 0 }, { 0, -20 }, { 0, 20 }, { -46, 0 }, { 46, 0 },
            { -46, -18 }, { 46, -18 }, { -46, 18 }, { 46, 18 },
            { -82, 0 }, { 82, 0 }, { -82, -16 }, { 82, -16 }, { -82, 16 }, { 82, 16 },
            { 0, -42 }, { 0, 42 },
        }
        local best = { x = cand_x, y = cand_y, w = pw, h = ph }
        local free = false
        for _, off in ipairs(offsets) do
            local tx, ty = clamp(cx - pw * 0.5 + off[1], cy - ph * 0.5 + off[2])
            local box = { x = tx, y = ty, w = pw, h = ph }
            local hit = false
            for _, card in pairs(boxes) do
                if rect_overlaps(box, { x = card.left, y = card.top, w = card_w, h = card.bottom - card.top }, 4) then
                    hit = true
                    break
                end
            end
            if not hit then
                for _, other in ipairs(placed_pills) do
                    if rect_overlaps(box, other, 4) then
                        hit = true
                        break
                    end
                end
            end
            if not hit then
                best, free = box, true
                break
            end
        end
        if not free then
            -- Crowded channel: slide sideways in small steps (two thin rows fit between cards) and keep the least covered spot.
            local least = math.huge
            for step = 0, 10 do
                for _, dy in ipairs({ 0, -12.5, 12.5 }) do
                    for _, side in ipairs({ -1, 1 }) do
                        local tx, ty = clamp(cx - pw * 0.5 + side * step * 12, cy - ph * 0.5 + dy)
                        local box = { x = tx, y = ty, w = pw, h = ph }
                        local cost = step
                        for _, card in pairs(boxes) do
                            if rect_overlaps(box, { x = card.left, y = card.top, w = card_w, h = card.bottom - card.top }, 2) then cost += 10000 end
                        end
                        for _, other in ipairs(placed_pills) do
                            if rect_overlaps(box, other, 2) then
                                cost += 100 + math.max(0, math.min(tx + pw, other.x + other.w) - math.max(tx, other.x))
                                    * math.max(0, math.min(ty + ph, other.y + ph) - math.max(ty, other.y))
                            end
                        end
                        if cost < least then best, least = box, cost end
                    end
                end
            end
        end
        placed_pills[#placed_pills + 1] = best
        return best
    end

    for _, edge in ipairs(graph.edges) do
        local mode = edge_mode[edge.id]
        if not mode then continue end
        local a, b = boxes[edge.from], boxes[edge.to]
        local d, arrow, sx, sy, lx, ly, is_back
        if mode == "direct" then
            sx, sy = a.cx + (out_port[edge.id] or 0), a.bottom
            local ex, ey = b.cx + (in_port[edge.id] or 0), b.top - 1
            local bow = pair_pos[edge.id] or 0
            local my = (sy + ey) * 0.5
            if bow ~= 0 then
                d = string.format("M %.1f %.1f C %.1f %.1f %.1f %.1f %.1f %.1f",
                    sx, sy, sx + bow, my, ex + bow, my, ex, ey - 2)
                lx, ly = (sx + ex) * 0.5 + bow * 0.75, my
            else
                d = string.format("M %.1f %.1f C %.1f %.1f %.1f %.1f %.1f %.1f",
                    sx, sy, sx, my, ex, my, ex, ey - 2)
                lx, ly = (sx + ex) * 0.5, my
            end
            arrow = arrow_polygon(ex, ey, "down")
        elseif mode == "threaded" then
            sx, sy = a.cx + (out_port[edge.id] or 0), a.bottom
            local ex, ey = b.cx + (in_port[edge.id] or 0), b.top - 1
            local pts = { { x = sx, y = sy } }
            -- Straight down past each row, so a wire only moves sideways between rows, clear of tall cards.
            for _, item in ipairs(edge_dummies[edge.id]) do
                local way = waypoints[item.key]
                pts[#pts + 1] = { x = way.x, y = way.top }
                pts[#pts + 1] = { x = way.x, y = way.bottom }
            end
            pts[#pts + 1] = { x = ex, y = ey - 2 }
            d = cubic_chain(pts)
            arrow = arrow_polygon(ex, ey, "down")
            -- Place label right in the first channel below the branching source card.
            lx = (pts[1].x + pts[2].x) * 0.5
            ly = pts[1].y + CARD_PAD_Y
        elseif mode == "back" and back_side[edge.id] == "left" then
            is_back = true
            sx, sy = a.left, a.cy + (left_oy[edge.id] or 0)
            local ex, ey = b.left - 1, b.cy + (left_iy[edge.id] or 0)
            local lane = left_lane_x[edge.id]
            d = rounded_back_path(sx, sy, lane, ex - 2, ey)
            arrow = arrow_polygon(ex, ey, "right")
            lx, ly = lane, (sy + ey) * 0.5
        elseif mode == "back" then
            is_back = true
            sx, sy = a.right, a.cy + (right_oy[edge.id] or 0)
            local ex, ey = b.right + 1, b.cy + (right_iy[edge.id] or 0)
            local lane = right_lane_x[edge.id]
            d = rounded_right_path(sx, sy, lane, ex + 2, ey)
            arrow = arrow_polygon(ex, ey, "left")
            lx, ly = lane, (sy + ey) * 0.5
        elseif mode == "skip" then
            sx, sy = a.right, a.cy + (right_oy[edge.id] or 0)
            local ex, ey = b.right + 1, b.cy + (right_iy[edge.id] or 0)
            local lane = right_lane_x[edge.id]
            d = rounded_right_path(sx, sy, lane, ex + 2, ey)
            arrow = arrow_polygon(ex, ey, "left")
            lx, ly = lane, (sy + ey) * 0.5
        else -- self-loop
            is_back = true
            local seq = loop_seq[edge.id] or 1
            sx, sy = a.right, a.cy - 18
            local ex, ey = a.right + 1, a.cy + 18
            local apex = a.right + 54 + (seq - 1) * 26
            d = string.format("M %.1f %.1f C %.1f %.1f %.1f %.1f %.1f %.1f",
                sx, sy, apex, sy - 24, apex, ey + 24, ex + 2, ey)
            arrow = arrow_polygon(ex, ey, "left")
            lx, ly = apex, a.cy
        end
        local label = flow_edge_label(edge)
        local pill = if label then place_pill(lx, ly, label) else nil
        paths[#paths + 1] = {
            edge = edge,
            d = d,
            arrow = arrow,
            sx = sx,
            sy = sy,
            lx = lx,
            ly = ly,
            label = label,
            pill = pill,
            back = is_back,
        }
    end

    return {
        rows = total_rows,
        cols = cols,
        back_lanes = back_lane_count,
        right_lanes = right_lane_count,
        width = width,
        height = height,
        slots = card_slots,
        reachable = reachable,
        paths = paths,
    }
end

local function svg_open(layout)
    return string.format(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" focusable="false">',
        layout.width, layout.height
    )
end

local function flow_svg(layout)
    local out = { svg_open(layout) }
    for _, item in ipairs(layout.paths) do
        local outcome = item.edge.outcome or "always"
        local back = if item.back then " pa-flow-back" else ""
        out[#out + 1] = '<path class="pa-flow-line pa-line-' .. outcome .. back .. '" d="' .. item.d .. '" fill="none"/>'
        out[#out + 1] = '<path class="pa-flow-pulse pa-pulse-' .. outcome .. back .. '" d="' .. item.d .. '" fill="none"/>'
        out[#out + 1] = string.format(
            '<circle class="pa-flow-port pa-port-%s" cx="%.1f" cy="%.1f" r="3"/>',
            outcome, item.sx, item.sy
        )
        out[#out + 1] = '<polygon class="pa-flow-arrow pa-arrow-' .. outcome .. '" points="' .. item.arrow .. '"/>'
    end
    out[#out + 1] = "</svg>"
    return table.concat(out)
end

local function focus_svg(layout, selected, nodes)
    local out, any = { svg_open(layout) }, false
    for _, item in ipairs(layout.paths) do
        local edge = item.edge
        if selected == edge.id or (selected and nodes[selected] and edge.from == selected) then
            any = true
            local outcome = edge.outcome or "always"
            local back = if item.back then " pa-flow-back" else ""
            out[#out + 1] = '<path class="pa-flow-focus-glow pa-focus-' .. outcome .. '" d="' .. item.d .. '" fill="none"/>'
            out[#out + 1] = '<path class="pa-flow-focus-line pa-focus-' .. outcome .. back .. '" d="' .. item.d .. '" fill="none"/>'
            out[#out + 1] = '<polygon class="pa-flow-arrow pa-flow-arrow-focus pa-arrow-' .. outcome .. '" points="' .. item.arrow .. '"/>'
        end
    end
    out[#out + 1] = "</svg>"
    return if any then table.concat(out) else nil
end

local outcome_token = {
    always = "--accent",
    pass = "--ok",
    fail = "--bad",
    exhausted = "--warn",
}

local function edge_canvas_items(layout, selected, nodes, selectable)
    local items = {}
    for _, item in ipairs(layout.paths) do
        local edge = item.edge
        local hit = if selectable then edge.id else nil
        local active = selected == edge.id
        local from_selected = selected and nodes[selected] and edge.from == selected
        local tone = outcome_token[edge.outcome or "always"] or "--accent"

        -- Wide transparent hit corridor along the wire so clicking any part of a link selects it.
        if selectable then
            items[#items + 1] = { "path", item.d, stroke = "#00000000", width = 16, hit = hit }
        end

        local pill = item.pill
        local label = item.label
        if not pill and active then
            label = "Always"
            local pw, ph = 56, 22
            pill = {
                x = math.max(6, math.min(layout.width - pw - 6, item.lx - pw * 0.5)),
                y = math.max(6, math.min(layout.height - ph - 6, item.ly - ph * 0.5)),
                w = pw,
                h = ph,
            }
        end

        if pill then
            items[#items + 1] = {
                "rect",
                pill.x, pill.y, pill.w, pill.h,
                fill = if active then "--bg-6" else "--bg-4",
                stroke = if active or from_selected then tone else "--l3",
                width = if active then 1.8 else 1,
                radius = 11,
                hit = hit,
            }
            items[#items + 1] = {
                "rect",
                pill.x + 7, pill.y + 8, 6, 6,
                fill = tone,
                radius = 3,
                hit = hit,
            }
            items[#items + 1] = {
                "text",
                pill.x + 17, pill.y + 14.5, label,
                size = 10.5,
                weight = if active then 700 else 600,
                ink = if active then "--t1" else "--t2",
                hit = hit,
            }
        elseif selectable then
            -- Small subtle handle dot on plain unconditional wires so users know they can click it.
            items[#items + 1] = {
                "rect",
                item.lx - 5, item.ly - 5, 10, 10,
                fill = "--bg-4",
                stroke = if from_selected then tone else "--l3",
                width = 1.2,
                radius = 5,
                hit = hit,
            }
            items[#items + 1] = {
                "rect",
                item.lx - 2, item.ly - 2, 4, 4,
                fill = tone,
                radius = 2,
                hit = hit,
            }
        end
    end
    return items
end

local function node(slot, step, lines, graph, selected, selectable, disabled, has_outgoing, reachable, select_action)
    local preset = roles.of(step)
    local classes = "pa-flow-node pa-map-step pa-kind-" .. step.kind .. " pa-role-" .. preset.id
    if graph.entry == step.id then classes ..= " pa-node-entry" end
    if not has_outgoing then classes ..= " pa-node-exit" end
    if not reachable then classes ..= " pa-node-orphan" end
    local model = step.model
    local skills = step.skills
    local tooltip = step.title .. " · " .. step.id .. " · " .. preset.label
        .. (if model and model.selector ~= "" then " · " .. model.selector .. (if model.effort ~= "" then " " .. model.effort else "") else "")
        .. (if skills and #skills > 0 then " · Skills: " .. table.concat(skills, ", ") else "")
    local attrs = { class = classes, ["data-pa-step"] = step.id, title = tooltip }
    if selectable then
        attrs["aria-pressed"] = tostring(selected == step.id)
        attrs.disabled = if disabled then "" else nil
        attrs.on = { click = dispatch(select_action, step.id) }
    end
    local card = el(slot, "card", if selectable then "button" else "div", attrs)
    local head = el(card, "head", "span", { class = "pa-node-head" })
    el(head, "role", "span", { class = "pa-node-role", text = preset.label })
    if graph.entry == step.id then
        el(head, "entry", "span", { class = "pa-node-pill pa-node-pill-entry", text = "Start" })
    elseif not has_outgoing then
        el(head, "exit", "span", { class = "pa-node-pill pa-node-pill-exit", text = "End" })
    end
    if not reachable then
        el(head, "orphan", "span", { class = "pa-node-pill pa-node-pill-orphan", text = "Not reachable" })
    end
    if skills and #skills > 0 then
        el(head, "skills", "span", {
            class = "pa-node-pill pa-node-pill-skills",
            text = tostring(#skills) .. (if #skills == 1 then " skill" else " skills"),
        })
    end
    local title = el(card, "title", "span", { class = "pa-node-title-box" })
    el(title, "text", "span", { class = "pa-node-title", text = if step.title == "" then "Untitled step" else step.title })
    local meta = el(card, "meta", "span", { class = "pa-node-meta" })
    el(meta, "id", "code", { class = "pa-node-id", text = step.id })
    for i, line in ipairs(lines) do
        el(meta, "model-" .. i, "span", { class = "pa-node-model", text = line })
    end
end

local function legend(heading, graph)
    local seen = {}
    for _, edge in ipairs(graph.edges) do seen[edge.outcome or "always"] = true end
    local count = 0
    for _ in pairs(seen) do count += 1 end
    if count == 0 then return end
    local bar = el(heading, "legend", "div", { class = "pa-flow-legend", ["aria-hidden"] = "true" })
    for _, key in ipairs({ "always", "pass", "fail", "exhausted" }) do
        if seen[key] then
            local item = el(bar, key, "span", { class = "pa-legend-item" })
            el(item, "dot", "span", { class = "pa-edge-dot pa-out-" .. key })
            el(item, "text", "span", { text = outcomes[key] })
        end
    end
end

local function map(parent, graph, nodes, outgoing, layout, selected, action, disabled, can_add)
    local selectable = action ~= nil
    local board = el(parent, "map", "section", { class = "pa-board pa-map", ["aria-label"] = "Workflow graph" })
    local heading = el(board, "heading", "div", { class = "pa-board-heading" })
    local caption = el(heading, "caption", "div", { class = "pa-map-caption" })
    local steps = #graph.steps .. (if #graph.steps == 1 then " step" else " steps")
    local count = #graph.edges .. (if #graph.edges == 1 then " link" else " links")
    el(caption, "title", "h2", { class = "pa-graph-title", text = if graph.title == "" then "Untitled workflow" else graph.title })
    el(caption, "kicker", "div", { class = "pa-kicker", text = steps .. " · " .. count })
    local right_head = el(heading, "meta", "div", { class = "pa-map-meta" })
    legend(right_head, graph)
    if selectable then
        el(right_head, "export", "button", {
            class = "pa-button pa-action-export-svg", text = "Export SVG", title = "Save this flowchart as an SVG in your Downloads folder",
            disabled = if disabled then "" else nil,
            on = {
                click = function(ui, ev)
                    ui.send(ev.key, "export-svg", draw_svg(graph, layout, nodes, outgoing, {
                        outcomes = outcomes, text_width = estimate_text_width, line_h = LINE_H,
                    }))
                end,
            },
        })
    end
    if can_add then
        button(right_head, "add-step", "+ Add step", "add-step", nil, disabled or #graph.steps >= 32)
    elseif selectable then
        el(right_head, "hint", "span", { class = "pa-kicker pa-map-hint", text = "Click a step or link to inspect" })
    end

    local scroll = el(board, "scroll", "div", { class = "pa-flow-scroll" })
    local stage_classes = "pa-flow-canvas pa-cols-" .. layout.cols
        .. " pa-bl-" .. layout.back_lanes .. " pa-sl-" .. layout.right_lanes
    local canvas = el(scroll, "canvas", "div", { class = stage_classes })
    el(canvas, "links", "div", { class = "pa-flow-links", ["aria-hidden"] = "true", svg = flow_svg(layout) })
    local focus = focus_svg(layout, selected, nodes)
    if focus then
        el(canvas, "focus", "div", { class = "pa-flow-focus", ["aria-hidden"] = "true", svg = focus })
    end
    local label_props = {
        class = if selectable then "pa-flow-labels pa-flow-labels-interactive" else "pa-flow-labels",
        canvas = edge_canvas_items(layout, selected, nodes, selectable),
    }
    if selectable and not disabled then
        label_props.on = {
            hit = function(ui, ev)
                if ev.value and ev.value ~= "" then ui.send(ev.key, action, ev.value) end
            end,
        }
    end
    el(canvas, "labels", "div", label_props)

    local grid = el(canvas, "grid", "div", { class = "pa-flow-grid", role = "group", ["aria-label"] = "Workflow steps" })
    for _, step in ipairs(graph.steps) do
        local slot_box = layout.slots[step.id]
        if slot_box then
            local slot = el(grid, short_key(step.id), "div", {
                class = "pa-flow-slot pa-r" .. slot_box.row .. " " .. slot_box.col_class,
                motion = { flip = 240 },
            })
            node(slot, step, slot_box.lines, graph, selected, selectable, disabled, #outgoing[step.id] > 0,
                layout.reachable[step.id] == true, action)
        end
    end
end

local function note(parent, step, preset, draft, disabled)
    local group = el(parent, "instructions-field", "div", { class = "pa-field" })
    local head = el(group, "head", "div", { class = "pa-field-head" })
    el(head, "label", "label", { ["for"] = "pa-instructions", text = "Instructions" })
    if (step.instructions or "") ~= preset.instructions then
        el(head, "template", "button", {
            class = "pa-template-link pa-action-apply-role-template",
            text = (if (step.instructions or "") == "" then "Insert " else "Replace with ") .. preset.label .. " template",
            disabled = if disabled then "" else nil,
            on = { click = dispatch("apply-role-template", preset.id) },
        })
    end
    el(group, "input-" .. tostring(draft.gen), "textarea", {
        id = "pa-instructions", rows = "5", maxlength = "4096", value = step.instructions or "",
        placeholder = preset.instructions,
        ["aria-label"] = "Instructions", disabled = if disabled then "" else nil,
        on = { input = dispatch("instructions") },
    })
end

local function step_skills(parent, step, preset, draft, checkout_skills, disabled)
    local skills = step.skills or {}
    local available_set = {}
    for _, slug in ipairs(checkout_skills or {}) do available_set[slug] = true end

    local section = el(parent, "skills", "div", { class = "pa-step-skills" })
    local head = el(section, "head", "div", { class = "pa-links-head" })
    el(head, "label", "span", { class = "pa-kicker", text = "Skills" })
    el(head, "count", "span", { class = "pa-pill", text = tostring(#skills) .. "/8" })

    if #skills == 0 then
        el(section, "hint", "p", { class = "pa-muted", text = preset.skill_hint .. "." })
    else
        local chips = el(section, "chips", "div", { class = "pa-skill-chips" })
        for _, slug in ipairs(skills) do
            local external = not available_set[slug]
            local chip = el(chips, "chip-" .. short_key(slug), "span", {
                class = if external then "pa-skill-chip pa-skill-chip-ext" else "pa-skill-chip",
                title = if external then "Not in this folder (may come from your profile)" else "Found in this folder",
            })
            el(chip, "name", "code", { text = slug })
            if external then
                el(chip, "ext", "span", { class = "pa-skill-ext-tag", text = "ext" })
            end
            el(chip, "rm", "button", {
                class = "pa-skill-remove",
                text = "×",
                ["data-pa-remove-skill"] = slug,
                ["aria-label"] = "Remove skill " .. slug,
                disabled = if disabled then "" else nil,
                on = { click = dispatch("remove-skill", slug) },
            })
        end
    end

    local add_row = el(section, "add-row", "div", { class = "pa-skill-add" })
    el(add_row, "skill-input-" .. tostring(draft.gen), "input", {
        id = "pa-skill-input",
        type = "text",
        value = draft.skill_input or "",
        maxlength = "64",
        placeholder = "skill-slug",
        ["aria-label"] = "Add skill",
        disabled = if disabled or #skills >= 8 then "" else nil,
        on = { input = dispatch("skill-input") },
    })
    el(add_row, "add", "button", {
        class = "pa-button pa-action-add-skill",
        text = "Add",
        disabled = if disabled or #skills >= 8 then "" else nil,
        on = { click = dispatch("add-skill", "") },
    })

    local pick_rows = {}
    for _, slug in ipairs(checkout_skills or {}) do
        if not table.find(skills, slug) then
            pick_rows[#pick_rows + 1] = { id = slug, label = slug }
        end
    end
    el(add_row, "pick-skill", "button", {
        id = "pa-pick-skill",
        class = "pa-button pa-choice pa-pick-skill",
        text = "Folder",
        ["aria-label"] = "Pick skill from folder",
        ["aria-haspopup"] = "menu",
        disabled = if disabled or #skills >= 8 or #pick_rows == 0 then "" else nil,
        on = {
            click = function(ui, ev) ui.menu(ev.key, pick_rows) end,
            menu = function(ui, ev)
                if ev.value ~= "" then ui.send(ev.key, "add-skill", ev.value) end
            end,
        },
    })
end

local function find_model_entry(models_state, model)
    local selector = model and model.selector
    if not models_state or not models_state.catalog or not models_state.catalog.items then return nil end
    if type(selector) ~= "string" or selector == "" then return nil end
    for _, item in ipairs(models_state.catalog.items) do
        if item.selector == selector and item.harness == model.harness then return item end
    end
    return nil
end

-- omp's score for a model, when it has one.
local function intelligence(parent, model)
    if not model or not model.intelligence then return end
    local score = tostring(model.intelligence)
    el(parent, "iq", "span", {
        class = "pa-pill pa-iq", text = "IQ " .. score, title = "Intelligence " .. score .. ", as rated by omp",
        ["aria-label"] = "Intelligence " .. score,
    })
end

local function harness_pill(parent, model)
    if not model or model.selector == "" then return end
    local label = harnesses.labels[harnesses.of(model)]
    el(parent, "harness", "span", { class = "pa-pill pa-harness", text = label, title = label .. " runs this step" })
end

-- Claude Code does not look in .agents/skills, so a step there can lose its skills without any error.
local function missing_skills(parent, step, claude_skills)
    local model = step.model
    local claude = model and (model.harness == "claude-code" or (model.backup and model.backup.harness == "claude-code"))
    if not claude or not claude_skills then return end
    local missing = {}
    for _, slug in ipairs(step.skills or {}) do
        if not table.find(claude_skills, slug) then missing[#missing + 1] = slug end
    end
    if #missing == 0 then return end
    el(parent, "claude-missing", "p", {
        class = "pa-claude-missing", role = "note",
        text = "Claude Code can't find " .. table.concat(missing, ", ")
            .. ". In .claude/skills, add a link with the same name to ../../.agents/skills/" .. (if #missing == 1 then missing[1] else "<name>") .. ".",
    })
end

-- One provider in Pi alone can list hundreds of models.
local shown_models = 50

local function model_options(parent, step, items, query, current, disabled)
    local needle = string.lower(query:match("^%s*(.-)%s*$"))
    local grouped, order = {}, {}
    for idx, item in ipairs(items) do
        local hay = string.lower(item.provider .. " " .. item.name .. " " .. item.selector)
        if needle == "" or string.find(hay, needle, 1, true) then
            if not grouped[item.provider] then
                grouped[item.provider] = {}
                table.insert(order, item.provider)
            end
            table.insert(grouped[item.provider], { idx = idx, item = item })
        end
    end
    if #order == 0 then
        el(parent, "none", "p", { class = "pa-muted pa-model-empty", text = "No matching models for \"" .. query .. "\"." })
        return
    end
    local list = el(parent, "list", "div", { class = "pa-model-list", role = "group", ["aria-label"] = "Logged-in models" })
    for _, provider in ipairs(order) do
        local bucket = grouped[provider]
        local sec = el(list, "prov-" .. short_key(provider), "div", { class = "pa-model-group" })
        local head = el(sec, "head", "div", { class = "pa-model-group-head" })
        el(head, "name", "span", { class = "pa-source-heading", text = provider })
        el(head, "count", "span", { class = "pa-pill", text = tostring(#bucket) })
        for at, entry in ipairs(bucket) do
            if at > shown_models then
                el(sec, "more", "p", { class = "pa-muted pa-model-empty", text = tostring(#bucket - shown_models) .. " more. Type a name above to find them." })
                break
            end
            local item = entry.item
            local active = current.selector == item.selector and current.harness == item.harness
            local option = el(sec, "m" .. entry.idx, "button", {
                class = if active then "pa-button pa-model-option pa-model-option-active" else "pa-button pa-model-option",
                ["aria-current"] = if active then "true" else nil,
                ["data-pa-model-option"] = item.selector, ["data-pa-harness"] = item.harness or "omp",
                disabled = if disabled then "" else nil,
                on = { click = dispatch("pick-model", step.id .. "\n" .. item.selector .. "\n" .. (item.harness or "")) },
            })
            local top = el(option, "top", "span", { class = "pa-model-option-top" })
            el(top, "name", "span", { class = "pa-model-option-name", text = item.name })
            intelligence(top, item)
            if active then el(top, "check", "span", { class = "pa-check", text = "✓", ["aria-hidden"] = "true" }) end
            el(option, "sel", "span", { class = "pa-model-option-sel", text = item.selector })
        end
    end
end

local harness_help = {
    omp = "Runs as a subagent when omp starts the step, in a Tern tab otherwise.",
    pi = "Runs as a subagent when Pi starts the step, in a Tern tab otherwise.",
    ["claude-code"] = "Always runs in a Tern tab.",
}
local no_models = {
    omp = "No logged-in models found. Run omp login, then refresh, or type a selector below.",
    pi = "No logged-in models found. Install Pi, use /login in it, then refresh, or type a selector below.",
    ["claude-code"] = "No models found. Install Claude Code, log in, then refresh, or type a selector below.",
}

-- First the harness, then one of its models.
local function model_picker_panel(parent, step, o)
    local draft, disabled = o.draft, o.disabled
    local catalog, loading = o.models.catalog, o.models.loading
    local harness = draft.model_harness or "omp"
    local items = {}
    for _, item in ipairs(if catalog then catalog.items else {}) do
        if harnesses.of(item) == harness then items[#items + 1] = item end
    end
    local known = #items > 0
    local current = step.model or { selector = "", effort = "" }
    local box = el(parent, "model-picker", "div", { class = "pa-model-drawer", role = "region", ["aria-label"] = "Available models" })
    local tabs = el(box, "harness", "div", { class = "pa-segmented pa-harness-tabs", role = "tablist", ["aria-label"] = "Harness" })
    for _, id in ipairs(harnesses.order) do
        el(tabs, id, "button", {
            class = "pa-segment", role = "tab", text = harnesses.labels[id],
            ["data-pa-harness-tab"] = id, ["aria-selected"] = tostring(id == harness),
            disabled = if disabled then "" else nil, on = { click = dispatch("pick-harness", id) },
        })
    end
    el(box, "help", "p", { class = "pa-kicker pa-harness-help", text = harness_help[harness] })
    local top = el(box, "top", "div", { class = "pa-model-picker-top" })
    local search = el(top, "search", "input", {
        id = "pa-model-search", class = "pa-filter", type = "text", value = draft.model_query, maxlength = "120",
        placeholder = "Filter provider or model…", ["aria-label"] = "Filter models",
        disabled = if disabled then "" else nil, on = { input = dispatch("model-query") },
    })
    if known then o.want_focus("models", search) end
    el(top, "refresh", "button", {
        class = "pa-button pa-model-refresh", text = "↻", title = "Refresh models from logged-in services",
        ["aria-label"] = "Refresh available models", disabled = if disabled or loading then "" else nil,
        on = { click = dispatch("refresh-models", "") },
    })
    if current.selector ~= "" then
        el(top, "clear", "button", {
            class = "pa-button pa-model-clear", text = "Clear", ["aria-label"] = "Clear model",
            disabled = if disabled then "" else nil, on = { click = dispatch("pick-model", step.id .. "\n") },
        })
    end
    el(top, "close", "button", {
        class = "pa-button pa-inspector-close", text = "×", ["aria-label"] = "Close model picker",
        on = { click = dispatch("close-model-picker", "") },
    })

    local note = catalog and catalog.notes and catalog.notes[harness]
    if known then
        model_options(box, step, items, draft.model_query, current, disabled)
    else
        el(box, "empty", "p", {
            class = "pa-muted pa-model-empty",
            text = if loading then "Loading models from logged-in services…"
                else note or (catalog and catalog.error) or no_models[harness],
        })
    end
    if known and not draft.model_custom then
        button(box, "custom", "Use custom selector…", "custom-model", nil, disabled)
    else
        field(box, "selector", "Custom selector (runs in " .. harnesses.labels[harness] .. ")",
            if harnesses.of(current) == harness then current.selector else "", "selector", 160, disabled,
            if harness == "claude-code" then "anthropic/claude-…" else "provider/model", harness)
    end
end

-- One control for a step's model: what is set now, and the picker that changes it.
local function model_combo(parent, step, picker, o)
    local selector = if step.model then step.model.selector else ""
    local known = find_model_entry(o.models, step.model)
    local open = o.draft.model_picker == picker
    local combo = el(parent, "combo", "button", {
        id = if picker == "inspector" then "pa-model" else nil,
        class = "pa-button pa-choice pa-model-combo", ["data-pa-model-picker"] = picker,
        ["aria-expanded"] = tostring(open),
        ["aria-label"] = "Model for " .. step_name(step) .. ": " .. (if selector == "" then "none" else selector),
        disabled = if o.disabled then "" else nil, on = { click = dispatch("toggle-model-picker", picker) },
    })
    local title = el(combo, "title", "span", { class = "pa-model-title" })
    el(title, "name", "span", {
        class = if selector == "" then "pa-model-name pa-model-unset" else "pa-model-name",
        text = if selector == "" then (if step.is_backup then "No backup — click to choose" else "No model — click to choose") elseif known then known.name else short_model(selector),
    })
    intelligence(title, known)
    harness_pill(title, step.model)
    if selector ~= "" then el(combo, "selector", "span", { class = "pa-model-selector", text = selector }) end
    if o.models.loading then
        el(combo, "loading", "span", { class = "pa-kicker", role = "status", text = "Loading models…" })
    end
end

-- Pills for the levels a model declares; free text when it declares none or the saved level is another one.
local function effort_control(parent, step, o)
    local model = step.model or { selector = "", effort = "" }
    local known = find_model_entry(o.models, model)
    local levels = if known then known.thinking else {}
    if #levels > 0 then
        local pills = el(parent, "effort-pills", "div", { class = "pa-effort-pills", role = "group", ["aria-label"] = "Effort" })
        for _, level in ipairs(levels) do
            local active = model.effort == level
            el(pills, "eff-" .. short_key(level), "button", {
                class = if active then "pa-button pa-effort-pill pa-effort-pill-active" else "pa-button pa-effort-pill",
                text = level, ["data-pa-effort-level"] = level, ["aria-pressed"] = tostring(active),
                disabled = if o.disabled then "" else nil, on = { click = dispatch("pick-effort", step.id .. "\n" .. level) },
            })
        end
        if model.effort == "" or table.find(levels, model.effort) then return end
    end
    el(parent, "effort-" .. tostring(o.draft.gen), "input", {
        id = if o.view == "flow" then (if step.is_backup then "pa-backup-effort" else "pa-effort") else nil,
        class = "pa-filter pa-effort-input", type = "text", value = model.effort, maxlength = "32",
        placeholder = "Effort, e.g. high", ["aria-label"] = step_name(step) .. " effort", ["data-pa-role-effort"] = step.id,
        disabled = if o.disabled then "" else nil,
        on = { input = function(ui, ev) ui.send(ev.key, "effort", step.id .. "\n" .. ev.value) end },
    })
end

-- The backup is edited like a step of its own, so it gets the same picker and effort control.
local function backup_slot(step)
    return { id = step.id .. "/backup", title = step_name(step) .. " backup", model = step.model.backup, is_backup = true }
end

local function backup_model(parent, step, o)
    local model = step.model
    if not model or model.selector == "" then return end
    local box = el(parent, "backup-section", "div", { class = "pa-model-section" })
    el(box, "label", "label", { text = "Backup model (optional)" })
    local slot = backup_slot(step)
    model_combo(box, slot, "backup", o)
    if o.draft.model_picker == "backup" then model_picker_panel(box, slot, o) end
    if model.backup then effort_control(box, slot, o) end
    el(box, "hint", "p", { class = "pa-kicker", text = "Takes over when the model's plan is out of quota. Self-review protection checks it too." })
end

local function link_rows(parent, step, outgoing, nodes, action, empty, disabled)
    local links = el(parent, "links", "div", { class = "pa-links" })
    local head = el(links, "head", "div", { class = "pa-links-head" })
    el(head, "label", "span", { class = "pa-kicker", text = "Links from this step" })
    el(head, "count", "span", { class = "pa-pill", text = tostring(#outgoing[step.id]) })
    if #outgoing[step.id] == 0 then el(links, "empty", "p", { class = "pa-muted", text = empty }) end
    for _, edge in ipairs(outgoing[step.id]) do
        local row = el(links, short_key(edge.id), "button", {
            class = "pa-button pa-link-row", ["data-pa-edge"] = edge.id,
            title = edge.id .. " · " .. edge_caption(edge),
            disabled = if disabled then "" else nil, on = { click = dispatch(action, edge.id) },
        })
        el(row, "dot", "span", { class = "pa-edge-dot pa-out-" .. (edge.outcome or "always"), ["aria-hidden"] = "true" })
        local text = el(row, "text", "span", { class = "pa-link-text" })
        local path = el(text, "path", "span", { class = "pa-link-path" })
        el(path, "arrow", "span", { class = "pa-link-arrow", text = "→", ["aria-hidden"] = "true" })
        el(path, "target", "strong", { class = "pa-link-target", text = step_name(nodes[edge.to]) })
        el(text, "rule", "span", { class = "pa-link-rule", text = edge_caption(edge) })
    end
end

local function id_field(parent, id, step, draft, disabled)
    local typed = draft.id_input
    local row = field(parent, "node-id", "ID", typed or id, "node-id", 64, disabled, "lowercase-with-dashes", draft.gen, "rename-id")
    local actions = el(row, "id-actions", "div", { class = "pa-id-actions" })
    if typed and typed ~= id then
        button(actions, "rename", "Rename", "rename-id", nil, disabled, true)
    elseif step then
        el(actions, "from-title", "button", {
            class = "pa-template-link pa-action-id-from-title", text = "Use the title",
            disabled = if disabled then "" else nil, on = { click = dispatch("id-from-title") },
        })
    end
end

local function inspect_step(parent, step, graph, outgoing, nodes, o)
    local draft, disabled = o.draft, o.disabled
    local preset = roles.of(step)
    local full = #graph.steps >= 32 or #graph.edges >= 96
    local head = el(parent, "head", "div", { class = "pa-inspector-head" })
    local top = el(head, "top", "div", { class = "pa-inspector-top" })
    el(top, "heading", "h3", { text = "Step" })
    button(top, "next", "+ Next step", "add-next-step", nil, disabled or full, true)
    local meta = el(head, "meta", "div", { class = "pa-inspector-meta" })
    el(meta, "id", "code", { class = "pa-id", text = step.id })
    if step.id == graph.entry then
        el(meta, "entry", "span", { class = "pa-node-pill pa-node-pill-entry", text = "Start" })
    end
    field(parent, "step-title", "Title", step.title, "step-title", 120, disabled, "Name this step", draft.gen)
    id_field(parent, step.id, step, draft, disabled)
    choice(parent, "role", "Role", preset.label, role_rows, disabled)
    el(parent, "role-summary", "p", { class = "pa-muted pa-role-summary", text = preset.summary })
    if step.kind == "author" then
        choice(parent, "step-grade", "Complexity", builder_grades[step.grade or "any"], builder_grade_rows, disabled)
        el(parent, "step-grade-help", "p", {
            class = "pa-kicker", text = "Work done here counts as at least this complex in later decisions.",
        })
    end

    local model = el(parent, "model-section", "div", { class = "pa-model-section" })
    el(model, "label", "label", { text = "Model & effort", ["for"] = "pa-model" })
    model_combo(model, step, "inspector", o)
    if draft.model_picker == "inspector" then model_picker_panel(model, step, o) end
    effort_control(model, step, o)
    el(model, "hint", "p", { class = "pa-kicker", text = preset.model_hint })
    backup_model(parent, step, o)

    note(parent, step, preset, draft, disabled)
    step_skills(parent, step, preset, draft, o.skills, disabled)
    missing_skills(parent, step, o.claude_skills)
    link_rows(parent, step, outgoing, nodes, "select-node", "No links yet.", disabled)

    local actions = el(parent, "actions", "div", { class = "pa-actions" })
    button(actions, "add-edge", "Add link", "add-edge", nil, disabled or #graph.edges >= 96)
    button(actions, "entry", "Set as start", "entry", nil, disabled or step.id == graph.entry)
    button(actions, "remove", "Delete step", "remove-node", nil, disabled or #graph.steps <= 1)
end

local function model_rule_note(parent, disabled)
    local box = el(parent, "model-rule", "div", { class = "pa-model-rule" })
    el(box, "text", "p", { class = "pa-muted", text = "This decision depends on a specific model. Complexity keeps the same routes and survives a model change." })
    button(box, "use-grades", "Use complexity everywhere", "use-grades", nil, disabled, true)
end

local function inspect_edge(parent, edge, graph, nodes, is_route, o)
    local disabled, gen = o.disabled, o.draft.gen
    local title_count = {}
    for _, step in ipairs(graph.steps) do
        local name = step_name(step)
        title_count[name] = (title_count[name] or 0) + 1
    end
    local rows = {}
    for i, step in ipairs(graph.steps) do
        local name = step_name(step)
        rows[i] = { id = step.id, label = name .. (if title_count[name] > 1 then " (" .. step.id .. ")" else "") }
    end
    local head = el(parent, "head", "div", { class = "pa-inspector-head" })
    el(head, "heading", "h3", { text = "Link" })
    local meta = el(head, "meta", "div", { class = "pa-inspector-meta" })
    el(meta, "id", "code", { class = "pa-id", text = edge.id })
    if is_route then el(meta, "route", "span", { class = "pa-pill pa-pill-route", text = "Review route" }) end
    id_field(parent, edge.id, nil, o.draft, disabled)
    choice(parent, "source", "From", step_name(nodes[edge.from]), rows, disabled)
    choice(parent, "destination", if is_route then "Reviewer" else "To", step_name(nodes[edge.to]), rows, disabled)
    choice(parent, "outcome", "Result", outcomes[edge.outcome], outcome_rows, disabled)
    choice(parent, "grade", "Complexity", if edge.when then edge_rule(edge) else grades[edge.grade or "any"], grade_rows, disabled)
    if edge.when then model_rule_note(parent, disabled) end
    if edge.grade then
        el(parent, "grade-help", "p", { class = "pa-kicker", text = "A complexity without its own link follows the next one up." })
    end
    local unlimited = edge.maxRounds == "unlimited"
    if unlimited or edge.outcome == "fail" then
        choice(parent, "repeat", "Repeat", repeats[if unlimited then "unlimited" else "limited"], repeat_rows, disabled)
    end
    if unlimited then
        el(parent, "repeat-help", "p", { class = "pa-kicker", text = "Never runs out of tries, so it can't have an 'Out of tries' link." })
    else
        field(parent, "rounds", "Retries (optional)", tostring(edge.maxRounds or ""), "rounds", 2, disabled, "1–16", gen)
        el(parent, "rounds-help", "p", { class = "pa-kicker", text = "How many times this link can be taken. The next failure takes the 'Out of tries' link, which a limit needs." })
    end
    local actions = el(parent, "actions", "div", { class = "pa-actions" })
    button(actions, "insert", "Insert step", "insert-step", nil, disabled or #graph.steps >= 32 or #graph.edges >= 96)
    button(actions, "remove", "Delete link", "remove-node", nil, disabled)
end

local function inspector(parent, selected, label)
    return el(parent, "inspect-" .. short_key(selected), "section", { class = "pa-inspector", ["aria-label"] = label })
end

local function inspect_step_readonly(parent, step, graph, outgoing, nodes, o)
    local preset = roles.of(step)
    local head = el(parent, "head", "div", { class = "pa-inspector-head" })
    local top = el(head, "top", "div", { class = "pa-inspector-top" })
    el(top, "role", "span", { class = "pa-node-role pa-role-" .. preset.id, text = preset.label })
    el(top, "close", "button", {
        class = "pa-button pa-inspector-close", text = "×", ["aria-label"] = "Close details",
        on = { click = dispatch("close-inspect", "") },
    })
    el(head, "title", "h3", { text = step_name(step) })
    local meta = el(head, "meta", "div", { class = "pa-inspector-meta" })
    el(meta, "id", "code", { class = "pa-id", text = step.id })
    if graph.entry == step.id then
        el(meta, "entry", "span", { class = "pa-node-pill pa-node-pill-entry", text = "Start" })
    end

    el(parent, "role-summary", "p", { class = "pa-muted pa-role-summary", text = preset.summary })
    if step.grade then
        local grade_sec = el(parent, "grade-sec", "div", { class = "pa-readonly-group" })
        el(grade_sec, "label", "span", { class = "pa-kicker", text = "Complexity" })
        el(grade_sec, "val", "span", { text = grades[step.grade] })
    end

    local model_sec = el(parent, "model-sec", "div", { class = "pa-readonly-group" })
    el(model_sec, "label", "span", { class = "pa-kicker", text = "Model & effort" })
    local model = step.model
    if model and model.selector ~= "" then
        local known = find_model_entry(o.models, model)
        if known then el(model_sec, "name", "strong", { class = "pa-model-name", text = known.name }) end
        el(model_sec, "val", "code", {
            class = "pa-readonly-code",
            text = model_line(model, model.selector),
        })
        if model.backup then
            el(model_sec, "backup-label", "span", { class = "pa-kicker", text = "Backup" })
            el(model_sec, "backup", "code", { class = "pa-readonly-code", text = model_line(model.backup, model.backup.selector) })
        end
    else
        el(model_sec, "val", "span", { class = "pa-muted", text = "No model assigned" })
    end

    local skills = step.skills or {}
    local available = {}
    for _, slug in ipairs(o.skills) do available[slug] = true end
    local skills_sec = el(parent, "skills-sec", "div", { class = "pa-readonly-group" })
    local sk_head = el(skills_sec, "head", "div", { class = "pa-links-head" })
    el(sk_head, "label", "span", { class = "pa-kicker", text = "Skills" })
    el(sk_head, "count", "span", { class = "pa-pill", text = tostring(#skills) })
    if #skills == 0 then
        el(skills_sec, "empty", "span", { class = "pa-muted", text = "No skills attached" })
    else
        local chips = el(skills_sec, "chips", "div", { class = "pa-skill-chips" })
        for _, slug in ipairs(skills) do
            local external = not available[slug]
            local chip = el(chips, "chip-" .. short_key(slug), "span", {
                class = if external then "pa-skill-chip pa-skill-chip-ext" else "pa-skill-chip",
            })
            el(chip, "name", "code", { text = slug })
            if external then el(chip, "ext", "span", { class = "pa-skill-ext-tag", text = "ext" }) end
        end
    end
    missing_skills(skills_sec, step, o.claude_skills)

    local note_sec = el(parent, "note-sec", "div", { class = "pa-readonly-group" })
    el(note_sec, "label", "span", { class = "pa-kicker", text = "Instructions" })
    if step.instructions and step.instructions ~= "" then
        el(note_sec, "note", "pre", { class = "pa-readonly-note", text = step.instructions })
    else
        el(note_sec, "empty", "span", { class = "pa-muted", text = "No instructions set." })
    end

    link_rows(parent, step, outgoing, nodes, "select-saved", "End step (no outgoing links).", o.disabled)

    if not o.read_only then
        local actions = el(parent, "actions", "div", { class = "pa-actions" })
        button(actions, "edit", "Edit this step", "edit", nil, o.disabled, true)
    end
end

local function inspect_edge_readonly(parent, edge, nodes, o)
    local is_review = edge.when ~= nil or (nodes[edge.to] and nodes[edge.to].kind == "review")
    local head = el(parent, "head", "div", { class = "pa-inspector-head" })
    local top = el(head, "top", "div", { class = "pa-inspector-top" })
    el(top, "heading", "h3", { text = if is_review then "Review link" else "Link" })
    el(top, "close", "button", {
        class = "pa-button pa-inspector-close", text = "×", ["aria-label"] = "Close details",
        on = { click = dispatch("close-inspect", "") },
    })
    local meta = el(head, "meta", "div", { class = "pa-inspector-meta" })
    el(meta, "id", "code", { class = "pa-id", text = edge.id })
    el(meta, "outcome", "span", { class = "pa-pill", text = outcomes[edge.outcome] or "Always" })
    if edge.maxRounds then
        el(meta, "rounds", "span", { class = "pa-pill", text = if edge.maxRounds == "unlimited" then repeats.unlimited else tries_label(edge) })
    end

    local function endpoint(key, label, step)
        local g = el(parent, key, "div", { class = "pa-readonly-group" })
        el(g, "label", "span", { class = "pa-kicker", text = label })
        if step then
            el(g, "btn", "button", {
                class = "pa-button pa-link-row",
                text = step_name(step) .. " (" .. step.id .. ")",
                on = { click = dispatch("select-saved", step.id) },
            })
        end
    end
    endpoint("from", "From", nodes[edge.from])
    endpoint("to", if is_review then "Reviewer" else "To", nodes[edge.to])

    local rule = edge_rule(edge)
    if rule then
        local cond = el(parent, "cond", "div", { class = "pa-readonly-group" })
        el(cond, "label", "span", { class = "pa-kicker", text = "Condition" })
        el(cond, "val", "code", {
            class = "pa-readonly-code",
            text = rule,
        })
    end

    if not o.read_only then
        local actions = el(parent, "actions", "div", { class = "pa-actions" })
        button(actions, "edit", "Edit this link", "edit", nil, o.disabled, true)
    end
end

-- Steps worth a row in the Models view: any with a specific role or a model, else all of them.
local function model_steps(graph)
    local items = {}
    for _, step in ipairs(graph.steps) do
        if step.model or roles.of(step).id ~= "step" then items[#items + 1] = step end
    end
    return if #items > 0 then items else graph.steps
end

local function models_view(parent, graph, o)
    local panel = el(parent, "models", "section", { class = "pa-models", ["aria-label"] = "Models" })
    local head = el(panel, "head", "div", { class = "pa-models-row pa-models-head", ["aria-hidden"] = "true" })
    for _, name in ipairs({ "Step", "Model", "Effort" }) do
        el(head, name, "span", { class = "pa-kicker", text = name })
    end
    for _, step in ipairs(model_steps(graph)) do
        local preset = roles.of(step)
        local model = step.model or { selector = "", effort = "" }
        local item = el(panel, "row-" .. short_key(step.id), "div", {
            class = "pa-models-item pa-role-" .. preset.id, ["data-pa-role-step"] = step.id,
        })
        local row = el(item, "row", "div", { class = "pa-models-row" })
        local open = el(row, "step", "button", {
            class = "pa-models-step", title = "Show in Flow", disabled = if o.disabled then "" else nil,
            on = { click = dispatch("reveal", step.id) },
        })
        el(open, "badge", "span", { class = "pa-node-role", text = preset.label })
        el(open, "name", "strong", { class = "pa-models-title", text = step_name(step) })
        local cell = el(row, "model", "div", { class = "pa-models-cell" })
        local effort = el(row, "effort", "div", { class = "pa-models-cell" })
        if o.draft then
            local picker = "role:" .. step.id
            model_combo(cell, step, picker, o)
            effort_control(effort, step, o)
            if o.draft.model_picker == picker then model_picker_panel(item, step, o) end
            if model.selector ~= "" then
                local slot, slot_picker = backup_slot(step), picker .. "/backup"
                local backup_row = el(item, "backup-row", "div", { class = "pa-models-row pa-models-backup" })
                el(backup_row, "label", "span", { class = "pa-kicker", text = "Backup" })
                model_combo(el(backup_row, "model", "div", { class = "pa-models-cell" }), slot, slot_picker, o)
                local backup_effort = el(backup_row, "effort", "div", { class = "pa-models-cell" })
                if model.backup then effort_control(backup_effort, slot, o) end
                if o.draft.model_picker == slot_picker then
                    model_picker_panel(el(item, "backup-picker", "div"), slot, o)
                end
            end
        else
            local known = find_model_entry(o.models, model)
            if model.selector == "" then
                el(cell, "name", "span", { class = "pa-muted", text = "No model" })
            else
                local title = el(cell, "title", "span", { class = "pa-model-title" })
                el(title, "name", "span", { class = "pa-model-name", text = if known then known.name else short_model(model.selector) })
                intelligence(title, known)
                harness_pill(title, model)
                el(cell, "selector", "span", { class = "pa-model-selector", text = model.selector })
            end
            el(effort, "level", "span", {
                class = if model.effort == "" then "pa-muted" else "pa-pill", text = if model.effort == "" then "—" else model.effort,
            })
        end
        if model.backup and not o.draft then
            el(cell, "backup", "span", {
                class = "pa-model-selector", text = "Backup: " .. model_line(model.backup, model.backup.selector),
            })
        end
    end
end

local function detail_fields(parent, graph, o)
    local draft = o.draft
    field(parent, "workflow-title", "Title", graph.title, "workflow-title", 120, o.disabled, "Workflow title", draft.gen)
    if not draft.create then return end
    for _, spec in ipairs({
        { "slug", "Short name", draft.slug, 64, "my-workflow" },
        { "description", "Description", draft.description, 240, "What this workflow does" },
    }) do
        local name = spec[1]
        local row, input = field(parent, "edit-" .. name, spec[2], spec[3], "edit-" .. name, spec[4], o.disabled, spec[5], draft.gen)
        if o.error and draft.prompt == name then
            el(row, "problem", "p", { class = "pa-error", role = "alert", text = o.error })
            o.want_focus("prompt", input)
        end
    end
end

-- Starting points for a new workflow, shown until its steps or links are edited.
local function template_strip(parent, graph, o)
    local strip = el(parent, "templates", "div", { class = "pa-template-strip" })
    local row = el(strip, "row", "div", { class = "pa-template-row", role = "group", ["aria-label"] = "Start from" })
    el(row, "label", "span", { class = "pa-kicker", text = "Start from" })
    local current
    for _, template in ipairs(o.draft.templates) do
        local active = template.id == o.draft.template
        if active then current = template end
        el(row, template.id, "button", {
            class = "pa-button pa-template", ["data-pa-template"] = template.id, title = template.summary,
            text = template.label, ["aria-pressed"] = tostring(active),
            disabled = if o.disabled then "" else nil, on = { click = dispatch("template", template.id) },
        })
    end
    local missing = 0
    for _, step in ipairs(graph.steps) do
        if step.kind ~= "task" and not step.model then missing += 1 end
    end
    el(strip, "summary", "p", {
        class = "pa-muted", role = "status",
        text = current.summary .. (if missing > 0 then " Choose " .. missing .. " models in Models before saving." else ""),
    })
end

local function policy_card(page, action, label, on, hint, o)
    local card = el(page, action .. "-card", "section", { class = "pa-card" })
    local head = el(card, "head", "div", { class = "pa-links-head" })
    el(head, "heading", "h3", { text = label })
    if o.draft then
        local switch = el(head, action, "button", {
            class = "pa-switch pa-action-" .. action, role = "switch", ["aria-checked"] = tostring(on),
            ["aria-label"] = label, disabled = if o.disabled then "" else nil, on = { click = dispatch(action) },
        })
        el(switch, "thumb", "span", { class = "pa-switch-thumb", ["aria-hidden"] = "true" })
    else
        el(head, "value", "span", { class = "pa-pill", text = if on then "On" else "Off" })
    end
    el(card, "hint", "p", { class = "pa-muted", text = hint })
end

local function settings_view(parent, graph, nodes, routes, o)
    local page = el(parent, "settings", "div", { class = "pa-settings" })
    local details = el(page, "details", "section", { class = "pa-card" })
    el(details, "heading", "h3", { text = "Details" })
    if o.draft then
        detail_fields(details, graph, o)
    else
        el(details, "title", "p", { class = "pa-setting-value", text = graph.title })
    end

    policy_card(page, "separation", "Self-review protection", graph.separateAuthors,
        "Block saving if any path lets a model review code it authored as a Builder.", o)
    policy_card(page, "auto-merge", "Auto-merge pull requests", graph.autoMerge == true,
        "Let the workflow merge a finished pull request without asking you. It merges only after the review and every check pass on the latest commit; otherwise the pull request stays open.", o)

    local routing = el(page, "review-routing", "section", { class = "pa-card pa-review-routing" })
    local routing_head = el(routing, "head", "div", { class = "pa-links-head" })
    el(routing_head, "heading", "h3", { text = "Review routes" })
    el(routing_head, "count", "span", { class = "pa-pill", text = tostring(#routes) })
    if #routes == 0 then
        el(routing, "empty", "p", { class = "pa-muted", text = "No links lead to a Reviewer step yet." })
    end
    local model_rules = false
    for _, edge in ipairs(graph.edges) do model_rules = model_rules or edge.when ~= nil end
    if model_rules and o.draft then model_rule_note(routing, o.disabled) end
    for _, edge in ipairs(routes) do
        local target = nodes[edge.to]
        local model = target.model
        local row = el(routing, short_key(edge.id), "button", {
            class = "pa-button pa-review-route", ["data-pa-review-route"] = edge.id, title = "Show in Flow",
            disabled = if o.disabled then "" else nil, on = { click = dispatch("reveal", edge.id) },
        })
        local source = el(row, "source", "span", { class = "pa-route-side" })
        el(source, "from", "span", { class = "pa-kicker", text = "From " .. step_name(nodes[edge.from])
            .. (if edge.outcome ~= "always" then " · " .. outcomes[edge.outcome] else "")
            .. (if edge.maxRounds then " · " .. tries_label(edge) else "") })
        el(source, "rule", "strong", { text = edge_rule(edge) or "Any complexity" })
        el(row, "arrow", "span", { class = "pa-link-arrow", text = "→", ["aria-hidden"] = "true" })
        local reviewer = el(row, "reviewer", "span", { class = "pa-route-side" })
        el(reviewer, "label", "span", { class = "pa-kicker", text = if target.kind == "review" then "Reviewer" else "Not a reviewer" })
        el(reviewer, "step", "strong", { text = step_name(target) })
        if model and model.selector ~= "" then
            el(reviewer, "model", "span", {
                class = "pa-model-selector", text = model_line(model, model.selector),
            })
        end
    end
end

local function flow_view(parent, graph, nodes, outgoing, routes, o)
    local selected = o.selected
    local row = el(parent, "flow", "div", { class = if selected then "pa-flow-view pa-graph-editor" else "pa-flow-view" })
    map(row, graph, nodes, outgoing, layout_graph(graph, nodes, outgoing), selected,
        if o.draft then "select-node" else "select-saved", o.disabled, o.draft ~= nil)
    if not selected then return end
    local panel = inspector(row, selected, if o.draft then "Edit" else "Details")
    local step = nodes[selected]
    if step then
        (if o.draft then inspect_step else inspect_step_readonly)(panel, step, graph, outgoing, nodes, o)
        return
    end
    for _, edge in ipairs(graph.edges) do
        if edge.id ~= selected then continue end
        if o.draft then
            inspect_edge(panel, edge, graph, nodes, table.find(routes, edge) ~= nil, o)
        else
            inspect_edge_readonly(panel, edge, nodes, o)
        end
        break
    end
end

local graph_ui = {}

-- The Flow, Models and Settings views of one workflow. Without o.draft it is read-only.
function graph_ui.studio(parent, graph, o)
    local nodes, outgoing, routes = index(graph)
    local bar = el(parent, "views", "div", { class = "pa-view-bar" })
    local tabs = el(bar, "tabs", "div", { class = "pa-segmented", role = "tablist", ["aria-label"] = "Workflow views" })
    for _, tab in ipairs({ { "flow", "Flow" }, { "models", "Models" }, { "settings", "Settings" } }) do
        local id = tab[1]
        local control = el(tabs, id, "button", {
            class = "pa-segment", role = "tab", ["data-pa-view"] = id, ["aria-selected"] = tostring(o.view == id),
            disabled = if o.disabled then "" else nil, on = { click = dispatch("view", id) },
        })
        el(control, "label", "span", { text = tab[2] })
        if id == "models" then
            el(control, "count", "span", { class = "pa-segment-count", text = tostring(#model_steps(graph)) })
        end
    end
    el(bar, "mode", "div", { class = "pa-stage", text = o.stage })

    if o.draft and o.draft.templates and o.view == "flow" then template_strip(parent, graph, o) end
    if o.draft and o.draft.create and o.view ~= "settings" then
        detail_fields(el(parent, "create", "div", { class = "pa-create-strip" }), graph, o)
    end
    if o.view == "models" then
        models_view(parent, graph, o)
    elseif o.view == "settings" then
        settings_view(parent, graph, nodes, routes, o)
    else
        flow_view(parent, graph, nodes, outgoing, routes, o)
    end
end

function graph_ui.preview(parent, graph)
    local nodes, outgoing = index(graph)
    map(parent, graph, nodes, outgoing, layout_graph(graph, nodes, outgoing), nil, nil, false, false)
end

return graph_ui
