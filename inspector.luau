local el = tern.kit.el
local roles = require("roles")
local harnesses = require("harnesses")
local controls = require("controls")
local labels = require("labels")

local outcomes, grades, short_model, model_line = labels.outcomes, labels.grades, labels.short_model, labels.model_line
local exit_kinds = labels.exit_kinds
local edge_rule, tries_label, step_name = labels.edge_rule, labels.tries_label, labels.step_name

local function options(names, ids)
    local rows = {}
    for i, id in ipairs(ids) do rows[i] = { id = id, label = names[id] } end
    return rows
end

local repeats = { limited = "Up to a limit", unlimited = "Until it passes" }
local repeat_rows = options(repeats, { "limited", "unlimited" })
local outcome_rows = options(outcomes, { "always", "pass", "fail", "exhausted" })
local grade_rows = options(grades, { "any", "easy", "medium", "hard" })
local exit_rows = options(exit_kinds, { "none", "approved", "open", "blocked" })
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

local function edge_caption(edge)
    local label = outcomes[edge.outcome] or edge.outcome
    local rule = edge_rule(edge)
    if rule then label ..= " · " .. rule end
    if edge.maxRounds then label ..= " · " .. tries_label(edge) end
    return label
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
    if typed and typed:find("%S") and typed ~= id then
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
    if graph.version == 3 and step.kind == "task" and #(outgoing[step.id] or {}) == 0 then
        choice(parent, "step-exit", "Exit kind", exit_kinds[step.exit or "none"], exit_rows, disabled)
        el(parent, "exit-help", "p", {
            class = "pa-kicker",
            text = "Approved allows merging only after a review pass on the latest change. Open and Blocked never allow merging.",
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
    elseif edge.outcome ~= "exhausted" or edge.maxRounds ~= nil then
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
    if graph.version == 3 and step.kind == "task" and #(outgoing[step.id] or {}) == 0 then
        local exit_sec = el(parent, "exit-sec", "div", { class = "pa-readonly-group" })
        el(exit_sec, "label", "span", { class = "pa-kicker", text = "Exit kind" })
        el(exit_sec, "val", "span", { id = "pa-step-exit", text = exit_kinds[step.exit or "none"] })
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

local function sim_reason_text(frame)
    local state = frame and frame.state
    if not frame or not frame.transition then
        local parts = { "Start step" }
        if state and state.model and state.model.backup_used then parts[#parts + 1] = "Backup model" end
        if state and state.hypothetical then parts[#parts + 1] = "Hypothetical" end
        return table.concat(parts, " · ")
    end
    local transition = frame.transition
    local reason = transition.reason or {}
    local action = reason.action or transition.action
    if action == "group_start" then
        local names = {}
        for _, branch in ipairs(reason.branches or {}) do names[#names + 1] = branch.id end
        local parts = { "Start group " .. tostring(reason.group_id), "branches " .. table.concat(names, ", ") }
        if reason.exclusive and #reason.exclusive > 0 then
            parts[#parts + 1] = "exclusive " .. table.concat(reason.exclusive, ", ")
        end
        if reason.on_incomplete_to then parts[#parts + 1] = "incomplete → " .. tostring(reason.on_incomplete_to) end
        if reason.hypothetical or transition.hypothetical then parts[#parts + 1] = "Hypothetical" end
        return table.concat(parts, " · ")
    elseif action == "branch_complete" then
        local parts = { "Branch " .. tostring(reason.branch_id) .. " · " .. tostring(reason.branch_status or "ok") }
        if reason.duplicate_ignored then parts[#parts + 1] = "Duplicate delivery ignored" end
        if reason.output then parts[#parts + 1] = "output " .. tostring(reason.output) end
        if transition.use_backup or reason.use_backup then parts[#parts + 1] = "Backup model" end
        if reason.hypothetical or transition.hypothetical then parts[#parts + 1] = "Hypothetical" end
        return table.concat(parts, " · ")
    elseif action == "group_join" then
        local parts = { "Join group " .. tostring(reason.group_id) }
        if reason.delivered then
            parts[#parts + 1] = "delivered " .. (if #reason.delivered > 0 then table.concat(reason.delivered, ", ") else "none")
        end
        if reason.incomplete_branches and #reason.incomplete_branches > 0 then
            parts[#parts + 1] = "missing " .. table.concat(reason.incomplete_branches, ", ")
        end
        if transition.use_backup or reason.use_backup then parts[#parts + 1] = "Backup model" end
        if reason.hypothetical or transition.hypothetical then parts[#parts + 1] = "Hypothetical" end
        return table.concat(parts, " · ")
    end
    local parts = {}
    local outcome_key = reason.outcome or transition.outcome or "always"
    if reason.blocked then
        parts[#parts + 1] = "Blocked"
    else
        parts[#parts + 1] = outcomes[outcome_key] or tostring(outcome_key)
    end
    if reason.edge_id or transition.edge_id then
        parts[#parts + 1] = "Link " .. (reason.edge_id or transition.edge_id)
    end
    if reason.matched_grade then
        if reason.jumped_grade then
            local from_grade = transition.grade or reason.grade_before
            parts[#parts + 1] = "Matched " .. (grades[reason.matched_grade] or reason.matched_grade)
                .. " (jumped from " .. (grades[from_grade] or tostring(from_grade)) .. ")"
        else
            parts[#parts + 1] = "Matched " .. (grades[reason.matched_grade] or reason.matched_grade) .. " complexity"
        end
    end
    if reason.legacy_rule then
        local rule = reason.legacy_rule
        local effective_when = if rule.matched ~= false then rule.when elseif rule.when == "with" then "without" else "with"
        parts[#parts + 1] = "Rule: " .. (if effective_when == "with" then "with " else "without ") .. tostring(rule.author)
    end
    if reason.exhausted_scope == "global" or (reason.rounds and reason.rounds.exhausted_scope == "global") then
        local limit = reason.rounds and reason.rounds.limit
        parts[#parts + 1] = "Shared review limit exhausted"
            .. (if limit then " after " .. tostring(limit) .. (if limit == 1 then " review" else " reviews") else "")
        if reason.exhausted_on then parts[#parts + 1] = "limit " .. tostring(reason.exhausted_on) end
    elseif reason.rounds and reason.rounds.exhausted then
        local rounds = reason.rounds
        local count = rounds.used or rounds.limit or 0
        parts[#parts + 1] = "Exhausted after " .. tostring(count) .. (if count == 1 then " round" else " rounds")
        if reason.exhausted_on then parts[#parts + 1] = "limit " .. tostring(reason.exhausted_on) end
    end
    if transition.use_backup or reason.use_backup then
        local target = reason.target_model
        parts[#parts + 1] = if target and target.selector then "Backup model " .. target.selector else "Backup model"
    end
    if transition.hypothetical or reason.hypothetical then parts[#parts + 1] = "Hypothetical" end
    if state and state.repeated then parts[#parts + 1] = "Repeats state" end
    if reason.blocked and reason.error then parts[#parts + 1] = reason.error end
    if state and state.stop_reason == "same_family" then parts[#parts + 1] = "Same model family"
    elseif state and state.stop_reason == "unapproved_exit" then parts[#parts + 1] = "Unapproved exit"
    elseif state and state.stop_reason == "review_limit" then parts[#parts + 1] = "Shared review limit reached"
    elseif state and state.stop_reason == "unverified_family" then parts[#parts + 1] = "Model family unknown" end
    return table.concat(parts, " · ")
end

local verdict_labels = { verified = "Verified", violated = "Violated", impossible = "Impossible", unverified = "Unverified" }

local function sim_panel(parent, graph, nodes, o)
    local sim = if type(o.sim) == "table" then o.sim else {}
    local history = if type(sim.history) == "table" then sim.history else {}
    local transitions = if type(sim.transitions) == "table" then sim.transitions else {}
    local analysis = sim.analysis
    local panel = el(parent, "sim-panel", "section", { class = "pa-inspector pa-sim-panel", ["aria-label"] = "Simulator" })
    local head = el(panel, "head", "div", { class = "pa-inspector-head" })
    local top = el(head, "top", "div", { class = "pa-inspector-top" })
    el(top, "heading", "h3", { text = "Simulator" })
    button(top, "exit", "Exit", "sim-exit", nil, o.disabled)
    local meta = el(head, "meta", "div", { class = "pa-inspector-meta" })
    local mode
    if o.read_only or not o.draft then
        mode = "Read only"
    elseif sim.stale then
        mode = "Stale"
    elseif sim.sim_error or (analysis and not analysis.ok) then
        mode = "Invalid"
    else
        mode = "Ready"
    end
    el(meta, "mode", "span", { class = "pa-pill pa-sim-mode", text = mode })
    if analysis and analysis.verdict then
        el(meta, "verdict", "span", {
            class = "pa-pill pa-sim-verdict pa-verdict-" .. analysis.verdict,
            text = verdict_labels[analysis.verdict] or tostring(analysis.verdict),
        })
    end

    local controls = el(panel, "controls", "div", { class = "pa-sim-controls" })
    choice(controls, "sim-grade", "Complexity", grades[sim.start_grade or "any"], grade_rows, o.disabled)
    if sim.entry_has_backup then
        el(controls, "start-backup", "button", {
            id = "pa-sim-start-backup",
            class = "pa-button pa-action-sim-start-backup",
            text = "Start on backup: " .. (if sim.start_backup then "On" else "Off"),
            ["aria-pressed"] = tostring(sim.start_backup == true),
            disabled = if o.disabled then "" else nil,
            on = { click = dispatch("sim-toggle-backup") },
        })
    end
    local actions = el(controls, "actions", "div", { class = "pa-actions" })
    button(actions, "back", "Back", "sim-back", nil, o.disabled or sim.stale or #history <= 1)
    button(actions, "restart", "Restart", "sim-restart", nil, o.disabled)

    if sim.stale then
        el(panel, "stale", "p", {
            class = "pa-sim-stale", role = "status",
            text = "Graph changed — previous simulation is out of date. Restart to simulate the updated draft.",
        })
    end

    if sim.sim_error or (analysis and not analysis.ok) then
        local message = sim.sim_error or (analysis and analysis.error) or "This workflow cannot be simulated."
        local issue = el(panel, "issue", "div", { class = "pa-sim-issue", role = "alert" })
        el(issue, "message", "p", { text = message })
        if analysis and analysis.witness then
            local witness = analysis.witness
            local list = el(panel, "witness", "ol", { class = "pa-sim-witness", ["aria-label"] = "Problem path" })
            for i, row in ipairs(witness.steps or {}) do
                local step = nodes[row.step_id] or { id = row.step_id, title = row.title or row.step_id, kind = row.kind }
                local label = step_name(step) .. " (" .. tostring(row.step_id) .. ")"
                if i > 1 and row.edge_id then
                    label = "→ " .. (outcomes[row.outcome] or tostring(row.outcome or "Always")) .. " · " .. label
                end
                el(list, "w-" .. i, "li", { text = label })
            end
            if witness.kind == "missing_grade" then
                el(list, "missing", "li", { text = "Missing " .. (grades[witness.grade] or tostring(witness.grade)) .. " complexity" })
            elseif witness.kind == "same_family" then
                el(list, "family", "li", {
                    text = "Same model family: " .. tostring(witness.reviewer) .. " (" .. tostring(witness.family) .. ")",
                })
            elseif witness.kind == "unapproved_exit" then
                el(list, "exit", "li", { text = "Unapproved exit" })
            elseif witness.kind == "review_limit" then
                el(list, "limit", "li", { text = "Shared review limit: " .. tostring(witness.limit) .. " rounds" })
            end
            el(panel, "witness-replay", "button", {
                class = "pa-button pa-action-sim-witness",
                text = "Replay problem path",
                disabled = if o.disabled or sim.sim_error ~= nil then "" else nil,
                on = { click = dispatch("sim-replay-witness") },
            })
        end
    end

    local frame = history[#history]
    if not sim.sim_error and frame and frame.state then
        local state = frame.state
        local step = nodes[state.step.id] or state.step
        local preset = roles.of(step)
        local current = el(panel, "current", "div", { class = "pa-sim-current" })
        el(current, "heading", "div", { class = "pa-kicker", text = "Current state" })
        local title_row = el(current, "title", "div", { class = "pa-sim-current-title" })
        el(title_row, "name", "strong", { text = step_name(step) })
        el(title_row, "id", "code", { class = "pa-id", text = state.step.id })
        local tags = el(current, "tags", "div", { class = "pa-sim-tags" })
        el(tags, "role", "span", { class = "pa-node-role pa-role-" .. preset.id, text = preset.label })
        if state.model and state.model.selector and state.model.selector ~= "" then
            el(tags, "model", "span", { class = "pa-pill pa-sim-model", text = model_line(state.model, state.model.selector) })
            if state.model.backup_used then
                el(tags, "backup", "span", { class = "pa-pill pa-sim-badge-backup", text = "Backup" })
            end
        else
            el(tags, "runner", "span", { class = "pa-pill pa-sim-runner", text = "Runner" })
        end
        if state.hypothetical then
            el(tags, "hypothetical", "span", { class = "pa-pill pa-sim-badge-hypothetical", text = "Hypothetical" })
        end
        local facts = el(current, "facts", "div", { class = "pa-sim-facts" })
        el(facts, "grade-label", "span", { class = "pa-kicker", text = "Complexity" })
        el(facts, "grade", "span", { text = if state.grade then (grades[state.grade] or state.grade) else "Not set" })
        el(facts, "approval-label", "span", { class = "pa-kicker", text = "Approval" })
        el(facts, "approval", "span", { text = if state.approved then "Approved" else "Not approved" })

        el(panel, "rule", "p", { class = "pa-sim-rule", text = sim_reason_text(frame) })

        if type(state.group) == "table" then
            local group = state.group
            local box = el(panel, "group", "div", { class = "pa-sim-group" })
            el(box, "heading", "div", { class = "pa-kicker", text = "Parallel group " .. tostring(group.id) })
            local locks = if type(group.exclusive) == "table" and #group.exclusive > 0
                then table.concat(group.exclusive, ", ") else "none"
            el(box, "locks", "span", { class = "pa-sim-group-locks", text = "Exclusive locks: " .. locks })
            local declared = if type(group.order) == "table" then table.concat(group.order, " → ") else ""
            local arrivals = if type(group.arrival_order) == "table" and #group.arrival_order > 0
                then table.concat(group.arrival_order, " → ") else "none yet"
            el(box, "order", "span", { class = "pa-sim-group-order", text = "Declared order: " .. declared })
            el(box, "arrivals", "span", { class = "pa-sim-group-arrivals", text = "Arrival order: " .. arrivals })
            local list = el(box, "branches", "ul", { class = "pa-sim-group-branches" })
            local duplicate = false
            for _, bid in ipairs(type(group.order) == "table" and group.order or {}) do
                local branch = type(group.branches) == "table" and group.branches[bid] or nil
                if branch then
                    local parts = {
                        tostring(bid), tostring(branch.status or "pending"),
                        "output " .. tostring(branch.output or ""),
                    }
                    if branch.write_scope then parts[#parts + 1] = "writeScope " .. tostring(branch.write_scope) end
                    parts[#parts + 1] = "deliveries " .. tostring(branch.deliveries or 0)
                    if branch.required == false then parts[#parts + 1] = "optional" end
                    if branch.use_backup then parts[#parts + 1] = "backup" end
                    if branch.duplicate_ignored then
                        duplicate = true
                        parts[#parts + 1] = "Duplicate output ignored"
                    end
                    el(list, short_key(bid), "li", { text = table.concat(parts, " · ") })
                end
            end
            if duplicate then
                el(box, "duplicate", "span", {
                    class = "pa-sim-badge pa-sim-badge-blocked pa-sim-group-duplicate",
                    text = "Duplicate output ignored",
                })
            end
        end

        if state.stop_reason ~= nil then
            local stop_text
            if state.stop_reason == "end" then
                stop_text = "Workflow finished"
            elseif state.stop_reason == "self_review" then
                stop_text = "Stopped: self-review by " .. tostring(state.conflict or "a model")
            elseif state.stop_reason == "missing_grade" then
                stop_text = "Stopped: " .. tostring(state.error or "missing complexity")
            elseif state.stop_reason == "same_family" then
                stop_text = "Stopped: same model family by " .. tostring(state.conflict or "a model")
            elseif state.stop_reason == "unapproved_exit" then
                stop_text = "Stopped: unapproved exit at " .. step_name(step)
            elseif state.stop_reason == "review_limit" then
                stop_text = "Stopped: shared review limit reached"
            elseif state.stop_reason == "unverified_family" then
                stop_text = "Stopped: " .. tostring(state.error or "model family cannot be determined")
            elseif state.stop_reason == "repeated_state" then
                stop_text = "Paused: state repeated (no automatic loop)"
            elseif state.stop_reason == "incomplete_join" then
                stop_text = "Stopped: incomplete_join — " .. tostring(state.error or "missing required branch result")
            else
                stop_text = "Stopped: " .. tostring(state.stop_reason)
            end
            el(panel, "stop", "p", { class = "pa-sim-stop", role = "status", text = stop_text })
        end

        local author_box = el(panel, "authors", "div", { class = "pa-sim-authors" })
        el(author_box, "label", "span", { class = "pa-kicker", text = "Authors" })
        local author_ids = {}
        for id in pairs(state.authors or {}) do author_ids[#author_ids + 1] = id end
        table.sort(author_ids)
        el(author_box, "list", "span", {
            text = if #author_ids == 0 then "None yet" else table.concat(author_ids, ", "),
        })
        if graph.separateFamilies then
            local family_box = el(panel, "families", "div", { class = "pa-sim-families" })
            el(family_box, "label", "span", { class = "pa-kicker", text = "Author families" })
            local families = {}
            for family in pairs(state.author_families or {}) do families[#families + 1] = family end
            table.sort(families)
            el(family_box, "list", "span", {
                text = if #families == 0 then "None yet" else table.concat(families, ", "),
            })
        end
        if state.review_rounds then
            local review_box = el(panel, "review-rounds", "div", { class = "pa-sim-review-rounds" })
            el(review_box, "label", "span", { class = "pa-kicker", text = "Shared review rounds" })
            local rr = state.review_rounds
            el(review_box, "value", "span", {
                text = tostring(rr.used) .. "/" .. tostring(rr.limit) .. " · " .. tostring(rr.remaining) .. " left",
            })
        end

        local rounds_box = el(panel, "rounds", "div", { class = "pa-sim-rounds" })
        el(rounds_box, "label", "span", { class = "pa-kicker", text = "Retries remaining" })
        local round_rows = {}
        for _, edge in ipairs(graph.edges) do
            local row = state.rounds and state.rounds[edge.id]
            if row then
                local dest = nodes[edge.to] or { id = edge.to, title = edge.to }
                round_rows[#round_rows + 1] = edge.id .. " (" .. (outcomes[edge.outcome] or "Always") .. " → "
                    .. step_name(dest) .. "): " .. tostring(row.remaining) .. "/" .. tostring(row.limit)
                    .. " left (" .. tostring(row.used) .. " used)"
            end
        end
        if #round_rows == 0 then
            el(rounds_box, "none", "span", { class = "pa-muted", text = "No retry limits" })
        else
            local list = el(rounds_box, "list", "ul", { class = "pa-sim-rounds-list" })
            for i, label in ipairs(round_rows) do
                el(list, "r-" .. i, "li", { text = label })
            end
        end

        local trans_box = el(panel, "transitions", "div", { class = "pa-sim-transitions" })
        el(trans_box, "label", "span", { class = "pa-kicker", text = "Next transitions" })
        if #transitions == 0 and state.stop_reason == nil then
            el(trans_box, "empty", "p", { class = "pa-muted", text = "No transitions available." })
        end
        for idx, transition in ipairs(transitions) do
            local reason = transition.reason or {}
            local action = reason.action or transition.action
            local item = el(trans_box, "t-" .. idx, "button", {
                class = "pa-button pa-sim-transition",
                ["data-pa-sim-transition"] = tostring(idx),
                ["data-pa-sim-action"] = action,
                ["data-pa-branch"] = transition.branch_id,
                ["data-pa-branch-status"] = transition.branch_status,
                disabled = if sim.stale or o.disabled then "" else nil,
                on = { click = dispatch("sim-step", tostring(idx)) },
            })
            local outcome_key = reason.outcome or transition.outcome or "always"
            local outcome_label
            if action == "group_start" then outcome_label = "Start group"
            elseif action == "branch_complete" then outcome_label = "Branch"
            elseif action == "group_join" then outcome_label = "Join"
            else outcome_label = outcomes[outcome_key] or outcomes[transition.outcome] or tostring(outcome_key) end
            local row_top = el(item, "top", "span", { class = "pa-sim-transition-top" })
            el(row_top, "outcome", "strong", { class = "pa-sim-outcome pa-out-" .. outcome_key, text = outcome_label })
            if transition.grade then
                local grade_text = grades[transition.grade] or transition.grade
                if reason.jumped_grade then
                    grade_text ..= " → jumps to " .. (grades[reason.matched_grade] or tostring(reason.matched_grade))
                end
                el(row_top, "grade", "span", { class = "pa-pill", text = grade_text })
            end
            local dest_row = el(item, "dest", "span", { class = "pa-sim-transition-dest" })
            if action == "group_start" then
                el(dest_row, "arrow", "span", { text = "→", ["aria-hidden"] = "true" })
                el(dest_row, "name", "strong", { text = "Group " .. tostring(reason.group_id) })
                local names = {}
                for _, branch in ipairs(reason.branches or {}) do names[#names + 1] = branch.id end
                el(dest_row, "branches", "span", { class = "pa-kicker", text = table.concat(names, ", ") })
            elseif action == "branch_complete" then
                el(dest_row, "arrow", "span", { text = "→", ["aria-hidden"] = "true" })
                el(dest_row, "name", "strong", {
                    text = "Branch " .. tostring(reason.branch_id) .. " · " .. tostring(reason.branch_status or "ok"),
                })
                if reason.output then
                    el(dest_row, "output", "span", { class = "pa-model-selector", text = "output " .. tostring(reason.output) })
                end
            elseif reason.blocked then
                el(dest_row, "arrow", "span", { text = "✕", ["aria-hidden"] = "true" })
                el(dest_row, "name", "strong", { text = "Blocked" })
            else
                local dest = reason.to_step and nodes[reason.to_step]
                el(dest_row, "arrow", "span", { text = "→", ["aria-hidden"] = "true" })
                el(dest_row, "name", "strong", { text = if dest then step_name(dest) else (reason.to_step or "Next step") })
                local dest_preset = roles.of(dest or { kind = "task" })
                el(dest_row, "role", "span", { class = "pa-node-role pa-role-" .. dest_preset.id, text = dest_preset.label })
                local target = reason.target_model
                if target and target.selector and target.selector ~= "" then
                    el(dest_row, "model", "span", { class = "pa-model-selector", text = model_line(target, target.selector) })
                end
            end
            local row_meta = el(item, "meta", "span", { class = "pa-sim-transition-meta" })
            local rounds = reason.rounds
            local retry_text
            if rounds then
                if rounds.unlimited then
                    retry_text = "Until it passes"
                elseif type(rounds.limit) == "number" then
                    if rounds.exhausted then
                        retry_text = if rounds.exhausted_scope == "global"
                            then "Shared review limit → Out of tries" else "Exhausts → Out of tries"
                    elseif type(rounds.remaining) == "number" then
                        retry_text = tostring(rounds.remaining) .. "/" .. tostring(rounds.limit) .. " left"
                    end
                end
            end
            if action == "group_start" and reason.exclusive and #reason.exclusive > 0 then
                el(row_meta, "locks", "span", { class = "pa-kicker", text = "exclusive " .. table.concat(reason.exclusive, ", ") })
            end
            if action == "group_join" and reason.delivered then
                el(row_meta, "delivered", "span", {
                    class = "pa-kicker",
                    text = "delivered " .. (if #reason.delivered > 0 then table.concat(reason.delivered, ", ") else "none"),
                })
            end
            if retry_text then el(row_meta, "retries", "span", { class = "pa-kicker", text = retry_text }) end
            if reason.exhausted_scope == "global" or (rounds and rounds.exhausted_scope == "global") then
                el(row_meta, "shared-limit", "span", { class = "pa-sim-badge pa-sim-badge-shared-limit", text = "Shared review limit" })
            end
            if transition.hypothetical or reason.hypothetical then
                el(row_meta, "hyp", "span", { class = "pa-sim-badge pa-sim-badge-hypothetical", text = "Hypothetical" })
            end
            if transition.use_backup or reason.use_backup then
                el(row_meta, "backup", "span", { class = "pa-sim-badge pa-sim-badge-backup", text = "Backup" })
            end
            if reason.will_repeat then
                el(row_meta, "repeat", "span", { class = "pa-sim-badge pa-sim-badge-repeat", text = "Repeats state" })
            end
            if transition.blocked then
                el(row_meta, "blocked", "span", { class = "pa-sim-badge pa-sim-badge-blocked", text = "Blocked" })
            end
        end

        local trace = el(panel, "trace", "ol", { class = "pa-sim-trace", ["aria-label"] = "Path taken" })
        for i, f in ipairs(history) do
            local s = f.state
            local trace_step = nodes[s.step.id] or s.step
            local trace_preset = roles.of(trace_step)
            local li = el(trace, "f-" .. i, "li", {
                class = if i == #history then "pa-sim-trace-item pa-sim-trace-current" else "pa-sim-trace-item",
            })
            local trace_head = el(li, "head", "div", { class = "pa-sim-trace-head" })
            el(trace_head, "index", "span", { class = "pa-kicker", text = "#" .. i })
            el(trace_head, "name", "strong", { text = step_name(trace_step) })
            el(trace_head, "role", "span", { class = "pa-node-role pa-role-" .. trace_preset.id, text = trace_preset.label })
            if s.model and s.model.selector and s.model.selector ~= "" then
                el(trace_head, "model", "span", { class = "pa-model-selector", text = model_line(s.model, s.model.selector) })
                if s.model.backup_used then
                    el(trace_head, "backup", "span", { class = "pa-sim-badge pa-sim-badge-backup", text = "Backup" })
                end
            else
                el(trace_head, "runner", "span", { class = "pa-kicker", text = "Runner" })
            end
            el(li, "rule", "span", { class = "pa-sim-trace-rule", text = sim_reason_text(f) })
        end
    end
end

return {
    find_model_entry = find_model_entry, intelligence = intelligence, harness_pill = harness_pill,
    model_picker_panel = model_picker_panel, model_combo = model_combo, effort_control = effort_control,
    backup_slot = backup_slot, inspect_step = inspect_step, model_rule_note = model_rule_note,
    inspect_edge = inspect_edge, inspector = inspector, inspect_step_readonly = inspect_step_readonly,
    inspect_edge_readonly = inspect_edge_readonly, simulate = sim_panel,
}
