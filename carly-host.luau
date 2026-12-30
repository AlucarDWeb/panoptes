local tern = require("tern")
local proposal = require("./proposal")
local workflow = require("./workflow")

local carly = {}
local grants = {}
local serial = 0
local inactive = "This Carly request has ended. Ask Carly again from the current draft."
local stale = "This proposal is for an older version of the draft."

local function revoke(request)
    if request.key then grants[request.key] = nil end
    if request.timer then request.timer:cancel() end
    request.key, request.timer = nil, nil
end

function carly.clear(state)
    if state.carly then revoke(state.carly) end
    state.carly = nil
end

local function clean_brief(value)
    if type(value) ~= "string" then return nil end
    local trimmed = value:match("^%s*(.-)%s*$")
    if trimmed == "" then return nil end
    if #trimmed > 1000 then
        local cut = 1000
        while cut > 0 and trimmed:byte(cut + 1) >= 0x80 and trimmed:byte(cut + 1) < 0xc0 do cut -= 1 end
        trimmed = trimmed:sub(1, cut)
    end
    return trimmed
end

function carly.ask(state, cx, origin, mode, brief)
    carly.clear(state)
    serial += 1
    local key = string.format("%d/%d-%d", cx.pane, math.floor(tern.now() * 1000), serial)
    local request = {
        state = state, cx = cx, key = key, draft = state.edit,
        revision = state.edit.revision, selected = state.edit.selected,
        mode = if mode == "create" then "create" else "edit",
        brief = clean_brief(brief),
        window = origin or "", status = "waiting",
    }
    state.carly, grants[key] = request, request
    request.timer = tern.timer(300000, function()
        if state.carly ~= request then return end
        revoke(request)
        state.carly = { status = "expired" }
        cx:render()
    end)
    cx:open("panoptes-carly://request/" .. key)
end

local function is_current(request)
    local state, draft = request.state, request.draft
    return state.edit == draft and draft.revision == request.revision and not state.preview and not state.busy
end

function carly.message(ev)
    local data = ev.data
    local request = if type(data.key) == "string" then grants[data.key] else nil
    if not request or (ev.window or "") ~= request.window then return { error = inactive } end
    if not is_current(request) then return { error = stale } end
    if data.op == "carly-claim" and not request.claimed then
        request.claimed = true
        return { claimed = true, mode = request.mode, brief = request.brief }
    end
    if not request.claimed then return { error = inactive } end
    if data.op == "carly-failed" then
        revoke(request)
        request.state.carly = { status = "unavailable" }
        request.cx:render()
        return { received = true }
    end
    if data.op == "carly-draft" then
        return proposal.snapshot(request.draft, request.selected)
    end
    if data.op ~= "carly-propose" then return { error = inactive } end
    if data.revision ~= request.revision then return { error = stale } end

    local graph, changes, err = proposal.build(request.draft.graph, data.patch)
    if graph then err = workflow.validate(graph) end
    request.status = if err then "rejected" else "ready"
    request.changes, request.error = changes, err
    if not err then
        request.graph = graph
        revoke(request)
    end
    request.cx:render()
    return { status = request.status }
end

function carly.apply(state)
    local request = state.carly
    if not request or request.status ~= "ready" then return end
    if not is_current(request) then
        carly.clear(state)
        state.error = stale
        return
    end
    local err = workflow.validate(request.graph)
    if err then
        request.status, request.error = "rejected", err
        return
    end
    state.edit.graph = request.graph
    state.edit.revision += 1
    state.edit.gen += 1
    local valid_sel = false
    for _, s in ipairs(request.graph.steps) do
        state.edit.ids[s.id] = true
        if s.id == state.edit.selected then valid_sel = true end
    end
    for _, e in ipairs(request.graph.edges) do
        state.edit.ids[e.id] = true
        if e.id == state.edit.selected then valid_sel = true end
    end
    if not valid_sel then state.edit.selected = request.graph.entry end
    state.carly, state.error = { status = "applied" }, nil
end

function carly.model(state)
    local request = state.carly
    if request then
        return { status = request.status, changes = request.changes, error = request.error }
    end
end

return carly
