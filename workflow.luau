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

local v2_graph_fields = { version = true, title = true, entry = true, separateAuthors = true, autoMerge = true, steps = true, edges = true }
local v3_graph_fields = {
    version = true, title = true, entry = true, separateAuthors = true, autoMerge = true, steps = true, edges = true,
    separateFamilies = true, maxReviewRounds = true, reviewExhaustedTo = true, groups = true,
}
local group_fields = { id = true, title = true, entry = true, join = true, branches = true, exclusive = true, onIncompleteTo = true }
local branch_fields = { id = true, steps = true, output = true, writeScope = true, required = true }
-- Slice complexity, lowest first. A slice never goes back down to a lower one.
local grades = { "easy", "medium", "hard" }
local v2_step_fields = { id = true, title = true, kind = true, role = true, grade = true, instructions = true, skills = true, model = true }
local v3_step_fields = {
    id = true, title = true, kind = true, role = true, grade = true, instructions = true, skills = true, model = true, exit = true,
}
local exit_kinds = { approved = true, open = true, blocked = true }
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

-- A safe relative folder: no control chars, no leading slash or backslash, no empty or dot segments.
local function safe_path(value)
    if type(value) ~= "string" or #value < 1 or #value > 120 or utf8.len(value) == nil then return false end
    if value:find("[%z\1-\31\127]") or value:find("\\", 1, true) then return false end
    if value:sub(1, 1) == "/" or value:match("^%a:") ~= nil then return false end
    for part in (value .. "/"):gmatch("([^/]*)/") do
        if part == "" or part == "." or part == ".." then return false end
    end
    return true
end

local function path_overlap(a, b)
    local x, y = a:lower(), b:lower()
    if x == y then return true end
    if #x < #y and y:sub(1, #x + 1) == x .. "/" then return true end
    if #y < #x and x:sub(1, #y + 1) == y .. "/" then return true end
    return false
end

local function overlap_scope(a, b)
    local x, y = a:lower(), b:lower()
    if x == y or (#x < #y and y:sub(1, #x + 1) == x .. "/") then return a end
    if #y < #x and x:sub(1, #y + 1) == y .. "/" then return b end
    return a
end

-- Structural rules for v3 parallel groups. Runs once the steps and links are known.
local function validate_groups(graph, steps, edge_ids, has_outgoing, incoming)
    local groups = graph.groups
    if groups == nil then return nil end
    if not is_array(groups, 1, 8) then
        return "Parallel groups must be a list of 1 to 8 groups."
    end
    local group_ids, entry_owner, join_owner = {}, {}, {}
    local branch_owner, branch_step_seen = {}, {}
    local role_used, on_incomplete_used = {}, {}
    local parsed = {}

    for _, group in ipairs(groups) do
        if type(group) ~= "table" or not is_object(group, group_fields) then
            return "Check the fields of parallel groups."
        end
        if not id(group.id) then return "Each parallel group needs a valid ID." end
        if steps[group.id] or edge_ids[group.id] or group_ids[group.id] then
            return "Group ID " .. group.id .. " is already used."
        end
        group_ids[group.id] = true
        if group.title ~= nil and not text(group.title, 120) then
            return "Check the title of group " .. group.id .. " (max 120 characters, one line)."
        end
        if not id(group.entry) or not steps[group.entry] then
            return "Group " .. group.id .. " needs an entry step that exists."
        end
        if not id(group.join) or not steps[group.join] then
            return "Group " .. group.id .. " needs a join step that exists."
        end
        if group.entry == group.join then
            return "Group " .. group.id .. " needs different entry and join steps."
        end
        if group.join == graph.entry then
            return "Group " .. group.id .. " cannot use the workflow start step as its join."
        end
        if role_used[group.entry] then
            return "Step " .. group.entry .. " is already used as an entry or join by another group."
        end
        if role_used[group.join] then
            return "Step " .. group.join .. " is already used as an entry or join by another group."
        end
        role_used[group.entry], role_used[group.join] = "entry", "join"
        entry_owner[group.entry], join_owner[group.join] = group.id, group.id

        if not is_array(group.branches, 2, 8) then
            return "Group " .. group.id .. " needs 2 to 8 branches."
        end
        local branch_ids = {}
        for _, branch in ipairs(group.branches) do
            if type(branch) ~= "table" or not is_object(branch, branch_fields) then
                return "Check the branch fields of group " .. group.id .. "."
            end
            if not id(branch.id) then return "Each branch of group " .. group.id .. " needs a valid ID." end
            if branch.id == group.id then
                return "Branch " .. branch.id .. " cannot reuse the ID of group " .. group.id .. "."
            end
            if branch_ids[branch.id] then
                return "Group " .. group.id .. " has two branches with the ID " .. branch.id .. "."
            end
            branch_ids[branch.id] = true
            if not is_array(branch.steps, 1, 16) then
                return "Branch " .. branch.id .. " needs 1 to 16 steps."
            end
            for _, sid in ipairs(branch.steps) do
                if not id(sid) or not steps[sid] then
                    return "Branch " .. branch.id .. " points at a step that does not exist."
                end
                if branch_step_seen[sid] then
                    return "Step " .. sid .. " can only belong to one branch."
                end
                branch_step_seen[sid] = { group = group, branch = branch }
            end
            if not safe_path(branch.output) then
                return "Branch " .. branch.id .. " needs a safe relative output folder (max 120 characters)."
            end
            if branch.writeScope ~= nil and not safe_path(branch.writeScope) then
                return "Branch " .. branch.id .. " needs a safe relative writeScope folder (max 120 characters)."
            end
            if branch.required ~= nil and type(branch.required) ~= "boolean" then
                return "Branch " .. branch.id .. " must say whether it is required."
            end
        end
        if group.exclusive ~= nil then
            if not is_array(group.exclusive, 1, 8) then
                return "Group " .. group.id .. " needs 1 to 8 exclusive resources."
            end
            local seen_exclusive = {}
            for _, resource in ipairs(group.exclusive) do
                if not workflow.valid_slug(resource) or seen_exclusive[resource] then
                    return "Each exclusive resource of group " .. group.id .. " needs a unique valid name."
                end
                seen_exclusive[resource] = true
            end
        end
        if group.onIncompleteTo ~= nil then
            if not id(group.onIncompleteTo) or not steps[group.onIncompleteTo] then
                return "Group " .. group.id .. " points at an incomplete exit that does not exist."
            end
        end
        parsed[#parsed + 1] = group
    end
    for _, group in ipairs(parsed) do
        for _, branch in ipairs(group.branches) do
            for _, sid in ipairs(branch.steps) do
                for _, other in ipairs(parsed) do
                    if other.entry == sid then return "Step " .. sid .. " cannot be inside a branch and a group entry." end
                    if other.join == sid then return "Step " .. sid .. " cannot be inside a branch and a group join." end
                    if other.onIncompleteTo == sid then
                        return "Step " .. sid .. " cannot be inside a branch and an incomplete exit."
                    end
                end
                if sid == graph.entry then
                    return "Step " .. sid .. " is the workflow start and cannot be inside a branch."
                end
            end
        end
    end
    for _, group in ipairs(parsed) do
        if branch_step_seen[group.entry] then
            return "Group " .. group.id .. " entry cannot be inside a branch."
        end
        if branch_step_seen[group.join] then
            return "Group " .. group.id .. " join cannot be inside a branch."
        end
        if steps[group.entry].exit ~= nil then
            return "Group " .. group.id .. " entry step cannot have an exit kind."
        end
        if has_outgoing[group.entry] then
            return "Group " .. group.id .. " entry step must not have ordinary outgoing links; activation is explicit."
        end
        if incoming[group.join] then
            return "Group " .. group.id .. " join step cannot have ordinary incoming links."
        end
        if group.onIncompleteTo ~= nil then
            local target = steps[group.onIncompleteTo]
            if branch_step_seen[group.onIncompleteTo] then
                return "Group " .. group.id .. " incomplete exit cannot be inside a branch."
            end
            if entry_owner[group.onIncompleteTo] then
                return "Group " .. group.id .. " incomplete exit cannot be another group's entry."
            end
            if has_outgoing[group.onIncompleteTo] or target.kind ~= "task"
                or (target.exit ~= "open" and target.exit ~= "blocked") then
                return "Group " .. group.id .. " incomplete exit must be an Open or Blocked end task step."
            end
        end
        local branch_has_author, branch_meta = {}, {}
        for _, branch in ipairs(group.branches) do
            local author = false
            for _, sid in ipairs(branch.steps) do
                local step = steps[sid]
                if step.exit ~= nil then
                    return "Group " .. group.id .. ": branch " .. branch.id
                        .. " step " .. sid .. " cannot have an exit kind."
                end
                if step.kind == "author" and step.model then author = true end
            end
            branch_has_author[branch.id] = author
            branch_meta[branch.id] = branch
            if author and branch.writeScope == nil then
                return "Group " .. group.id .. ": branch " .. branch.id .. " has a Builder step and needs a writeScope folder."
            end
        end
        for i = 1, #group.branches - 1 do
            for j = i + 1, #group.branches do
                local b1, b2 = group.branches[i], group.branches[j]
                if path_overlap(b1.output, b2.output) then
                    return "Group " .. group.id .. ": branches " .. b1.id .. " and " .. b2.id
                        .. " have overlapping output folders."
                end
                if b1.writeScope ~= nil and b2.writeScope ~= nil
                    and path_overlap(b1.writeScope, b2.writeScope) then
                    return "Write conflict in group " .. group.id .. ": branches " .. b1.id .. " and " .. b2.id
                        .. " overlap on " .. overlap_scope(b1.writeScope, b2.writeScope) .. "."
                end
            end
        end
        for _, branch in ipairs(group.branches) do
            if branch.writeScope ~= nil then
                for _, other in ipairs(group.branches) do
                    if other.id ~= branch.id and path_overlap(branch.writeScope, other.output) then
                        return "Group " .. group.id .. ": branch " .. branch.id
                            .. " writeScope overlaps another branch's output folder."
                    end
                end
            end
        end
    end
    if graph.reviewExhaustedTo ~= nil then
        if branch_step_seen[graph.reviewExhaustedTo] then
            return "Step " .. graph.reviewExhaustedTo .. " is the shared review limit exit and cannot be inside a branch."
        end
        if entry_owner[graph.reviewExhaustedTo] then
            return "Step " .. graph.reviewExhaustedTo .. " is the shared review limit exit and cannot be a group entry."
        end
    end
    -- Every link stays either outside all branches or inside a single branch.
    for _, edge in ipairs(graph.edges) do
        local from_owner, to_owner = branch_step_seen[edge.from], branch_step_seen[edge.to]
        if to_owner and not from_owner then
            return "Link " .. edge.id .. " cannot enter branch " .. to_owner.branch.id .. " from outside."
        end
        if from_owner and not to_owner then
            return "Link " .. edge.id .. " cannot leave branch " .. from_owner.branch.id .. "."
        end
        if from_owner and to_owner and (from_owner.group ~= to_owner.group or from_owner.branch ~= to_owner.branch) then
            return "Link " .. edge.id .. " cannot cross between branches."
        end
    end
    -- Every step of a branch must be reachable from its first step using internal links only.
    for _, group in ipairs(parsed) do
        for _, branch in ipairs(group.branches) do
            local want = {}
            for _, sid in ipairs(branch.steps) do want[sid] = true end
            local seen, queue, head = {}, { branch.steps[1] }, 1
            seen[branch.steps[1]] = true
            while head <= #queue do
                local cur = queue[head]
                head += 1
                for _, edge in ipairs(graph.edges) do
                    if edge.from == cur and want[edge.to] and not seen[edge.to] then
                        seen[edge.to] = true
                        queue[#queue + 1] = edge.to
                    end
                end
            end
            for _, sid in ipairs(branch.steps) do
                if not seen[sid] then
                    return "Group " .. group.id .. ": branch " .. branch.id
                        .. " step " .. sid .. " is not reachable from its first step."
                end
            end
        end
    end
    return nil
end

-- Check the stored shape separately so a graph that breaks a policy can still be edited.
local function validate_v2_shape(graph)
    local version = graph.version
    if not is_object(graph, if version == 3 then v3_graph_fields else v2_graph_fields) then
        return "Some workflow fields are not valid."
    end
    if not text(graph.title, 120) then return "Add a title (max 120 characters, one line)." end
    if type(graph.separateAuthors) ~= "boolean" then return "Say whether to block self-review." end
    if graph.autoMerge ~= nil and type(graph.autoMerge) ~= "boolean" then return "Auto-merge must be on or off." end
    if version == 3 then
        if graph.separateFamilies ~= nil and type(graph.separateFamilies) ~= "boolean" then
            return "Family separation must be on or off."
        end
        local limit = graph.maxReviewRounds
        if limit ~= nil and (type(limit) ~= "number" or limit < 1 or limit > 16 or limit % 1 ~= 0) then
            return "The shared review limit must be a whole number from 1 to 16."
        end
        if graph.reviewExhaustedTo ~= nil and limit == nil then
            return "Set a shared review limit before choosing where it goes."
        end
    end
    if not is_array(graph.steps, 1, 32) or not is_array(graph.edges, 0, 96) then
        return "A workflow needs 1–32 steps and up to 96 links."
    end
    local steps, edge_ids, has_outgoing, incoming = {}, {}, {}, {}
    for _, step in ipairs(graph.steps) do
        if not is_object(step, if version == 3 then v3_step_fields else v2_step_fields)
            or not id(step.id) or steps[step.id] then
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
        if version == 3 and step.exit ~= nil then
            if not exit_kinds[step.exit] then
                return "Choose Approved, Open or Blocked for the exit of " .. step.title .. "."
            end
            if step.kind ~= "task" then
                return "Only a task step can have an exit kind. Check " .. step.title .. "."
            end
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
        has_outgoing[edge.from] = true
        incoming[edge.to] = true
    end
    if version == 3 then
        for _, step in ipairs(graph.steps) do
            if step.exit ~= nil and has_outgoing[step.id] then
                return "Only an end step can have an exit kind. Check " .. step.title .. "."
            end
        end
        local group_err = validate_groups(graph, steps, edge_ids, has_outgoing, incoming)
        if group_err then return group_err end
        if graph.maxReviewRounds ~= nil then
            local target = if id(graph.reviewExhaustedTo) then steps[graph.reviewExhaustedTo] else nil
            if graph.reviewExhaustedTo == nil then
                return "Choose where the shared review limit goes."
            end
            if not target or target.kind ~= "task" or has_outgoing[target.id]
                or (target.exit ~= "open" and target.exit ~= "blocked") then
                return "The shared review limit exit must be an Open or Blocked end step, not a builder or an Approved exit."
            end
        end
    end
    return nil, steps
end

local function clone_array(list)
    local copy = {}
    for i, value in ipairs(list) do copy[i] = value end
    return copy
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
    if type(graph.groups) == "table" then
        local groups = table.create(#graph.groups)
        for i, group in ipairs(graph.groups) do
            local copy = if type(group) == "table" then table.clone(group) else group
            if type(group) == "table" then
                if type(group.branches) == "table" then
                    copy.branches = table.create(#group.branches)
                    for j, branch in ipairs(group.branches) do
                        local bcopy = if type(branch) == "table" then table.clone(branch) else branch
                        if type(branch) == "table" then
                            if type(branch.steps) == "table" then bcopy.steps = clone_array(branch.steps) end
                        end
                        copy.branches[j] = bcopy
                    end
                end
                if type(group.exclusive) == "table" then copy.exclusive = clone_array(group.exclusive) end
            end
            groups[i] = copy
        end
        draft.groups = groups
    end
    return draft
end

function workflow.upgrade_to_v3(graph)
    local copy = workflow.upgrade(graph)
    copy.version = 3
    return copy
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

local function validate_bounds(graph, outgoing, group_maps)
    -- With bounded and until-it-passes transitions removed, every remaining path must terminate.
    local active, done = {}, {}
    local function cyclic(step)
        if active[step] then return true end
        if done[step] then return false end
        active[step] = true
        local entry_group = group_maps and group_maps.by_entry[step]
        if entry_group and cyclic(entry_group.join) then return true end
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
function workflow.model_identity(selector)
    local name = selector:match("([^/]+)$"):lower()
    -- OpenRouter adds the way it serves a model, such as ":free". Elsewhere a tag can be another model.
    if selector:sub(1, 11) == "openrouter/" then name = name:gsub(":.*$", "") end
    for _, date in ipairs(dates) do name = name:gsub(date, "") end
    return (name:gsub("%.", "-"))
end

local model_identity = workflow.model_identity

function workflow.model_family(selector)
    if type(selector) ~= "string" then return nil end
    local name = model_identity(selector)
    if name:match("^claude") then return "claude" end
    if name:match("^gpt%-") or name == "gpt" or name:match("^o[1-9]") or name:match("^codex") then return "openai" end
    if name:match("^gemini") then return "gemini" end
    if name:match("^deepseek") then return "deepseek" end
    if name:match("^llama") or name:match("^muse") then return "meta" end
    if name:match("^mistral") or name:match("^mixtral") or name:match("^codestral") or name:match("^devstral") then
        return "mistral"
    end
    if name:match("^qwen") or name:match("^qwq") then return "qwen" end
    if name:match("^grok") then return "xai" end
    if name:match("^command") then return "cohere" end
    if name:match("^kimi") then return "moonshot" end
    if name:match("^glm") then return "zhipu" end
    if name:match("^minimax") then return "minimax" end
    return nil
end

local model_family = workflow.model_family

local function family_error(selector, step)
    return "Model family cannot be determined for " .. selector .. " on " .. step.title
        .. ". Choose a recognized model family or turn off Family separation."
end

table.freeze(grades)
workflow.grades = grades

-- Raise the slice's complexity, never lower it.
function workflow.raise_grade(current, step_grade)
    if not step_grade then return current end
    if not current then return step_grade end
    return if table.find(grades, step_grade) > table.find(grades, current) then step_grade else current
end

local raise_grade = workflow.raise_grade

-- Pick the lowest edge grade at or above level. Never picks a lower one.
function workflow.match_grade(route, level, step)
    local level_at = if type(level) == "number" then level else table.find(grades, level)
    if type(level_at) ~= "number" or level_at ~= level_at or not grades[level_at] then
        return nil, "Choose a complexity: easy, medium or hard."
    end
    local best, best_at
    for _, edge in ipairs(route) do
        local at = table.find(grades, edge.grade)
        if at and at >= level_at and (not best or at < best_at) then best, best_at = edge, at end
    end
    if not best then
        return nil, if step then "From " .. step.title .. ", add a link for " .. grades[level_at] .. " complexity." else nil
    end
    return best
end

local match_grade = workflow.match_grade

-- Pure round accounting shared by validation and simulation.
local function round_step(used, edge, group)
    local max = edge.maxRounds
    if max == "unlimited" then
        return { edge = edge, used = used, limit = "unlimited", remaining = nil, unlimited = true, exhausted = false, changed = false }
    end
    if type(max) == "number" then
        if used == max then
            return {
                edge = group.exhausted[1], exhausted_on = edge, used = used, limit = max, remaining = 0,
                unlimited = false, exhausted = true, changed = false,
            }
        end
        local next_used = used + 1
        return {
            edge = edge, used = next_used, limit = max, remaining = max - next_used,
            unlimited = false, exhausted = false, changed = true, round_edge = edge,
        }
    end
    return { edge = edge, used = used, limit = nil, remaining = nil, unlimited = false, exhausted = false, changed = false }
end

-- Pure transition resolution for one outgoing route.
-- Returns ordered moves; a blocked move carries the exact missing-grade error.
local function route_moves(route, group, step, grade, includes, round_used, outcome, review_limit, review_rounds, review_exhausted_to)
    local moves = {}
    local function add(edge, matched_grade, effective_grade, hypothesis_grade, legacy_rule)
        local used = round_used(edge)
        if outcome == "fail" and step.kind == "review" and review_limit ~= nil
            and review_rounds >= review_limit and review_exhausted_to ~= nil then
            local virtual = {
                id = edge.id, from = edge.from, to = review_exhausted_to, outcome = "exhausted",
                maxRounds = edge.maxRounds, grade = edge.grade, when = edge.when, author = edge.author,
            }
            moves[#moves + 1] = {
                outcome = "exhausted",
                edge = virtual,
                round = {
                    edge = edge, exhausted_on = edge, used = review_rounds, limit = review_limit, remaining = 0,
                    unlimited = false, exhausted = true, changed = false, exhausted_scope = "global",
                },
                matched_grade = matched_grade,
                effective_grade = effective_grade,
                route_grade = if effective_grade ~= nil then effective_grade else grade,
                hypothesis_grade = hypothesis_grade,
                legacy_rule = legacy_rule,
                global_exhausted = true,
            }
            return
        end
        local round = round_step(used, edge, group)
        moves[#moves + 1] = {
            outcome = outcome,
            edge = round.edge,
            round = round,
            matched_grade = matched_grade,
            effective_grade = effective_grade,
            route_grade = if effective_grade ~= nil then effective_grade else grade,
            hypothesis_grade = hypothesis_grade,
            legacy_rule = legacy_rule,
        }
    end
    local first, second = route[1], route[2]
    if not second then
        add(first)
        return moves
    end
    if first.grade then
        -- A complexity without its own link follows the next one up, never one below.
        local levels = if grade then { grade } else grades
        for _, level in ipairs(levels) do
            local best, err = match_grade(route, level, step)
            if best then
                add(best, best.grade, level, if grade == nil then level else nil)
            else
                moves[#moves + 1] = {
                    outcome = outcome,
                    blocked = true,
                    grade = level,
                    error = err,
                    hypothesis_grade = if grade == nil then level else nil,
                }
            end
        end
        return moves
    end
    local has = includes(first.author)
    local matched = if first.when == "with" then has else not has
    add(if matched then first else second, nil, nil, nil, { when = first.when, author = first.author, matched = matched })
    return moves
end

local function copy_map(map)
    local copy = {}
    for key, value in pairs(map) do copy[key] = value end
    return copy
end

local function copy_list(list)
    local copy = {}
    for i, value in ipairs(list) do copy[i] = value end
    return copy
end

local function copy_rounds(rounds)
    local copy = {}
    for id, row in pairs(rounds) do
        copy[id] = { id = row.id, used = row.used, limit = row.limit, remaining = row.remaining }
    end
    return copy
end

local function witness_path(state)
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
            if row.group_trace and type(row.group_trace.branches) == "table" then
                local names = {}
                for _, branch in ipairs(row.group_trace.branches) do names[#names + 1] = branch.id end
                path[#path + 1] = "Group " .. tostring(row.group_trace.id) .. ": branches "
                    .. table.concat(names, ", ")
            end
            local label = step.title .. (if step.model
                then " [" .. step.kind .. ": " .. table.concat(models_of(step), ", backup ") .. "]" else "")
            if row.edge then
                local chosen = row.exhausted_on or row.edge
                local route
                if row.exhausted_scope == "global" then
                    local source = row.exhausted_on or chosen
                    route = "exhausted (shared review limit)"
                    if source.grade then route ..= " (" .. source.grade .. " complexity)" end
                    if source.when then route ..= " " .. source.when .. " " .. source.author end
                else
                    route = chosen.outcome
                    if chosen.grade then route ..= " (" .. chosen.grade .. " complexity)" end
                    if chosen.when then route ..= " " .. chosen.when .. " " .. chosen.author end
                    if row.exhausted_on then
                        route = "exhausted after " .. chosen.maxRounds .. " rounds (" .. route .. ")"
                    end
                end
                label = "→ " .. route .. " · " .. label
            end
            path[#path + 1] = label
        end
    end
    return table.concat(path, "\n")
end

local function self_review_witness(state, reviewer)
    return "Self-review: " .. reviewer .. " also wrote this code on this path.\n" .. witness_path(state)
end

local function same_family_witness(state, reviewer, family)
    return "Same model family: " .. reviewer .. " (" .. family .. ") also wrote this code on this path.\n"
        .. witness_path(state)
end

local function unapproved_exit_witness(state, step)
    return "Unapproved exit: " .. step.title
        .. " is reached without a review pass after the last code change.\n" .. witness_path(state)
end

local function review_limit_witness(state, limit)
    return "Review limit exceeded: more than " .. tostring(limit)
        .. " review rounds reached on this path.\n" .. witness_path(state)
end

local function witness_steps(state)
    local reversed, rows = {}, {}
    while state do
        reversed[#reversed + 1] = state
        state = state.parent
    end
    for i = #reversed, 1, -1 do
        local row = reversed[i]
        local step = row.step
        local trace = row.group_trace
        if trace and type(trace.branches) == "table" then
            for _, branch in ipairs(trace.branches) do
                rows[#rows + 1] = {
                    step_id = branch.start_step,
                    title = "Branch " .. tostring(branch.id),
                    kind = "group",
                    group_id = trace.id,
                    branch_id = branch.id,
                    branch_steps = copy_list(branch.steps or {}),
                    group_branch = true,
                    branch_status = branch.status or "ok",
                    review_rounds = branch.review_rounds,
                }
            end
        end
        local chosen = row.edge
        local base = row.exhausted_on or chosen
        local entry = {
            step_id = step.id,
            title = step.title,
            kind = step.kind,
            edge_id = chosen and chosen.id or nil,
            outcome = chosen and chosen.outcome or nil,
            to_step = chosen and chosen.to or nil,
            grade = row.grade,
            matched_grade = row.matched_grade,
            effective_grade = row.effective_grade,
            exhausted_on = row.exhausted_on and row.exhausted_on.id or nil,
            exhausted_scope = row.exhausted_scope,
            max_rounds = base and base.maxRounds or nil,
            when = base and base.when or nil,
            author = base and base.author or nil,
        }
        if trace then
            entry.group_id = trace.id
            entry.group_join = true
        elseif row.group_id then
            entry.group_id = row.group_id
            entry.branch_id = row.branch_id
        end
        rows[#rows + 1] = entry
    end
    return rows
end

-- A 64-bit author set in two 32-bit halves: 32 steps may each contribute two models.
-- Only models that can be observed by a review or a legacy model rule need a bit.
local function author_masks(graph)
    local observed = {}
    for _, edge in ipairs(graph.edges) do
        if edge.author then observed[model_identity(edge.author)] = true end
    end
    if graph.separateAuthors then
        for _, step in ipairs(graph.steps) do
            if step.kind ~= "review" then continue end
            for _, model in ipairs(models_of(step)) do observed[model_identity(model)] = true end
        end
    end
    local masks, count = {}, 0
    for _, step in ipairs(graph.steps) do
        if step.kind ~= "author" then continue end
        for _, selector in ipairs(models_of(step)) do
            local model = model_identity(selector)
            if observed[model] and not masks[model] then
                masks[model] = { hi = count >= 32, bit = bit32.lshift(1, count % 32) }
                count += 1
            end
        end
    end
    return masks
end

local function includes_model(authors_lo, authors_hi, masks, selector)
    local mask = masks[model_identity(selector)]
    if not mask then return false end
    return bit32.band(if mask.hi then authors_hi else authors_lo, mask.bit) ~= 0
end

local function family_masks(graph)
    local observed = {}
    for _, step in ipairs(graph.steps) do
        if step.kind ~= "review" then continue end
        for _, selector in ipairs(models_of(step)) do
            local family = model_family(selector)
            if family then observed[family] = true end
        end
    end
    local masks, count = {}, 0
    for _, step in ipairs(graph.steps) do
        if step.kind ~= "author" then continue end
        for _, selector in ipairs(models_of(step)) do
            local family = model_family(selector)
            if family and observed[family] and not masks[family] then
                masks[family] = { hi = count >= 32, bit = bit32.lshift(1, count % 32) }
                count += 1
            end
        end
    end
    return masks
end

local function includes_family(fam_lo, fam_hi, masks, selector)
    local family = model_family(selector)
    local mask = family and masks[family]
    if not mask then return false end
    return bit32.band(if mask.hi then fam_hi else fam_lo, mask.bit) ~= 0
end

local function policy_violation(kind)
    return kind == "self_review" or kind == "same_family" or kind == "unapproved_exit" or kind == "review_limit"
end

local function error_verdict(kind)
    if kind == "incomplete" then return "unverified" end
    if policy_violation(kind) then return "violated" end
    return "impossible"
end

local function build_group_maps(graph)
    local maps = { by_entry = {}, by_join = {}, branch_of = {}, groups = {} }
    if graph.version ~= 3 or type(graph.groups) ~= "table" then return maps end
    for _, group in ipairs(graph.groups) do
        maps.groups[#maps.groups + 1] = group
        maps.by_entry[group.entry] = group
        maps.by_join[group.join] = group
        for _, branch in ipairs(group.branches) do
            for _, sid in ipairs(branch.steps) do
                maps.branch_of[sid] = { group = group, branch = branch }
            end
        end
    end
    return maps
end

-- Look at one branch from its first step with the same routing, grade and shared review rules.
-- With check_conflicts it reports internal self-review, family, missing-grade and review-limit problems.
local function scan_branch(graph, steps, outgoing, branch, opts)
    local base = opts.base or {}
    local base_review = base.review_rounds or 0
    local base_grade = base.grade
    local review_limit = opts.review_limit
    local review_exhausted_to = opts.review_exhausted_to
    local separate_authors = opts.separate_authors
    local separate_families = opts.separate_families
    local check_conflicts = opts.check_conflicts ~= false
    local author_variant = opts.author_variant or "both"
    local state_limit = opts.state_limit or policy_state_limit
    local branch_steps = {}
    for _, sid in ipairs(branch.steps) do branch_steps[sid] = true end

    local function branch_models(step)
        if not step.model then return {} end
        if author_variant == "both" then return models_of(step) end
        if author_variant == "backup" then
            local src = step.model.backup or step.model
            return { src.selector }
        end
        return { step.model.selector }
    end

    local profile = {
        reached = {}, authors = {}, families = {}, has_author = false,
        max_grade = base_grade, max_review_rounds = base_review, external_reached = {},
    }
    local function rounds_key(rounds)
        local ids = {}
        for id in pairs(rounds) do ids[#ids + 1] = id end
        table.sort(ids)
        local parts = {}
        for _, id in ipairs(ids) do parts[#parts + 1] = id .. "=" .. tostring(rounds[id]) end
        return table.concat(parts, ",")
    end
    local function state_key(step_id, st)
        local ids = {}
        for id in pairs(st.authors) do ids[#ids + 1] = id end
        table.sort(ids)
        local fams = {}
        for family in pairs(st.families) do fams[#fams + 1] = family end
        table.sort(fams)
        return table.concat({
            step_id, table.concat(ids, ","), table.concat(fams, ","), st.grade or "",
            tostring(st.review_rounds), rounds_key(st.rounds),
        }, "|")
    end
    local queue, seen, head = {}, {}, 1
    local function try_push(step_id, st_authors, st_families, grade, rounds, review_rounds, parent, edge, exhausted_on,
        matched_grade, effective_grade, exhausted_scope)
        local step = steps[step_id]
        if not step then return { err = "A branch points at a step that does not exist.", kind = "invalid" } end
        grade = raise_grade(grade, step.grade)
        if step.kind == "author" and step.model then
            profile.has_author = true
            for _, selector in ipairs(branch_models(step)) do
                local identity = model_identity(selector)
                st_authors[identity] = true
                local family = model_family(selector)
                if family then st_families[family] = true end
                profile.authors[identity] = true
                if family then profile.families[family] = true end
            end
        end
        if review_limit ~= nil and step.kind == "review" then review_rounds += 1 end
        local key = state_key(step_id, {
            authors = st_authors, families = st_families, grade = grade, rounds = rounds, review_rounds = review_rounds,
        })
        if seen[key] then return nil end
        if #queue >= state_limit then return { budget = true } end
        local state = {
            step = step, authors = st_authors, families = st_families, grade = grade, rounds = rounds,
            review_rounds = review_rounds, parent = parent, edge = edge, exhausted_on = exhausted_on,
            matched_grade = matched_grade, effective_grade = effective_grade, exhausted_scope = exhausted_scope,
            group_id = opts.group_id, branch_id = opts.branch_id,
        }
        if review_limit ~= nil and step.kind == "review" and review_rounds > review_limit then
            return { err = review_limit_witness(state, review_limit), kind = "review_limit", state = state }
        end
        if check_conflicts and separate_authors and step.kind == "review" and step.model then
            for _, selector in ipairs(models_of(step)) do
                if st_authors[model_identity(selector)] then
                    return {
                        err = self_review_witness(state, selector), kind = "self_review", state = state, reviewer = selector,
                    }
                end
            end
        end
        if check_conflicts and separate_families and step.kind == "review" and step.model then
            for _, selector in ipairs(models_of(step)) do
                local family = model_family(selector)
                if family and st_families[family] then
                    return {
                        err = same_family_witness(state, selector, family), kind = "same_family",
                        state = state, reviewer = selector, family = family,
                    }
                end
            end
        end
        seen[key] = true
        queue[#queue + 1] = state
        profile.reached[step_id] = true
        profile.max_grade = raise_grade(profile.max_grade, grade)
        if review_rounds > profile.max_review_rounds then profile.max_review_rounds = review_rounds end
        return state
    end

    local init_authors = copy_map(base.authors or {})
    local init_families = copy_map(base.families or {})
    local init_rounds = copy_map(base.rounds or {})
    local first = try_push(branch.steps[1], init_authors, init_families, base_grade, init_rounds, base_review,
        base.parent, nil, nil, nil, nil, nil)
    if type(first) == "table" and first.err then return first end
    if type(first) == "table" and first.budget then
        return { err = "Too many paths to check. Simplify the links or limits.", kind = "incomplete" }
    end
    while head <= #queue do
        local st = queue[head]
        head += 1
        local step = st.step
        local group = outgoing[step.id]
        if group then
            local routes = if group.always then { { "always", group.always } }
                else { { "pass", group.pass }, { "fail", group.fail } }
            for _, item in ipairs(routes) do
                local outcome, route = item[1], item[2]
                local moves = route_moves(route, group, step, st.grade,
                    function(selector) return st.authors[model_identity(selector)] == true end,
                    function(edge) return st.rounds[edge.id] or 0 end,
                    outcome, review_limit, st.review_rounds, review_exhausted_to)
                for _, move in ipairs(moves) do
                    if move.blocked then
                        return {
                            err = move.error, kind = "missing_grade", state = st, witness_grade = move.grade,
                        }
                    end
                    if not branch_steps[move.edge.to] then
                        if move.round and move.round.exhausted_scope == "global" then
                            profile.external_reached[move.edge.to] = true
                        else
                            return {
                                err = "Link " .. move.edge.id .. " crosses a branch boundary.", kind = "invalid",
                            }
                        end
                    else
                        local next_authors = copy_map(st.authors)
                        local next_families = copy_map(st.families)
                        local next_rounds = copy_map(st.rounds)
                        local round = move.round
                        if round and round.changed and round.round_edge then
                            next_rounds[round.round_edge.id] = round.used
                        end
                        local pushed = try_push(move.edge.to, next_authors, next_families, move.route_grade, next_rounds,
                            st.review_rounds, st, move.edge, round and round.exhausted_on or nil,
                            move.matched_grade, move.effective_grade, round and round.exhausted_scope or nil)
                        if type(pushed) == "table" and pushed.err then return pushed end
                        if type(pushed) == "table" and pushed.budget then
                            return { err = "Too many paths to check. Simplify the links or limits.", kind = "incomplete" }
                        end
                    end
                end
            end
        end
    end
    return profile
end

function workflow.analyze(graph, options)
    local state_limit = policy_state_limit
    local function result(status, err, extra)
        local verdict = extra and extra.verdict
        if not verdict then
            verdict = if status == "valid" then "verified" elseif status == "incomplete" then "unverified" else "impossible"
        end
        return {
            ok = status == "valid",
            complete = status ~= "incomplete",
            status = status,
            verdict = verdict,
            error = err,
            states_visited = extra and extra.states_visited or 0,
            state_limit = state_limit,
            reached = extra and extra.reached or {},
            witness = extra and extra.witness or nil,
        }
    end
    if type(options) == "table" and options.state_limit ~= nil then
        local limit = options.state_limit
        if type(limit) ~= "number" or limit ~= limit or limit == math.huge or limit < 0 or limit % 1 ~= 0 then
            return result("invalid", "State limit must be a whole number zero or greater.")
        end
        state_limit = limit
    end
    if type(graph) ~= "table" then return result("invalid", "This workflow version is not supported.") end
    if graph.version == 1 then return result("invalid", "Only version 2 workflows can be edited.") end
    if graph.version ~= 2 and graph.version ~= 3 then
        return result("invalid", "This workflow version is not supported.")
    end
    local err, steps = validate_v2_shape(graph)
    if err then return result("invalid", err) end
    if graph.autoMerge then
        local reviewed = false
        for _, step in ipairs(graph.steps) do reviewed = reviewed or step.kind == "review" end
        if not graph.separateAuthors then return result("invalid", "Auto-merge needs Self-review protection. Turn it on in Settings.") end
        if not reviewed then return result("invalid", "Auto-merge needs at least one Reviewer step.") end
        if graph.version == 3 then
            local approved_exit = false
            for _, step in ipairs(graph.steps) do approved_exit = approved_exit or step.exit == "approved" end
            if not approved_exit then
                return result("invalid", "Auto-merge needs an Approved exit step. Mark an end step as Approved in Flow.")
            end
        end
    end
    local outgoing, route_err, round_index, count = group_routes(graph)
    if route_err then return result("invalid", route_err) end
    local group_maps = build_group_maps(graph)
    local bounds_err = validate_bounds(graph, outgoing, group_maps)
    if bounds_err then return result("invalid", bounds_err) end

    local separate_families = graph.separateFamilies == true
    if separate_families then
        for _, step in ipairs(graph.steps) do
            if step.kind ~= "author" and step.kind ~= "review" then continue end
            for _, selector in ipairs(models_of(step)) do
                if model_family(selector) == nil then
                    return result("incomplete", family_error(selector, step), { verdict = "unverified" })
                end
            end
        end
    end

    local masks = author_masks(graph)
    local fam_masks = if separate_families then family_masks(graph) else {}
    local possible_conflict = false
    if graph.separateAuthors then
        for _, step in ipairs(graph.steps) do
            if step.kind ~= "review" then continue end
            for _, model in ipairs(models_of(step)) do possible_conflict = possible_conflict or masks[model_identity(model)] ~= nil end
        end
    end

    -- A decision without a Hard link is only safe if no hard slice gets there, so look at every path.
    local walk_all = possible_conflict or separate_families or graph.maxReviewRounds ~= nil
    for _, step in ipairs(graph.steps) do
        if step.exit == "approved" then walk_all = true end
    end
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

    local limit_error = "Too many paths to check. Simplify the links or limits."
    local queue, seen, reached, reached_count = {}, {}, {}, 0
    local function mark_reached(step_id)
        if not reached[step_id] then
            reached[step_id], reached_count = true, reached_count + 1
        end
    end
    local function make_witness(kind, err, state, model, family)
        if kind == "self_review" then
            return { kind = "self_review", reviewer = model, error = err, steps = witness_steps(state) }
        elseif kind == "same_family" then
            return { kind = "same_family", reviewer = model, family = family, error = err, steps = witness_steps(state) }
        elseif kind == "unapproved_exit" then
            return { kind = "unapproved_exit", step_id = state.step.id, error = err, steps = witness_steps(state) }
        elseif kind == "review_limit" then
            return { kind = "review_limit", limit = graph.maxReviewRounds, error = err, steps = witness_steps(state) }
        end
    end
    local function enqueue(step, authors_lo, authors_hi, grade, rounds, parent, edge, exhausted_on, matched_grade,
        effective_grade, approved, review_rounds, fam_lo, fam_hi, exhausted_scope, group_trace)
        grade = raise_grade(grade, step.grade)
        fam_lo, fam_hi = fam_lo or 0, fam_hi or 0
        review_rounds = review_rounds or 0
        if step.kind == "author" then
            approved = false
            for _, model in ipairs(models_of(step)) do
                local mask = masks[model_identity(model)]
                if mask then
                    if mask.hi then authors_hi = bit32.bor(authors_hi, mask.bit)
                    else authors_lo = bit32.bor(authors_lo, mask.bit) end
                end
                if separate_families then
                    local family = model_family(model)
                    local fmask = family and fam_masks[family]
                    if fmask then
                        if fmask.hi then fam_hi = bit32.bor(fam_hi, fmask.bit)
                        else fam_lo = bit32.bor(fam_lo, fmask.bit) end
                    end
                end
            end
        end
        if graph.maxReviewRounds ~= nil and step.kind == "review" then review_rounds += 1 end
        local key = step.id .. ":" .. tostring(authors_lo) .. ":" .. tostring(authors_hi) .. ":" .. (grade or "") .. ":" .. rounds
        if graph.version == 3 then key ..= ":" .. (if approved then "1" else "0") end
        if graph.maxReviewRounds ~= nil then key ..= ":r" .. tostring(review_rounds) end
        if separate_families then key ..= ":f" .. tostring(fam_lo) .. ":" .. tostring(fam_hi) end
        if seen[key] then return nil end
        if #queue >= state_limit then return limit_error, "incomplete" end
        local state = {
            step = step, authors_lo = authors_lo, authors_hi = authors_hi,
            grade = grade, rounds = rounds, parent = parent, edge = edge, exhausted_on = exhausted_on,
            matched_grade = matched_grade, effective_grade = effective_grade,
            approved = approved == true, review_rounds = review_rounds,
            fam_lo = fam_lo, fam_hi = fam_hi, exhausted_scope = exhausted_scope, group_trace = group_trace,
        }
        if graph.maxReviewRounds ~= nil and step.kind == "review" and review_rounds > graph.maxReviewRounds then
            return review_limit_witness(state, graph.maxReviewRounds), "review_limit", state
        end
        if possible_conflict and step.kind == "review" then
            for _, model in ipairs(models_of(step)) do
                if includes_model(authors_lo, authors_hi, masks, model) then
                    return self_review_witness(state, model), "self_review", state, model
                end
            end
        end
        if separate_families and step.kind == "review" then
            for _, model in ipairs(models_of(step)) do
                if includes_family(fam_lo, fam_hi, fam_masks, model) then
                    local family = model_family(model)
                    return same_family_witness(state, model, family), "same_family", state, model, family
                end
            end
        end
        if graph.version == 3 and step.exit == "approved" and not approved then
            return unapproved_exit_witness(state, step), "unapproved_exit", state
        end
        seen[key] = true
        queue[#queue + 1] = state
        mark_reached(step.id)
        return nil
    end

    local function next_rounds(rounds, move)
        local round = move.round
        if not round.changed then return rounds end
        local slot = round_index[round.round_edge.id]
        return rounds:sub(1, slot - 1) .. string.char(rounds:byte(slot) + 1) .. rounds:sub(slot + 1)
    end

    local function take_move(state, move)
        if move.blocked then
            return move.error, "missing_grade", {
                kind = "missing_grade", grade = move.grade, error = move.error, steps = witness_steps(state),
            }
        end
        local next_approved = state.approved == true
        if state.step.kind == "review" and move.edge.outcome ~= "always" then
            next_approved = move.edge.outcome == "pass"
        end
        local err, kind, wstate, reviewer, family = enqueue(steps[move.edge.to], state.authors_lo, state.authors_hi,
            move.route_grade, next_rounds(state.rounds, move), state, move.edge, move.round.exhausted_on,
            move.matched_grade, move.effective_grade, next_approved, state.review_rounds,
            state.fam_lo, state.fam_hi, move.round.exhausted_scope)
        if err then
            if policy_violation(kind) then
                return err, kind, make_witness(kind, err, wstate, reviewer, family)
            end
            return err, kind
        end
    end

    local function eval_route(state, route, outcome)
        local moves = route_moves(route, outgoing[state.step.id], state.step, state.grade,
            function(selector) return includes_model(state.authors_lo, state.authors_hi, masks, selector) end,
            function(edge)
                local slot = round_index[edge.id]
                return if slot then state.rounds:byte(slot) else 0
            end,
            outcome, graph.maxReviewRounds, state.review_rounds, graph.reviewExhaustedTo)
        for _, move in ipairs(moves) do
            local err, kind, witness = take_move(state, move)
            if err then return err, kind, witness end
        end
    end

    local function entry_authors_set(lo, hi)
        local set = {}
        for identity, mask in pairs(masks) do
            local bits = if mask.hi then hi else lo
            if bit32.band(bits, mask.bit) ~= 0 then set[identity] = true end
        end
        return set
    end
    local function entry_families_set(lo, hi)
        local set = {}
        for family, mask in pairs(fam_masks) do
            local bits = if mask.hi then hi else lo
            if bit32.band(bits, mask.bit) ~= 0 then set[family] = true end
        end
        return set
    end
    local function expand_group(state, g)
        local entry_authors = entry_authors_set(state.authors_lo, state.authors_hi)
        local entry_families = entry_families_set(state.fam_lo or 0, state.fam_hi or 0)
        local merged_authors_set, merged_families_set = copy_map(entry_authors), copy_map(entry_families)
        local merged_grade = state.grade
        local sum_review = 0
        local has_branch_author = false
        local trace_branches = {}
        local base_review = state.review_rounds or 0
        for _, branch in ipairs(g.branches) do
            local base_authors, base_families = copy_map(entry_authors), copy_map(entry_families)
            local profile = scan_branch(graph, steps, outgoing, branch, {
                base = {
                    authors = base_authors, families = base_families, grade = state.grade,
                    rounds = {}, review_rounds = base_review, parent = state,
                },
                review_limit = graph.maxReviewRounds, review_exhausted_to = graph.reviewExhaustedTo,
                separate_authors = graph.separateAuthors, separate_families = separate_families,
                check_conflicts = true, author_variant = "both", state_limit = state_limit,
                group_id = g.id, branch_id = branch.id,
            })
            if profile.err then
                local witness
                if policy_violation(profile.kind) then
                    witness = make_witness(profile.kind, profile.err, profile.state, profile.reviewer, profile.family)
                elseif profile.kind == "missing_grade" then
                    witness = {
                        kind = "missing_grade", grade = profile.witness_grade, error = profile.err,
                        steps = witness_steps(profile.state),
                    }
                end
                return profile.err, profile.kind, witness
            end
            for sid in pairs(profile.reached) do mark_reached(sid) end
            for sid in pairs(profile.external_reached) do mark_reached(sid) end
            for identity in pairs(profile.authors) do merged_authors_set[identity] = true end
            for family in pairs(profile.families) do merged_families_set[family] = true end
            merged_grade = raise_grade(merged_grade, profile.max_grade)
            local additional = profile.max_review_rounds - base_review
            sum_review += additional
            if profile.has_author then has_branch_author = true end
            trace_branches[#trace_branches + 1] = {
                id = branch.id, start_step = branch.steps[1], steps = copy_list(branch.steps),
                review_rounds = additional, status = "ok",
            }
        end
        local merged_lo, merged_hi = state.authors_lo, state.authors_hi
        for identity in pairs(merged_authors_set) do
            local mask = masks[identity]
            if mask then
                if mask.hi then merged_hi = bit32.bor(merged_hi, mask.bit)
                else merged_lo = bit32.bor(merged_lo, mask.bit) end
            end
        end
        local merged_fam_lo, merged_fam_hi = state.fam_lo or 0, state.fam_hi or 0
        if separate_families then
            for family in pairs(merged_families_set) do
                local fmask = fam_masks[family]
                if fmask then
                    if fmask.hi then merged_fam_hi = bit32.bor(merged_fam_hi, fmask.bit)
                    else merged_fam_lo = bit32.bor(merged_fam_lo, fmask.bit) end
                end
            end
        end
        local merged_review_rounds = base_review + sum_review
        local merged_approved = if has_branch_author then false else state.approved == true
        local trace = { id = g.id, branches = trace_branches }
        local join_step = steps[g.join]
        if graph.maxReviewRounds ~= nil and merged_review_rounds > graph.maxReviewRounds then
            local synthetic = {
                step = join_step, authors_lo = merged_lo, authors_hi = merged_hi, grade = merged_grade,
                rounds = state.rounds, parent = state, edge = nil, approved = merged_approved,
                review_rounds = merged_review_rounds, fam_lo = merged_fam_lo, fam_hi = merged_fam_hi,
                group_trace = trace,
            }
            local err = review_limit_witness(synthetic, graph.maxReviewRounds)
            return err, "review_limit", make_witness("review_limit", err, synthetic)
        end
        if g.onIncompleteTo then
            mark_reached(g.onIncompleteTo)
        elseif join_step.exit == "approved" then
            local first_req
            for i, branch in ipairs(g.branches) do
                if branch.required ~= false then first_req = i break end
            end
            if first_req ~= nil then
                local missing_rows = {}
                for i, br in ipairs(trace_branches) do
                    local copy = table.clone(br)
                    if i == first_req then copy.status = "missing" end
                    missing_rows[i] = copy
                end
                local synthetic = {
                    step = join_step, authors_lo = merged_lo, authors_hi = merged_hi, grade = merged_grade,
                    rounds = state.rounds, parent = state, edge = nil, approved = false,
                    review_rounds = merged_review_rounds, fam_lo = merged_fam_lo, fam_hi = merged_fam_hi,
                    group_trace = { id = g.id, branches = missing_rows },
                }
                local err = "Unapproved exit: Group " .. tostring(g.id)
                    .. " cannot approve synthesis without onIncompleteTo: a missing required branch cannot reach an approved exit."
                return err, "unapproved_exit", make_witness("unapproved_exit", err, synthetic)
            end
        end
        local join_err, join_kind, join_state, join_reviewer, join_family = enqueue(join_step, merged_lo, merged_hi,
            merged_grade, state.rounds, state, nil, nil, nil, nil, merged_approved, merged_review_rounds,
            merged_fam_lo, merged_fam_hi, nil, trace)
        if join_err then
            if policy_violation(join_kind) then
                return join_err, join_kind, make_witness(join_kind, join_err, join_state, join_reviewer, join_family)
            end
            return join_err, join_kind, join_state
        end
        return nil
    end

    local entry_err, entry_kind, entry_state, entry_reviewer, entry_family = enqueue(steps[graph.entry], 0, 0, nil,
        string.rep("\0", count), nil, nil, nil, nil, nil, false, 0, 0, 0, nil, nil)
    if entry_err then
        local witness
        if policy_violation(entry_kind) then
            witness = make_witness(entry_kind, entry_err, entry_state, entry_reviewer, entry_family)
        end
        return result(if entry_kind == "incomplete" then "incomplete" else "invalid", entry_err,
            { states_visited = #queue, reached = reached, witness = witness, verdict = error_verdict(entry_kind) })
    end
    local head = 1
    while head <= #queue do
        if not walk_all and reached_count == #graph.steps then break end
        local state = queue[head]
        local entry_group = group_maps.by_entry[state.step.id]
        if entry_group then
            local err, kind, witness = expand_group(state, entry_group)
            if err then
                return result(if kind == "incomplete" then "incomplete" else "invalid", err,
                    { states_visited = #queue, reached = reached, witness = witness, verdict = error_verdict(kind) })
            end
        else
            local group = outgoing[state.step.id]
            if group then
                local err, kind, witness
                if group.always then
                    err, kind, witness = eval_route(state, group.always, "always")
                else
                    err, kind, witness = eval_route(state, group.pass, "pass")
                    if not err then err, kind, witness = eval_route(state, group.fail, "fail") end
                end
                if err then
                    return result(if kind == "incomplete" then "incomplete" else "invalid", err,
                        { states_visited = #queue, reached = reached, witness = witness, verdict = error_verdict(kind) })
                end
            end
        end
        head += 1
    end
    for _, step in ipairs(graph.steps) do
        if reached[step.id] then continue end
        local linked = false
        for _, edge in ipairs(graph.edges) do linked = linked or edge.to == step.id end
        return result("invalid", "Step " .. step.title .. " can't be reached: " .. (if linked
            then "no path from the start meets the conditions of the links to it."
            else "no link leads to it. Set another step's link to go there."),
            { states_visited = #queue, reached = reached })
    end
    return result("valid", nil, { states_visited = #queue, reached = reached })
end

function workflow.validate(graph)
    return workflow.analyze(graph).error
end

local function step_view(step)
    return { id = step.id, title = step.title, kind = step.kind }
end

local function copy_model(model)
    if not model then return nil end
    return { selector = model.selector, effort = model.effort, harness = model.harness, backup_used = model.backup_used == true }
end

local function chosen_model(step, use_backup)
    if not step.model then
        if use_backup then return nil, "The step " .. step.title .. " has no backup model." end
        return nil
    end
    local source = if use_backup then step.model.backup else step.model
    if not source then return nil, "The step " .. step.title .. " has no backup model." end
    return { selector = source.selector, effort = source.effort, harness = source.harness, backup_used = use_backup == true }
end

local function add_hypothesis(list, label)
    if not table.find(list, label) then list[#list + 1] = label end
end

local function authors_key(authors)
    local ids = {}
    for id in pairs(authors) do ids[#ids + 1] = id end
    table.sort(ids)
    return json.encode(ids)
end

local function families_key(families)
    local names = {}
    for family in pairs(families or {}) do names[#names + 1] = family end
    table.sort(names)
    return table.concat(names, ",")
end

local function semantic_key(step_id, authors, grade, rounds, model, bounded_ids, suffix)
    local round_parts = {}
    for _, id in ipairs(bounded_ids) do
        local row = rounds[id]
        round_parts[#round_parts + 1] = id .. "=" .. tostring(row and row.used or 0)
    end
    local model_id = if model then model_identity(model.selector) else ""
    return table.concat({
        json.encode(step_id),
        authors_key(authors),
        json.encode(grade or ""),
        table.concat(round_parts, ","),
        json.encode(model_id),
        if model and model.backup_used then "1" else "0",
    }, "|") .. (suffix or "")
end

local function sim_policy_suffix(graph, approved, review_used, families)
    local parts = {}
    if graph.version == 3 then
        parts[#parts + 1] = if approved then "a1" else "a0"
    end
    if graph.maxReviewRounds ~= nil then parts[#parts + 1] = "r" .. tostring(review_used or 0) end
    if graph.separateFamilies then parts[#parts + 1] = "f" .. families_key(families) end
    if #parts == 0 then return "" end
    return "|" .. table.concat(parts, "|")
end

function workflow.simulator(graph)
    if type(graph) ~= "table" then return nil, "This workflow version is not supported." end
    if graph.version == 1 then return nil, "Only version 2 workflows can be edited." end
    if graph.version ~= 2 and graph.version ~= 3 then
        return nil, "This workflow version is not supported."
    end
    local err, steps = validate_v2_shape(graph)
    if err then return nil, err end
    local outgoing, route_err = group_routes(graph)
    if route_err then return nil, route_err end
    local group_maps = build_group_maps(graph)
    local bounds_err = validate_bounds(graph, outgoing, group_maps)
    if bounds_err then return nil, bounds_err end

    local review_limit = graph.maxReviewRounds
    local separate_families = graph.separateFamilies == true
    local bounded_ids, limits = {}, {}
    for _, edge in ipairs(graph.edges) do
        if type(edge.maxRounds) == "number" then
            bounded_ids[#bounded_ids + 1] = edge.id
            limits[edge.id] = edge.maxRounds
        end
    end

    local function initial_rounds()
        local rounds = {}
        for _, id in ipairs(bounded_ids) do
            rounds[id] = { id = id, used = 0, limit = limits[id], remaining = limits[id] }
        end
        return rounds
    end

    local function copy_families(families)
        local copy = {}
        for family, value in pairs(families or {}) do copy[family] = value end
        return copy
    end

    local function review_rounds_state(used)
        if review_limit == nil then return nil end
        return { used = used, limit = review_limit, remaining = math.max(0, review_limit - used) }
    end

    local function copy_review_state(row)
        if not row then return nil end
        return { used = row.used, limit = row.limit, remaining = row.remaining }
    end

    local function branch_has_backup(branch)
        for _, sid in ipairs(branch.steps) do
            local s = steps[sid]
            if s and s.model and s.model.backup then return true end
        end
        return false
    end

    local function init_group(g)
        local branches, order = {}, {}
        for _, b in ipairs(g.branches) do
            order[#order + 1] = b.id
            branches[b.id] = {
                id = b.id, status = "pending", required = b.required ~= false,
                output = b.output, write_scope = b.writeScope,
                has_backup = branch_has_backup(b), use_backup = false,
                authors = {}, families = {}, grade = nil, review_rounds = 0,
                deliveries = 0, duplicate_ignored = false,
            }
        end
        return {
            id = g.id, entry = g.entry, join = g.join, on_incomplete_to = g.onIncompleteTo,
            exclusive = copy_list(g.exclusive or {}), order = order,
            arrival_order = {}, branches = branches,
        }
    end

    local function copy_group(group)
        if group == nil then return nil end
        local branches = {}
        for id, b in pairs(group.branches or {}) do
            branches[id] = {
                id = b.id, status = b.status, required = b.required ~= false, output = b.output,
                write_scope = b.write_scope, has_backup = b.has_backup == true, use_backup = b.use_backup == true,
                authors = copy_map(b.authors or {}), families = copy_families(b.families or {}),
                grade = b.grade, review_rounds = b.review_rounds or 0,
                deliveries = b.deliveries or 0, duplicate_ignored = b.duplicate_ignored == true,
            }
        end
        return {
            id = group.id, entry = group.entry, join = group.join, on_incomplete_to = group.on_incomplete_to,
            exclusive = copy_list(group.exclusive or {}), order = copy_list(group.order or {}),
            arrival_order = copy_list(group.arrival_order or {}), branches = branches,
        }
    end

    local function sim_branch_profile(g, branch, state, use_backup, check_conflicts)
        local base_review = if state.review_rounds then state.review_rounds.used else 0
        local profile = scan_branch(graph, steps, outgoing, branch, {
            base = {
                authors = copy_map(state.authors or {}),
                families = copy_families(state.author_families or {}),
                grade = state.grade, rounds = {}, review_rounds = base_review,
            },
            review_limit = review_limit, review_exhausted_to = graph.reviewExhaustedTo,
            separate_authors = graph.separateAuthors, separate_families = separate_families,
            check_conflicts = check_conflicts == true,
            author_variant = if use_backup then "backup" else "primary",
            state_limit = policy_state_limit, group_id = g.id, branch_id = branch.id,
        })
        if profile.err then
            return {
                authors = profile.authors or {}, families = profile.families or {},
                grade = profile.max_grade,
                review_rounds = math.max(0, (profile.max_review_rounds or base_review) - base_review),
                has_author = profile.has_author == true,
                conflict = {
                    kind = profile.kind, error = profile.err, reviewer = profile.reviewer,
                    family = profile.family, grade = profile.witness_grade,
                },
            }
        end
        if not profile.reached then
            local authors, families, grade, has_author, review_rounds = {}, {}, state.grade, false, 0
            for _, sid in ipairs(branch.steps) do
                local s = steps[sid]
                if s then
                    grade = raise_grade(grade, s.grade)
                    if s.kind == "author" and s.model then
                        has_author = true
                        local source = if use_backup and s.model.backup then s.model.backup else s.model
                        authors[model_identity(source.selector)] = true
                        local family = model_family(source.selector)
                        if family then families[family] = true end
                    elseif s.kind == "review" and review_limit ~= nil then
                        review_rounds += 1
                    end
                end
            end
            return {
                authors = authors, families = families, grade = grade,
                review_rounds = math.max(0, review_rounds - base_review), has_author = has_author,
            }
        end
        return {
            authors = profile.authors, families = profile.families, grade = profile.max_grade,
            review_rounds = math.max(0, profile.max_review_rounds - base_review),
            has_author = profile.has_author,
        }
    end

    local sim = {}

    function sim.initial(options)
        if options ~= nil and type(options) ~= "table" then return nil, "Options must be a table." end
        local opts = options or {}
        local grade = opts.grade
        if grade ~= nil and not table.find(grades, grade) then
            return nil, "Choose a complexity: easy, medium or hard."
        end
        local use_backup = opts.use_backup == true
        local step = steps[graph.entry]
        local model, model_err = chosen_model(step, use_backup)
        if model_err then return nil, model_err end
        local authors, author_families = {}, {}
        if step.kind == "author" and model then
            authors[model_identity(model.selector)] = true
            local family = model_family(model.selector)
            if family then author_families[family] = true end
        end
        local next_grade = raise_grade(grade, step.grade)
        local grade_raised_by_step = step.grade ~= nil and next_grade ~= grade
        local hypotheses = {}
        if use_backup then hypotheses[1] = "backup:" .. step.id end
        local rounds = initial_rounds()
        local approved = false
        local review_used = if step.kind == "review" then 1 else 0
        local review_rounds = review_rounds_state(review_used)
        local key = semantic_key(step.id, authors, next_grade, rounds, model, bounded_ids,
            sim_policy_suffix(graph, approved, review_used, author_families))
        local at_end = outgoing[step.id] == nil and group_maps.by_entry[step.id] == nil
        local family_unknown = separate_families and model ~= nil
            and (step.kind == "author" or step.kind == "review") and model_family(model.selector) == nil
        local unapproved = graph.version == 3 and step.exit == "approved" and not approved
            and group_maps.by_entry[step.id] == nil
        local stop_reason, error_text
        if family_unknown then
            stop_reason, error_text = "unverified_family", family_error(model.selector, step)
        elseif unapproved then
            stop_reason = "unapproved_exit"
        elseif at_end then
            stop_reason = "end"
        end
        return {
            step = step_view(step),
            model = copy_model(model),
            grade = next_grade,
            authors = authors,
            author_families = author_families,
            approved = approved,
            key = key,
            visited = { [key] = true },
            repeated = false,
            stop_reason = stop_reason,
            rounds = rounds,
            review_rounds = review_rounds,
            hypotheses = hypotheses,
            hypothetical = #hypotheses > 0,
            conflict = nil,
            error = error_text,
            reason = {
                step = step.id,
                model = copy_model(model),
                grade_raised_by_step = grade_raised_by_step,
                author_added = step.kind == "author" and model ~= nil,
                conflict = nil,
                ["end"] = at_end,
            },
        }
    end

    function sim.transitions(state)
        if type(state) ~= "table" then return {} end
        if type(state.authors) ~= "table" or type(state.rounds) ~= "table" then return {} end
        local reason = state.stop_reason
        if reason == "end" or reason == "missing_grade" or reason == "self_review" or reason == "same_family"
            or reason == "unapproved_exit" or reason == "review_limit" or reason == "unverified_family"
            or reason == "incomplete_join" or state.conflict ~= nil then return {} end
        local step = steps[state.step and state.step.id]
        if not step then return {} end
        if state.group ~= nil and type(state.group) == "table" then
            if type(state.group.branches) ~= "table" or type(state.group.order) ~= "table" then return {} end
            local group = state.group
            local g = group_maps.by_entry[group.entry] or group_maps.by_join[group.join]
            if not g then return {} end
            local transitions = {}
            local pending = false
            local specs = {}
            for _, b in ipairs(g.branches) do specs[b.id] = b end
            for _, bid in ipairs(group.order) do
                local branch = group.branches[bid]
                local spec = specs[bid]
                if branch and spec and branch.status == "pending" then
                    pending = true
                    local base_hyps = copy_list(state.hypotheses or {})
                    local primary = sim_branch_profile(g, spec, state, false, true)
                    local function add_branch(branch_status, use_backup, profile, hyps_in)
                        local hyps = copy_list(hyps_in or base_hyps)
                        local hypothetical = #hyps > 0
                        transitions[#transitions + 1] = {
                            outcome = "branch", action = "branch_complete",
                            group_id = g.id, branch_id = spec.id, branch_status = branch_status,
                            use_backup = use_backup, hypothetical = hypothetical,
                            hypotheses = hyps, blocked = false,
                            reason = {
                                outcome = "branch", action = "branch_complete",
                                group_id = g.id, from_step = step.id,
                                branch_id = spec.id, branch_status = branch_status,
                                output = spec.output, write_scope = spec.writeScope,
                                required = spec.required ~= false,
                                use_backup = use_backup, hypothetical = hypothetical,
                                hypotheses = copy_list(hyps),
                                authors = copy_map(profile.authors or {}),
                                families = copy_families(profile.families or {}),
                                grade = profile.grade,
                                review_rounds = profile.review_rounds or 0,
                                has_author = profile.has_author == true,
                                branch_conflict = if branch_status == "ok" then profile.conflict else nil,
                            },
                        }
                    end
                    add_branch("ok", false, primary)
                    if branch.has_backup then
                        local hyps = copy_list(base_hyps)
                        add_hypothesis(hyps, "backup:" .. spec.id)
                        add_branch("ok", true, sim_branch_profile(g, spec, state, true, true), hyps)
                    end
                    for _, status in ipairs({ "failed", "cancelled", "missing" }) do
                        local profile
                        if status == "failed" then
                            profile = primary
                        else
                            profile = { authors = {}, families = {}, grade = nil, review_rounds = 0, has_author = false }
                        end
                        add_branch(status, false, profile)
                    end
                end
            end
            if not pending then
                local join_step = steps[group.join]
                if join_step then
                    local variants = { false }
                    if join_step.model and join_step.model.backup then variants[2] = true end
                    local delivered, missing, statuses = {}, {}, {}
                    for _, bid in ipairs(group.order) do
                        local b = group.branches[bid]
                        if b then
                            statuses[bid] = b.status
                            if b.status == "ok" then delivered[#delivered + 1] = bid
                            elseif b.required ~= false then missing[#missing + 1] = bid end
                        end
                    end
                    for _, use_backup in ipairs(variants) do
                        local target_model = chosen_model(join_step, use_backup)
                        local hyps = copy_list(state.hypotheses or {})
                        if use_backup then add_hypothesis(hyps, "backup:" .. join_step.id) end
                        local hypothetical = #hyps > 0
                        transitions[#transitions + 1] = {
                            outcome = "group", action = "group_join", group_id = g.id,
                            to_step = group.join, use_backup = use_backup,
                            hypothetical = hypothetical, hypotheses = hyps, blocked = false,
                            reason = {
                                outcome = "group", action = "group_join",
                                group_id = g.id, from_step = step.id, to_step = group.join,
                                target_model = target_model, use_backup = use_backup,
                                hypothetical = hypothetical, hypotheses = copy_list(hyps),
                                delivered = copy_list(delivered),
                                incomplete_branches = if #missing > 0 then copy_list(missing) else nil,
                                order = copy_list(group.order),
                                branch_statuses = statuses,
                                exclusive = copy_list(group.exclusive or {}),
                            },
                        }
                    end
                end
            end
            return transitions
        end
        local entry_group = group_maps.by_entry[step.id]
        if entry_group then
            local hyps = copy_list(state.hypotheses or {})
            local hypothetical = #hyps > 0
            local branches, outputs = {}, {}
            for _, b in ipairs(entry_group.branches) do
                branches[#branches + 1] = {
                    id = b.id, steps = copy_list(b.steps), output = b.output,
                    write_scope = b.writeScope, required = b.required ~= false,
                }
                outputs[#outputs + 1] = b.id .. ":" .. tostring(b.output)
            end
            return {
                {
                    outcome = "group", action = "group_start", group_id = entry_group.id,
                    use_backup = false, hypothetical = hypothetical, hypotheses = hyps, blocked = false,
                    reason = {
                        outcome = "group", action = "group_start", group_id = entry_group.id,
                        group_title = entry_group.title, from_step = step.id,
                        entry = entry_group.entry, join = entry_group.join,
                        branches = branches, outputs = outputs,
                        exclusive = copy_list(entry_group.exclusive or {}),
                        on_incomplete_to = entry_group.onIncompleteTo,
                        hypothetical = hypothetical, hypotheses = copy_list(hyps),
                    },
                },
            }
        end
        local group = outgoing[step.id]
        if not group then return {} end
        local transitions = {}
        local function append_blocked(move, outcome, hyps)
            local hypothetical = #hyps > 0
            transitions[#transitions + 1] = {
                outcome = outcome,
                grade = move.grade,
                use_backup = false,
                hypothetical = hypothetical,
                hypotheses = hyps,
                blocked = true,
                stop_reason = "missing_grade",
                error = move.error,
                reason = {
                    outcome = outcome,
                    edge_id = nil,
                    exhausted_on = nil,
                    from_step = step.id,
                    to_step = nil,
                    grade_before = state.grade,
                    grade_after = state.grade,
                    matched_grade = nil,
                    jumped_grade = false,
                    legacy_rule = nil,
                    rounds = nil,
                    target_model = nil,
                    use_backup = false,
                    hypothetical = hypothetical,
                    hypotheses = copy_list(hyps),
                    will_repeat = false,
                    will_end = false,
                    blocked = true,
                    error = move.error,
                },
            }
        end
        local function append_move(move, outcome)
            if move.blocked then
                local hyps = copy_list(state.hypotheses or {})
                if move.hypothesis_grade then add_hypothesis(hyps, "grade:" .. move.hypothesis_grade) end
                append_blocked(move, outcome, hyps)
                return
            end
            local dest = steps[move.edge.to]
            local grade_after = raise_grade(move.route_grade, dest.grade)
            local base_hypotheses = copy_list(state.hypotheses or {})
            if move.hypothesis_grade then add_hypothesis(base_hypotheses, "grade:" .. move.hypothesis_grade) end
            local round = move.round
            local accounted = round.exhausted_on or round.edge
            local move_outcome = move.outcome or outcome
            local leave_approved = state.approved == true
            if step.kind == "review" and move.edge.outcome ~= "always" then
                leave_approved = move.edge.outcome == "pass"
            end
            local base_families = state.author_families or {}
            local base_review_used = if state.review_rounds then state.review_rounds.used else 0
            local variants = { false }
            if dest.model and dest.model.backup then variants[2] = true end
            for _, use_backup in ipairs(variants) do
                local target_model = chosen_model(dest, use_backup)
                local target_family = if target_model then model_family(target_model.selector) else nil
                local dest_authors = copy_map(state.authors)
                local dest_families = copy_families(base_families)
                if dest.kind == "author" and target_model then
                    dest_authors[model_identity(target_model.selector)] = true
                    if target_family then dest_families[target_family] = true end
                end
                local dest_approved = leave_approved
                if dest.kind == "author" then dest_approved = false end
                local dest_rounds = copy_rounds(state.rounds)
                if round.changed then
                    local id = round.round_edge.id
                    dest_rounds[id] = { id = id, used = round.used, limit = round.limit, remaining = round.remaining }
                end
                local dest_review_used = base_review_used + (if dest.kind == "review" then 1 else 0)
                local hyps = copy_list(base_hypotheses)
                if use_backup then add_hypothesis(hyps, "backup:" .. dest.id) end
                local hypothetical = #hyps > 0
                local round_reason = {
                    edge_id = accounted.id,
                    used = round.used,
                    limit = round.limit,
                    remaining = round.remaining,
                    unlimited = round.unlimited,
                    exhausted = round.exhausted,
                    exhausted_scope = round.exhausted_scope,
                }
                local next_key = semantic_key(dest.id, dest_authors, grade_after, dest_rounds, target_model,
                    bounded_ids, sim_policy_suffix(graph, dest_approved, dest_review_used, dest_families))
                local will_repeat = state.visited ~= nil and state.visited[next_key] == true
                local conflict = nil
                if graph.separateAuthors and dest.kind == "review" and target_model
                    and dest_authors[model_identity(target_model.selector)] then
                    conflict = target_model.selector
                elseif separate_families and dest.kind == "review" and target_model and target_family
                    and dest_families[target_family] then
                    conflict = target_model.selector
                end
                local family_unknown = separate_families and target_model ~= nil
                    and (dest.kind == "author" or dest.kind == "review") and target_family == nil
                local review_exceeded = review_limit ~= nil and dest_review_used > review_limit
                local unapproved = graph.version == 3 and dest.exit == "approved" and not dest_approved
                    and group_maps.by_entry[dest.id] == nil
                local will_end = not review_exceeded and conflict == nil and not family_unknown
                    and not unapproved and outgoing[dest.id] == nil and group_maps.by_entry[dest.id] == nil
                transitions[#transitions + 1] = {
                    outcome = move_outcome,
                    edge_outcome = move.edge.outcome,
                    edge_id = move.edge.id,
                    grade = move.effective_grade,
                    use_backup = use_backup,
                    hypothetical = hypothetical,
                    hypotheses = hyps,
                    blocked = false,
                    error = nil,
                    reason = {
                        outcome = move.edge.outcome,
                        edge_id = move.edge.id,
                        exhausted_on = round.exhausted_on and round.exhausted_on.id or nil,
                        exhausted_scope = round.exhausted_scope,
                        from_step = step.id,
                        to_step = dest.id,
                        grade_before = state.grade,
                        grade_after = grade_after,
                        matched_grade = move.matched_grade,
                        jumped_grade = move.matched_grade ~= nil and move.effective_grade ~= nil
                            and move.matched_grade ~= move.effective_grade,
                        legacy_rule = move.legacy_rule and {
                            when = move.legacy_rule.when,
                            author = move.legacy_rule.author,
                            matched = move.legacy_rule.matched,
                        } or nil,
                        rounds = round_reason,
                        target_model = target_model,
                        use_backup = use_backup,
                        hypothetical = hypothetical,
                        hypotheses = copy_list(hyps),
                        will_repeat = will_repeat,
                        will_end = will_end,
                        blocked = false,
                        error = nil,
                    },
                }
            end
        end

        local routes = if group.always then { { "always", group.always } }
            else { { "pass", group.pass }, { "fail", group.fail } }
        local base_review_used = if state.review_rounds then state.review_rounds.used else 0
        for _, item in ipairs(routes) do
            local outcome, route = item[1], item[2]
            local moves = route_moves(route, group, step, state.grade,
                function(selector) return state.authors[model_identity(selector)] == true end,
                function(edge)
                    local row = state.rounds[edge.id]
                    return if row then row.used else 0
                end,
                outcome, review_limit, base_review_used, graph.reviewExhaustedTo)
            for _, move in ipairs(moves) do append_move(move, outcome) end
        end
        return transitions
    end

    function sim.step(state, choice)
        if type(state) ~= "table" or type(state.visited) ~= "table" then return nil, "Invalid state." end
        if state.stop_reason == "end" then return nil, "The workflow has ended." end
        if state.stop_reason == "self_review" then return nil, "Self-review stops this path." end
        if state.stop_reason == "same_family" then return nil, "A same-family review stops this path." end
        if state.stop_reason == "unapproved_exit" then return nil, "An unapproved exit stops this path." end
        if state.stop_reason == "review_limit" then return nil, "The shared review limit stops this path." end
        if state.stop_reason == "unverified_family" then return nil, "The model family cannot be determined." end
        if state.stop_reason == "incomplete_join" then
            return nil, state.error or "The group cannot approve synthesis."
        end
        if state.conflict ~= nil then return nil, "Self-review stops this path." end
        if state.stop_reason == "missing_grade" then return nil, "A missing complexity stopped this path." end
        if type(choice) ~= "table" then return nil, "Choose a transition." end
        if choice.outcome == nil then return nil, "Choose an outcome." end
        if state.group ~= nil and type(state.group) == "table" and choice.outcome == "branch"
            and type(choice.branch_id) == "string" then
            local existing = type(state.group.branches) == "table" and state.group.branches[choice.branch_id] or nil
            if existing and existing.status ~= "pending" then
                local next_group = copy_group(state.group)
                local nb = next_group.branches[choice.branch_id]
                nb.deliveries = (nb.deliveries or 0) + 1
                nb.duplicate_ignored = true
                local current_step = steps[state.step.id]
                local reason = {
                    outcome = "branch", action = "branch_complete", group_id = state.group.id,
                    branch_id = choice.branch_id, branch_status = nb.status,
                    duplicate_ignored = true, use_backup = choice.use_backup == true,
                    hypothetical = state.hypothetical == true,
                    hypotheses = copy_list(state.hypotheses or {}),
                    deliveries = nb.deliveries,
                }
                return {
                    step = step_view(current_step), model = copy_model(state.model), grade = state.grade,
                    authors = copy_map(state.authors), author_families = copy_families(state.author_families),
                    approved = state.approved == true, key = state.key, visited = copy_map(state.visited),
                    repeated = state.repeated, stop_reason = state.stop_reason,
                    rounds = copy_rounds(state.rounds), review_rounds = copy_review_state(state.review_rounds),
                    hypotheses = copy_list(state.hypotheses or {}), hypothetical = state.hypothetical == true,
                    conflict = state.conflict, error = state.error, group = next_group, reason = reason,
                }, nil
            end
        end
        local transitions = sim.transitions(state)
        if #transitions == 0 then return nil, "No transitions are available." end
        local use_backup = choice.use_backup == true
        local candidates = {}
        for _, transition in ipairs(transitions) do
            local outcome_ok = transition.outcome == choice.outcome or transition.edge_outcome == choice.outcome
            if outcome_ok and transition.use_backup == use_backup
                and (choice.grade == nil or transition.grade == choice.grade)
                and (choice.edge_id == nil or transition.edge_id == choice.edge_id)
                and (choice.action == nil or transition.action == choice.action)
                and (choice.branch_id == nil or transition.branch_id == choice.branch_id)
                and (choice.branch_status == nil or transition.branch_status == choice.branch_status)
                and (type(choice.blocked) ~= "boolean" or transition.blocked == choice.blocked) then
                candidates[#candidates + 1] = transition
            end
        end
        local transition
        if #candidates == 1 then
            transition = candidates[1]
        elseif #candidates == 0 then
            return nil, "That transition is not available."
        elseif choice.grade == nil then
            return nil, "Choose a complexity: easy, medium or hard."
        else
            return nil, "That transition is ambiguous."
        end
        if transition.action == "group_start" then
            local current_step = steps[state.step.id]
            local g = group_maps.by_entry[state.step.id]
            local hyps = copy_list(transition.hypotheses or state.hypotheses or {})
            return {
                step = step_view(current_step), model = copy_model(state.model), grade = state.grade,
                authors = copy_map(state.authors), author_families = copy_families(state.author_families),
                approved = state.approved == true, key = state.key, visited = copy_map(state.visited),
                repeated = state.repeated, stop_reason = nil,
                rounds = copy_rounds(state.rounds), review_rounds = copy_review_state(state.review_rounds),
                hypotheses = hyps, hypothetical = #hyps > 0,
                conflict = nil, error = nil, group = init_group(g), reason = transition.reason,
            }, nil
        end
        if transition.action == "branch_complete" then
            local current_step = steps[state.step.id]
            local next_group = copy_group(state.group)
            local branch = next_group.branches[transition.branch_id]
            local reason = transition.reason
            branch.status = transition.branch_status or "ok"
            branch.use_backup = transition.use_backup == true
            branch.deliveries = 1
            branch.duplicate_ignored = false
            next_group.arrival_order[#next_group.arrival_order + 1] = branch.id
            branch.authors = copy_map(reason.authors or {})
            branch.families = copy_families(reason.families or {})
            branch.grade = reason.grade
            branch.review_rounds = reason.review_rounds or 0
            local hypotheses = copy_list(reason.hypotheses or state.hypotheses or {})
            local stop_reason, state_conflict, error_text
            local branch_conflict = if branch.status == "ok" then reason.branch_conflict else nil
            if branch_conflict then
                local kind = branch_conflict.kind
                if kind == "self_review" or kind == "same_family" or kind == "missing_grade"
                    or kind == "review_limit" then
                    stop_reason = kind
                    error_text = branch_conflict.error
                    if kind == "self_review" or kind == "same_family" then
                        state_conflict = branch_conflict.reviewer
                    end
                end
            end
            return {
                step = step_view(current_step), model = copy_model(state.model), grade = state.grade,
                authors = copy_map(state.authors), author_families = copy_families(state.author_families),
                approved = state.approved == true, key = state.key, visited = copy_map(state.visited),
                repeated = state.repeated, stop_reason = stop_reason,
                rounds = copy_rounds(state.rounds), review_rounds = copy_review_state(state.review_rounds),
                hypotheses = hypotheses, hypothetical = #hypotheses > 0,
                conflict = state_conflict, error = error_text, group = next_group, reason = reason,
            }, nil
        end
        if transition.action == "group_join" then
            local current_step = steps[state.step.id]
            local group = state.group
            local g = group_maps.by_entry[group.entry] or group_maps.by_join[group.join]
            local join_step = steps[group.join]
            local join_backup = transition.use_backup == true
            local target_model, model_err = chosen_model(join_step, join_backup)
            if model_err then return nil, model_err end
            local missing, delivered, statuses = {}, {}, {}
            for _, bid in ipairs(group.order) do
                local b = group.branches[bid]
                if b then
                    statuses[bid] = b.status
                    if b.status == "ok" then delivered[#delivered + 1] = bid
                    elseif b.required ~= false then missing[#missing + 1] = bid end
                end
            end
            local next_authors = copy_map(state.authors)
            local next_families = copy_families(state.author_families)
            local next_grade = state.grade
            local branch_review_total = 0
            local branch_has_author = false
            for _, bid in ipairs(group.order) do
                local b = group.branches[bid]
                if b and (b.status == "ok" or b.status == "failed") then
                    for identity in pairs(b.authors or {}) do next_authors[identity] = true end
                    for family in pairs(b.families or {}) do next_families[family] = true end
                    next_grade = raise_grade(next_grade, b.grade)
                    branch_review_total += (b.review_rounds or 0)
                    if next(b.authors or {}) ~= nil then branch_has_author = true end
                end
            end
            local base_review_used = if state.review_rounds then state.review_rounds.used else 0
            local total_review_used = base_review_used + branch_review_total
            local branch_backup_keys = {}
            for _, bid in ipairs(group.order) do branch_backup_keys["backup:" .. bid] = true end
            local hypotheses, seen_hypotheses = {}, {}
            for _, h in ipairs(state.hypotheses or {}) do
                if not branch_backup_keys[h] and not seen_hypotheses[h] then
                    hypotheses[#hypotheses + 1] = h
                    seen_hypotheses[h] = true
                end
            end
            for _, bid in ipairs(group.order) do
                local b = group.branches[bid]
                if b and b.use_backup then
                    local h = "backup:" .. bid
                    if not seen_hypotheses[h] then
                        hypotheses[#hypotheses + 1] = h
                        seen_hypotheses[h] = true
                    end
                end
            end
            local reason = transition.reason
            reason.delivered = copy_list(delivered)
            reason.order = copy_list(group.order)
            reason.branch_statuses = statuses
            reason.exclusive = copy_list(group.exclusive or {})
            if #missing > 0 and not g.onIncompleteTo then
                local error_text = "Group " .. tostring(g.id)
                    .. " cannot approve synthesis: missing required branch result (" .. table.concat(missing, ", ") .. ")."
                local next_grade_join = raise_grade(next_grade, join_step.grade)
                local next_key = semantic_key(join_step.id, next_authors, next_grade_join, copy_rounds(state.rounds),
                    target_model, bounded_ids, sim_policy_suffix(graph, false, total_review_used, next_families))
                local next_visited = copy_map(state.visited)
                local repeated = next_visited[next_key] == true
                next_visited[next_key] = true
                reason.outcome = "group"
                reason.action = "group_join"
                reason.group_id = g.id
                reason.from_step = current_step.id
                reason.to_step = join_step.id
                reason.target_model = target_model
                reason.use_backup = join_backup
                reason.hypothetical = #hypotheses > 0
                reason.hypotheses = copy_list(hypotheses)
                reason.grade_before = state.grade
                reason.grade_after = next_grade_join
                reason.incomplete_branches = copy_list(missing)
                reason.arrival_order = nil
                return {
                    step = step_view(join_step), model = copy_model(target_model), grade = next_grade_join,
                    authors = next_authors, author_families = next_families, approved = false,
                    key = next_key, visited = next_visited, repeated = repeated,
                    stop_reason = "incomplete_join",
                    rounds = copy_rounds(state.rounds), review_rounds = review_rounds_state(total_review_used),
                    hypotheses = hypotheses, hypothetical = #hypotheses > 0,
                    conflict = nil, error = error_text, reason = reason, group = nil,
                    delivered = copy_list(delivered),
                }, nil
            end
            if #missing > 0 then
                local dest = steps[g.onIncompleteTo]
                local dest_model = chosen_model(dest, false)
                local next_grade_dest = raise_grade(next_grade, dest.grade)
                local next_review_used = total_review_used + (if dest.kind == "review" then 1 else 0)
                local next_key = semantic_key(dest.id, next_authors, next_grade_dest, copy_rounds(state.rounds),
                    dest_model, bounded_ids, sim_policy_suffix(graph, false, next_review_used, next_families))
                local next_visited = copy_map(state.visited)
                local repeated = next_visited[next_key] == true
                next_visited[next_key] = true
                local at_end = outgoing[dest.id] == nil and group_maps.by_entry[dest.id] == nil
                reason.outcome = "group"
                reason.action = "group_join"
                reason.group_id = g.id
                reason.from_step = current_step.id
                reason.to_step = dest.id
                reason.target_model = dest_model
                reason.use_backup = false
                reason.hypothetical = #hypotheses > 0
                reason.hypotheses = copy_list(hypotheses)
                reason.grade_before = state.grade
                reason.grade_after = next_grade_dest
                reason.incomplete_branches = copy_list(missing)
                reason.arrival_order = nil
                return {
                    step = step_view(dest), model = copy_model(dest_model), grade = next_grade_dest,
                    authors = next_authors, author_families = next_families, approved = false,
                    key = next_key, visited = next_visited, repeated = repeated,
                    stop_reason = if at_end then "end" else nil,
                    rounds = copy_rounds(state.rounds), review_rounds = review_rounds_state(total_review_used),
                    hypotheses = hypotheses, hypothetical = #hypotheses > 0,
                    conflict = nil, error = nil, reason = reason, group = nil,
                    delivered = copy_list(delivered),
                }, nil
            end
            if join_backup then add_hypothesis(hypotheses, "backup:" .. join_step.id) end
            local next_grade_join = raise_grade(next_grade, join_step.grade)
            local next_approved = state.approved == true
            if branch_has_author then next_approved = false end
            if join_step.kind == "author" then next_approved = false end
            if join_step.kind == "author" and target_model then
                next_authors[model_identity(target_model.selector)] = true
                local family = model_family(target_model.selector)
                if family then next_families[family] = true end
            end
            local next_review_used = total_review_used + (if join_step.kind == "review" then 1 else 0)
            local next_rounds = copy_rounds(state.rounds)
            local next_key = semantic_key(join_step.id, next_authors, next_grade_join, next_rounds, target_model,
                bounded_ids, sim_policy_suffix(graph, next_approved, next_review_used, next_families))
            local repeated = state.visited[next_key] == true
            local next_visited = copy_map(state.visited)
            next_visited[next_key] = true
            local target_family = if target_model then model_family(target_model.selector) else nil
            local conflict, self_review_conflict = nil, false
            if graph.separateAuthors and join_step.kind == "review" and target_model
                and next_authors[model_identity(target_model.selector)] then
                conflict, self_review_conflict = target_model.selector, true
            elseif separate_families and join_step.kind == "review" and target_model and target_family
                and next_families[target_family] then
                conflict = target_model.selector
            end
            local family_unknown = separate_families and target_model ~= nil
                and (join_step.kind == "author" or join_step.kind == "review") and target_family == nil
            local review_exceeded = review_limit ~= nil and next_review_used > review_limit
            local unapproved = graph.version == 3 and join_step.exit == "approved" and not next_approved
                and group_maps.by_entry[join_step.id] == nil
            local at_end = outgoing[join_step.id] == nil and group_maps.by_entry[join_step.id] == nil
            local stop_reason, error_text
            if review_exceeded then
                stop_reason = "review_limit"
            elseif conflict ~= nil then
                stop_reason = if self_review_conflict then "self_review" else "same_family"
            elseif family_unknown then
                stop_reason, error_text = "unverified_family", family_error(target_model.selector, join_step)
            elseif unapproved then
                stop_reason = "unapproved_exit"
            elseif at_end then
                stop_reason = "end"
            elseif repeated then
                stop_reason = "repeated_state"
            end
            local state_conflict = if stop_reason == "self_review" or stop_reason == "same_family" then conflict else nil
            reason.outcome = "group"
            reason.action = "group_join"
            reason.group_id = g.id
            reason.from_step = current_step.id
            reason.to_step = join_step.id
            reason.target_model = target_model
            reason.use_backup = join_backup
            reason.hypothetical = #hypotheses > 0
            reason.hypotheses = copy_list(hypotheses)
            reason.grade_before = state.grade
            reason.grade_after = next_grade_join
            reason.incomplete_branches = nil
            reason.arrival_order = nil
            return {
                step = step_view(join_step), model = copy_model(target_model), grade = next_grade_join,
                authors = next_authors, author_families = next_families, approved = next_approved,
                key = next_key, visited = next_visited, repeated = repeated, stop_reason = stop_reason,
                rounds = next_rounds, review_rounds = review_rounds_state(next_review_used),
                hypotheses = hypotheses, hypothetical = #hypotheses > 0,
                conflict = state_conflict, error = error_text, reason = reason, group = nil,
                delivered = copy_list(delivered),
            }, nil
        end
        if transition.blocked then
            return {
                step = step_view(steps[state.step.id]),
                model = copy_model(state.model),
                grade = state.grade,
                authors = copy_map(state.authors),
                author_families = copy_families(state.author_families),
                approved = state.approved == true,
                key = state.key,
                visited = copy_map(state.visited),
                repeated = state.repeated,
                stop_reason = "missing_grade",
                rounds = copy_rounds(state.rounds),
                review_rounds = if state.review_rounds then {
                    used = state.review_rounds.used, limit = state.review_rounds.limit,
                    remaining = state.review_rounds.remaining,
                } else nil,
                hypotheses = copy_list(transition.reason.hypotheses),
                hypothetical = #transition.reason.hypotheses > 0,
                conflict = state.conflict,
                error = transition.error,
                reason = transition.reason,
            }, nil
        end
        local reason = transition.reason
        local current_step = steps[state.step.id]
        local dest = steps[reason.to_step]
        local next_model = copy_model(reason.target_model)
        local next_authors = copy_map(state.authors)
        local next_families = copy_families(state.author_families)
        local next_family = if next_model then model_family(next_model.selector) else nil
        if dest.kind == "author" and next_model then
            next_authors[model_identity(next_model.selector)] = true
            if next_family then next_families[next_family] = true end
        end
        local leave_outcome = reason.outcome or transition.outcome
        local next_approved = state.approved == true
        if current_step and current_step.kind == "review" and leave_outcome ~= "always" then
            next_approved = leave_outcome == "pass"
        end
        if dest.kind == "author" then next_approved = false end
        local next_grade = reason.grade_after
        local next_rounds = copy_rounds(state.rounds)
        local round = reason.rounds
        if round and round.limit ~= nil and not round.unlimited and not round.exhausted then
            local id = round.edge_id
            next_rounds[id] = { id = id, used = round.used, limit = round.limit, remaining = round.remaining }
        end
        local next_review_used = (if state.review_rounds then state.review_rounds.used else 0)
            + (if dest.kind == "review" then 1 else 0)
        local next_review_rounds = review_rounds_state(next_review_used)
        local next_key = semantic_key(dest.id, next_authors, next_grade, next_rounds, next_model, bounded_ids,
            sim_policy_suffix(graph, next_approved, next_review_used, next_families))
        local repeated = state.visited[next_key] == true
        local next_visited = copy_map(state.visited)
        next_visited[next_key] = true
        local hypotheses = copy_list(reason.hypotheses)
        local conflict = nil
        local self_review_conflict = false
        if graph.separateAuthors and dest.kind == "review" and next_model
            and next_authors[model_identity(next_model.selector)] then
            conflict, self_review_conflict = next_model.selector, true
        elseif separate_families and dest.kind == "review" and next_model and next_family
            and next_families[next_family] then
            conflict = next_model.selector
        end
        local family_unknown = separate_families and next_model ~= nil
            and (dest.kind == "author" or dest.kind == "review") and next_family == nil
        local review_exceeded = review_limit ~= nil and next_review_used > review_limit
        local unapproved = graph.version == 3 and dest.exit == "approved" and not next_approved
            and group_maps.by_entry[dest.id] == nil
        local at_end = outgoing[dest.id] == nil and group_maps.by_entry[dest.id] == nil
        local stop_reason, error_text
        if review_exceeded then
            stop_reason = "review_limit"
        elseif conflict ~= nil then
            stop_reason = if self_review_conflict then "self_review" else "same_family"
        elseif family_unknown then
            stop_reason, error_text = "unverified_family", family_error(next_model.selector, dest)
        elseif unapproved then
            stop_reason = "unapproved_exit"
        elseif at_end then
            stop_reason = "end"
        elseif repeated then
            stop_reason = "repeated_state"
        end
        local state_conflict = if stop_reason == "self_review" or stop_reason == "same_family" then conflict else nil
        return {
            step = step_view(dest),
            model = next_model,
            grade = next_grade,
            authors = next_authors,
            author_families = next_families,
            approved = next_approved,
            key = next_key,
            visited = next_visited,
            repeated = repeated,
            stop_reason = stop_reason,
            rounds = next_rounds,
            review_rounds = next_review_rounds,
            hypotheses = hypotheses,
            hypothetical = #hypotheses > 0,
            conflict = state_conflict,
            error = error_text,
            reason = reason,
        }, nil
    end

    return sim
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
    if type(graph) ~= "table" or (graph.version ~= 2 and graph.version ~= 3) then
        return nil, "Only version 2 or 3 workflows are supported."
    end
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
    elseif graph.version == 2 or graph.version == 3 then
        err = v2_error(graph)
    else
        err = "This workflow version is not supported."
    end
    if err then return nil, err end
    return graph, nil, block
end

return workflow
