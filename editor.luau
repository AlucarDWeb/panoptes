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
    for _, group in ipairs(type(graph.groups) == "table" and graph.groups or {}) do
        if type(group) == "table" then
            if type(group.id) == "string" then ids[group.id] = true end
            for _, branch in ipairs(type(group.branches) == "table" and group.branches or {}) do
                if type(branch) == "table" and type(branch.id) == "string" then ids[branch.id] = true end
            end
        end
    end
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
    if step.exit ~= nil then
        step.exit = nil
        if draft.graph.reviewExhaustedTo == step.id then draft.graph.reviewExhaustedTo = nil end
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
    for _, group in ipairs(type(graph.groups) == "table" and graph.groups or {}) do
        if type(group) == "table" and group.id == new then
            return false, "A parallel group already uses the ID " .. new .. "."
        end
    end
    local si, ei = index(graph.steps, old), index(graph.edges, old)
    if si then
        graph.steps[si].id = new
        for _, edge in ipairs(graph.edges) do
            if edge.from == old then edge.from = new end
            if edge.to == old then edge.to = new end
        end
        if graph.entry == old then graph.entry = new end
        if graph.reviewExhaustedTo == old then graph.reviewExhaustedTo = new end
        for _, group in ipairs(type(graph.groups) == "table" and graph.groups or {}) do
            if type(group) == "table" then
                if group.entry == old then group.entry = new end
                if group.join == old then group.join = new end
                if group.onIncompleteTo == old then group.onIncompleteTo = new end
                for _, branch in ipairs(type(group.branches) == "table" and group.branches or {}) do
                    for i, sid in ipairs(type(branch.steps) == "table" and branch.steps or {}) do
                        if sid == old then branch.steps[i] = new end
                    end
                end
            end
        end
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
    elseif action == "upgrade-v3" and graph.version == 2 then
        graph.version = 3
        draft.gen += 1
    elseif action == "toggle-separate-families" and graph.version == 3 then
        graph.separateFamilies = if graph.separateFamilies then nil else true
        draft.gen += 1
    elseif action == "max-review-rounds" and graph.version == 3 then
        local raw = if type(value) == "string" then value:match("^%s*(.-)%s*$") else ""
        if raw == "" then
            graph.maxReviewRounds, graph.reviewExhaustedTo = nil, nil
        else
            local n = tonumber(raw)
            if not n or n % 1 ~= 0 or n < 1 or n > 16 then
                graph.maxReviewRounds = n or raw
            else
                graph.maxReviewRounds = n
                if graph.reviewExhaustedTo == nil then
                    local outgoing = {}
                    for _, edge in ipairs(edges) do outgoing[edge.from] = true end
                    for _, row in ipairs(steps) do
                        if row.kind == "task" and not outgoing[row.id]
                            and (row.exit == "open" or row.exit == "blocked") then
                            graph.reviewExhaustedTo = row.id
                            break
                        end
                    end
                end
            end
        end
    elseif action == "review-exhausted-to" and graph.version == 3 then
        if value == "none" or value == "" then
            graph.reviewExhaustedTo = nil
        elseif index(steps, value) then
            graph.reviewExhaustedTo = value
        else
            return false
        end
        draft.gen += 1
    elseif action == "add-step" and #steps < 32 then
        draft.selected = new_step(draft, si or #steps)
    elseif step and action == "step-exit" and graph.version == 3 then
        local outgoing = false
        for _, edge in ipairs(edges) do
            if edge.from == step.id then outgoing = true break end
        end
        if step.kind ~= "task" or outgoing then return false end
        if value == "none" or value == "" then
            step.exit = nil
        elseif value == "approved" or value == "open" or value == "blocked" then
            step.exit = value
        else
            return false
        end
        draft.gen += 1
    elseif action == "add-next-step" and step and #steps < 32 and #edges < 96 then
        add_next_step(draft, step, si)
    elseif action == "insert-step" and edge and #steps < 32 and #edges < 96 then
        local inserted = new_step(draft, index(steps, edge.from) or #steps)
        new_edge(draft, inserted, edge.to)
        edge.to = inserted
        draft.selected = inserted
    elseif action == "add-edge" and step and #edges < 96 then
        if step.exit ~= nil then
            step.exit = nil
            if graph.reviewExhaustedTo == step.id then graph.reviewExhaustedTo = nil end
        end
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
        if graph.reviewExhaustedTo == step.id then graph.reviewExhaustedTo = nil end
        draft.selected = steps[math.min(si, #steps)].id
    elseif step and action == "step-title" then
        step.title = value
    elseif step and action == "instructions" then
        step.instructions = if value == "" then nil else value
    elseif step and action == "kind" and (value == "task" or value == "author" or value == "review") then
        step.kind = value
        step.role = nil
        if value ~= "author" then step.grade = nil end
        if value ~= "task" then
            step.exit = nil
            if graph.reviewExhaustedTo == step.id then graph.reviewExhaustedTo = nil end
        end
    elseif step and action == "role" then
        local preset = roles.by_id(value)
        if not preset then return false end
        step.kind = preset.kind
        if step.kind ~= "author" then step.grade = nil end
        if step.kind ~= "task" then
            step.exit = nil
            if graph.reviewExhaustedTo == step.id then graph.reviewExhaustedTo = nil end
        end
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
        local row = steps[index(steps, value)]
        if row and row.exit ~= nil then
            row.exit = nil
            if graph.reviewExhaustedTo == row.id then graph.reviewExhaustedTo = nil end
        end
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

-- Simulation sessions are plain JSON tables: the host persists them and rebuilds the simulator on demand.
local function sim_find_step(graph, id)
    for _, step in ipairs(graph.steps) do
        if step.id == id then return step end
    end
end

local function sim_matches_model(model, selector)
    return model ~= nil and type(model.selector) == "string" and type(selector) == "string"
        and workflow.model_identity(model.selector) == workflow.model_identity(selector)
end

local function sim_matches_any(model, selectors)
    if not model or type(selectors) ~= "table" then return false end
    for _, selector in ipairs(selectors) do
        if sim_matches_model(model, selector) then return true end
    end
    return false
end

local function sim_wants_backup(step, selectors)
    if not step or not step.model or not step.model.backup then return false end
    if step.kind ~= "author" and step.kind ~= "review" then return false end
    return sim_matches_any(step.model.backup, selectors) and not sim_matches_any(step.model, selectors)
end

local function sim_needed_authors(witness, rows)
    local needed, seen = {}, {}
    local function add(selector)
        if type(selector) ~= "string" or selector == "" then return end
        local identity = workflow.model_identity(selector)
        if not seen[identity] then
            seen[identity] = true
            needed[#needed + 1] = selector
        end
    end
    add(witness.reviewer)
    for _, row in ipairs(rows) do
        if row.when == "with" then add(row.author) end
    end
    return needed
end

local function sim_replay_backup(step, author_needed, review_needed, witness)
    if not step then return false end
    if step.kind == "author" then
        if witness and witness.kind == "same_family" and type(witness.family) == "string"
            and step.model and step.model.backup then
            local primary = workflow.model_family(step.model.selector)
            local backup = workflow.model_family(step.model.backup.selector)
            if primary == witness.family then return false end
            if primary ~= witness.family and backup == witness.family then return true end
        end
        return sim_wants_backup(step, author_needed)
    end
    if step.kind == "review" then return sim_wants_backup(step, review_needed) end
    return false
end

local function sim_analysis(analysis)
    return {
        ok = analysis.ok,
        complete = analysis.complete,
        status = analysis.status,
        verdict = analysis.verdict,
        error = analysis.error,
        witness = analysis.witness,
    }
end

local function sim_fields(opts)
    opts = if type(opts) == "table" then opts else {}
    local grade = opts.start_grade
    if grade ~= "easy" and grade ~= "medium" and grade ~= "hard" then grade = nil end
    return {
        source = if opts.source == "saved" then "saved" else "edit",
        revision = if type(opts.revision) == "number" then opts.revision else 0,
        start_grade = grade,
        start_backup = opts.start_backup == true,
    }
end

function editor.sim_start(graph, opts)
    local fields = sim_fields(opts)
    local analysis = workflow.analyze(graph)
    local sim, sim_err = workflow.simulator(graph)
    local entry = if type(graph) == "table" and type(graph.steps) == "table"
        then sim_find_step(graph, graph.entry) else nil
    local entry_has_backup = entry ~= nil and entry.model ~= nil and entry.model.backup ~= nil
    local start_backup = fields.start_backup
    if start_backup and not entry_has_backup then start_backup = false end
    local session = {
        source = fields.source, revision = fields.revision, stale = false,
        start_grade = fields.start_grade, start_backup = start_backup,
        analysis = sim_analysis(analysis), sim_error = sim_err,
        history = {}, transitions = {}, entry_has_backup = entry_has_backup,
    }
    if not sim then return session end
    local initial, init_err = sim.initial({ grade = fields.start_grade, use_backup = start_backup })
    if not initial then
        session.sim_error = init_err
        return session
    end
    session.history = { { state = initial, transition = nil } }
    session.transitions = sim.transitions(initial)
    return session
end

function editor.sim_step(session, graph, index)
    if type(session) ~= "table" then return false, "Start the simulation first." end
    if session.stale then return false, "Restart the simulation after editing the graph." end
    if session.sim_error then return false, session.sim_error end
    local i = type(index) == "string" and tonumber(index) or index
    local history, transitions = session.history, session.transitions
    if type(i) ~= "number" or i % 1 ~= 0 or not history or #history == 0
        or not transitions or i < 1 or i > #transitions then
        return false, "That transition is not available."
    end
    local sim, err = workflow.simulator(graph)
    if not sim then return false, err end
    local current, chosen = history[#history], transitions[i]
    local next_state, step_err = sim.step(current.state, chosen)
    if not next_state then return false, step_err end
    history[#history + 1] = { state = next_state, transition = chosen }
    session.transitions = sim.transitions(next_state)
    return true
end

function editor.sim_back(session, graph)
    if type(session) ~= "table" then return false, "Start the simulation first." end
    if session.stale then return false, "Restart the simulation after editing the graph." end
    if session.sim_error then return false, session.sim_error end
    local history = session.history
    if not history or #history <= 1 then return false, "There is no earlier step." end
    local sim, err = workflow.simulator(graph)
    if not sim then return false, err end
    table.remove(history)
    session.transitions = sim.transitions(history[#history].state)
    return true
end

function editor.sim_replay_witness(session, graph)
    if type(session) ~= "table" then return false, "Start the simulation first." end
    if session.stale then return false, "Restart the simulation after editing the graph." end
    if session.sim_error then return false, session.sim_error end
    local witness = session.analysis and session.analysis.witness
    if not witness or type(witness.steps) ~= "table" or #witness.steps == 0 then
        return false, "There is no problem path to replay."
    end
    local sim, err = workflow.simulator(graph)
    if not sim then return false, err end
    local rows = witness.steps
    local author_needed = sim_needed_authors(witness, rows)
    local review_needed = {}
    if type(witness.reviewer) == "string" and witness.reviewer ~= "" then review_needed[1] = witness.reviewer end
    local first = rows[1]
    local start_grade = first.effective_grade or nil
    local entry = sim_find_step(graph, first.step_id)
    local start_backup = sim_replay_backup(entry, author_needed, review_needed, witness)
    local state, init_err = sim.initial({ grade = start_grade, use_backup = start_backup })
    if not state then return false, init_err end
    local history = { { state = state, transition = nil } }
    local transitions = sim.transitions(state)
    local function find_transition(predicate)
        for _, transition in ipairs(transitions) do
            if not transition.blocked and predicate(transition) then return transition end
        end
    end
    local function apply_transition(chosen)
        local next_state, step_err = sim.step(state, chosen)
        if not next_state then return step_err end
        history[#history + 1] = { state = next_state, transition = chosen }
        state = next_state
        transitions = sim.transitions(state)
        return nil
    end
    local function branch_spec_steps(group_id, branch_id)
        for _, group in ipairs(type(graph.groups) == "table" and graph.groups or {}) do
            if type(group) == "table" and group.id == group_id then
                for _, branch in ipairs(type(group.branches) == "table" and group.branches or {}) do
                    if type(branch) == "table" and branch.id == branch_id then return branch.steps or {} end
                end
            end
        end
        return {}
    end
    local function branch_wants_backup(row)
        local steps_list = row.branch_steps
        if (type(steps_list) ~= "table" or #steps_list == 0) and row.group_id and row.branch_id then
            steps_list = branch_spec_steps(row.group_id, row.branch_id)
        end
        for _, sid in ipairs(steps_list or {}) do
            local stp = sim_find_step(graph, sid)
            if sim_replay_backup(stp, author_needed, review_needed, witness) then return true end
        end
        return false
    end
    local function branch_complete_transition(branch_id, status, want_backup)
        local function match(backup)
            return find_transition(function(t)
                return t.action == "branch_complete" and t.branch_id == branch_id
                    and t.branch_status == status and t.use_backup == backup
            end)
        end
        local chosen = match(want_backup)
        if not chosen and want_backup then chosen = match(false) end
        return chosen
    end
    local replayed_internal = {}
    for i = 2, #rows do
        local row = rows[i]
        if row.group_branch then
            if state.group == nil then
                local start = find_transition(function(t) return t.action == "group_start" end)
                if not start then return false, "The problem path no longer matches this graph." end
                local step_err = apply_transition(start)
                if step_err then return false, step_err end
            end
            local status = row.branch_status or "ok"
            local want_backup = branch_wants_backup(row)
            local chosen = branch_complete_transition(row.branch_id, status, want_backup)
            if not chosen then return false, "The problem path no longer matches this graph." end
            local step_err = apply_transition(chosen)
            if step_err then return false, step_err end
        elseif row.group_id ~= nil and row.branch_id ~= nil and not row.group_join then
            if state.group == nil then
                local start = find_transition(function(t) return t.action == "group_start" end)
                if not start then return false, "The problem path no longer matches this graph." end
                local step_err = apply_transition(start)
                if step_err then return false, step_err end
            end
            local key = tostring(row.group_id) .. "\0" .. tostring(row.branch_id)
            if not replayed_internal[key] then
                local want_backup = branch_wants_backup(row)
                local chosen = branch_complete_transition(row.branch_id, "ok", want_backup)
                if not chosen then return false, "The problem path no longer matches this graph." end
                local step_err = apply_transition(chosen)
                if step_err then return false, step_err end
                replayed_internal[key] = true
            end
        elseif row.group_join then
            local dest = sim_find_step(graph, row.step_id)
            local want_backup = sim_replay_backup(dest, author_needed, review_needed, witness)
            local function join_match(backup)
                return find_transition(function(t)
                    return t.action == "group_join" and t.use_backup == backup
                end)
            end
            local chosen = join_match(want_backup)
            if not chosen and want_backup then chosen = join_match(false) end
            if not chosen then return false, "The problem path no longer matches this graph." end
            local step_err = apply_transition(chosen)
            if step_err then return false, step_err end
        else
            local dest = sim_find_step(graph, row.step_id)
            local use_backup = sim_replay_backup(dest, author_needed, review_needed, witness)
            local chosen
            for _, transition in ipairs(transitions) do
                local reason = transition.reason
                if not transition.blocked and reason
                    and reason.edge_id == row.edge_id
                    and reason.to_step == row.step_id
                    and (reason.exhausted_on or nil) == (row.exhausted_on or nil)
                    and (row.exhausted_scope == nil or reason.exhausted_scope == row.exhausted_scope)
                    and (row.outcome == nil or transition.edge_outcome == row.outcome or reason.outcome == row.outcome)
                    and (row.effective_grade == nil or transition.grade == row.effective_grade)
                    and (row.matched_grade == nil or reason.matched_grade == row.matched_grade)
                    and transition.use_backup == use_backup then
                    chosen = transition
                    break
                end
            end
            if not chosen then return false, "The problem path no longer matches this graph." end
            local step_err = apply_transition(chosen)
            if step_err then return false, step_err end
        end
    end
    if witness.kind == "missing_grade" then
        if not (state.stop_reason == "missing_grade"
            and (witness.error == nil or state.error == witness.error)) then
            local chosen
            for _, transition in ipairs(transitions) do
                if transition.blocked and transition.grade == witness.grade
                    and (witness.error == nil or transition.error == witness.error) then
                    chosen = transition
                    break
                end
            end
            if not chosen then return false, "The missing complexity no longer matches this graph." end
            local stopped, step_err = sim.step(state, chosen)
            if not stopped then return false, step_err end
            history[#history + 1] = { state = stopped, transition = chosen }
            transitions = sim.transitions(stopped)
        end
    elseif witness.kind == "self_review" then
        if state.stop_reason ~= "self_review" then
            return false, "The problem path did not reach a self-review."
        end
    elseif witness.kind == "same_family" then
        if state.stop_reason ~= "same_family" then
            return false, "The problem path did not reach a same-family review."
        end
    elseif witness.kind == "unapproved_exit" then
        local incomplete = state.stop_reason == "incomplete_join"
            and (witness.step_id == nil or state.step.id == witness.step_id)
        if (state.stop_reason ~= "unapproved_exit" and not incomplete)
            or (witness.step_id ~= nil and state.step.id ~= witness.step_id) then
            return false, "The problem path did not reach an unapproved exit."
        end
    elseif witness.kind == "review_limit" then
        if state.stop_reason ~= "review_limit" then
            return false, "The problem path did not reach the shared review limit."
        end
    else
        return false, "This problem path cannot be replayed."
    end
    session.history = history
    session.transitions = transitions
    session.start_grade = start_grade
    session.start_backup = start_backup
    return true
end

function editor.sim_valid(sim)
    if type(sim) ~= "table" then return false end
    if sim.source ~= "edit" and sim.source ~= "saved" then return false end
    if type(sim.history) ~= "table" or type(sim.transitions) ~= "table" then return false end
    if sim.sim_error == nil and #sim.history == 0 then return false end
    for _, frame in ipairs(sim.history) do
        local state = type(frame) == "table" and frame.state
        if type(state) ~= "table" or type(state.step) ~= "table"
            or type(state.step.id) ~= "string" or state.step.id == ""
            or type(state.authors) ~= "table" or type(state.rounds) ~= "table"
            or type(state.visited) ~= "table" then
            return false
        end
        if state.group ~= nil then
            local group = state.group
            if type(group) ~= "table" or type(group.id) ~= "string" or group.id == ""
                or type(group.entry) ~= "string" or group.entry == ""
                or type(group.join) ~= "string" or group.join == ""
                or type(group.order) ~= "table" or type(group.branches) ~= "table"
                or type(group.arrival_order) ~= "table" then
                return false
            end
            for _, bid in ipairs(group.order) do
                local branch = group.branches[bid]
                if type(branch) ~= "table" or type(branch.status) ~= "string" or branch.status == "" then
                    return false
                end
            end
        end
    end
    return true
end

function editor.sim_invalidate(session)
    if type(session) == "table" then session.stale = true end
end

return editor
