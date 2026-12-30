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

-- The row of each step and its place in it; flow-layout turns them into pixels.
local function order_graph(graph, nodes, outgoing)
    local declared = {}
    for i, step in ipairs(graph.steps) do declared[step.id] = i end

    -- Group edges are virtual: they order branches side by side and connect them to the join,
    -- without changing the stored workflow links.
    local extra, group_out = {}, {}
    if type(graph.groups) == "table" then
        for _, group in ipairs(graph.groups) do
            if type(group) == "table" and type(group.branches) == "table"
                and nodes[group.entry] and nodes[group.join] then
                local seq = 0
                for _, branch in ipairs(group.branches) do
                    if type(branch) == "table" and type(branch.steps) == "table" then
                        local in_branch = {}
                        for _, sid in ipairs(branch.steps) do in_branch[sid] = true end
                        local start = branch.steps[1]
                        if nodes[start] then
                            seq += 1
                            extra[#extra + 1] = {
                                id = "~group:" .. tostring(group.id) .. ":start:" .. seq,
                                from = group.entry, to = start, outcome = "always",
                                synthetic = true, group_id = group.id, branch_id = branch.id, group_kind = "start",
                            }
                            group_out[group.entry] = true
                        end
                        for _, sid in ipairs(branch.steps) do
                            if nodes[sid] then
                                local has_internal_out = false
                                for _, edge in ipairs(outgoing[sid] or {}) do
                                    if in_branch[edge.to] then has_internal_out = true break end
                                end
                                if not has_internal_out then
                                    seq += 1
                                    extra[#extra + 1] = {
                                        id = "~group:" .. tostring(group.id) .. ":join:" .. seq,
                                        from = sid, to = group.join, outcome = "always",
                                        synthetic = true, group_id = group.id, branch_id = branch.id, group_kind = "join",
                                    }
                                    group_out[sid] = true
                                end
                            end
                        end
                    end
                end
                if group.onIncompleteTo ~= nil and nodes[group.onIncompleteTo] then
                    seq += 1
                    extra[#extra + 1] = {
                        id = "~group:" .. tostring(group.id) .. ":incomplete:" .. seq,
                        from = group.entry, to = group.onIncompleteTo, outcome = "always",
                        synthetic = true, group_id = group.id, group_kind = "incomplete",
                    }
                    group_out[group.entry] = true
                end
            end
        end
    end
    local edges, out = graph.edges, outgoing
    if #extra > 0 then
        edges = {}
        for i, edge in ipairs(graph.edges) do edges[i] = edge end
        for i, edge in ipairs(extra) do edges[#edges + 1] = edge end
        out = {}
        for id, list in pairs(outgoing) do
            local copy = {}
            for i, edge in ipairs(list) do copy[i] = edge end
            out[id] = copy
        end
        for _, edge in ipairs(extra) do
            out[edge.from] = out[edge.from] or {}
            out[edge.from][#out[edge.from] + 1] = edge
        end
    end

    -- 1. Reachability from entry (over all edges) + unbounded-first DFS so bounded retry/correction
    -- loops (maxRounds) never invert the forward execution order of the DAG.
    local reachable, rq = {}, {}
    if nodes[graph.entry] then
        local rh = 1
        rq[1] = graph.entry
        reachable[graph.entry] = true
        while rh <= #rq do
            local cur = rq[rh]
            rh += 1
            for _, edge in ipairs(out[cur]) do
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
        for _, edge in ipairs(out[id]) do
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
    for _, edge in ipairs(edges) do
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
    local function leads_to(from, to, seen)
        if from == to then return true end
        if seen[from] then return false end
        seen[from] = true
        for _, id in ipairs(fwd_out[from]) do
            if leads_to(id, to, seen) then return true end
        end
        return false
    end
    -- Bounded edges come second, from the entry outwards: one that would close a loop goes back.
    for _, bounded in ipairs({ false, true }) do
        for _, id in ipairs(rq) do
            for _, edge in ipairs(out[id]) do
                if back_edge[edge.id] or (edge.maxRounds ~= nil) ~= bounded then continue end
                if bounded and (edge.to == graph.entry or unbounded_in[edge.to] or leads_to(edge.to, id, {})) then
                    back_edge[edge.id] = true
                else
                    table.insert(fwd_out[id], edge.to)
                    indeg[edge.to] += 1
                end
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
    for idx, edge in ipairs(edges) do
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
    for _, edge in ipairs(edges) do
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

    return {
        reachable = reachable, rank = rank, rows = rows, total_rows = total_rows,
        edge_mode = edge_mode, edge_dummies = edge_dummies, edge_index = edge_index,
        back_edges = back_edges, skip_edges = skip_edges, self_loops = self_loops,
        extra_edges = extra, group_out = group_out,
    }
end

return { order_graph = order_graph, branch_bias = branch_bias }
