local el = tern.kit.el
local roles = require("roles")
local controls = require("controls")
local draw_svg = require("svg")
local labels = require("labels")
local outcomes = labels.outcomes
local exits = labels.exits
local flow_layout = require("flow-layout")

local button, dispatch, short_key = controls.button, controls.send, controls.short_key
local estimate_text_width, LINE_H = flow_layout.estimate_text_width, flow_layout.LINE_H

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
    for _, item in ipairs(layout.group_paths or {}) do
        out[#out + 1] = '<path class="pa-flow-group-line pa-group-' .. tostring(item.group_kind or "start")
            .. '" d="' .. item.d .. '" fill="none"/>'
    end
    out[#out + 1] = "</svg>"
    return table.concat(out)
end

local function sim_edge_active(sim, id)
    return sim ~= nil and id ~= nil and ((sim.visited_edges and sim.visited_edges[id] == true)
        or (sim.witness_edges and sim.witness_edges[id] == true))
end

local function focus_svg(layout, selected, nodes, sim)
    local out, any = { svg_open(layout) }, false
    for _, item in ipairs(layout.paths) do
        local edge = item.edge
        local sim_edge = sim_edge_active(sim, edge.id)
        if selected == edge.id or (selected and nodes[selected] and edge.from == selected) or sim_edge then
            any = true
            local outcome = edge.outcome or "always"
            local back = if item.back then " pa-flow-back" else ""
            local extra = if sim_edge then " pa-focus-sim" else ""
            out[#out + 1] = '<path class="pa-flow-focus-glow pa-focus-' .. outcome .. extra .. '" d="' .. item.d .. '" fill="none"/>'
            out[#out + 1] = '<path class="pa-flow-focus-line pa-focus-' .. outcome .. back .. extra .. '" d="' .. item.d .. '" fill="none"/>'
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

local function edge_canvas_items(layout, selected, nodes, selectable, sim)
    local items = {}
    for _, item in ipairs(layout.paths) do
        local edge = item.edge
        local hit = if selectable then edge.id else nil
        local active = selected == edge.id
        local sim_edge = sim_edge_active(sim, edge.id)
        local lit = active or sim_edge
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
                fill = if lit then "--bg-6" else "--bg-4",
                stroke = if lit or from_selected then tone else "--l3",
                width = if lit then 1.8 else 1,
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
                weight = if lit then 700 else 600,
                ink = if lit then "--t1" else "--t2",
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
        elseif sim_edge then
            items[#items + 1] = {
                "rect",
                item.lx - 5, item.ly - 5, 10, 10,
                fill = "--bg-4",
                stroke = tone,
                width = 1.4,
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

local function group_badges(graph)
    local branch_of, joins, entries = {}, {}, {}
    if type(graph.groups) == "table" then
        for _, group in ipairs(graph.groups) do
            if type(group) == "table" then
                if type(group.entry) == "string" then entries[group.entry] = true end
                if type(group.join) == "string" then joins[group.join] = true end
                for _, branch in ipairs(type(group.branches) == "table" and group.branches or {}) do
                    if type(branch) == "table" and type(branch.id) == "string" then
                        for _, sid in ipairs(type(branch.steps) == "table" and branch.steps or {}) do
                            branch_of[sid] = branch.id
                        end
                    end
                end
            end
        end
    end
    return branch_of, joins, entries
end

local function node(slot, step, lines, graph, selected, selectable, disabled, has_outgoing, reachable, select_action, sim, badges)
    local preset = roles.of(step)
    local classes = "pa-flow-node pa-map-step pa-kind-" .. step.kind .. " pa-role-" .. preset.id
    if graph.entry == step.id then classes ..= " pa-node-entry" end
    if not has_outgoing then classes ..= " pa-node-exit" end
    if not reachable then classes ..= " pa-node-orphan" end
    local sim_path = sim and ((sim.visited_steps and sim.visited_steps[step.id] == true)
        or (sim.witness_steps and sim.witness_steps[step.id] == true))
    local sim_current = sim and sim.current == step.id
    local sim_backup = sim and sim.backup_steps and sim.backup_steps[step.id] == true
    local sim_conflict = sim and sim.conflict_step == step.id
    if sim_path then classes ..= " pa-node-sim-path" end
    if sim_current then classes ..= " pa-node-sim-current" end
    if sim_conflict then classes ..= " pa-node-sim-conflict" end
    local model = step.model
    local skills = step.skills
    local title_text = if step.title == "" then "Untitled step" else step.title
    local tooltip = title_text .. " · " .. step.id .. " · " .. preset.label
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
    end
    if badges then
        if badges.branch_of[step.id] then
            el(head, "branch", "span", {
                class = "pa-node-pill pa-node-pill-branch", text = "Branch: " .. badges.branch_of[step.id],
            })
        end
        if badges.joins[step.id] then
            el(head, "join", "span", { class = "pa-node-pill pa-node-pill-join", text = "Join" })
        end
        if badges.entries[step.id] then
            el(head, "group", "span", { class = "pa-node-pill pa-node-pill-group", text = "Group" })
        end
    end
    if not has_outgoing then
        local exit = step.exit
        if exit ~= nil and exits[exit] then
            el(head, "exit", "span", { class = "pa-node-pill pa-node-pill-exit pa-node-pill-exit-" .. exit, text = exits[exit] })
        elseif graph.entry ~= step.id then
            el(head, "exit", "span", { class = "pa-node-pill pa-node-pill-exit", text = "End" })
        end
    end
    if not reachable then
        el(head, "orphan", "span", { class = "pa-node-pill pa-node-pill-orphan", text = "Not reachable" })
    end
    if sim_current then
        el(head, "sim-current", "span", { class = "pa-node-pill pa-node-pill-sim-current", text = "Current" })
    end
    if sim_backup then
        el(head, "sim-backup", "span", { class = "pa-node-pill pa-node-pill-sim-backup", text = "Backup" })
    end
    if sim_conflict then
        el(head, "sim-conflict", "span", { class = "pa-node-pill pa-node-pill-sim-conflict", text = "Conflict" })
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

local function map(parent, graph, nodes, outgoing, layout, selected, action, disabled, can_add, sim)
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
                    ui.send(ev.key, "export-svg", draw_svg(graph, layout, outgoing, {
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
    local focus = focus_svg(layout, selected, nodes, sim)
    if focus then
        el(canvas, "focus", "div", { class = "pa-flow-focus", ["aria-hidden"] = "true", svg = focus })
    end
    local label_props = {
        class = if selectable then "pa-flow-labels pa-flow-labels-interactive" else "pa-flow-labels",
        canvas = edge_canvas_items(layout, selected, nodes, selectable, sim),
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
    local branch_of, joins, entries = group_badges(graph)
    local badges = { branch_of = branch_of, joins = joins, entries = entries }
    for _, step in ipairs(graph.steps) do
        local slot_box = layout.slots[step.id]
        if slot_box then
            local slot = el(grid, short_key(step.id), "div", {
                class = "pa-flow-slot pa-r" .. slot_box.row .. " " .. slot_box.col_class,
                motion = { flip = 240 },
            })
            local reachable = layout.reachable[step.id] == true
                or (graph.maxReviewRounds ~= nil and graph.reviewExhaustedTo == step.id)
            node(slot, step, slot_box.lines, graph, selected, selectable, disabled,
                #outgoing[step.id] > 0 or (layout.group_out and layout.group_out[step.id] == true),
                reachable, action, sim, badges)
        end
    end
end

return map
