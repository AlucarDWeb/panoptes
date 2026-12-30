local el = tern.kit.el
local roles = require("roles")
local controls = require("controls")
local labels = require("labels")
local layout_graph = require("flow-layout").layout_graph
local map = require("flow-map")
local inspect = require("inspector")

local button, field, dispatch, short_key = controls.button, controls.field, controls.send, controls.short_key
local outcomes, short_model, model_line = labels.outcomes, labels.short_model, labels.model_line
local exits = labels.exits
local edge_rule, tries_label, step_name = labels.edge_rule, labels.tries_label, labels.step_name
local find_model_entry, intelligence, harness_pill = inspect.find_model_entry, inspect.intelligence, inspect.harness_pill
local model_picker_panel, model_combo = inspect.model_picker_panel, inspect.model_combo
local effort_control, backup_slot, model_rule_note = inspect.effort_control, inspect.backup_slot, inspect.model_rule_note
local inspector, inspect_step, inspect_edge = inspect.inspector, inspect.inspect_step, inspect.inspect_edge
local inspect_step_readonly, inspect_edge_readonly = inspect.inspect_step_readonly, inspect.inspect_edge_readonly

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
    local row = el(strip, "row", "div", { class = "pa-template-row pa-template-choices", role = "group", ["aria-label"] = "Start from" })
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
    local summary = if current then current.summary else ""
    local count = if missing == 1 then "1 model" else tostring(missing) .. " models"
    el(strip, "summary", "p", {
        class = "pa-muted", role = "status",
        text = summary .. (if missing > 0 then " Choose " .. count .. " in Models before saving." else ""),
    })
end

local function choice_control(parent, action, label, shown, rows, disabled)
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

local function settings_view(parent, graph, nodes, outgoing, routes, o)
    local page = el(parent, "settings", "div", { class = "pa-settings" })
    local details = el(page, "details", "section", { class = "pa-card" })
    el(details, "heading", "h3", { text = "Details" })
    if o.draft then
        detail_fields(details, graph, o)
    else
        el(details, "title", "p", { class = "pa-setting-value", text = graph.title })
    end

    if graph.version == 3 then
        local version_card = el(page, "v3-card", "section", { class = "pa-card pa-v3-card" })
        local vhead = el(version_card, "head", "div", { class = "pa-links-head" })
        el(vhead, "heading", "h3", { text = "Version 3" })
        el(vhead, "badge", "span", { class = "pa-pill pa-v3-badge", text = "Version 3" })
        el(version_card, "hint", "p", { class = "pa-muted", text = "Global policy checks and structural exits." })
        el(page, "v3-reminder", "p", {
            class = "pa-muted pa-v3-reminder",
            text = "Static checks do not replace verifying the actual HEAD commit before merging.",
        })
    elseif o.draft then
        local upgrade = el(page, "v3-upgrade", "section", { class = "pa-card pa-v3-card" })
        el(upgrade, "heading", "h3", { text = "Version 3 policies" })
        el(upgrade, "hint", "p", {
            class = "pa-muted",
            text = "Version 3 adds family separation, a shared review limit across the whole run, and structural exits that block merging without a review pass.",
        })
        button(upgrade, "upgrade-v3", "Upgrade draft to v3", "upgrade-v3", nil, o.disabled)
    end

    if graph.version == 3 and type(graph.groups) == "table" and #graph.groups > 0 then
        local card = el(page, "parallel-groups", "section", { class = "pa-card pa-parallel-groups" })
        el(card, "heading", "h3", { text = "Parallel groups" })
        for _, group in ipairs(graph.groups) do
            local box = el(card, "g-" .. short_key(tostring(group.id)), "div", {
                class = "pa-group-summary", ["data-pa-group"] = tostring(group.id),
            })
            local entry = nodes[group.entry]
            local join = nodes[group.join]
            el(box, "title", "strong", {
                text = "Group " .. tostring(group.id) .. (if group.title ~= nil then " · " .. group.title else ""),
            })
            el(box, "entry", "p", {
                class = "pa-muted",
                text = "Entry: " .. (if entry then step_name(entry) .. " (" .. entry.id .. ")" else tostring(group.entry)),
            })
            for _, branch in ipairs(type(group.branches) == "table" and group.branches or {}) do
                local parts = {
                    "Branch " .. tostring(branch.id), "steps " .. table.concat(branch.steps or {}, ", "),
                    "output " .. tostring(branch.output),
                }
                if branch.writeScope ~= nil then parts[#parts + 1] = "writeScope " .. tostring(branch.writeScope) end
                if branch.required == false then parts[#parts + 1] = "optional" end
                el(box, "b-" .. short_key(tostring(branch.id)), "p", { class = "pa-muted", text = table.concat(parts, " · ") })
            end
            local locks = if type(group.exclusive) == "table" and #group.exclusive > 0
                then table.concat(group.exclusive, ", ") else "none"
            el(box, "exclusive", "p", { class = "pa-muted", text = "Exclusive resources: " .. locks })
            el(box, "join", "p", {
                class = "pa-muted",
                text = "Join: " .. (if join then step_name(join) .. " (" .. join.id .. ")" else tostring(group.join)),
            })
            if group.onIncompleteTo ~= nil then
                local target = nodes[group.onIncompleteTo]
                el(box, "incomplete", "p", {
                    class = "pa-muted",
                    text = "On incomplete: " .. (if target then step_name(target) .. " (" .. target.id .. ")"
                        else tostring(group.onIncompleteTo)),
                })
            end
        end
    end

    policy_card(page, "separation", "Self-review protection", graph.separateAuthors,
        "Block saving if any path lets a model review code it authored as a Builder.", o)
    local auto_hint = if graph.version == 3
        then "Let the workflow merge a finished pull request without asking you. It merges only after the review and every check pass on the latest commit; otherwise the pull request stays open. Version 3 also needs an Approved exit step."
        else "Let the workflow merge a finished pull request without asking you. It merges only after the review and every check pass on the latest commit; otherwise the pull request stays open."
    policy_card(page, "auto-merge", "Auto-merge pull requests", graph.autoMerge == true, auto_hint, o)
    if graph.version == 3 then
        policy_card(page, "toggle-separate-families", "Family separation", graph.separateFamilies == true,
            "Block saving if any path lets a reviewer share a model family with a builder.", o)
        local limit = el(page, "review-limit", "section", { class = "pa-card pa-review-limit" })
        el(limit, "heading", "h3", { text = "Shared review limit" })
        if o.draft then
            field(limit, "max-review-rounds", "Review rounds (1–16)", tostring(graph.maxReviewRounds or ""),
                "max-review-rounds", 2, o.disabled, "No limit", o.draft.gen)
            local rows = { { id = "none", label = "Not set" } }
            local shown = "Not set"
            for _, step in ipairs(graph.steps) do
                local terminal = #(outgoing[step.id] or {}) == 0
                if step.kind == "task" and terminal and (step.exit == "open" or step.exit == "blocked") then
                    local label = step_name(step) .. " · " .. exits[step.exit]
                    rows[#rows + 1] = { id = step.id, label = label }
                    if graph.reviewExhaustedTo == step.id then shown = label end
                end
            end
            if graph.reviewExhaustedTo ~= nil and shown == "Not set" then
                local target = nodes[graph.reviewExhaustedTo]
                shown = if target then step_name(target) .. " (invalid exit)" else tostring(graph.reviewExhaustedTo)
            end
            choice_control(limit, "review-exhausted-to", "When review limit is reached", shown, rows, o.disabled)
            el(limit, "hint", "p", {
                class = "pa-muted",
                text = "Counts every review round across the whole run. Mark an end task step as Open or Blocked in Flow to choose it here.",
            })
        else
            el(limit, "value", "p", {
                class = "pa-setting-value",
                text = if graph.maxReviewRounds
                    then tostring(graph.maxReviewRounds) .. (if graph.maxReviewRounds == 1 then " review round" else " review rounds") .. " shared across the run"
                    else "No limit",
            })
            local target = graph.reviewExhaustedTo and nodes[graph.reviewExhaustedTo]
            el(limit, "target", "p", {
                class = "pa-muted",
                text = "When review limit is reached: " .. (if target then step_name(target) else "Not set"),
            })
        end
    end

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

local experiment_factor_rows = {
    { id = "instructions", label = "Instructions" },
    { id = "model", label = "Model" },
    { id = "workflow", label = "Workflow" },
    { id = "effort", label = "Effort" },
    { id = "policy", label = "Policy" },
}

local function exp_field(parent, key, label, value, limit, o, placeholder)
    return field(parent, key, label, value or "", key, limit, o.disabled, placeholder, o.experiment_gen)
end

local function exp_area(parent, key, label, value, limit, o, placeholder)
    local row = el(parent, key .. "-field-" .. tostring(o.experiment_gen or 0), "div", { class = "pa-field" })
    el(row, "label", "label", { text = label, ["for"] = "pa-" .. key })
    local input = el(row, key, "textarea", {
        id = "pa-" .. key, rows = "4", maxlength = tostring(limit), value = value or "",
        placeholder = placeholder, ["aria-label"] = label, disabled = if o.disabled then "" else nil,
        on = { input = dispatch(key) },
    })
    return row, input
end

local function exp_switch(parent, key, label, on, o, action, value)
    local row = el(parent, key .. "-row", "div", { class = "pa-exp-switch-row" })
    el(row, "label", "span", { class = "pa-exp-switch-label", text = label })
    local act = action or key
    local sw = el(row, key, "button", {
        id = "pa-" .. key, class = "pa-switch pa-action-" .. act, role = "switch",
        ["aria-checked"] = tostring(on == true), ["aria-label"] = label,
        disabled = if o.disabled then "" else nil,
        on = { click = if value ~= nil then dispatch(act, value) else dispatch(act) },
    })
    el(sw, "thumb", "span", { class = "pa-switch-thumb", ["aria-hidden"] = "true" })
end

local function number_text(value)
    if type(value) ~= "number" then return "N/A" end
    if value == math.floor(value) then return string.format("%.0f", value) end
    local text = string.format("%.3f", value)
    text = text:gsub("0+$", ""):gsub("%.$", "")
    return text
end

local function results_stats_text(stats)
    if type(stats) ~= "table" then return "N/A · missing 0" end
    local missing = tostring(stats.missing or 0)
    if (stats.count or 0) == 0 or stats.median == nil then
        return "N/A · missing " .. missing
    end
    return number_text(stats.median) .. " median · IQR " .. number_text(stats.iqr)
        .. " · " .. tostring(stats.count or 0) .. "/" .. tostring(stats.denominator or 0)
        .. " · missing " .. missing
end

local function results_section(parent, o)
    local section = el(parent, "results", "section", {
        class = "pa-card pa-results-section", ["aria-label"] = "Imported results comparison",
    })
    el(section, "heading", "h3", { text = "Compare imported results (read-only)" })
    el(section, "note", "p", {
        class = "pa-muted pa-results-note",
        text = "Read-only import: never modifies skills, models, or policies, and never opens external references.",
    })
    local form = el(section, "controls", "div", { class = "pa-results-controls" })
    local path_field = el(form, "results-path-field-0", "div", { class = "pa-field" })
    el(path_field, "label", "label", { text = "Results file path", ["for"] = "pa-results-path" })
    local function send_import(ui, ev)
        ui.send(ev.key, "results-import", ev.value or "")
    end
    el(path_field, "input", "input", {
        id = "pa-results-path", type = "text", value = o.results_path or "", maxlength = "4096",
        placeholder = "/path/to/results.json", ["aria-label"] = "Results file path",
        disabled = if o.disabled then "" else nil,
        on = {
            input = dispatch("results-path"),
            submit = send_import,
            keydown = function(ui, ev)
                if ev.value == "Enter" then send_import(ui, ev) end
            end,
        },
    })
    local actions = el(form, "actions", "div", { class = "pa-results-actions" })
    button(actions, "import", "Import results", "results-import", nil, o.disabled, true)
    button(actions, "clear", "Clear", "results-clear", nil, o.disabled)
    exp_switch(form, "results-toggle-match", "Match current experiment and config", o.results_match_config == true, o)

    local report = if type(o.results_report) == "table" then o.results_report else nil
    if not report then
        el(section, "empty", "p", { class = "pa-muted", text = "No imported results yet." })
        return
    end
    local variant_list = if type(report.variants) == "table" then report.variants else {}
    local conclusion = if type(report.conclusion) == "table" then report.conclusion else {}
    local ready = conclusion.status == "review_ready"
    local verdict = el(section, "verdict", "div", {
        class = "pa-results-verdict " .. (if ready then "pa-results-verdict-ready" else "pa-results-verdict-inconclusive"),
        role = "status",
    })
    el(verdict, "headline", "strong", {
        text = if ready then "Ready for human review — no automatic promotion"
            else "Inconclusive — no sharp ranking or automatic promotion",
    })
    local reasons = if type(conclusion.reasons) == "table" then conclusion.reasons else {}
    if #reasons > 0 then
        local list_box = el(verdict, "reasons", "ul", { class = "pa-results-reasons" })
        for idx, reason in ipairs(reasons) do
            el(list_box, "r" .. tostring(idx), "li", { text = tostring(reason) })
        end
    end
    el(section, "meta", "p", {
        class = "pa-muted pa-results-meta",
        text = "Experiment " .. tostring(report.experimentId or "") .. " · Config "
            .. tostring(report.configId or "") .. " · Baseline " .. tostring(report.baselineCode or "")
            .. " · Records " .. tostring(report.recordCount or 0),
    })

    local coverage = el(section, "coverage", "div", { class = "pa-results-coverage" })
    el(coverage, "heading", "h4", { text = "Coverage" })
    for _, variant in ipairs(variant_list) do
        local row = el(coverage, "v-" .. short_key(tostring(variant.code or "")), "div", {
            class = "pa-results-coverage-row",
        })
        el(row, "code", "strong", {
            text = tostring(variant.code or "") .. (if variant.isBaseline then " (baseline)" else ""),
        })
        el(row, "counts", "p", {
            class = "pa-muted",
            text = "assigned " .. number_text(variant.assigned) .. " · completed " .. number_text(variant.completed)
                .. " · failed " .. number_text(variant.failed) .. " · abandoned " .. number_text(variant.abandoned)
                .. " · excluded " .. number_text(variant.excluded) .. " · partial " .. number_text(variant.partial)
                .. " · missing " .. number_text(variant.missing),
        })
    end

    local scroll = el(section, "table-wrap", "div", {
        class = "pa-results-scroll", tabindex = "0", ["aria-label"] = "Comparison metrics",
    })
    local grid = el(scroll, "table", "table", { class = "pa-results-table" })
    local head = el(grid, "head", "thead")
    local head_row = el(head, "row", "tr")
    el(head_row, "metric", "th", { text = "Metric", scope = "col" })
    for _, variant in ipairs(variant_list) do
        local code = tostring(variant.code or "")
        el(head_row, "v-" .. short_key(code), "th", {
            text = code .. (if variant.isBaseline then " (baseline)" else ""), scope = "col",
        })
    end
    local body = el(grid, "body", "tbody")
    local function metric_row(key, label, render)
        local row = el(body, key, "tr")
        el(row, "label", "th", { text = label, scope = "row" })
        for _, variant in ipairs(variant_list) do
            local code = tostring(variant.code or "")
            el(row, "v-" .. short_key(code), "td", { text = render(variant) })
        end
    end
    metric_row("first-pass", "First-pass success", function(variant)
        local first_pass = if type(variant.firstPass) == "table" then variant.firstPass else {}
        local missing = first_pass.missing or 0
        return number_text(first_pass.numerator or 0) .. "/" .. number_text(first_pass.denominator or 0)
            .. (if missing > 0 then " · missing " .. number_text(missing) else "")
    end)
    metric_row("correction-rounds", "Correction rounds", function(variant)
        return results_stats_text(variant.correctionRounds)
    end)
    metric_row("review-rounds", "Review rounds", function(variant)
        return results_stats_text(variant.reviewRounds)
    end)
    metric_row("escalations", "Escalations", function(variant)
        local escalations = if type(variant.escalations) == "table" then variant.escalations else {}
        return tostring(escalations.numerator or 0) .. "/" .. tostring(escalations.denominator or 0)
            .. " · missing " .. tostring(escalations.missing or 0)
    end)
    metric_row("escaped-defects", "Escaped defects", function(variant)
        local escaped = if type(variant.escapedDefects) == "table" then variant.escapedDefects else {}
        if escaped.estimateAvailable == true then
            local window = if escaped.windowDays ~= nil then tostring(escaped.windowDays) .. " days"
                else "window not set"
            return tostring(escaped.runsWithDefects or 0) .. "/" .. tostring(escaped.concluded or 0)
                .. " (" .. window .. ")"
        end
        return "Not concluded (" .. tostring(escaped.concluded or 0) .. "/" .. tostring(variant.completed or 0)
            .. ") — no estimate"
    end)
    metric_row("tokens", "Tokens / completed task", function(variant)
        return results_stats_text(variant.tokensPerCompleted)
    end)
    metric_row("active-time", "Active time", function(variant)
        return results_stats_text(variant.activeSeconds)
    end)
    metric_row("wait-time", "Wait time", function(variant)
        return results_stats_text(variant.waitSeconds)
    end)

    local pairwise = if type(report.pairwise) == "table" then report.pairwise else nil
    if pairwise and (pairwise.present == true or (pairwise.entries or 0) > 0) then
        local box = el(section, "pairwise", "div", { class = "pa-results-pairwise" })
        el(box, "heading", "h4", { text = "Pairwise" })
        local wins = if type(pairwise.wins) == "table" then pairwise.wins else {}
        local win_parts = {}
        for _, variant in ipairs(variant_list) do
            local code = tostring(variant.code or "")
            win_parts[#win_parts + 1] = code .. ": " .. tostring(wins[code] or 0)
        end
        el(box, "counts", "p", {
            class = "pa-muted",
            text = "paired " .. number_text(pairwise.paired) .. " · wins " .. table.concat(win_parts, ", ")
                .. " · ties " .. number_text(pairwise.ties) .. " · order-flip ties "
                .. number_text(pairwise.orderFlipTies) .. " · unpaired " .. number_text(pairwise.unpaired),
        })
    end
end

local function variant_form(grid, prefix, variant, o)
    exp_field(grid, prefix .. "-id", "ID", variant.id or "", 64, o)
    exp_field(grid, prefix .. "-label", "Label", variant.label or "", 80, o)
    exp_field(grid, prefix .. "-model", "Model (provider/model)", variant.model or "", 160, o, "provider/model")
    exp_field(grid, prefix .. "-effort", "Effort", variant.effort or "", 32, o)
    exp_field(grid, prefix .. "-harness", "Harness (optional: pi, claude-code)", variant.harness or "", 16, o, "omp")
    exp_field(grid, prefix .. "-workflowRef", "Workflow ref", variant.workflowRef or "", 160, o)
    exp_field(grid, prefix .. "-instructionsRef", "Instructions ref", variant.instructionsRef or "", 160, o)
    exp_field(grid, prefix .. "-policyRef", "Policy ref (optional)", variant.policyRef or "", 160, o)
end

local function experiment_view(parent, o)
    local exp = if type(o.experiment) == "table" then o.experiment else nil
    local page = el(parent, "experiment", "div", { class = "pa-experiment-view", ["aria-label"] = "Experiment" })
    local actions = el(page, "actions", "div", { class = "pa-experiment-actions" })
    button(actions, "validate", "Validate", "exp-validate", nil, o.disabled)
    button(actions, "export", "Export bundle", "exp-export", nil, o.disabled, true)
    if o.experiment_status then
        el(actions, "status", "p", { class = "pa-muted pa-exp-status", role = "status", text = o.experiment_status })
    end
    el(page, "execution-note", "p", {
        class = "pa-muted pa-exp-note",
        text = "Panoptes only defines and exports experiment manifests. It never runs experiments, commands, or agents; "
            .. "external execution requires separate authorization in isolated environments.",
    })
    if not exp then
        el(page, "empty", "p", { class = "pa-muted", text = "Open an experiment configuration to begin." })
        results_section(page, o)
        return
    end

    local details = el(page, "d", "section", { class = "pa-card pa-exp-card" })
    el(details, "heading", "h3", { text = "Experiment definition" })
    local dgrid = el(details, "f", "div", { class = "pa-exp-grid" })
    exp_field(dgrid, "exp-field-id", "Experiment ID", exp.id or "", 64, o)
    exp_field(dgrid, "exp-field-title", "Title", exp.title or "", 120, o)
    choice_control(dgrid, "exp-field-factor", "Factor", exp.factor or "", experiment_factor_rows, o.disabled)
    exp_field(dgrid, "exp-field-baseCommit", "Base commit (7-40 hex)", exp.baseCommit or "", 40, o, "0000000")
    exp_field(dgrid, "exp-field-replicates", "Replicates (1-20)",
        if exp.replicates ~= nil then tostring(exp.replicates) else "", 3, o)

    local baseline_card = el(page, "b", "section", { class = "pa-card pa-exp-card" })
    el(baseline_card, "heading", "h3", { text = "Baseline (V1)" })
    variant_form(el(baseline_card, "f", "div", { class = "pa-exp-grid" }), "exp-baseline", exp.baseline or {}, o)

    local alternatives_card = el(page, "a", "section", { class = "pa-card pa-exp-card" })
    el(alternatives_card, "heading", "h3", { text = "Alternatives" })
    for idx, alt in ipairs(exp.alternatives or {}) do
        local item = el(alternatives_card, "a" .. idx, "div", { class = "pa-exp-subcard" })
        local head = el(item, "head", "div", { class = "pa-exp-item-head" })
        el(head, "title", "strong", { text = "Alternative " .. tostring(idx) })
        button(head, "remove", "Remove", "exp-alt-remove", tostring(idx), o.disabled)
        variant_form(el(item, "f", "div", { class = "pa-exp-grid" }), "exp-alt-" .. idx, alt, o)
    end
    button(alternatives_card, "add", "Add alternative", "exp-alt-add", nil, o.disabled)

    local tasks_card = el(page, "t", "section", { class = "pa-card pa-exp-card" })
    el(tasks_card, "heading", "h3", { text = "Tasks" })
    for idx, task in ipairs(exp.tasks or {}) do
        local item = el(tasks_card, "t" .. idx, "div", { class = "pa-exp-subcard" })
        local head = el(item, "head", "div", { class = "pa-exp-item-head" })
        el(head, "title", "strong", { text = "Task " .. tostring(idx) })
        button(head, "remove", "Remove", "exp-task-remove", tostring(idx), o.disabled)
        local grid = el(item, "f", "div", { class = "pa-exp-grid" })
        local prefix = "exp-task-" .. idx
        exp_field(grid, prefix .. "-id", "ID", task.id or "", 64, o)
        exp_field(grid, prefix .. "-title", "Title", task.title or "", 120, o)
        exp_field(grid, prefix .. "-inputRef", "Input ref (optional)", task.inputRef or "", 160, o)
        exp_area(item, prefix .. "-prompt", "Prompt", task.prompt or "", 4096, o)
    end
    button(tasks_card, "add", "Add task", "exp-task-add", nil, o.disabled)

    local checks_card = el(page, "c", "section", { class = "pa-card pa-exp-card" })
    el(checks_card, "heading", "h3", { text = "Checks" })
    for idx, check in ipairs(exp.checks or {}) do
        local item = el(checks_card, "c" .. idx, "div", { class = "pa-exp-subcard" })
        local head = el(item, "head", "div", { class = "pa-exp-item-head" })
        el(head, "title", "strong", { text = "Check " .. tostring(idx) })
        button(head, "remove", "Remove", "exp-check-remove", tostring(idx), o.disabled)
        local grid = el(item, "f", "div", { class = "pa-exp-grid" })
        local prefix = "exp-check-" .. idx
        exp_field(grid, prefix .. "-id", "ID", check.id or "", 64, o)
        exp_field(grid, prefix .. "-label", "Label", check.label or "", 120, o)
        exp_field(grid, prefix .. "-command", "Command", check.command or "", 512, o)
        exp_switch(item, prefix .. "-hidden", "Hidden from candidate package", check.hidden ~= false, o, "exp-check-toggle", tostring(idx))
    end
    button(checks_card, "add", "Add check", "exp-check-add", nil, o.disabled)

    local policy_card = el(page, "r", "section", { class = "pa-card pa-exp-card" })
    el(policy_card, "heading", "h3", { text = "Promotion, exclusions, budget and inconclusive rules" })
    el(policy_card, "promotion-heading", "h4", { text = "Promotion" })
    local pg = el(policy_card, "p", "div", { class = "pa-exp-grid" })
    exp_field(pg, "exp-policy-minPassDelta", "Min pass delta (0 to 1)",
        tostring(exp.promotion and exp.promotion.minPassDelta or ""), 12, o)
    exp_field(pg, "exp-policy-maxRegression", "Max regression (0 to 0.5)",
        tostring(exp.promotion and exp.promotion.maxRegression or ""), 12, o)
    exp_field(pg, "exp-policy-minCompletedRate", "Min completed rate (0 to 1)",
        tostring(exp.promotion and exp.promotion.minCompletedRate or ""), 12, o)
    exp_switch(policy_card, "exp-policy-requireChecksPass", "Require checks to pass",
        exp.promotion and exp.promotion.requireChecksPass == true, o)
    el(policy_card, "exclusions-heading", "h4", { text = "Exclusions" })
    for idx, item_text in ipairs(exp.exclusions or {}) do
        local row = el(policy_card, "x" .. idx, "div", { class = "pa-exp-exclusion-row" })
        exp_field(row, "exp-exclusion-" .. idx, "Exclusion " .. tostring(idx), item_text or "", 512, o)
        button(row, "remove", "Remove", "exp-exclusion-remove", tostring(idx), o.disabled)
    end
    button(policy_card, "exclusion-add", "Add exclusion", "exp-exclusion-add", nil, o.disabled)
    el(policy_card, "budget-heading", "h4", { text = "Budget" })
    local bg = el(policy_card, "b", "div", { class = "pa-exp-grid" })
    exp_field(bg, "exp-policy-maxCostUsd", "Max cost (USD)",
        tostring(exp.budget and exp.budget.maxCostUsd or ""), 12, o)
    exp_field(bg, "exp-policy-maxTokens", "Max tokens",
        tostring(exp.budget and exp.budget.maxTokens or ""), 12, o)
    exp_field(bg, "exp-policy-maxWallMinutes", "Max wall minutes",
        tostring(exp.budget and exp.budget.maxWallMinutes or ""), 12, o)
    el(policy_card, "inconclusive-heading", "h4", { text = "Inconclusive" })
    local ig = el(policy_card, "i", "div", { class = "pa-exp-grid" })
    exp_field(ig, "exp-policy-minSamplesPerVariant", "Min samples per variant",
        tostring(exp.inconclusive and exp.inconclusive.minSamplesPerVariant or ""), 6, o)
    exp_field(ig, "exp-policy-maxTieRate", "Max tie rate (0 to 1)",
        tostring(exp.inconclusive and exp.inconclusive.maxTieRate or ""), 12, o)
    exp_field(ig, "exp-policy-minEffectSize", "Min effect size (0 to 1)",
        tostring(exp.inconclusive and exp.inconclusive.minEffectSize or ""), 12, o)
    exp_switch(policy_card, "exp-policy-requireBalancedPairs", "Require balanced pairs",
        exp.inconclusive and exp.inconclusive.requireBalancedPairs == true, o)

    local judge_card = el(page, "j", "section", { class = "pa-card pa-exp-card" })
    el(judge_card, "heading", "h3", { text = "Independent judge" })
    local judge_required = type(exp.judge) == "table" and exp.judge.required == true
    exp_switch(judge_card, "exp-judge-toggle", "Judge required", judge_required, o)
    if judge_required then
        exp_field(judge_card, "exp-judge-model", "Judge model (provider/model)",
            exp.judge.model or "", 160, o, "provider/judge-model")
        exp_area(judge_card, "exp-judge-rubric", "Judge rubric", exp.judge.rubric or "", 4096, o)
        exp_switch(judge_card, "exp-judge-swap", "Swap pair order", true, { disabled = true })
        exp_switch(judge_card, "exp-judge-tie", "Treat order flips as ties", true, { disabled = true })
        el(judge_card, "pairing", "p", {
            class = "pa-muted",
            text = "Deterministic checks run before judging. Pairwise order is always swapped and order flips count as ties.",
        })
    else
        el(judge_card, "none", "p", {
            class = "pa-muted",
            text = "No independent judge required. Deterministic checks decide the evaluation.",
        })
    end
    results_section(page, o)
end

local function sim_overlay(sim)
    if not sim then return nil end
    local overlay = { visited_steps = {}, visited_edges = {}, backup_steps = {}, witness_steps = {}, witness_edges = {} }
    local history = if type(sim.history) == "table" then sim.history else {}
    if #history >= 1 then
        local current = history[#history]
        local current_state = current and current.state
        local current_step = current_state and current_state.step
        if current_step then overlay.current = current_step.id end
        for _, frame in ipairs(history) do
            local state = frame.state
            if state and state.step then
                overlay.visited_steps[state.step.id] = true
                if state.model and state.model.backup_used then overlay.backup_steps[state.step.id] = true end
            end
            local transition = frame.transition
            if transition then
                local reason = transition.reason or {}
                local edge_id = reason.edge_id or transition.edge_id
                if edge_id then overlay.visited_edges[edge_id] = true end
            end
        end
        if current_step and current_state and table.find({
            "self_review", "same_family", "missing_grade", "unapproved_exit", "review_limit", "unverified_family",
        }, current_state.stop_reason) then
            overlay.conflict_step = current_step.id
        end
    end
    local witness = sim.analysis and sim.analysis.witness
    if witness and type(witness.steps) == "table" and (not history or #history <= 1) then
        for _, row in ipairs(witness.steps) do
            if row.step_id then overlay.witness_steps[row.step_id] = true end
            if row.edge_id then overlay.witness_edges[row.edge_id] = true end
        end
    end
    return overlay
end

local function sim_view(parent, graph, nodes, outgoing, o)
    local row = el(parent, "simulate", "div", { class = "pa-flow-view pa-graph-editor" })
    map(row, graph, nodes, outgoing, layout_graph(graph, nodes, outgoing), nil, nil, o.disabled, false, sim_overlay(o.sim))
    inspect.simulate(row, graph, nodes, o)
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
            inspect_edge(panel, edge, graph, nodes, nodes[edge.to] and nodes[edge.to].kind == "review", o)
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
    for _, tab in ipairs({
        { "flow", "Flow" }, { "simulate", "Simulate" }, { "models", "Models" },
        { "settings", "Settings" }, { "experiment", "Experiments" },
    }) do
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
    if o.draft and o.draft.create and o.view ~= "settings" and o.view ~= "experiment" then
        detail_fields(el(parent, "create", "div", { class = "pa-create-strip" }), graph, o)
    end
    if o.view == "models" then
        models_view(parent, graph, o)
    elseif o.view == "settings" then
        settings_view(parent, graph, nodes, outgoing, routes, o)
    elseif o.view == "experiment" then
        experiment_view(parent, o)
    elseif o.view == "simulate" then
        sim_view(parent, graph, nodes, outgoing, o)
    else
        flow_view(parent, graph, nodes, outgoing, routes, o)
    end
end

function graph_ui.preview(parent, graph)
    local nodes, outgoing = index(graph)
    map(parent, graph, nodes, outgoing, layout_graph(graph, nodes, outgoing), nil, nil, false, false)
end

return graph_ui
