local json = require("tern").json
local roles = require("./roles")
local harnesses = require("./harnesses")
local workflow = require("./workflow")
local proposal = {}

local kinds = { task = true, author = true, review = true }
local outcomes = { always = true, pass = true, fail = true, exhausted = true }

local function valid_rounds(value)
    return value == "unlimited" or (type(value) == "number" and value >= 1 and value <= 16 and value % 1 == 0)
end
local function valid_review_limit(value)
    return type(value) == "number" and value >= 1 and value <= 16 and value % 1 == 0
end
local exit_kinds = { approved = true, open = true, blocked = true }
local conditions = { with = true, without = true } -- older files only; proposals use grades
local grades = { easy = true, medium = true, hard = true }

local function graph_id(value)
    return type(value) == "string" and #value <= 64 and value:match("^[a-z0-9][a-z0-9%-]*$") ~= nil
end

local function selector(value)
    if type(value) ~= "string" or #value > 160 then return false end
    local model = value:match("^[A-Za-z0-9][A-Za-z0-9_.%-]*/([A-Za-z0-9][A-Za-z0-9_./:@+%-]*)$")
    return model ~= nil and not model:find("/[^A-Za-z0-9]") and model:sub(-1) ~= "/"
end

local function effort(value)
    return type(value) == "string" and #value <= 32 and value:match("^[A-Za-z0-9][A-Za-z0-9_%-]*$") ~= nil
end

local function harness(value)
    return value == nil or harnesses.labels[value] ~= nil
end

local function instructions(value)
    return type(value) == "string" and #value <= 4096 and not value:find("[%z\1-\8\11\12\14-\31\127]")
        and utf8.len(value) ~= nil
end

local function single_line(value, max_len)
    return type(value) == "string" and #value >= 1 and #value <= max_len
        and not value:find("[%z\1-\31\127]") and utf8.len(value) ~= nil
end

local function valid_skills(list)
    if type(list) ~= "table" then return nil end
    local count, seen, out = 0, {}, {}
    for k in pairs(list) do
        if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return nil end
        count += 1
    end
    if count ~= #list or #list > 8 then return nil end
    for i, slug in ipairs(list) do
        if not workflow.valid_slug(slug) or seen[slug] then return nil end
        seen[slug] = true
        out[i] = slug
    end
    return out
end

local function snapshot_groups(graph)
    if graph.version ~= 3 or type(graph.groups) ~= "table" or #graph.groups == 0 then return nil end
    local out = {}
    for _, group in ipairs(graph.groups) do
        if type(group) == "table" then
            local branches = {}
            for _, branch in ipairs(type(group.branches) == "table" and group.branches or {}) do
                if type(branch) == "table" then
                    local steps = {}
                    for _, sid in ipairs(type(branch.steps) == "table" and branch.steps or {}) do
                        if graph_id(sid) then steps[#steps + 1] = sid end
                    end
                    if #steps == 0 then json.array(steps) end
                    local output = if type(branch.output) == "string" and #branch.output >= 1 and #branch.output <= 120
                        then branch.output else nil
                    local scope = if type(branch.writeScope) == "string" and #branch.writeScope >= 1
                        and #branch.writeScope <= 120 then branch.writeScope else nil
                    branches[#branches + 1] = {
                        id = if graph_id(branch.id) then branch.id else nil,
                        steps = steps,
                        output = output,
                        writeScope = scope,
                        required = if type(branch.required) == "boolean" then branch.required else nil,
                    }
                end
            end
            if #branches == 0 then json.array(branches) end
            local exclusive
            if type(group.exclusive) == "table" then
                exclusive = {}
                for _, resource in ipairs(group.exclusive) do
                    if graph_id(resource) then exclusive[#exclusive + 1] = resource end
                end
                if #exclusive == 0 then json.array(exclusive) end
            end
            out[#out + 1] = {
                id = if graph_id(group.id) then group.id else nil,
                title = if single_line(group.title, 120) then group.title else nil,
                entry = if graph_id(group.entry) then group.entry else nil,
                join = if graph_id(group.join) then group.join else nil,
                branches = branches,
                exclusive = exclusive,
                onIncompleteTo = if graph_id(group.onIncompleteTo) then group.onIncompleteTo else nil,
            }
        end
    end
    if #out == 0 then json.array(out) end
    return out
end

function proposal.snapshot(draft, selected)
    local graph = draft.graph
    local steps, edges = table.create(#graph.steps), table.create(#graph.edges)
    for i, step in ipairs(graph.steps) do
        local model = step.model
        steps[i] = {
            id = if graph_id(step.id) then step.id else nil,
            kind = if kinds[step.kind] then step.kind else nil,
            role = if roles.by_id(step.role) then step.role else nil,
            grade = if grades[step.grade] then step.grade else nil,
            model = if type(model) == "table" and selector(model.selector) and effort(model.effort)
                then { selector = model.selector, effort = model.effort, harness = harnesses.stored(model.harness) } else nil,
        }
        if graph.version == 3 and exit_kinds[step.exit] then steps[i].exit = step.exit end
    end
    for i, edge in ipairs(graph.edges) do
        local conditional = conditions[edge.when]
        local rounds = edge.maxRounds
        edges[i] = {
            id = if graph_id(edge.id) then edge.id else nil,
            from = if graph_id(edge.from) then edge.from else nil,
            to = if graph_id(edge.to) then edge.to else nil,
            outcome = if outcomes[edge.outcome] then edge.outcome else nil,
            grade = if grades[edge.grade] then edge.grade else nil,
            when = if conditional then edge.when else nil,
            author = if conditional and selector(edge.author) then edge.author else nil,
            maxRounds = if valid_rounds(rounds) then rounds else nil,
        }
    end
    if #steps == 0 then json.array(steps) end
    if #edges == 0 then json.array(edges) end
    local view = {
        entry = if graph_id(graph.entry) then graph.entry else nil,
        separateAuthors = if type(graph.separateAuthors) == "boolean" then graph.separateAuthors else nil,
        selected = if graph_id(selected) then selected else nil,
        steps = steps,
        edges = edges,
    }
    if graph.version == 3 then
        view.version = 3
        view.separateFamilies = if type(graph.separateFamilies) == "boolean" then graph.separateFamilies else nil
        view.maxReviewRounds = if valid_review_limit(graph.maxReviewRounds) then graph.maxReviewRounds else nil
        view.reviewExhaustedTo = if graph_id(graph.reviewExhaustedTo) then graph.reviewExhaustedTo else nil
        local groups = snapshot_groups(graph)
        if groups then view.groups = groups end
    end
    return {
        revision = draft.revision,
        view = view,
    }
end

local patch_fields = { version = true, operations = true }
local protected_fields = {
    autoMerge = true, separateAuthors = true, separateFamilies = true,
    maxReviewRounds = true, reviewExhaustedTo = true, exit = true,
}
local operation_fields = {
    set_route = { kind = true, edge = true, to = true },
    set_model = { kind = true, step = true, selector = true, effort = true, harness = true },
    set_instructions = { kind = true, step = true, text = true },
    add_step = { kind = true, id = true, title = true, role = true, selector = true, effort = true, harness = true, instructions = true, skills = true, after = true, grade = true },
    remove_step = { kind = true, step = true },
    rename_step = { kind = true, step = true, id = true },
    set_role = { kind = true, step = true, role = true },
    set_grade = { kind = true, step = true, grade = true },
    set_title = { kind = true, step = true, title = true },
    set_skills = { kind = true, step = true, skills = true },
    add_edge = { kind = true, id = true, from = true, to = true, outcome = true, grade = true, maxRounds = true },
    set_edge = { kind = true, edge = true, from = true, to = true, outcome = true, grade = true, maxRounds = true },
    remove_edge = { kind = true, edge = true },
    set_entry = { kind = true, step = true },
}

local function object(value, fields)
    if type(value) ~= "table" then return false end
    for key in pairs(value) do
        if not fields[key] then return false end
    end
    return true
end

local function operation_count(operations)
    if type(operations) ~= "table" then return nil end
    local length = #operations
    if length == 0 or length > 48 then return nil end
    local count = 0
    for key in pairs(operations) do
        if type(key) ~= "number" or key < 1 or key > length or key % 1 ~= 0 then return nil end
        count += 1
    end
    return if count == length then length else nil
end

local function model_label(model)
    if not model then return "" end
    return model.selector .. " · " .. model.effort .. (if model.harness then " · " .. harnesses.labels[model.harness] else "")
end

local function edge_summary(edge)
    local out = edge.from .. " -> " .. edge.to .. " (" .. (edge.outcome or "always")
    if edge.grade then out ..= ", " .. edge.grade .. " complexity" end
    if edge.when then out ..= ", " .. edge.when .. " " .. (edge.author or "") end
    if edge.maxRounds then
        out ..= if edge.maxRounds == "unlimited" then ", until it passes" else ", retries: " .. tostring(edge.maxRounds)
    end
    return out .. ")"
end

local function index_of(list, id)
    for i, item in ipairs(list) do
        if item.id == id then return i end
    end
    return nil
end

function proposal.build(graph, patch)
    if not object(patch, patch_fields) or patch.version ~= 1 then
        return nil, nil, "Send a version 1 proposal."
    end
    local length = operation_count(patch.operations)
    if not length then return nil, nil, "Send 1 to 48 changes." end

    local candidate = workflow.upgrade(graph)
    local steps, edges = {}, {}
    for _, step in ipairs(candidate.steps) do steps[step.id] = step end
    for _, edge in ipairs(candidate.edges) do edges[edge.id] = edge end
    local changes, seen, text_bytes = {}, {}, 0
    local before = {
        autoMerge = candidate.autoMerge,
        separateAuthors = candidate.separateAuthors,
        separateFamilies = candidate.separateFamilies,
        maxReviewRounds = candidate.maxReviewRounds,
    }
    local exhausted_step = if candidate.reviewExhaustedTo then steps[candidate.reviewExhaustedTo] else nil
    local protected_exits = {}
    for _, step in ipairs(candidate.steps) do
        if step.exit ~= nil then protected_exits[step] = step.exit end
    end

    for i, op in ipairs(patch.operations) do
        if type(op) == "table" then
            for key in pairs(op) do
                if protected_fields[key] then
                    return nil, nil, "Change " .. i .. " cannot change a protected policy setting."
                end
            end
        end
        local kind = if type(op) == "table" and type(op.kind) == "string" then op.kind else nil
        local fields = operation_fields[kind]
        if not fields or not object(op, fields) then
            return nil, nil, "Change " .. i .. " is invalid."
        end

        if kind == "add_step" then
            if #candidate.steps >= 32 then return nil, nil, "Change " .. i .. " exceeds the 32-step limit." end
            if not graph_id(op.id) or steps[op.id] or edges[op.id] then
                return nil, nil, "Change " .. i .. " needs a unique step ID."
            end
            if not single_line(op.title, 120) then
                return nil, nil, "Change " .. i .. " needs a step title (1–120 characters)."
            end
            local preset = roles.by_id(op.role or "step")
            if not preset then return nil, nil, "Change " .. i .. " has an unknown role." end
            local step = {
                id = op.id,
                title = op.title,
                kind = preset.kind,
                role = if preset.default_for_kind then nil else preset.id,
            }
            if op.selector ~= nil or op.effort ~= nil or op.harness ~= nil then
                if not selector(op.selector) or not effort(op.effort) or not harness(op.harness) then
                    return nil, nil, "Change " .. i .. " needs a valid model and effort."
                end
                step.model = { selector = op.selector, effort = op.effort, harness = harnesses.stored(op.harness) }
            end
            if op.instructions ~= nil then
                if not instructions(op.instructions) then
                    return nil, nil, "Change " .. i .. " has invalid instructions."
                end
                text_bytes += #op.instructions
                if text_bytes > 32768 then return nil, nil, "The instructions are too long (max 32 KiB)." end
                step.instructions = if op.instructions == "" then nil else op.instructions
            elseif preset.id ~= "step" then
                step.instructions = preset.instructions
            end
            if op.skills ~= nil then
                local sk = valid_skills(op.skills)
                if not sk then return nil, nil, "Change " .. i .. " has invalid skills." end
                if #sk > 0 then step.skills = sk end
            end
            if op.grade ~= nil then
                if step.kind ~= "author" or not grades[op.grade] then
                    return nil, nil, "Change " .. i .. " needs a builder and easy, medium or hard complexity."
                end
                step.grade = op.grade
            end
            local pos = #candidate.steps + 1
            if op.after ~= nil then
                local at = if graph_id(op.after) then index_of(candidate.steps, op.after) else nil
                if not at then return nil, nil, "Change " .. i .. " references an unknown 'after' step." end
                pos = at + 1
            end
            table.insert(candidate.steps, pos, step)
            steps[step.id] = step
            local desc = preset.label .. ": " .. step.title
            if step.model then desc ..= " (" .. model_label(step.model) .. ")" end
            changes[#changes + 1] = { label = step.id .. " · add step", before = "", after = desc }
        elseif kind == "remove_step" then
            if not graph_id(op.step) or not steps[op.step] then
                return nil, nil, "Change " .. i .. " points at a step that does not exist."
            end
            if #candidate.steps <= 1 then
                return nil, nil, "Change " .. i .. " cannot remove the last step."
            end
            if candidate.reviewExhaustedTo == op.step then
                return nil, nil, "Change " .. i .. " cannot remove the shared review limit exit."
            end
            for _, group in ipairs(type(candidate.groups) == "table" and candidate.groups or {}) do
                if group.entry == op.step or group.join == op.step or group.onIncompleteTo == op.step then
                    return nil, nil, "Change " .. i .. " cannot remove a step used by a parallel group."
                end
                for _, branch in ipairs(group.branches or {}) do
                    if table.find(branch.steps or {}, op.step) then
                        return nil, nil, "Change " .. i .. " cannot remove a step used by a parallel group."
                    end
                end
            end
            local old = steps[op.step]
            table.remove(candidate.steps, index_of(candidate.steps, op.step))
            steps[op.step] = nil
            for ei = #candidate.edges, 1, -1 do
                local e = candidate.edges[ei]
                if e.from == op.step or e.to == op.step then
                    edges[e.id] = nil
                    table.remove(candidate.edges, ei)
                end
            end
            if candidate.entry == op.step then candidate.entry = candidate.steps[1].id end
            changes[#changes + 1] = { label = op.step .. " · remove step", before = old.title, after = "" }
        elseif kind == "rename_step" then
            local step = if graph_id(op.step) then steps[op.step] else nil
            if not step then return nil, nil, "Change " .. i .. " points at a step that does not exist." end
            if not graph_id(op.id) or steps[op.id] or edges[op.id] then
                return nil, nil, "Change " .. i .. " needs a unique step ID."
            end
            steps[op.step], steps[op.id] = nil, step
            step.id = op.id
            for _, edge in ipairs(candidate.edges) do
                if edge.from == op.step then edge.from = op.id end
                if edge.to == op.step then edge.to = op.id end
            end
            if candidate.entry == op.step then candidate.entry = op.id end
            if candidate.reviewExhaustedTo == op.step then candidate.reviewExhaustedTo = op.id end
            for _, group in ipairs(type(candidate.groups) == "table" and candidate.groups or {}) do
                if group.entry == op.step then group.entry = op.id end
                if group.join == op.step then group.join = op.id end
                if group.onIncompleteTo == op.step then group.onIncompleteTo = op.id end
                for _, branch in ipairs(group.branches or {}) do
                    for bi, sid in ipairs(branch.steps or {}) do
                        if sid == op.step then branch.steps[bi] = op.id end
                    end
                end
            end
            changes[#changes + 1] = { label = op.step .. " · ID", before = op.step, after = op.id }
        elseif kind == "add_edge" then
            if #candidate.edges >= 96 then return nil, nil, "Change " .. i .. " exceeds the 96-link limit." end
            if not graph_id(op.id) or edges[op.id] or steps[op.id] then
                return nil, nil, "Change " .. i .. " needs a unique link ID."
            end
            if not (graph_id(op.from) and steps[op.from] and graph_id(op.to) and steps[op.to]) then
                return nil, nil, "Change " .. i .. " has invalid link endpoints."
            end
            local outcome = op.outcome or "always"
            if not outcomes[outcome] then return nil, nil, "Change " .. i .. " has an invalid outcome." end
            local edge = { id = op.id, from = op.from, to = op.to, outcome = outcome }
            if op.grade ~= nil then
                if not grades[op.grade] then return nil, nil, "Change " .. i .. " has an invalid complexity." end
                edge.grade = op.grade
            end
            if op.maxRounds ~= nil then
                if not valid_rounds(op.maxRounds) then
                    return nil, nil, "Change " .. i .. " needs maxRounds between 1 and 16, or \"unlimited\"."
                end
                edge.maxRounds = op.maxRounds
            end
            candidate.edges[#candidate.edges + 1] = edge
            edges[edge.id] = edge
            changes[#changes + 1] = { label = edge.id .. " · add link", before = "", after = edge_summary(edge) }
        elseif kind == "remove_edge" then
            if not graph_id(op.edge) or not edges[op.edge] then
                return nil, nil, "Change " .. i .. " points at a link that does not exist."
            end
            local old = edges[op.edge]
            table.remove(candidate.edges, index_of(candidate.edges, op.edge))
            edges[op.edge] = nil
            changes[#changes + 1] = { label = op.edge .. " · remove link", before = edge_summary(old), after = "" }
        elseif kind == "set_entry" then
            if not graph_id(op.step) or not steps[op.step] then
                return nil, nil, "Change " .. i .. " points at a step that does not exist."
            end
            if candidate.entry ~= op.step then
                local before = candidate.entry
                candidate.entry = op.step
                changes[#changes + 1] = { label = "workflow · start step", before = before, after = op.step }
            end
        elseif kind == "set_edge" then
            if not graph_id(op.edge) or not edges[op.edge] then
                return nil, nil, "Change " .. i .. " points at a link that does not exist."
            end
            local key = kind .. ":" .. op.edge
            if seen[key] then return nil, nil, "Change " .. i .. " changes the same thing twice." end
            seen[key] = true
            local target = edges[op.edge]
            local before = edge_summary(target)
            if op.from ~= nil then
                if not graph_id(op.from) or not steps[op.from] then return nil, nil, "Change " .. i .. " has an invalid source." end
                target.from = op.from
            end
            if op.to ~= nil then
                if not graph_id(op.to) or not steps[op.to] then return nil, nil, "Change " .. i .. " has an invalid destination." end
                target.to = op.to
            end
            if op.outcome ~= nil then
                if not outcomes[op.outcome] then return nil, nil, "Change " .. i .. " has an invalid outcome." end
                target.outcome = op.outcome
            end
            if op.grade ~= nil then
                if op.grade ~= "any" and not grades[op.grade] then return nil, nil, "Change " .. i .. " has an invalid complexity." end
                target.grade = if op.grade == "any" then nil else op.grade
                target.when, target.author = nil, nil
            end
            if op.maxRounds ~= nil then
                if op.maxRounds == 0 then
                    target.maxRounds = nil
                elseif valid_rounds(op.maxRounds) then
                    target.maxRounds = op.maxRounds
                else
                    return nil, nil, "Change " .. i .. " needs maxRounds between 1 and 16, or \"unlimited\"."
                end
            end
            local after = edge_summary(target)
            if before ~= after then
                changes[#changes + 1] = { label = op.edge .. " · link", before = before, after = after }
            end
        else
            local target_id = if kind == "set_route" then op.edge else op.step
            if not graph_id(target_id) then return nil, nil, "Change " .. i .. " has an invalid target." end
            local target = if kind == "set_route" then edges[target_id] else steps[target_id]
            if not target then return nil, nil, "Change " .. i .. " points at something that does not exist." end
            local key = kind .. ":" .. target_id
            if seen[key] then return nil, nil, "Change " .. i .. " changes the same thing twice." end
            seen[key] = true

            local property, before, after
            if kind == "set_route" then
                if not graph_id(op.to) or not steps[op.to] then
                    return nil, nil, "Change " .. i .. " has an invalid destination."
                end
                property, before, after = "link", target.to, op.to
                if before ~= after then target.to = op.to end
            elseif kind == "set_model" then
                if not selector(op.selector) or not effort(op.effort) or not harness(op.harness) then
                    return nil, nil, "Change " .. i .. " needs a model and one effort."
                end
                local old = target.model
                local model = { selector = op.selector, effort = op.effort, harness = harnesses.stored(op.harness) }
                -- An effort change that does not mention the harness keeps it.
                if op.harness == nil and old and old.selector == op.selector then model.harness = old.harness end
                property, before, after = "model", model_label(old), model_label(model)
                if before ~= after then
                    -- Keep the user's backup unless it became the model itself.
                    local backup = old and old.backup
                    if backup and backup.selector == op.selector then backup = nil end
                    model.backup = backup
                    target.model = model
                end
            elseif kind == "set_role" then
                local preset = roles.by_id(op.role)
                if not preset then return nil, nil, "Change " .. i .. " has an unknown role." end
                property, before, after = "role", roles.of(target).label, preset.label
                if before ~= after then
                    target.kind = preset.kind
                    target.role = if preset.default_for_kind then nil else preset.id
                    if target.kind ~= "author" then target.grade = nil end
                    if roles.is_default_instructions(target.instructions) then
                        target.instructions = if preset.id == "step" then nil else preset.instructions
                    end
                end
            elseif kind == "set_grade" then
                if target.kind ~= "author" or (op.grade ~= "any" and not grades[op.grade]) then
                    return nil, nil, "Change " .. i .. " needs a builder and easy, medium, hard or any complexity."
                end
                property, before, after = "complexity", target.grade or "any", op.grade
                if before ~= after then target.grade = if op.grade == "any" then nil else op.grade end
            elseif kind == "set_title" then
                if not single_line(op.title, 120) then return nil, nil, "Change " .. i .. " needs a title (1–120 characters)." end
                property, before, after = "title", target.title, op.title
                if before ~= after then target.title = op.title end
            elseif kind == "set_skills" then
                local sk = valid_skills(op.skills)
                if not sk then return nil, nil, "Change " .. i .. " has invalid skills." end
                property = "skills"
                before = table.concat(target.skills or {}, ", ")
                after = table.concat(sk, ", ")
                if before ~= after then target.skills = if #sk > 0 then sk else nil end
            else
                if not instructions(op.text) then return nil, nil, "Change " .. i .. " has invalid instructions." end
                text_bytes += #op.text
                if text_bytes > 32768 then return nil, nil, "The instructions are too long (max 32 KiB)." end
                property, before, after = "instructions", target.instructions or "", op.text
                if before ~= after then target.instructions = if op.text == "" then nil else op.text end
            end
            if before ~= after then
                changes[#changes + 1] = { label = target_id .. " · " .. property, before = before, after = after }
            end
        end
    end
    if #changes == 0 then return nil, nil, "The proposal changes nothing." end
    if candidate.autoMerge ~= before.autoMerge or candidate.separateAuthors ~= before.separateAuthors
        or candidate.separateFamilies ~= before.separateFamilies
        or candidate.maxReviewRounds ~= before.maxReviewRounds then
        return nil, changes, "The proposal cannot change protected policy settings."
    end
    if exhausted_step ~= nil then
        local target = if candidate.reviewExhaustedTo then steps[candidate.reviewExhaustedTo] else nil
        if target ~= exhausted_step then
            return nil, changes, "The proposal cannot change protected policy settings."
        end
    end
    for step, exit_kind in pairs(protected_exits) do
        if steps[step.id] ~= step or step.exit ~= exit_kind then
            return nil, changes, "The proposal cannot change protected policy settings."
        end
    end
    for _, step in ipairs(candidate.steps) do
        if step.exit == "approved" and protected_exits[step] ~= "approved" then
            return nil, changes, "The proposal cannot change protected policy settings."
        end
    end
    local err = workflow.validate(candidate)
    if err then return nil, changes, err end
    return candidate, changes
end

return proposal
