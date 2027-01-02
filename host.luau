local tern = require("tern")
local workflow = require("./workflow")
local storage = require("./storage")
local editor = require("./editor")
local templates = require("./templates")
local experiment = require("./experiment")
local results = require("./results")
local carly = require("./carly-host")

local requests = {}
local serial = 0

local function is_snapshot(state)
    return state.checkout ~= nil and state.checkout.snapshot ~= nil
end

local function in_work_mode(state)
    return state.edit ~= nil or state.import ~= nil or state.preview ~= nil
end
local function active_graph(state)
    if state.edit then return state.edit.graph, "edit", state.edit.revision end
    if state.skill and state.skill.graph then return state.skill.graph, "saved", 0 end
    return nil
end

local function selected(state, op, slug)
    return {
        op = op,
        path = state.checkout.path,
        identity = state.checkout.identity,
        snapshot = state.checkout.snapshot,
        slug = slug,
    }
end

local function run(state, cx, request, apply)
    state.busy, state.error, state.notice = true, nil, nil
    storage(request, function(result, err)
        state.busy, state.error = false, err
        if not err then apply(result) end
        cx:render()
    end)
end

-- A confirmation leaves by itself; errors stay until the next action.
local longest_notice = 12000
local function arm_notice(state, cx)
    if not state.notice then return end
    -- Tern's clock starts again with its daemon, so a restored time can be far ahead.
    local remaining = math.min((state.notice_until or 0) - math.floor(tern.now()), longest_notice)
    if remaining <= 0 then
        state.notice, state.notice_until = nil, nil
        return
    end
    local id = (state.notice_id or 0) + 1
    state.notice_id = id
    tern.timer(remaining, function()
        if state.unmounted or state.notice_id ~= id or not state.notice then return end
        state.notice, state.notice_until = nil, nil
        cx:render()
    end)
end

local function notify(state, cx, text, ms)
    state.notice, state.notice_until = text, math.floor(tern.now()) + ms
    arm_notice(state, cx)
end

local function fetch_models(state, cx, force)
    if state.models_loading then return end
    if not force and state.models and state.models.loaded then return end
    state.models_loading = true
    storage({ op = "models" }, function(result, err)
        if state.unmounted then return end
        state.models_loading = false
        if err then
            state.models = {
                loaded = false,
                items = if state.models then state.models.items else {},
                error = err,
            }
        else
            state.models = {
                loaded = true,
                items = if result and type(result.models) == "table" then result.models else {},
                notes = result and result.notes,
            }
        end
        cx:render()
    end)
end

local function close_pickers(state)
    state.picker_open, state.sources_open, state.skill_query = false, false, ""
end

-- Leave whatever is open; the checkout itself stays.
local function reset_document(state)
    carly.clear(state)
    close_pickers(state)
    state.edit, state.preview, state.skill, state.source, state.import, state.inspect = nil, nil, nil, nil, nil, nil
    state.pull = nil
    state.sim = nil
    state.error, state.notice = nil, nil
    state.experiment, state.experiment_status, state.experiment_gen = nil, nil, 0
    state.results_report = nil
    state.view, state.carly_open = "flow", false
end

local function experiment_slug(state)
    local raw = if state.edit then state.edit.slug else if state.skill then state.skill.slug else nil
    if type(raw) == "string" then
        local slug = raw:match("^%s*(.-)%s*$")
        if workflow.valid_slug(slug) then return slug end
    end
    return "synthetic-experiment"
end

local function tag_experiment(draft)
    if type(draft) ~= "table" then return draft end
    if type(draft.alternatives) == "table" then tern.json.array(draft.alternatives) end
    if type(draft.tasks) == "table" then tern.json.array(draft.tasks) end
    if type(draft.checks) == "table" then tern.json.array(draft.checks) end
    if type(draft.exclusions) == "table" then tern.json.array(draft.exclusions) end
    return draft
end

local function parse_number(value)
    local n = tonumber(value)
    if n ~= nil and n == n and n ~= math.huge and n ~= -math.huge then
        if n == 0 then n = 0 end
        return n
    end
    return value
end

local function ensure_experiment(state)
    if type(state.experiment) ~= "table" then
        state.experiment = experiment.default(experiment_slug(state))
    end
    state.experiment_gen = state.experiment_gen or 0
    return tag_experiment(state.experiment)
end

local function experiment_edited(state, structural)
    state.error, state.notice, state.experiment_status = nil, nil, nil
    if structural then state.experiment_gen = (state.experiment_gen or 0) + 1 end
end

local experiment_number_fields = {
    ["exp-policy-minPassDelta"] = { "promotion", "minPassDelta" },
    ["exp-policy-maxRegression"] = { "promotion", "maxRegression" },
    ["exp-policy-minCompletedRate"] = { "promotion", "minCompletedRate" },
    ["exp-policy-maxCostUsd"] = { "budget", "maxCostUsd" },
    ["exp-policy-maxTokens"] = { "budget", "maxTokens" },
    ["exp-policy-maxWallMinutes"] = { "budget", "maxWallMinutes" },
    ["exp-policy-minSamplesPerVariant"] = { "inconclusive", "minSamplesPerVariant" },
    ["exp-policy-maxTieRate"] = { "inconclusive", "maxTieRate" },
    ["exp-policy-minEffectSize"] = { "inconclusive", "minEffectSize" },
}

local experiment_variant_fields = {
    id = true, label = true, model = true, effort = true, harness = true,
    workflowRef = true, instructionsRef = true, policyRef = true,
}

local function next_experiment_id(existing, prefix, start)
    local used = {}
    for _, item in ipairs(existing) do
        if type(item) == "table" and item.id ~= nil then used[item.id] = true end
    end
    local n = start or (#existing + 1)
    while used[prefix .. tostring(n)] do n += 1 end
    return prefix .. tostring(n), n
end

local function add_experiment_alternative(state, draft)
    local baseline = draft.baseline or {}
    local id, n = next_experiment_id(draft.alternatives, "alternative-", #draft.alternatives + 1)
    if baseline.id == id then
        id, n = next_experiment_id(draft.alternatives, "alternative-", n + 1)
    end
    local alt = {
        id = id,
        label = "Alternative " .. tostring(n),
        model = baseline.model,
        effort = baseline.effort,
        harness = baseline.harness,
        workflowRef = baseline.workflowRef,
        instructionsRef = baseline.instructionsRef,
        policyRef = baseline.policyRef,
    }
    local factor = draft.factor
    if factor == "model" then
        alt.model = "synthetic/model-alt" .. tostring(n)
    elseif factor == "effort" then
        alt.effort = if baseline.effort == "medium" then "high" else "medium"
    elseif factor == "workflow" then
        alt.workflowRef = "workflows/alternative-" .. tostring(n)
    elseif factor == "policy" then
        alt.policyRef = "policies/alternative-" .. tostring(n) .. ".md"
    else
        alt.instructionsRef = "instructions/alternative-" .. tostring(n) .. ".md"
    end
    table.insert(draft.alternatives, alt)
end

local function bind_checkout(state, checkout)
    reset_document(state)
    state.sources = nil
    state.checkout = checkout
    state.path = checkout.path
    state.path_gen += 1
end

local function add_slug(list, slug)
    if table.find(list, slug) then return end
    table.insert(list, slug)
    table.sort(list)
end

local function tag_graph(graph)
    if type(graph) ~= "table" then return end
    if type(graph.steps) == "table" then tern.json.array(graph.steps) end
    if type(graph.edges) == "table" then tern.json.array(graph.edges) end
    if type(graph.groups) == "table" then
        tern.json.array(graph.groups)
        for _, group in ipairs(graph.groups) do
            if type(group) ~= "table" then continue end
            if type(group.exclusive) == "table" then tern.json.array(group.exclusive) end
            if type(group.branches) == "table" then
                tern.json.array(group.branches)
                for _, branch in ipairs(group.branches) do
                    if type(branch) == "table" and type(branch.steps) == "table" then
                        tern.json.array(branch.steps)
                    end
                end
            end
        end
    end
end

-- Replace the whole draft with a starting point. Details typed by hand stay.
local function start_from(state, template)
    local old = state.edit
    local before = templates.by_id(old.template)
    local graph = template.graph()
    tag_graph(graph)
    if old.graph.title ~= before.graph().title then graph.title = old.graph.title end
    local draft = editor.new(graph, if old.slug == before.slug then template.slug else old.slug, {
        create = true, carly_brief = old.carly_brief,
        description = if old.description == before.description then template.description else old.description,
    })
    draft.template, draft.revision, draft.gen = template.id, old.revision + 1, old.gen + 1
    state.edit = draft
end

local function has_id(graph, id)
    for _, items in ipairs({ graph.steps, graph.edges }) do
        for _, item in ipairs(items) do
            if item.id == id then return true end
        end
    end
    return false
end

-- pull: what to ask about a pull request once the file is open; only after a save.
local function open_skill(state, cx, slug, pull)
    reset_document(state)
    run(state, cx, selected(state, "read", slug), function(result)
        local graph, err, block = workflow.parse(result.markdown)
        -- Version 1 files show in the same flowchart; only a save rewrites them.
        if graph then graph = workflow.upgrade(graph) end
        state.saving = nil
        state.skill = { slug = slug, graph = graph, raw = if graph then nil else result.markdown, invalid = err }
        if not is_snapshot(state) and result.revision then
            local span = block or (not err and workflow.valid_slug(slug) and workflow.insertion(result.markdown))
            if span then state.source = { revision = result.revision, block = span } end
        end
        if result.proposable then state.pull = pull end
    end)
end

-- before: the revision that the save replaced; nil for a new workflow.
local function saved_as(state, cx, slug, before)
    add_slug(state.checkout.skills, slug)
    add_slug(state.checkout.workflow_slugs, slug)
    open_skill(state, cx, slug, { before = before })
    notify(state, cx, "Saved " .. slug, 5000)
end

-- A save in the plugin's own folder makes Tern reload Panoptes, perhaps before the reply: the file tells.
local function resume_save(state, cx, saving)
    state.busy = true
    storage(selected(state, "read", saving.slug), function(result, err)
        state.busy = false
        local function plain(text) return (text:gsub("\r\n", "\n")) end
        if not err and plain(result.markdown):find(plain(saving.markdown), 1, true) then
            saved_as(state, cx, saving.slug, saving.before)
        else
            state.saving = nil
            state.error = "Panoptes reloaded before the save finished. Check the changes and save again."
        end
        cx:render()
    end)
end

local function is_new_workflow(state)
    return state.edit.create
end

local function change(state, op, markdown, span)
    if is_new_workflow(state) then
        local request = selected(state, op, state.edit.slug:match("^%s*(.-)%s*$"))
        request.markdown = markdown
        return request
    end
    local request = selected(state, op, state.edit.slug)
    request.markdown, request.revision = markdown, state.source.revision
    request.offset, request.old, request.eol = span.offset, span.text, span.eol
    return request
end

local function serialize(state)
    if state.edit.create then
        return workflow.preview_new_v2(state.edit.graph, state.edit.slug, state.edit.description)
    end
    local markdown, err, span = workflow.preview_update(state.edit.graph, state.source.block)
    return markdown, err, state.edit.graph, nil, span
end

local function preview(state, cx)
    local renamed, id_err = editor.commit_id(state.edit)
    if id_err then
        state.error = id_err
        return
    end
    if renamed then
        state.edit.revision += 1
        state.edit.template = nil
        carly.clear(state)
        if state.sim and state.sim.source == "edit" then editor.sim_invalidate(state.sim) end
    end
    local markdown, err, graph, field, span = serialize(state)
    state.error, state.edit.prompt = err, field
    if err then return end
    local op = if is_new_workflow(state) then "check" else "check-update"
    run(state, cx, change(state, op, markdown, span), function(result)
        carly.clear(state)
        state.preview = { markdown = markdown, graph = graph, diff = result.diff }
    end)
end

local function save(state, cx)
    local markdown, err, _, _, span = serialize(state)
    if err or markdown ~= state.preview.markdown then
        state.error = err or "The draft changed. Preview again before saving."
        state.preview = nil
        return
    end
    local op = if is_new_workflow(state) then "publish" else "update"
    local request = change(state, op, markdown, span)
    serial += 1
    local key = tostring(cx.pane) .. "/" .. tostring(serial)
    state.busy, state.error = true, nil
    state.saving = { slug = request.slug, markdown = markdown, before = request.revision }
    requests[key] = { state = state, cx = cx, request = request }
    -- Only a Save click can issue a request. The link carries no path or document text.
    cx:open("panoptes-save://request/" .. key)
    tern.timer(10000, function()
        local pending = requests[key]
        if pending and not pending.claimed then
            requests[key] = nil
            state.busy, state.saving, state.error = false, nil, "Saving needs the Panoptes desktop."
            cx:render()
        end
    end)
end

tern.on("message", function(ev)
    local data = ev.data
    if type(data) ~= "table" or type(data.op) ~= "string" then return { error = "Invalid Panoptes request." } end
    if data.op:sub(1, 6) == "carly-" then return carly.message(ev) end
    local pending = requests[data.key]
    if not pending then return { error = "No matching Panoptes save request." } end
    if data.op == "claim" and not pending.claimed then
        pending.claimed = true
        pending.window = ev.window
        return { request = pending.request }
    end
    if data.op == "complete" and pending.claimed and pending.window == ev.window then
        requests[data.key] = nil
        local state, cx = pending.state, pending.cx
        state.busy = false
        if data.error then
            state.saving, state.error = nil, data.error
            cx:render()
        else
            saved_as(state, cx, pending.request.slug, pending.request.revision)
        end
        return { completed = true }
    end
    return { error = "Unexpected Panoptes save response." }
end)

tern.block.define("workflow", {
    init = function(cx, args, saved)
        local state = { path = args[1] or "", path_gen = 0, view = "flow", skill_query = "", results_path = "", results_match_config = false }
        if type(saved) ~= "table" then return state end
        if type(saved.path) == "string" then state.path = saved.path end
        if type(saved.path_gen) == "number" then state.path_gen = saved.path_gen end
        if table.find({ "flow", "simulate", "models", "settings", "experiment" }, saved.view) then state.view = saved.view end
        for _, key in ipairs({ "checkout", "skill", "source", "edit", "preview", "sources", "pull" }) do
            if type(saved[key]) == "table" then state[key] = saved[key] end
        end
        if experiment.draft_valid(saved.experiment) then state.experiment = saved.experiment end
        if type(saved.experiment_gen) == "number" then state.experiment_gen = saved.experiment_gen end
        if type(saved.results_path) == "string" then state.results_path = saved.results_path end
        state.results_match_config = saved.results_match_config == true
        if results.report_valid(saved.results_report) then
            state.results_report = results.tag_report(saved.results_report)
        end
        if editor.sim_valid(saved.sim) then state.sim = saved.sim end
        -- The page keeps typed text by itself, so it only gets the text that a reload took from it.
        if type(saved.import) == "string" then state.import, state.import_restored = saved.import, saved.import end
        state.carly_open = saved.carly_open == true
        if saved.carly_lost == true then state.carly = { status = "expired" } end
        if type(saved.inspect) == "string" then state.inspect = saved.inspect end
        if type(saved.error) == "string" then state.error = saved.error end
        if type(saved.notice) == "string" then state.notice = saved.notice end
        if type(saved.notice_until) == "number" then state.notice_until = saved.notice_until end
        arm_notice(state, cx)
        if state.checkout and type(saved.saving) == "table" then
            state.saving = saved.saving
            resume_save(state, cx, saved.saving)
        elseif state.edit or state.view == "models" then
            fetch_models(state, cx, false)
        end
        if state.view == "simulate" then
            local graph, source, revision = active_graph(state)
            if not graph then
                state.view = "flow"
            elseif not state.sim or state.sim.source ~= source then
                state.sim = editor.sim_start(graph, { source = source, revision = revision })
            elseif source == "edit" and state.sim.revision ~= revision then
                editor.sim_invalidate(state.sim)
            end
        end
        if state.view == "experiment" then ensure_experiment(state) end
        return state
    end,
    -- What a reload or a restart of Tern must not lose.
    save = function(state)
        local proposal = state.carly and state.carly.status
        tag_graph(state.edit and state.edit.graph)
        tag_graph(state.skill and state.skill.graph)
        tag_graph(state.preview and state.preview.graph)
        return {
            path = state.path, path_gen = state.path_gen, checkout = state.checkout,
            skill = state.skill, source = state.source, edit = state.edit, preview = state.preview, pull = state.pull,
            sources = state.sources, import = state.import, inspect = state.inspect, view = state.view, sim = state.sim,
            experiment = tag_experiment(state.experiment), experiment_gen = state.experiment_gen or 0,
            results_path = state.results_path or "", results_match_config = state.results_match_config == true,
            results_report = if state.results_report then results.tag_report(state.results_report) else nil,
            error = state.error, notice = state.notice, notice_until = state.notice_until, saving = state.saving,
            carly_open = state.carly_open == true,
            carly_lost = proposal == "waiting" or proposal == "ready" or proposal == "rejected" or proposal == "expired",
        }
    end,
    title = function() return "Panoptes" end,
    model = function(state)
        local draft = state.edit
        if state.view == "experiment" then ensure_experiment(state) end
        return {
            path = state.path, path_gen = state.path_gen,
            checkout = state.checkout, busy = state.busy,
            error = state.error, notice = state.notice,
            skill = state.skill, inspect = state.inspect, pull = state.pull,
            view = state.view, sim = state.sim, carly_open = state.carly_open == true, skill_query = state.skill_query,
            experiment = state.experiment, experiment_status = state.experiment_status,
            experiment_gen = state.experiment_gen or 0,
            results_path = state.results_path or "", results_match_config = state.results_match_config == true,
            results_report = if state.results_report then results.tag_report(state.results_report) else nil,
            picker_open = state.picker_open == true,
            sources_open = state.sources_open == true,
            sources = state.sources,
            models = state.models,
            models_loading = state.models_loading == true,
            importing = state.import ~= nil, import_restored = state.import_restored,
            convertible = (not is_snapshot(state)) and state.source ~= nil and state.source.block.text == "",
            edit = if draft then {
                graph = draft.graph, slug = draft.slug, selected = draft.selected,
                create = draft.create, template = draft.template,
                templates = if draft.template then templates.choices else nil, description = draft.description, carly_brief = draft.carly_brief,
                gen = draft.gen, id_input = draft.id_input, skill_input = draft.skill_input, prompt = draft.prompt,
                model_picker = draft.model_picker, model_harness = draft.model_harness,
                model_query = draft.model_query, model_custom = draft.model_custom,
            } else nil,
            preview = state.preview, carly = carly.model(state),
        }
    end,
    unmount = function(state, cx)
        state.unmounted = true
        carly.clear(state)
        for key, pending in pairs(requests) do
            if pending.cx == cx then requests[key] = nil end
        end
    end,
    event = function(state, ev, cx)
        if state.busy then return end
        state.saving = nil
        local action, value = ev.ev, ev.value
        if action == "path" and not in_work_mode(state) then
            state.path = value
        elseif action == "toggle-picker" and state.checkout then
            local open = not state.picker_open
            close_pickers(state)
            state.picker_open = open
        elseif action == "skill-query" and state.picker_open then
            state.skill_query = value
        elseif action == "toggle-sources" and state.checkout and not in_work_mode(state) then
            local open = not state.sources_open
            close_pickers(state)
            if open then
                -- Open even when Git fails: the folder field in here is the only way to another repository.
                state.busy = true
                storage(selected(state, "sources"), function(result, err)
                    state.busy = false
                    state.sources = if err then { items = {}, error = err } else result
                    state.sources_open = true
                    cx:render()
                end)
            end
        elseif action == "select-source" and state.checkout and not in_work_mode(state) and state.sources and state.sources.items then
            local idx = tonumber(value)
            local item = idx and state.sources.items[idx]
            if not item then return end
            close_pickers(state)
            local prev_slug = state.skill and state.skill.slug or nil
            local req = selected(state, "select-source")
            req.item = item
            run(state, cx, req, function(result)
                bind_checkout(state, result)
                if prev_slug and table.find(result.skills, prev_slug) then
                    open_skill(state, cx, prev_slug)
                end
            end)
        elseif action == "choose" and not in_work_mode(state) then
            close_pickers(state)
            run(state, cx, { op = "list", path = state.path }, function(result)
                bind_checkout(state, result)
            end)
        elseif action == "new" and state.checkout and not in_work_mode(state) and not is_snapshot(state) then
            reset_document(state)
            local template = templates.by_id("blank")
            state.edit = editor.new(template.graph(), template.slug, { create = true })
            state.edit.template = template.id
            state.carly_open = true
            fetch_models(state, cx, false)
        elseif action == "open" and state.checkout and table.find(state.checkout.skills, value) then
            open_skill(state, cx, value)
        elseif action == "select-saved" and state.skill and state.skill.graph and not state.edit and not state.preview then
            if value == state.inspect then
                state.inspect = nil
            elseif has_id(state.skill.graph, value) then
                state.inspect = value
            end
        elseif action == "export-svg" and type(value) == "string" and not state.preview and (state.edit or state.skill) then
            local slug = if state.edit then state.edit.slug:match("^%s*(.-)%s*$") else state.skill.slug
            if not workflow.valid_slug(slug) then slug = "workflow" end
            run(state, cx, { op = "export", slug = slug, svg = value }, function(result)
                -- Longer: there is a path to read.
                notify(state, cx, "Exported to " .. result.path, longest_notice)
            end)
        elseif action == "results-path" and type(value) == "string" then
            state.results_path = value
        elseif action == "results-toggle-match" then
            state.results_match_config = not (state.results_match_config == true)
        elseif action == "results-clear" then
            state.results_report, state.error, state.notice = nil, nil, nil
        elseif action == "results-import" then
            local path = if type(state.results_path) == "string" then state.results_path:match("^%s*(.-)%s*$") else ""
            local expected = nil
            if state.results_match_config then
                local draft = ensure_experiment(state)
                expected = { experimentId = draft.id, configId = experiment.config_id(draft) }
            end
            state.busy, state.error, state.notice = true, nil, nil
            storage({ op = "read-results", path = path }, function(result, err)
                state.busy = false
                if err then
                    state.error, state.results_report = err, nil
                else
                    local report, parse_err = results.parse_and_compare(result and result.raw, expected)
                    if report then
                        state.results_report, state.error = results.tag_report(report), nil
                        notify(state, cx, "Imported results (read-only).", longest_notice)
                    else
                        state.error, state.results_report = parse_err, nil
                    end
                end
                cx:render()
            end)
        elseif action == "exp-validate" then
            if state.edit then state.edit.prompt = nil end
            local draft = ensure_experiment(state)
            local err = experiment.validate(draft)
            if err then
                state.error, state.notice, state.experiment_status = err, nil, nil
            else
                state.error = nil
                local message = "Experiment configuration is valid (" .. experiment.config_id(draft) .. ")."
                state.experiment_status = message
                notify(state, cx, message, longest_notice)
            end
        elseif action == "exp-export" then
            if state.edit then state.edit.prompt = nil end
            local draft = ensure_experiment(state)
            local bundle, err = experiment.build_bundle(draft)
            if not bundle then
                state.error, state.notice, state.experiment_status = err, nil, nil
            else
                run(state, cx, { op = "export-experiment", slug = bundle.id, files = bundle.files }, function(result)
                    local message = "Exported experiment bundle to " .. result.path
                    state.experiment_status = message
                    notify(state, cx, message, longest_notice)
                end)
            end
        elseif action == "exp-judge-toggle" then
            local draft = ensure_experiment(state)
            local on = not (type(draft.judge) == "table" and draft.judge.required == true)
            if on then
                draft.judge = { required = true, model = "", rubric = "", swapPairOrder = true, treatOrderFlipAsTie = true }
            else
                draft.judge = { required = false }
            end
            experiment_edited(state, true)
        elseif action == "exp-alt-add" then
            local draft = ensure_experiment(state)
            if #draft.alternatives < 8 then
                add_experiment_alternative(state, draft)
                experiment_edited(state, true)
            end
        elseif action == "exp-alt-remove" then
            local draft = ensure_experiment(state)
            local idx = tonumber(value)
            if idx and draft.alternatives[idx] then
                table.remove(draft.alternatives, idx)
                experiment_edited(state, true)
            end
        elseif action == "exp-task-add" then
            local draft = ensure_experiment(state)
            if #draft.tasks < 64 then
                local id, n = next_experiment_id(draft.tasks, "task-", #draft.tasks + 1)
                table.insert(draft.tasks, { id = id, title = "Task " .. tostring(n), prompt = "Complete the synthetic task." })
                experiment_edited(state, true)
            end
        elseif action == "exp-task-remove" then
            local draft = ensure_experiment(state)
            local idx = tonumber(value)
            if idx and draft.tasks[idx] then
                table.remove(draft.tasks, idx)
                experiment_edited(state, true)
            end
        elseif action == "exp-check-add" then
            local draft = ensure_experiment(state)
            if #draft.checks < 16 then
                local id, n = next_experiment_id(draft.checks, "check-", #draft.checks + 1)
                table.insert(draft.checks, { id = id, label = "Check " .. tostring(n), command = "true", hidden = true })
                experiment_edited(state, true)
            end
        elseif action == "exp-check-remove" then
            local draft = ensure_experiment(state)
            local idx = tonumber(value)
            if idx and draft.checks[idx] then
                table.remove(draft.checks, idx)
                experiment_edited(state, true)
            end
        elseif action == "exp-check-toggle" then
            local draft = ensure_experiment(state)
            local idx = tonumber(value)
            local check = idx and draft.checks[idx]
            if check then
                check.hidden = check.hidden == false
                experiment_edited(state, false)
            end
        elseif action == "exp-exclusion-add" then
            local draft = ensure_experiment(state)
            if #draft.exclusions < 16 then
                local n = #draft.exclusions + 1
                local used = {}
                for _, item in ipairs(draft.exclusions) do used[item] = true end
                while used["Exclusion " .. tostring(n)] do n += 1 end
                table.insert(draft.exclusions, "Exclusion " .. tostring(n))
                experiment_edited(state, true)
            end
        elseif action == "exp-exclusion-remove" then
            local draft = ensure_experiment(state)
            local idx = tonumber(value)
            if idx and draft.exclusions[idx] then
                table.remove(draft.exclusions, idx)
                experiment_edited(state, true)
            end
        elseif action == "exp-policy-requireChecksPass" then
            local draft = ensure_experiment(state)
            if type(draft.promotion) == "table" then
                draft.promotion.requireChecksPass = not (draft.promotion.requireChecksPass == true)
                experiment_edited(state, false)
            end
        elseif action == "exp-policy-requireBalancedPairs" then
            local draft = ensure_experiment(state)
            if type(draft.inconclusive) == "table" then
                draft.inconclusive.requireBalancedPairs = not (draft.inconclusive.requireBalancedPairs == true)
                experiment_edited(state, false)
            end
        elseif experiment_number_fields[action] then
            local draft = ensure_experiment(state)
            local spec = experiment_number_fields[action]
            local section = draft[spec[1]]
            if type(section) == "table" then
                section[spec[2]] = parse_number(value)
                experiment_edited(state, false)
            end
        elseif action == "exp-judge-model" then
            local draft = ensure_experiment(state)
            if type(draft.judge) == "table" and draft.judge.required == true then
                draft.judge.model = value
                experiment_edited(state, false)
            end
        elseif action == "exp-judge-rubric" then
            local draft = ensure_experiment(state)
            if type(draft.judge) == "table" and draft.judge.required == true then
                draft.judge.rubric = value
                experiment_edited(state, false)
            end
        elseif action:sub(1, 10) == "exp-field-" then
            local field = action:sub(11)
            local draft = ensure_experiment(state)
            if field == "id" or field == "title" or field == "factor" or field == "baseCommit" then
                draft[field] = value
                experiment_edited(state, false)
            elseif field == "replicates" then
                draft.replicates = parse_number(value)
                experiment_edited(state, false)
            end
        elseif action:sub(1, 13) == "exp-baseline-" then
            local field = action:sub(14)
            local draft = ensure_experiment(state)
            if experiment_variant_fields[field] and type(draft.baseline) == "table" then
                draft.baseline[field] = if field == "harness" or field == "policyRef"
                    then (if value == "" then nil else value)
                    else value
                experiment_edited(state, false)
            end
        elseif action:match("^exp%-alt%-(%d+)%-(.+)$") then
            local idx, field = action:match("^exp%-alt%-(%d+)%-(.+)$")
            local draft = ensure_experiment(state)
            local alt = draft.alternatives and draft.alternatives[tonumber(idx)]
            if alt and experiment_variant_fields[field] then
                alt[field] = if field == "harness" or field == "policyRef"
                    then (if value == "" then nil else value)
                    else value
                experiment_edited(state, false)
            end
        elseif action:match("^exp%-task%-(%d+)%-(.+)$") then
            local idx, field = action:match("^exp%-task%-(%d+)%-(.+)$")
            local draft = ensure_experiment(state)
            local task = draft.tasks and draft.tasks[tonumber(idx)]
            if task and (field == "id" or field == "title" or field == "prompt" or field == "inputRef") then
                task[field] = if field == "inputRef" and value == "" then nil else value
                experiment_edited(state, false)
            end
        elseif action:match("^exp%-check%-(%d+)%-(.+)$") then
            local idx, field = action:match("^exp%-check%-(%d+)%-(.+)$")
            local draft = ensure_experiment(state)
            local check = draft.checks and draft.checks[tonumber(idx)]
            if check and (field == "id" or field == "label" or field == "command") then
                check[field] = value
                experiment_edited(state, false)
            end
        elseif action:match("^exp%-exclusion%-(%d+)$") then
            local idx = tonumber(action:match("^exp%-exclusion%-(%d+)$"))
            local draft = ensure_experiment(state)
            if idx and draft.exclusions and draft.exclusions[idx] ~= nil then
                draft.exclusions[idx] = value
                experiment_edited(state, false)
            end
        elseif action == "view" and not state.preview and table.find({ "flow", "simulate", "models", "settings", "experiment" }, value) then
            local graph, source, revision = active_graph(state)
            if value ~= "simulate" or graph then
                state.view = value
                if value == "experiment" then
                    if state.edit then state.edit.prompt = nil end
                    ensure_experiment(state)
                end
                if state.edit then editor.apply(state.edit, { ev = "close-model-picker" }) end
                if value == "models" then fetch_models(state, cx, false) end
                if value == "simulate" then
                    if state.sim == nil or state.sim.source ~= source then
                        state.sim = editor.sim_start(graph, { source = source, revision = revision })
                    elseif source == "edit" and state.sim.revision ~= revision then
                        editor.sim_invalidate(state.sim)
                    end
                end
            end
        elseif action == "reveal" and not state.preview and (state.edit or (state.skill and state.skill.graph)) then
            -- Show a step or link from the Models or Settings view in the flowchart and its inspector.
            state.view = "flow"
            if state.edit then
                local changed, err = editor.apply(state.edit, { ev = "select-node", value = value })
                if changed then
                    state.edit.revision += 1
                    state.edit.template = nil
                    carly.clear(state)
                    if state.sim and state.sim.source == "edit" then editor.sim_invalidate(state.sim) end
                    state.error = nil
                elseif err then
                    state.error = err
                end
            elseif has_id(state.skill.graph, value) then
                state.inspect = value
            end
        elseif action == "toggle-carly" and state.edit and not state.preview then
            state.carly_open = not state.carly_open
        elseif action == "close-inspect" and state.inspect then
            state.inspect = nil
        elseif action == "edit" and state.skill and state.skill.graph and not state.edit and not is_snapshot(state) then
            close_pickers(state)
            state.edit = editor.new(workflow.upgrade(state.skill.graph), state.skill.slug, { selected = state.inspect })
            state.inspect, state.error, state.notice = nil, nil, nil
            state.sim = nil
            if state.view == "simulate" then state.view = "flow" end
            fetch_models(state, cx, false)
        elseif action == "convert" and state.skill and state.source and state.source.block.text == "" and not state.edit and not is_snapshot(state) then
            close_pickers(state)
            state.import, state.import_restored, state.error, state.notice = "", nil, nil, nil
        elseif action == "conversion-json" and state.import ~= nil and type(value) == "string" and not is_snapshot(state) then
            state.import, state.error = value, nil
        elseif action == "cancel-conversion" and state.import ~= nil then
            state.import, state.error = nil, nil
        elseif action == "load-conversion" and state.import ~= nil and not is_snapshot(state) then
            if #state.import > 128 * 1024 then
                state.error = "The workflow JSON is too large (max 128 KiB)."
                return
            end
            local graph, err = workflow.conversion_draft(state.import)
            state.error = err
            if graph then
                state.edit = editor.new(graph, state.skill.slug)
                state.import = nil
                state.sim = nil
                if state.view == "simulate" then state.view = "flow" end
                fetch_models(state, cx, false)
            end
        elseif action == "cancel-edit" and state.edit and not state.preview then
            carly.clear(state)
            state.edit, state.error, state.carly_open = nil, nil, false
            state.sim = nil
            if state.view == "simulate" then state.view = "flow" end
        elseif action == "preview" and state.edit and not state.preview and not is_snapshot(state) then
            preview(state, cx)
        elseif action == "back" then
            state.preview, state.error = nil, nil
        elseif action == "save" and state.preview and not is_snapshot(state) then
            save(state, cx)
        elseif action == "create-pull" and state.pull and not state.pull.url and state.source and not in_work_mode(state) then
            local request = selected(state, "pull-request", state.skill.slug)
            request.revision, request.before = state.source.revision, state.pull.before
            run(state, cx, request, function(result) state.pull = result end)
        elseif action == "open-pull" and state.pull and state.pull.url then
            cx:open(state.pull.url)
        elseif action == "dismiss-pull" then
            state.pull = nil
        elseif action == "sim-exit" then
            state.view = "flow"
        elseif not state.preview and (action == "sim-grade" or action == "sim-toggle-backup" or action == "sim-step"
            or action == "sim-back" or action == "sim-restart" or action == "sim-replay-witness") then
            local graph, source, revision = active_graph(state)
            if not graph then return end
            local sim = state.sim
            if action == "sim-step" then
                if sim then editor.sim_step(sim, graph, tonumber(value)) end
            elseif action == "sim-back" then
                if sim then editor.sim_back(sim, graph) end
            elseif action == "sim-restart" then
                state.sim = editor.sim_start(graph, {
                    source = source, revision = revision,
                    start_grade = sim and sim.start_grade or nil,
                    start_backup = sim and sim.start_backup == true,
                })
            elseif action == "sim-replay-witness" then
                if sim then
                    if sim.stale or (source == "edit" and sim.revision ~= revision) then
                        sim = editor.sim_start(graph, {
                            source = source, revision = revision,
                            start_grade = sim.start_grade, start_backup = sim.start_backup == true,
                        })
                        state.sim = sim
                    end
                    local ok, err = editor.sim_replay_witness(sim, graph)
                    state.error = if ok then nil else err
                end
            elseif action == "sim-grade" then
                if value == "any" or value == "easy" or value == "medium" or value == "hard" then
                    state.sim = editor.sim_start(graph, {
                        source = source, revision = revision,
                        start_grade = if value == "any" then nil else value,
                        start_backup = sim and sim.start_backup == true,
                    })
                end
            elseif action == "sim-toggle-backup" then
                state.sim = editor.sim_start(graph, {
                    source = source, revision = revision,
                    start_grade = sim and sim.start_grade or nil,
                    start_backup = not (sim and sim.start_backup == true),
                })
            end
        elseif state.edit and not state.preview and not is_snapshot(state) then
            if action == "ask-carly" then
                carly.ask(state, cx, ev.window, if state.edit.create then "create" else "edit", state.edit.carly_brief)
            elseif action == "clear-carly" then
                carly.clear(state)
            elseif action == "apply-carly" then
                carly.apply(state)
                if state.carly and state.carly.status == "applied" then
                    state.edit.template = nil
                    if state.sim and state.sim.source == "edit" then editor.sim_invalidate(state.sim) end
                end
            elseif action == "template" then
                -- Only while the steps are untouched, so a switch never discards work.
                local template = templates.by_id(value)
                if not template or not state.edit.template or value == state.edit.template then return end
                carly.clear(state)
                start_from(state, template)
                if state.sim and state.sim.source == "edit" then editor.sim_invalidate(state.sim) end
                state.error = nil
            elseif action == "refresh-models" then
                fetch_models(state, cx, true)
            else
                if action == "toggle-model-picker" then
                    fetch_models(state, cx, false)
                end
                local changed, err = editor.apply(state.edit, ev)
                if changed then
                    state.edit.revision += 1
                    if action ~= "workflow-title" then state.edit.template = nil end
                    carly.clear(state)
                    if state.sim and state.sim.source == "edit" then editor.sim_invalidate(state.sim) end
                    state.error = nil
                elseif err then
                    state.error = err
                end
            end
        end
    end,
})
