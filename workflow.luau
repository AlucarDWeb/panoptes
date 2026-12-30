local json = require("tern").json
local roles = require("./roles")
local harnesses = require("./harnesses")
local commands = require("./commands")
local guide = require("./guide")
local workflow = {}

local function text(value, limit)
    return type(value) == "string" and (limit == nil or #value <= limit) and value:find("%S") ~= nil
        and not value:find("%c") and utf8.len(value) ~= nil
end

local function id(value)
    return type(value) == "string" and #value <= 64 and value:match("^[a-z0-9][a-z0-9%-]*$") ~= nil
end

workflow.valid_id = id

function workflow.valid_slug(slug)
    return id(slug) and not slug:find("--", 1, true) and slug:sub(-1) ~= "-"
end

local function is_array(value, min, max)
    if type(value) ~= "table" or #value < min or #value > max then return false end
    local count, length = 0, #value
    for key in pairs(value) do
        if type(key) ~= "number" or key < 1 or key > length or key % 1 ~= 0 then return false end
        count += 1
    end
    return count == length
end

local function validate_v1(graph)
    if not text(graph.title, 120) then
        return "Add a title (max 120 characters, one line)."
    end
    local steps, edges = graph.steps, graph.edges
    if not is_array(steps, 2, 2) or not is_array(edges, 1, 1) then
        return "This starter workflow needs two steps and one link."
    end
    local by_id = {}
    for _, step in ipairs(steps) do
        if type(step) ~= "table" or not id(step.id) or by_id[step.id] then
            return "Each step needs a unique ID."
        end
        if not text(step.title, 120) then
            return "Name both steps (max 120 characters each)."
        end
        by_id[step.id] = step
    end
    local edge = edges[1]
    if type(edge) ~= "table" or not id(edge.id) or by_id[edge.id]
        or not id(edge.from) or not id(edge.to) or not by_id[edge.from] or not by_id[edge.to]
        or edge.from == edge.to or graph.entry ~= edge.from then
        return "The link must go from the first step to the second, with its own ID."
    end
end

-- On a bad short name or description the fourth result names the field to fix.
function workflow.preview_new_v2(graph, slug_raw, description_raw)
    local slug = if type(slug_raw) == "string" then slug_raw:match("^%s*(.-)%s*$") else ""
    if not workflow.valid_slug(slug) then
        return nil, "Use a short name: lowercase letters, digits and single dashes (max 64).", nil, "slug"
    end
    local description = if type(description_raw) == "string" then description_raw:match("^%s*(.-)%s*$") else ""
    if not text(description, 240) then
        return nil, "Add a description (max 240 characters, one line).", nil, "description"
    end
    local err = workflow.validate(graph)
    if err then return nil, err end
    local copy = workflow.upgrade(graph)
    if #copy.steps == 0 then json.array(copy.steps) end
    if #copy.edges == 0 then json.array(copy.edges) end
    local section = commands.section(copy)
    local markdown = table.concat({
        "---", "name: " .. json.encode(slug), "description: " .. json.encode(description), "---", "",
        "## Invocation", "",
        "Invoke this skill by name (`" .. slug .. "`) and provide the workflow input.",
        "The workflow definition below describes the steps, roles, skills and links.", "",
        "**You are the runner.** You start the steps and pass on their results. A step with a `model` is",
        "never yours: start a new agent on that model, even for the first step and even if you run on the",
        "same model. Before that, do not investigate, edit or review anything yourself. You do only the",
        "steps without a `model`. Read «How to run it» below the definition before you start.", "",
        "```panoptes-workflow", json.encode(copy, true), "```", "",
    }, "\n") .. "\n" .. (if section then section .. "\n" else "") .. guide
    return markdown, nil, copy
end

local graph_fields = { version = true, title = true, entry = true, separateAuthors = true, autoMerge = true, steps = true, edges = true }
-- Slice complexity, lowest first. A slice never goes back down to a lower one.
local grades = { "easy", "medium", "hard" }
local step_fields = { id = true, title = true, kind = true, role = true, grade = true, instructions = true, skills = true, model = true }
local model_fields = { selector = true, effort = true, harness = true, backup = true }
local backup_fields = { selector = true, effort = true, harness = true }
local edge_fields = { id = true, from = true, to = true, outcome = true, grade = true, when = true, author = true, maxRounds = true }
local kinds = { task = true, author = true, review = true }
local outcomes = { "always", "pass", "fail", "exhausted" }

local function is_object(value, fields)
    if type(value) ~= "table" then return false end
    for field in pairs(value) do
        if not fields[field] then return false end
    end
    return true
end

local function selector(value)
    return type(value) == "string" and #value <= 160 and value:match("^[^/%s%c]+/[^%s%c]+$") ~= nil
        and not value:find("//", 1, true) and value:sub(-1) ~= "/" and utf8.len(value) ~= nil
end

local function instructions(value)
    return type(value) == "string" and #value <= 4096 and not value:find("[%z\1-\8\11\12\14-\31\127]")
        and utf8.len(value) ~= nil
end

-- omp runs a model unless its harness says otherwise. Claude Code only runs Claude models, by their full name.
local function harness_error(model, title)
    if model.harness == nil then return nil end
    if harnesses.stored(model.harness) ~= model.harness then
        return "The harness of " .. title .. " can only be pi or claude-code. Leave it out for omp."
    end
    if model.harness == "claude-code" and not model.selector:match("^anthropic/claude%-[a-z0-9%-]+$") then
        return "Claude Code can't run " .. model.selector .. ". Pick another model for " .. title .. "."
    end
    return nil
end

-- Check the stored shape separately so a graph that breaks a policy can still be edited.
local function validate_v2_shape(graph)
    if not is_object(graph, graph_fields) then return "Some workflow fields are not valid." end
    if not text(graph.title, 120) then return "Add a title (max 120 characters, one line)." end
    if type(graph.separateAuthors) ~= "boolean" then return "Say whether to block self-review." end
    if graph.autoMerge ~= nil and type(graph.autoMerge) ~= "boolean" then return "Auto-merge must be on or off." end
    if not is_array(graph.steps, 1, 32) or not is_array(graph.edges, 0, 96) then
        return "A workflow needs 1–32 steps and up to 96 links."
    end
    local steps, edge_ids = {}, {}
    for _, step in ipairs(graph.steps) do
        if not is_object(step, step_fields) or not id(step.id) or steps[step.id] then
            return "Each step needs a unique ID and valid fields."
        end
        if not text(step.title, 120) then return "Name each step (max 120 characters, one line)." end
        if not kinds[step.kind] then return "Choose a role for " .. step.title .. "." end
        if step.role ~= nil then
            local preset = roles.by_id(step.role)
            if not preset then return "Choose a valid role preset for " .. step.title .. "." end
            if preset.kind ~= step.kind then
                return "Role " .. preset.label .. " does not match the step kind for " .. step.title .. "."
            end
        end
        if step.grade ~= nil and (step.kind ~= "author" or not table.find(grades, step.grade)) then
            return "Only a Builder can have a complexity: easy, medium or hard. Check " .. step.title .. "."
        end
        if step.instructions ~= nil and not instructions(step.instructions) then
            return "Check the instructions for " .. step.title .. "."
        end
        if step.skills ~= nil then
            if not is_array(step.skills, 1, 8) then
                return "Attach 1 to 8 skills on " .. step.title .. "."
            end
            local seen_skills = {}
            for _, skill in ipairs(step.skills) do
                if not workflow.valid_slug(skill) or seen_skills[skill] then
                    return "Each skill on " .. step.title .. " needs a unique valid name."
                end
                seen_skills[skill] = true
            end
        end
        local model = step.model
        if (model ~= nil or step.kind ~= "task") and (not is_object(model, model_fields)
            or not selector(model.selector) or not text(model.effort, 32)) then
            return "Add a model (provider/model) and effort for " .. step.title .. "."
        end
        local backup = model and model.backup
        if backup ~= nil and (not is_object(backup, backup_fields)
            or not selector(backup.selector) or not text(backup.effort, 32)) then
            return "Add a model (provider/model) and effort for the backup of " .. step.title .. "."
        end
        if backup and backup.selector == model.selector then
            return "The backup of " .. step.title .. " needs a different model."
        end
        local harness_err = (model and harness_error(model, step.title))
            or (backup and harness_error(backup, "the backup of " .. step.title))
        if harness_err then return harness_err end
        steps[step.id] = step
    end
    if not id(graph.entry) or not steps[graph.entry] then return "The start step does not exist." end
    for _, edge in ipairs(graph.edges) do
        if not is_object(edge, edge_fields) or not id(edge.id) or steps[edge.id] or edge_ids[edge.id] then
            return "Each link needs a unique ID and valid fields."
        end
        if not id(edge.from) or not id(edge.to) or not steps[edge.from] or not steps[edge.to] then
            return "Link " .. edge.id .. " must connect two steps that exist."
        end
        if type(edge.outcome) ~= "string" or not table.find(outcomes, edge.outcome) then
            return "Choose a result for link " .. edge.id .. "."
        end
        if edge.grade ~= nil and (not table.find(grades, edge.grade) or edge.when ~= nil or edge.author ~= nil) then
            return "Choose Easy, Medium or Hard complexity for link " .. edge.id .. ", without a model rule."
        end
        if edge.when ~= nil and edge.when ~= "with" and edge.when ~= "without" then
            return "Choose a code condition for link " .. edge.id .. "."
        end
        if edge.author ~= nil and not selector(edge.author) then
            return "Add an exact provider/model for link " .. edge.id .. "."
        end
        local max = edge.maxRounds
        if max == "unlimited" then
            -- Only a Fail link may repeat freely: its Pass link is the way out.
            if edge.outcome ~= "fail" then
                return "Only a Fail link can repeat until it passes. Check link " .. edge.id .. "."
            end
        elseif max ~= nil and (type(max) ~= "number" or max < 1 or max > 16 or max % 1 ~= 0) then
            return "Retries for link " .. edge.id .. " must be a whole number from 1 to 16."
        end
        edge_ids[edge.id] = true
    end
    return nil, steps
end

function workflow.upgrade(graph)
    if graph.version == 1 then
        local steps, edges = {}, {}
        for i, step in ipairs(graph.steps) do
            steps[i] = { id = step.id, title = step.title, kind = "task" }
        end
        for i, edge in ipairs(graph.edges) do
            edges[i] = { id = edge.id, from = edge.from, to = edge.to, outcome = "always" }
        end
        return {
            version = 2, title = graph.title, entry = graph.entry, separateAuthors = true, steps = steps, edges = edges,
        }
    end
    local draft = table.clone(graph)
    draft.steps, draft.edges = table.create(#graph.steps), table.create(#graph.edges)
    for i, step in ipairs(graph.steps) do
        local copy = table.clone(step)
        if step.model then
            copy.model = table.clone(step.model)
            if step.model.backup then copy.model.backup = table.clone(step.model.backup) end
        end
        if step.skills then
            local skills = table.create(#step.skills)
            for j, skill in ipairs(step.skills) do skills[j] = skill end
            copy.skills = skills
        end
        draft.steps[i] = copy
    end
    for i, edge in ipairs(graph.edges) do
        draft.edges[i] = table.clone(edge)
    end
    return draft
end

local function valid_route(edges)
    if #edges == 1 then
        return edges[1].grade == nil and edges[1].when == nil and edges[1].author == nil
    end
    local seen, graded = {}, 0
    for _, edge in ipairs(edges) do
        if edge.grade and not seen[edge.grade] then
            seen[edge.grade] = true
            graded += 1
        end
    end
    if graded > 0 then return graded == #edges end
    if #edges ~= 2 then return false end
    local first, second = edges[1], edges[2]
    -- Rules on a model come from older files. They still run, and use_grades replaces them.
    return first.when ~= nil and second.when ~= nil and first.when ~= second.when
        and first.author ~= nil and first.author == second.author
end

local function group_routes(graph)
    local outgoing, round_index, count = {}, {}, 0
    for _, edge in ipairs(graph.edges) do
        local group = outgoing[edge.from]
        if not group then
            group = {}
            outgoing[edge.from] = group
        end
        local route = group[edge.outcome]
        if not route then
            route = {}
            group[edge.outcome] = route
        end
        table.insert(route, edge)
    end

    for _, step in ipairs(graph.steps) do
        local group = outgoing[step.id]
        if not group then continue end
        if (group.always and (group.pass or group.fail)) or (not group.always and not (group.pass and group.fail)) then
            return nil, "From " .. step.title .. ", use either Always or both Pass and Fail."
        end

        local bounded, unlimited
        for _, outcome in ipairs(outcomes) do
            local route = group[outcome]
            if not route then continue end
            if not valid_route(route) or (outcome == "exhausted" and #route ~= 1) then
                local name = if outcome == "pass" then "Pass" elseif outcome == "fail" then "Fail"
                    elseif outcome == "exhausted" then "Out of tries" else "Always"
                return nil, "From " .. step.title .. ", the " .. name .. " link needs no condition"
                    .. (if outcome == "exhausted" then "." else " or one link for each complexity, without repeats.")
            end
            for _, edge in ipairs(route) do
                if edge.maxRounds == "unlimited" then
                    unlimited = true
                elseif edge.maxRounds then
                    if outcome == "exhausted" or bounded then
                        return nil, "Only one link from " .. step.title .. " can have a retry limit."
                    end
                    bounded = edge
                end
            end
        end
        if unlimited and not bounded and group.exhausted then
            return nil, step.title .. " repeats until it passes, so delete its 'Out of tries' link."
        end
        if (bounded ~= nil) ~= (group.exhausted ~= nil) then
            return nil, "From " .. step.title .. ", a retry limit and an 'Out of tries' link go together."
        end
        if bounded then
            count += 1
            round_index[bounded.id] = count
        end
    end
    return outgoing, nil, round_index, count
end

local function validate_bounds(graph, outgoing)
    -- With bounded and until-it-passes transitions removed, every remaining path must terminate.
    local active, done = {}, {}
    local function cyclic(step)
        if active[step] then return true end
        if done[step] then return false end
        active[step] = true
        local group = outgoing[step]
        if group then
            for _, route in pairs(group) do
                for _, edge in ipairs(route) do
                    if not edge.maxRounds and cyclic(edge.to) then return true end
                end
            end
        end
        active[step], done[step] = nil, true
        return false
    end
    for _, step in ipairs(graph.steps) do
        if cyclic(step.id) then return "Loop from " .. step.title .. " has no exit." end
    end
end

-- Replace "code includes model X" rules with complexity: the builders on X are the hard ones.
-- A slice that X touched stays hard, so every path keeps the reviewer it had.
function workflow.use_grades(graph)
    local model
    for _, edge in ipairs(graph.edges) do
        if edge.when then
            if edge.grade or not edge.author or (model and model ~= edge.author) then
                return "These links depend on different models. Set Complexity on each of them."
            end
            model = edge.author
        elseif edge.grade then
            return "Some links already use complexity. Set it on the others too."
        end
    end
    local built = false
    for _, step in ipairs(graph.steps) do
        if step.kind == "author" and step.model and step.model.selector == model then built = true end
    end
    if not built then return "No Builder uses that model. Set Complexity on each link." end
    for _, step in ipairs(graph.steps) do
        if step.kind == "author" then
            step.grade = if step.model and step.model.selector == model then "hard" else "medium"
        end
    end
    for _, edge in ipairs(graph.edges) do
        if edge.when then
            edge.grade = if edge.when == "with" then "hard" else "medium"
            edge.when, edge.author = nil, nil
        end
    end
    return nil
end

local policy_state_limit = 16384

-- Either model of a step can end up doing the work.
local function models_of(step)
    local backup = step.model.backup
    return if backup then { step.model.selector, backup.selector } else { step.model.selector }
end

-- One model has a selector per provider and harness, and often one more for each dated version. Compare plain names.
local dates = { "%-20%d%d%-?%d%d%-?%d%d$", "%-%d%d%-20%d%d$", "%-%d%d%-%d%d$", "%-%d%d%d%d$" }
local function identity(selector)
    local name = selector:match("([^/]+)$"):lower()
    -- OpenRouter adds the way it serves a model, such as ":free". Elsewhere a tag can be another model.
    if selector:sub(1, 11) == "openrouter/" then name = name:gsub(":.*$", "") end
    for _, date in ipairs(dates) do name = name:gsub(date, "") end
    return (name:gsub("%.", "-"))
end

local function self_review_witness(state, reviewer)
    local path, reversed = {}, {}
    while state do
        reversed[#reversed + 1] = state
        state = state.parent
    end
    local n = #reversed
    for i = n, 1, -1 do
        if n > 32 and i == n - 12 then
            path[#path + 1] = "… " .. (n - 32) .. " steps omitted …"
        end
        if i <= 20 or i > n - 12 then
            local row = reversed[i]
            local step = row.step
            local label = step.title .. (if step.model
                then " [" .. step.kind .. ": " .. table.concat(models_of(step), ", backup ") .. "]" else "")
            if row.edge then
                local chosen = row.exhausted_on or row.edge
                local route = chosen.outcome
                if chosen.grade then route ..= " (" .. chosen.grade .. " complexity)" end
                if chosen.when then route ..= " " .. chosen.when .. " " .. chosen.author end
                if row.exhausted_on then
                    route = "exhausted after " .. chosen.maxRounds .. " rounds (" .. route .. ")"
                end
                label = "→ " .. route .. " · " .. label
            end
            path[#path + 1] = label
        end
    end
    return "Self-review: " .. reviewer .. " also wrote this code on this path.\n" .. table.concat(path, "\n")
end

local function validate_paths(graph, steps, outgoing, round_index, count)
    local observed, masks, author_count = {}, {}, 0
    for _, edge in ipairs(graph.edges) do
        if edge.author then observed[identity(edge.author)] = true end
    end
    if graph.separateAuthors then
        for _, step in ipairs(graph.steps) do
            if step.kind == "review" then
                for _, model in ipairs(models_of(step)) do observed[identity(model)] = true end
            end
        end
    end
    for _, step in ipairs(graph.steps) do
        if step.kind ~= "author" then continue end
        for _, selector in ipairs(models_of(step)) do
            local model = identity(selector)
            if observed[model] and not masks[model] then
                masks[model] = bit32.lshift(1, author_count)
                author_count += 1
            end
        end
    end
    local possible_conflict = false
    if graph.separateAuthors then
        for _, step in ipairs(graph.steps) do
            if step.kind ~= "review" then continue end
            for _, model in ipairs(models_of(step)) do possible_conflict = possible_conflict or masks[identity(model)] ~= nil end
        end
    end

    -- A decision without a Hard link is only safe if no hard slice gets there, so look at every path.
    local walk_all = possible_conflict
    for _, group in pairs(outgoing) do
        for _, route in pairs(group) do
            local graded, top = false, false
            for _, edge in ipairs(route) do
                graded = graded or edge.grade ~= nil
                top = top or edge.grade == grades[#grades]
            end
            walk_all = walk_all or (graded and not top)
        end
    end

    local function includes(authors, model)
        local mask = masks[identity(model)]
        return mask ~= nil and bit32.band(authors, mask) ~= 0
    end

    -- Each state carries only the exact author set and one byte per bounded edge.
    -- Breadth-first traversal gives a shortest counterexample without copying the path.
    local queue, seen, reached, reached_count = {}, {}, {}, 0
    -- grade 0 means nobody has rated the slice yet, so a decision can go either way.
    local function enqueue(step, authors, grade, rounds, parent, edge, exhausted_on)
        if step.grade then grade = math.max(grade, table.find(grades, step.grade)) end
        if step.kind == "author" then
            for _, model in ipairs(models_of(step)) do authors = bit32.bor(authors, masks[identity(model)] or 0) end
        end
        local key = step.id .. ":" .. tostring(authors) .. ":" .. grade .. ":" .. rounds
        if seen[key] then return end
        if #queue >= policy_state_limit then
            return "Too many paths to check. Simplify the links or limits."
        end
        local state = {
            step = step, authors = authors, grade = grade, rounds = rounds, parent = parent, edge = edge, exhausted_on = exhausted_on,
        }
        if possible_conflict and step.kind == "review" then
            for _, model in ipairs(models_of(step)) do
                if includes(authors, model) then return self_review_witness(state, model) end
            end
        end
        seen[key] = true
        queue[#queue + 1] = state
        if not reached[step.id] then
            reached[step.id], reached_count = true, reached_count + 1
        end
    end

    local function take(state, edge, group, rated)
        -- The first decision a slice meets rates it. After that only a builder can raise it.
        local grade = rated or state.grade
        local rounds, exhausted_on = state.rounds, nil
        local slot = round_index[edge.id]
        if slot then
            local used = rounds:byte(slot)
            if used == edge.maxRounds then
                exhausted_on, edge = edge, group.exhausted[1]
            else
                rounds = rounds:sub(1, slot - 1) .. string.char(used + 1) .. rounds:sub(slot + 1)
            end
        end
        return enqueue(steps[edge.to], state.authors, grade, rounds, state, edge, exhausted_on)
    end

    local function follow(state, route, group)
        local first, second = route[1], route[2]
        if not second then return take(state, first, group) end
        if first.grade then
            -- A complexity without its own link follows the next one up, never one below.
            -- A slice nobody has rated yet can have any of them.
            for level = math.max(state.grade, 1), if state.grade == 0 then #grades else state.grade do
                local best, best_level
                for _, edge in ipairs(route) do
                    local at = table.find(grades, edge.grade)
                    if at >= level and (not best or at < best_level) then best, best_level = edge, at end
                end
                if not best then
                    return "From " .. state.step.title .. ", add a link for " .. grades[level] .. " complexity."
                end
                local err = take(state, best, group, level)
                if err then return err end
            end
            return nil
        end
        return take(state, if (first.when == "with") == includes(state.authors, first.author) then first else second, group)
    end

    enqueue(steps[graph.entry], 0, 0, string.rep("\0", count))
    local head = 1
    while head <= #queue do
        if not walk_all and reached_count == #graph.steps then return end
        local state = queue[head]
        local group = outgoing[state.step.id]
        if group then
            local err = if group.always then follow(state, group.always, group)
                else follow(state, group.pass, group) or follow(state, group.fail, group)
            if err then return err end
        end
        head += 1
    end
    for _, step in ipairs(graph.steps) do
        if reached[step.id] then continue end
        local linked = false
        for _, edge in ipairs(graph.edges) do linked = linked or edge.to == step.id end
        return "Step " .. step.title .. " can't be reached: " .. (if linked
            then "no path from the start meets the conditions of the links to it."
            else "no link leads to it. Set another step's link to go there.")
    end
end

function workflow.validate(graph)
    if type(graph) ~= "table" or graph.version ~= 2 then return "Only version 2 workflows can be edited." end
    local err, steps = validate_v2_shape(graph)
    if err then return err end
    if graph.autoMerge then
        local reviewed = false
        for _, step in ipairs(graph.steps) do reviewed = reviewed or step.kind == "review" end
        if not graph.separateAuthors then return "Auto-merge needs Self-review protection. Turn it on in Settings." end
        if not reviewed then return "Auto-merge needs at least one Reviewer step." end
    end
    local outgoing, route_err, round_index, count = group_routes(graph)
    if route_err then return route_err end
    return validate_bounds(graph, outgoing) or validate_paths(graph, steps, outgoing, round_index, count)
end

-- An edit gets one kind of line ending, so the lines it carries along must already have it.
local function same_endings(lines, eol)
    local plain = lines:gsub("\r\n", "\n")
    local written = if eol == "\r\n" then plain:gsub("\n", "\r\n") else plain
    return if written == lines then plain else nil
end

-- The new workflow and its commands as one edit, with the lines it replaces as the third result.
-- Text between the two stays as it is.
function workflow.preview_update(graph, block)
    if not block then return nil, "This file has no workflow block." end
    local err = workflow.validate(graph)
    if err then return nil, err end
    if #graph.edges == 0 then json.array(graph.edges) end
    local payload = json.encode(graph, true) .. "\n"
    local section = commands.section(graph)
    if block.text == "" then
        return "\n```panoptes-workflow\n" .. payload .. "```\n\n" .. (if section then section .. "\n" else ""), nil, block
    end
    if not block.commands then
        -- A draft kept from before Panoptes wrote commands has no fence line to put them under.
        if not section or not block.fence then return payload, nil, block end
        return payload .. block.fence:gsub("\r?\n$", "") .. "\n\n" .. section, nil,
            { offset = block.offset, eol = block.eol, text = block.text .. block.fence }
    end
    local between = same_endings(block.between, block.eol)
    if not between then
        return nil, "The text between the workflow block and its commands mixes two kinds of line endings. Save the file with one kind, then reopen it."
    end
    if block.commands_first then
        return (if section then section .. between else between:gsub("^\n", "")) .. payload, nil,
            { offset = block.offset - #block.between - #block.commands, eol = block.eol, text = block.commands .. block.between .. block.text }
    end
    return payload .. (if section then between .. section else between:gsub("\n\n$", "\n")), nil,
        { offset = block.offset, eol = block.eol, text = block.text .. block.between .. block.commands }
end

function workflow.insertion(markdown)
    local first = markdown:find("\n", 1, true)
    if not first or not markdown:sub(1, first):gsub("^\239\187\191", ""):match("^%-%-%-[ \t]*\r?\n$") then return nil end
    local at = first + 1
    while at <= #markdown do
        local lf = markdown:find("\n", at, true)
        if not lf then return nil end
        local line = markdown:sub(at, lf - 1)
        if line:match("^%-%-%-[ \t]*\r?$") or line:match("^%.%.%.[ \t]*\r?$") then
            return { text = "", offset = lf, eol = if line:sub(-1) == "\r" then "\r\n" else "\n" }
        end
        at = lf + 1
    end
    return nil
end

-- Files written before the rename call the middle complexity "normal".
local function rename_normal(rows)
    if type(rows) ~= "table" then return end
    for _, row in pairs(rows) do
        if type(row) == "table" and row.grade == "normal" then row.grade = "medium" end
    end
end

local function v2_error(graph)
    rename_normal(graph.steps)
    rename_normal(graph.edges)
    local err = validate_v2_shape(graph)
    if not err and #graph.edges == 0 and json.encode(graph.edges) ~= "[]" then
        return "Links must be a JSON array."
    end
    return err
end

function workflow.conversion_draft(input)
    local ok, graph = pcall(json.decode, input)
    if not ok then return nil, "Paste a workflow as JSON." end
    if type(graph) ~= "table" or graph.version ~= 2 then return nil, "Only version 2 workflows are supported." end
    local err = v2_error(graph)
    if err then return nil, err end
    return graph
end

local broken_commands = "The commands that Panoptes writes in this file are damaged. Delete them, from the line with "
    .. "panoptes:commands to the one with /panoptes:commands. The next save writes them again."

-- Track other fences too: an example inside a longer code fence is not a workflow.
local function managed_block(markdown)
    local fence, block, offset, eol, frontmatter
    -- Where the commands start and stop, as offsets like the block's.
    local first, last
    local at = 1
    while at <= #markdown do
        local lf = markdown:find("\n", at, true)
        local line = markdown:sub(at, (lf or #markdown + 1) - 1)
        local ending = "\n"
        if lf and line:sub(-1) == "\r" then
            line, ending = line:sub(1, -2), "\r\n"
        end
        if at == 1 and line:sub(1, 3) == "\239\187\191" then line = line:sub(4) end
        if at == 1 and line:match("^%-%-%-[ \t]*$") then
            frontmatter = true
        elseif frontmatter then
            if line:match("^%-%-%-[ \t]*$") or line:match("^%.%.%.[ \t]*$") then frontmatter = false end
        else
            local indent, content = line:match("^( *)(.*)$")
            local run, info
            if #indent <= 3 then
                run, info = content:match("^(````*)(.*)$")
                if not run then run, info = content:match("^(~~~~*)(.*)$") end
            end
            if fence then
                if run and run:sub(1, 1) == fence:sub(1, 1) and #run >= #fence and info:match("^[ \t]*$") then
                    if offset then
                        block = { text = markdown:sub(offset + 1, at - 1), offset = offset, eol = eol, fence = markdown:sub(at, lf or -1) }
                        offset = nil
                    end
                    fence = nil
                end
            elseif run and (run:sub(1, 1) == "~" or not info:find("`", 1, true)) then
                fence = run
                if info:match("^[ \t]*(%S+)") == "panoptes-workflow" then
                    if block then return nil, "This file has more than one workflow block." end
                    if first and not last then return nil, broken_commands end
                    offset, eol = lf or #markdown, ending
                end
            elseif #indent <= 3 and content:sub(1, #commands.first) == commands.first then
                if first then return nil, broken_commands end
                first = at - 1
            elseif #indent <= 3 and content:sub(1, #commands.last) == commands.last then
                if not first or last then return nil, broken_commands end
                last = lf or #markdown
            end
        end
        if not lf then break end
        at = lf + 1
    end
    if offset then return nil, "A workflow block is not closed." end
    if first and not (last and block) then return nil, broken_commands end
    if first then
        block.commands, block.commands_first = markdown:sub(first + 1, last), first < block.offset
        block.between = if block.commands_first then markdown:sub(last + 1, block.offset)
            else markdown:sub(block.offset + #block.text + 1, first)
    end
    return block
end

function workflow.parse(markdown)
    local block, block_err = managed_block(markdown)
    if not block then return nil, block_err end
    local ok, graph = pcall(json.decode, block.text)
    if not ok then return nil, "The workflow block is not valid JSON." end
    local err
    if type(graph) ~= "table" then
        err = "This workflow version is not supported."
    elseif graph.version == 1 then
        err = validate_v1(graph)
    elseif graph.version == 2 then
        err = v2_error(graph)
    else
        err = "This workflow version is not supported."
    end
    if err then return nil, err end
    return graph, nil, block
end

return workflow
