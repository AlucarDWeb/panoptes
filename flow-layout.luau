local harnesses = require("harnesses")
local labels = require("labels")
local flow_order = require("flow-order")

local outcomes, grades, short_model, tries_label = labels.outcomes, labels.grades, labels.short_model, labels.tries_label
local branch_bias = flow_order.branch_bias

-- A model on a flowchart card, shortened so that most fit on one of its lines.
local function card_line(model)
    local name = short_model(model.selector)
    if model.harness == "claude-code" then name = name:gsub("^claude%-", "") end
    return (if model.harness then harnesses.labels[model.harness] .. " · " else "") .. name
        .. (if model.effort ~= "" then " · " .. model.effort else "")
end

local function truncate(str, max_chars)
    if #str <= max_chars then return str end
    return str:sub(1, utf8.offset(str, 0, max_chars) - 1) .. "…" -- never inside a character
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
    local order = flow_order.order_graph(graph, nodes, outgoing)
    local reachable, rank, rows, total_rows = order.reachable, order.rank, order.rows, order.total_rows
    local edge_mode, edge_dummies, edge_index = order.edge_mode, order.edge_dummies, order.edge_index
    local back_edges, skip_edges, self_loops = order.back_edges, order.skip_edges, order.self_loops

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

    local group_paths = {}
    for _, edge in ipairs(order.extra_edges or {}) do
        local a, b = boxes[edge.from], boxes[edge.to]
        if a and b then
            local sx, sy = a.cx, a.bottom
            local ex, ey = b.cx, b.top - 1
            local d
            local mode = edge_mode[edge.id]
            if mode == "threaded" and edge_dummies[edge.id] then
                local pts = { { x = sx, y = sy } }
                for _, item in ipairs(edge_dummies[edge.id]) do
                    local way = waypoints[item.key]
                    pts[#pts + 1] = { x = way.x, y = way.top }
                    pts[#pts + 1] = { x = way.x, y = way.bottom }
                end
                pts[#pts + 1] = { x = ex, y = ey - 2 }
                d = cubic_chain(pts)
            elseif ey >= sy then
                local my = (sy + ey) * 0.5
                d = string.format("M %.1f %.1f C %.1f %.1f %.1f %.1f %.1f %.1f",
                    sx, sy, sx, my, ex, my, ex, ey - 2)
            else
                d = string.format("M %.1f %.1f C %.1f %.1f %.1f %.1f %.1f %.1f",
                    sx, sy, sx, sy + 42, ex, ey - 42, ex, ey - 2)
            end
            group_paths[#group_paths + 1] = {
                edge = edge, d = d, sx = sx, sy = sy, ex = ex, ey = ey,
                group_id = edge.group_id, group_kind = edge.group_kind,
                from = edge.from, to = edge.to,
            }
        end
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
        group_paths = group_paths,
        group_out = order.group_out or {},
    }
end

return {
    layout_graph = layout_graph, estimate_text_width = estimate_text_width, LINE_H = LINE_H,
}
