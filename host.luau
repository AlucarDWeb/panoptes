local tern = require("tern")
local workflow = require("./workflow")
local storage = require("./storage")
local editor = require("./editor")
local templates = require("./templates")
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
    state.sim = nil
    state.error, state.notice = nil, nil
    state.view, state.carly_open = "flow", false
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

local function open_skill(state, cx, slug)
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
    end)
end

local function saved_as(state, cx, slug)
    add_slug(state.checkout.skills, slug)
    add_slug(state.checkout.workflow_slugs, slug)
    open_skill(state, cx, slug)
    notify(state, cx, "Saved " .. slug, 5000)
end

-- A save in the plugin's own folder makes Tern reload Panoptes, perhaps before the reply: the file tells.
local function resume_save(state, cx, saving)
    state.busy = true
    storage(selected(state, "read", saving.slug), function(result, err)
        state.busy = false
        local function plain(text) return (text:gsub("\r\n", "\n")) end
        if not err and plain(result.markdown):find(plain(saving.markdown), 1, true) then
            saved_as(state, cx, saving.slug)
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
    state.saving = { slug = request.slug, markdown = markdown }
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
            saved_as(state, cx, pending.request.slug)
        end
        return { completed = true }
    end
    return { error = "Unexpected Panoptes save response." }
end)

tern.block.define("workflow", {
    init = function(cx, args, saved)
        local state = { path = args[1] or "", path_gen = 0, view = "flow", skill_query = "" }
        if type(saved) ~= "table" then return state end
        if type(saved.path) == "string" then state.path = saved.path end
        if type(saved.path_gen) == "number" then state.path_gen = saved.path_gen end
        if table.find({ "flow", "simulate", "models", "settings" }, saved.view) then state.view = saved.view end
        for _, key in ipairs({ "checkout", "skill", "source", "edit", "preview", "sources" }) do
            if type(saved[key]) == "table" then state[key] = saved[key] end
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
            skill = state.skill, source = state.source, edit = state.edit, preview = state.preview,
            sources = state.sources, import = state.import, inspect = state.inspect, view = state.view, sim = state.sim,
            error = state.error, notice = state.notice, notice_until = state.notice_until, saving = state.saving,
            carly_open = state.carly_open == true,
            carly_lost = proposal == "waiting" or proposal == "ready" or proposal == "rejected" or proposal == "expired",
        }
    end,
    title = function() return "Panoptes" end,
    model = function(state)
        local draft = state.edit
        return {
            path = state.path, path_gen = state.path_gen,
            checkout = state.checkout, busy = state.busy,
            error = state.error, notice = state.notice,
            skill = state.skill, inspect = state.inspect,
            view = state.view, sim = state.sim, carly_open = state.carly_open == true, skill_query = state.skill_query,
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
        elseif action == "view" and not state.preview and table.find({ "flow", "simulate", "models", "settings" }, value) then
            local graph, source, revision = active_graph(state)
            if value ~= "simulate" or graph then
                state.view = value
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
