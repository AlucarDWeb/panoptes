local roles = require("./roles")
local harnesses = require("./harnesses")
local workflow = require("./workflow")
local editor = {}

local grades = { any = true, easy = true, medium = true, hard = true }

local function index(items, id)
    for i, item in ipairs(items) do
        if item.id == id then return i end
    end
    return nil
end

-- Never reuse an ID within a draft, even if its item is deleted.
local function allocate(draft, prefix)
    local id
    repeat
        draft.serial[prefix] += 1
        id = prefix .. "-" .. draft.serial[prefix]
    until not draft.ids[id]
    draft.ids[id] = true
    return id
end

function editor.new(graph, slug, opts)
    local ids = {}
    for _, step in ipairs(graph.steps) do ids[step.id] = true end
    for _, edge in ipairs(graph.edges) do ids[edge.id] = true end
    opts = opts or {}
    local selected = opts.selected
    if not (selected and ids[selected]) then selected = graph.entry end
    return {
        graph = graph, slug = slug or "", selected = selected, revision = 0,
        create = opts.create == true, description = opts.description or "",
        carly_brief = opts.carly_brief or "",
        -- Text fields keep what was typed; bump gen to remount them when anything else changes their value.
        gen = 0, skill_input = "",
        -- A new ID being typed; it applies on Rename, when leaving the item, or on Review & save.
        id_input = nil,
        model_picker = nil, model_harness = "omp", model_query = "", model_custom = false,
        ids = ids, serial = { step = 0, edge = 0 },
    }
end

local function new_step(draft, after)
    local id = allocate(draft, "step")
    table.insert(draft.graph.steps, after + 1, { id = id, title = "New step", kind = "task" })
    return id
end

local function new_edge(draft, from, to)
    local id = allocate(draft, "edge")
    table.insert(draft.graph.edges, { id = id, from = from, to = to, outcome = "always" })
    return id
end

-- "<step>" points at a step's model and "<step>/backup" at its backup, which needs a model first.
local function model_slot(steps, ref, selected)
    local id, backup = ref:match("^(.-)(/backup)$")
    id = id or ref
    local at = if id ~= "" then index(steps, id) else selected
    local step = at and steps[at]
    if not step or (backup and not step.model) then return nil end
    if backup then return step.model, "backup" end
    return step, "model"
end

local function set_model_field(owner, key, field, value)
    local model = owner[key] or { selector = "", effort = "" }
    model[field] = value
    owner[key] = if model.selector == "" and model.effort == "" and not model.backup then nil else model
end

local function set_model_picker(draft, picker)
    draft.model_picker, draft.model_query, draft.model_custom = picker, "", false
end

-- The result that keeps a step's outgoing links consistent when one more is added.
local function next_outcome(outgoing)
    local has, bounded = {}, false
    for _, edge in ipairs(outgoing) do
        has[edge.outcome] = true
        if type(edge.maxRounds) == "number" then bounded = true end
    end
    if bounded and not has.exhausted then return "exhausted" end
    if has.pass and not has.fail then return "fail" end
    if has.fail and not has.pass then return "pass" end
    if has.pass or has.fail then return "pass" end
    return "always"
end

local function add_next_step(draft, step, at)
    local outgoing = {}
    for _, edge in ipairs(draft.graph.edges) do
        if edge.from == step.id then table.insert(outgoing, edge) end
    end
    local only = outgoing[1]
    local id = new_step(draft, at)
    if #outgoing == 1 and only.outcome == "always" and not only.when and not only.maxRounds then
        -- A second Always link would be ambiguous, so go through the new step instead.
        new_edge(draft, id, only.to)
        only.to = id
    else
        local link = new_edge(draft, step.id, id)
        draft.graph.edges[index(draft.graph.edges, link)].outcome = next_outcome(outgoing)
    end
    draft.selected = id
end

-- Apply the typed ID to the selected step or link and to everything that points at it.
function editor.commit_id(draft)
    local graph, old, new = draft.graph, draft.selected, draft.id_input
    if new == nil then return false end
    new = new:match("^%s*(.-)%s*$")
    if new == old then
        draft.id_input = nil
        return false
    end
    if not workflow.valid_id(new) then return false, "Use lowercase letters, digits and dashes for the ID (max 64)." end
    if index(graph.steps, new) or index(graph.edges, new) then return false, "Another step or link already uses the ID " .. new .. "." end
    local si, ei = index(graph.steps, old), index(graph.edges, old)
    if si then
        graph.steps[si].id = new
        for _, edge in ipairs(graph.edges) do
            if edge.from == old then edge.from = new end
            if edge.to == old then edge.to = new end
        end
        if graph.entry == old then graph.entry = new end
        for _, slot in ipairs({ "", "/backup" }) do
            if draft.model_picker == "role:" .. old .. slot then draft.model_picker = "role:" .. new .. slot end
        end
    elseif ei then
        graph.edges[ei].id = new
    end
    draft.ids[new] = true
    draft.selected, draft.id_input = new, nil
    draft.gen += 1
    return true
end

-- An ID made from a title: "Sol builds / takes over" becomes "sol-builds-takes-over".
local function title_id(draft, current, title)
    local base = title:lower():gsub("[^a-z0-9]+", "-"):gsub("^%-+", ""):sub(1, 64):gsub("%-+$", "")
    if base == "" then return nil end
    local id, n = base, 1
    while id ~= current and draft.ids[id] do
        n += 1
        local suffix = "-" .. n
        id = base:sub(1, 64 - #suffix):gsub("%-+$", "") .. suffix
    end
    return id
end

function editor.apply(draft, ev)
    local graph, action, value = draft.graph, ev.ev, ev.value
    local steps, edges = graph.steps, graph.edges
    local si, ei = index(steps, draft.selected), index(edges, draft.selected)
    local step = si and steps[si]
    local edge = ei and edges[ei]
    if action == "select-node" and (index(steps, value) or index(edges, value)) then
        local renamed = false
        if value ~= draft.selected then
            local id_err
            renamed, id_err = editor.commit_id(draft)
            if id_err then return false, id_err end
            draft.id_input = nil
        end
        draft.selected = value
        draft.skill_input = ""
        set_model_picker(draft, nil)
        return renamed
    elseif action == "node-id" and type(value) == "string" then
        draft.id_input = value
        return false
    elseif action == "rename-id" then
        return editor.commit_id(draft)
    elseif action == "id-from-title" and step then
        draft.id_input = title_id(draft, step.id, step.title)
        return editor.commit_id(draft)
    elseif action == "use-grades" then
        local err = workflow.use_grades(graph)
        if err then return false, err end
    elseif action == "toggle-model-picker" and type(value) == "string" then
        -- A picker in the Models table also selects its step, so typed selectors reach the right one.
        local renamed = false
        local target_id = value:match("^role:([^/]+)")
        if target_id then
            if not index(steps, target_id) then return false end
            if target_id ~= draft.selected then
                local id_err
                renamed, id_err = editor.commit_id(draft)
                if id_err then return false, id_err end
                draft.id_input = nil
            end
            draft.selected = target_id
        end
        set_model_picker(draft, if draft.model_picker == value then nil else value)
        -- Start on the harness of the model set now. A new backup starts where the main model runs.
        local at = index(steps, draft.selected)
        local model = at and steps[at].model
        if model and (value == "backup" or value:match("/backup$")) then model = model.backup or model end
        draft.model_harness = harnesses.of(model)
        return renamed
    elseif action == "pick-harness" and harnesses.labels[value] then
        draft.model_harness = value
        return false
    elseif action == "close-model-picker" then
        set_model_picker(draft, nil)
        return false
    elseif action == "custom-model" then
        draft.model_custom = not draft.model_custom
        return false
    elseif action == "model-query" and type(value) == "string" then
        draft.model_query = value
        return false
    elseif action == "pick-model" and type(value) == "string" then
        local target_id, selector, harness = value:match("^([^\n]*)\n([^\n]*)\n?(.*)$")
        local owner, key = model_slot(steps, target_id or "", si)
        if not owner then return false end
        if selector == "" then
            owner[key] = nil
        else
            set_model_field(owner, key, "selector", selector)
            owner[key].harness = harnesses.stored(harness)
        end
        draft.gen += 1
        set_model_picker(draft, nil)
    elseif (action == "pick-effort" or action == "effort") and type(value) == "string" then
        local target_id, effort = value:match("^([^\n]*)\n(.*)$")
        local owner, key = model_slot(steps, target_id or "", si)
        if not owner then return false end
        set_model_field(owner, key, "effort", effort)
        if action == "pick-effort" then draft.gen += 1 end
    elseif action == "skill-input" and type(value) == "string" then
        draft.skill_input = value
        return false
    elseif action == "carly-brief" and type(value) == "string" then
        draft.carly_brief = value
        return false
    elseif action == "edit-slug" and draft.create and type(value) == "string" then
        draft.slug = value
        return false
    elseif action == "edit-description" and draft.create and type(value) == "string" then
        draft.description = value
        return false
    elseif action == "workflow-title" then
        graph.title = value
    elseif action == "separation" then
        graph.separateAuthors = not graph.separateAuthors
    elseif action == "auto-merge" then
        -- Off is the default, so it leaves no field behind.
        graph.autoMerge = if graph.autoMerge then nil else true
    elseif action == "add-step" and #steps < 32 then
        draft.selected = new_step(draft, si or #steps)
    elseif action == "add-next-step" and step and #steps < 32 and #edges < 96 then
        add_next_step(draft, step, si)
    elseif action == "insert-step" and edge and #steps < 32 and #edges < 96 then
        local inserted = new_step(draft, index(steps, edge.from) or #steps)
        new_edge(draft, inserted, edge.to)
        edge.to = inserted
        draft.selected = inserted
    elseif action == "add-edge" and step and #edges < 96 then
        local target = steps[(si % #steps) + 1].id
        draft.selected = new_edge(draft, step.id, target)
    elseif action == "entry" and step then
        graph.entry = step.id
    elseif action == "remove-node" and edge then
        table.remove(edges, ei)
        draft.selected = edge.from
    elseif action == "remove-node" and step and #steps > 1 then
        table.remove(steps, si)
        for i = #edges, 1, -1 do
            if edges[i].from == step.id or edges[i].to == step.id then table.remove(edges, i) end
        end
        if graph.entry == step.id then graph.entry = steps[1].id end
        draft.selected = steps[math.min(si, #steps)].id
    elseif step and action == "step-title" then
        step.title = value
    elseif step and action == "instructions" then
        step.instructions = if value == "" then nil else value
    elseif step and action == "kind" and (value == "task" or value == "author" or value == "review") then
        step.kind = value
        step.role = nil
        if value ~= "author" then step.grade = nil end
    elseif step and action == "role" then
        local preset = roles.by_id(value)
        if not preset then return false end
        step.kind = preset.kind
        if step.kind ~= "author" then step.grade = nil end
        step.role = if preset.default_for_kind then nil else preset.id
        if roles.is_default_instructions(step.instructions) then
            step.instructions = if preset.id == "step" then nil else preset.instructions
            draft.gen += 1
        end
    elseif step and action == "apply-role-template" then
        local preset = roles.of(step)
        step.instructions = preset.instructions
        draft.gen += 1
    elseif step and action == "add-skill" then
        local raw = if type(value) == "string" and value ~= "" then value else (draft.skill_input or "")
        local slug = raw:match("^%s*(.-)%s*$")
        if slug == "" then return false, "Enter a skill name to add." end
        if not workflow.valid_slug(slug) then
            return false, "Use a valid skill name: lowercase letters, digits and single dashes."
        end
        local skills = step.skills or {}
        if #skills >= 8 then return false, "A step can use at most 8 skills." end
        if table.find(skills, slug) then
            draft.skill_input = ""
            draft.gen += 1
            return false
        end
        table.insert(skills, slug)
        step.skills = skills
        draft.skill_input = ""
        draft.gen += 1
    elseif step and action == "remove-skill" and step.skills then
        local at = table.find(step.skills, value)
        if not at then return false end
        table.remove(step.skills, at)
        if #step.skills == 0 then step.skills = nil end
    elseif step and action == "selector" then
        local picker = draft.model_picker or ""
        local is_backup = picker == "backup" or picker:match("/backup$")
        local owner, key = model_slot(steps, step.id .. (if is_backup then "/backup" else ""), si)
        if not owner then return false end
        set_model_field(owner, key, "selector", value)
        if owner[key] then owner[key].harness = harnesses.stored(draft.model_harness) end
        -- Keep the custom field open if the catalog finishes loading while someone types in it.
        draft.model_custom = true
    elseif edge and action == "destination" and index(steps, value) then
        edge.to = value
    elseif edge and action == "source" and index(steps, value) then
        edge.from = value
    elseif edge and action == "outcome" and table.find({ "always", "pass", "fail", "exhausted" }, value) then
        edge.outcome = value
        if value == "exhausted" then edge.maxRounds = nil end
    elseif step and action == "step-grade" and step.kind == "author" and grades[value] then
        step.grade = if value == "any" then nil else value
    elseif edge and action == "grade" and grades[value] then
        local before = edge.grade
        edge.grade = if value == "any" then nil else value
        edge.when, edge.author = nil, nil
        -- A decision has one link per complexity: swap with the link that had this one, and complete a new pair.
        local others = {}
        for _, other in ipairs(edges) do
            if other ~= edge and other.from == edge.from and other.outcome == edge.outcome then table.insert(others, other) end
        end
        if edge.grade then
            for _, other in ipairs(others) do
                if other.grade == edge.grade or (#others == 1 and not other.grade) then
                    other.grade = if before and before ~= edge.grade then before
                        elseif edge.grade == "medium" then "hard" else "medium"
                    other.when, other.author = nil, nil
                end
            end
        end
    elseif edge and action == "repeat" and (value == "limited" or value == "unlimited") then
        if value == "unlimited" then
            edge.maxRounds = value
        elseif edge.maxRounds == "unlimited" then
            edge.maxRounds = nil
        end
    elseif edge and action == "rounds" then
        edge.maxRounds = if value == "" then nil else tonumber(value) or value
    else
        return false
    end
    return true
end

return editor
