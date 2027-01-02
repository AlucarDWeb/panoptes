local kit = tern.kit
local view = kit.view()
local el = kit.el
local controls = require("controls")

local send, button = controls.send, controls.button

-- Tern stops a call after 50 ms and counts compiling too, so the graph loads one module per call, each after those it needs.
local parts = { "roles", "harnesses", "labels", "svg", "flow-order", "flow-layout", "flow-map", "inspector", "graph-ui" }
local graph_ui, latest

local function short_oid(oid)
    if type(oid) ~= "string" then return "" end
    return oid:sub(1, 7)
end

-- A worktree is known by its branch, or by its folder when HEAD is detached.
local function source_title(item)
    if item.branch and item.branch ~= "" then return item.branch end
    local folder = (item.path or ""):match("([^/]+)/*$") or "Checkout"
    return if item.oid and item.oid ~= "" then folder .. " · " .. short_oid(item.oid) else folder
end

local function folder_form(parent, state, disabled)
    local form = el(parent, "checkout", "div", { class = "pa-checkout" })
    el(form, "path-" .. tostring(state.path_gen), "input", {
        id = "pa-path", type = "text", value = state.path or "", maxlength = "4096",
        placeholder = "/path/to/repository", ["aria-label"] = "Folder",
        disabled = if disabled then "" else nil, on = { input = send("path") },
    })
    button(form, "choose", if state.checkout then "Switch" else "Open", "choose", nil, disabled, not state.checkout)
end

local function source_row(parent, idx, item, current, disabled)
    local row = el(parent, "src-" .. tostring(idx), "button", {
        class = if current then "pa-button pa-source-item pa-source-item-active" else "pa-button pa-source-item",
        ["data-pa-source"] = if item.kind == "branch" then item.branch else item.path,
        ["aria-current"] = if current then "true" else nil,
        disabled = if disabled then "" else nil,
        on = { click = send("select-source", tostring(idx)) },
    })
    local top = el(row, "top", "span", { class = "pa-source-item-top" })
    el(top, "title", "span", { class = "pa-source-item-title", text = source_title(item) })
    if current then el(top, "check", "span", { class = "pa-check", text = "✓", ["aria-hidden"] = "true" }) end
    -- A detached title already carries the commit.
    if item.branch and item.oid then
        el(top, "oid", "span", { class = "pa-pill", text = short_oid(item.oid) })
    end
    if item.kind == "worktree" then el(row, "path", "span", { class = "pa-source-path", text = item.path }) end
end

local function sources_popover(parent, state)
    local snap = state.checkout.snapshot
    local pop = el(parent, "popover", "div", {
        class = "pa-popover pa-source-popover", role = "region", ["aria-label"] = "Repository and branch",
    })
    local folder = el(pop, "folder", "div", { class = "pa-source-section" })
    el(folder, "heading", "div", { class = "pa-source-heading", text = "Repository folder" })
    folder_form(folder, state, state.busy)

    if state.sources.error then
        el(pop, "error", "p", { class = "pa-error", role = "alert", text = state.sources.error })
        return
    end
    local worktrees = el(pop, "worktrees", "div", { class = "pa-source-section" })
    el(worktrees, "heading", "div", { class = "pa-source-heading", text = "Worktrees" })
    local branches = el(pop, "branches", "div", { class = "pa-source-section" })
    el(branches, "heading", "div", { class = "pa-source-heading", text = "Local branches · Read only" })
    local others = 0
    for idx, item in ipairs(state.sources.items) do
        if item.kind == "branch" then
            others += 1
            source_row(branches, idx, item, snap ~= nil and snap.branch == item.branch and snap.oid == item.oid, state.busy)
        else
            source_row(worktrees, idx, item, not snap and item.path == state.checkout.path, state.busy)
        end
    end
    if others == 0 then
        el(branches, "empty", "p", { class = "pa-muted pa-source-empty", text = "No other local branches" })
    end
end

local function skill_sections(parent, checkout, query, active, disabled)
    local needle = string.lower(query:match("^%s*(.-)%s*$"))
    local workflows, others = {}, {}
    for idx, slug in ipairs(checkout.skills) do
        if needle ~= "" and not string.find(string.lower(slug), needle, 1, true) then continue end
        table.insert(if table.find(checkout.workflow_slugs, slug) then workflows else others, { idx = idx, slug = slug })
    end
    local function section(key, title, items)
        if #items == 0 then return end
        local box = el(parent, key, "div", { class = "pa-skill-section pa-skills-" .. key })
        el(box, "heading", "div", { class = "pa-source-heading", text = title })
        local entries = el(box, "entries", "div", { class = "pa-entries" })
        for _, item in ipairs(items) do
            local slug = item.slug
            local entry = el(entries, "s" .. item.idx, "button", {
                class = "pa-button pa-action-open", ["data-pa-skill"] = slug,
                ["aria-current"] = if active == slug then "true" else nil,
                disabled = if disabled then "" else nil, on = { click = send("open", slug) },
            })
            el(entry, "file", "span", { class = "pa-file-mark", ["aria-hidden"] = "true" })
            el(entry, "name", "span", { class = "pa-skill-name", text = slug })
            if active == slug then
                el(entry, "check", "span", { class = "pa-check", text = "✓", ["aria-hidden"] = "true" })
            end
        end
    end
    section("workflows", "Workflows", workflows)
    section("others", "Other skills · Read only", others)
    if #workflows + #others == 0 then
        el(parent, "none", "p", {
            class = "pa-muted",
            text = if needle ~= "" then "No matches for \"" .. query .. "\"."
                elseif checkout.snapshot then "No workflows on this branch."
                else "No workflows in this folder yet.",
        })
    end
end

local function document(parent, title, contents, diff)
    local panel = el(parent, "document", "section", { class = "pa-document" })
    local bar = el(panel, "bar", "div", { class = "pa-document-bar" })
    el(bar, "title", "h3", { text = title })
    el(bar, "format", "span", { class = "pa-pill", text = if diff then "Changes" else "Markdown" })
    local code = el(panel, "markdown", "pre", {
        class = "pa-markdown", tabindex = "0", ["aria-label"] = if diff then "Changes" else "Markdown",
        text = if diff then nil else contents,
    })
    if diff then
        local n = 0
        local text = if contents ~= "" and contents:sub(-1) ~= "\n" then contents .. "\n" else contents
        for line in text:gmatch("[^\n]*\n") do
            n += 1
            local mark = line:sub(1, 1)
            local tone = if mark == "+" then "pa-added" elseif mark == "-" then "pa-removed" else nil
            el(code, tostring(n), "span", { class = tone, text = line })
        end
    end
end

local function error_banner(parent, message)
    local summary, path = message:match("^([^\n]+)\n(.+)$")
    local alert = el(parent, "error", "div", { class = "pa-error", role = "alert" })
    el(alert, "summary", "strong", { text = summary or message })
    if path then
        local trace = el(alert, "trace", "ol", { class = "pa-trace", tabindex = "0", ["aria-label"] = "Validation path" })
        local n = 0
        for line in path:gmatch("[^\n]+") do
            n += 1
            el(trace, tostring(n), "li", { text = line })
        end
    end
end

-- The step after a save: nothing goes to GitHub without a click here.
local function pull_request(parent, pull, disabled)
    local bar = el(parent, "pull", "section", { class = "pa-pull", ["aria-label"] = "Pull request" })
    el(bar, "text", "strong", {
        role = "status",
        text = if not pull.url then "Create a pull request on GitHub for this workflow?"
            else "Pull request #" .. pull.url:match("%d*$") .. (if pull.created then " created" else " updated"),
    })
    local actions = el(bar, "actions", "div", { class = "pa-actions" })
    button(actions, "dismiss", if pull.url then "Close" else "Not now", "dismiss-pull", nil, disabled)
    if pull.url then
        button(actions, "open", "Open on GitHub", "open-pull", nil, disabled, true)
    else
        button(actions, "create", "Create pull request", "create-pull", nil, disabled, true)
    end
end

local proposal_status = {
    waiting = "Sent. Editing the draft cancels it.",
    ready = "Valid. Nothing changed yet.",
    rejected = "Not valid. Nothing changed.",
    applied = "Added to the draft. Preview and Save to keep it.",
    unavailable = "Carly is off. Keep editing and save normally.",
    expired = "Expired. Ask Carly again.",
}

local function carly_review(parent, proposal, disabled)
    local panel = el(parent, "carly-review", "section", { class = "pa-carly-review", ["aria-label"] = "Carly proposal" })
    local bar = el(panel, "bar", "div", { class = "pa-carly-bar" })
    local heading = el(bar, "heading", "div", {})
    el(heading, "title", "h3", { text = "Carly proposal" })
    el(heading, "status", "div", { class = "pa-muted", role = "status", text = proposal_status[proposal.status] })
    local actions = el(bar, "actions", "div", { class = "pa-actions" })
    local pending = proposal.status == "ready" or proposal.status == "rejected"
    button(actions, "dismiss", if pending then "Discard" elseif proposal.status == "waiting" then "Cancel" else "Close",
        "clear-carly", nil, disabled)
    if proposal.status == "ready" then
        button(actions, "apply", "Apply to draft", "apply-carly", nil, disabled, true)
    end
    if proposal.error then error_banner(panel, proposal.error) end
    for i, change in ipairs(proposal.changes or {}) do
        local row = el(panel, "change-" .. i, "div", { class = "pa-carly-change" })
        el(row, "title", "strong", { text = change.label })
        local values = el(row, "values", "div", { class = "pa-carly-values" })
        for _, name in ipairs({ "before", "after" }) do
            local item = el(values, name, "div", { class = "pa-carly-value" })
            el(item, "label", "span", { class = "pa-kicker", text = if name == "before" then "Before" else "Proposed" })
            el(item, "text", "pre", {
                class = if name == "before" then "pa-removed" else "pa-added",
                text = if change[name] == "" then "(empty)" else change[name],
            })
        end
    end
end

local function carly_drawer(parent, state, want_focus)
    local drawer = el(parent, "carly", "section", { class = "pa-carly-drawer", ["aria-label"] = "Carly assistant" })
    local row = el(drawer, "row", "div", { class = "pa-carly-row" })
    local input = el(row, "brief", "input", {
        id = "pa-carly-brief", type = "text", value = state.edit.carly_brief, maxlength = "1000",
        placeholder = "Describe phases, roles, gates, retries, or changes…", ["aria-label"] = "Goal for Carly",
        disabled = if state.busy then "" else nil, on = { input = send("carly-brief") },
    })
    want_focus("carly", input)
    button(row, "ask", "Ask Carly", "ask-carly", nil, state.busy, true)
    el(drawer, "scope", "p", {
        class = "pa-muted", text = "Carly sees steps, roles, models and links. Titles, instructions and files stay private.",
    })
    if state.carly then carly_review(drawer, state.carly, state.busy) end
end

local function header_actions(actions, state, snap)
    if state.busy then el(actions, "busy", "span", { class = "pa-busy", role = "status", text = "Working…" }) end
    if state.preview then
        button(actions, "back", "Back", "back", nil, state.busy)
        button(actions, "save", "Save", "save", nil, state.busy, true)
    elseif state.edit then
        local proposal = state.carly and (state.carly.status == "ready" or state.carly.status == "rejected")
        el(actions, "carly", "button", {
            class = "pa-button pa-action-toggle-carly", ["aria-expanded"] = tostring(state.carly_open),
            text = if proposal and not state.carly_open then "Ask Carly · 1 proposal" else "Ask Carly",
            disabled = if state.busy then "" else nil, on = { click = send("toggle-carly") },
        })
        button(actions, "cancel", "Cancel", "cancel-edit", nil, state.busy)
        button(actions, "preview", "Review & save", "preview", nil, state.busy, true)
    elseif state.importing then
        button(actions, "cancel", "Cancel", "cancel-conversion", nil, state.busy)
        button(actions, "load", "Open draft", "load-conversion", nil, state.busy, true)
    elseif snap then
        el(actions, "snapshot", "span", {
            class = "pa-snapshot-banner", role = "status",
            text = "Read only · " .. snap.branch .. " · " .. short_oid(snap.oid),
        })
    elseif state.checkout then
        local editable = state.skill ~= nil and state.skill.graph ~= nil
        if editable then
            button(actions, "edit", "Edit", "edit", nil, state.busy, true)
        elseif state.convertible then
            button(actions, "convert", "Convert", "convert", nil, state.busy, true)
        end
        button(actions, "new", "+ New", "new", nil, state.busy, not editable and not state.convertible)
    end
end

local function header(parent, state, snap, want_focus)
    local bar = el(parent, "header", "header", { class = "pa-header" })
    local left = el(bar, "left", "div", { class = "pa-header-left" })
    local brand = el(left, "brand", "div", { class = "pa-brand" })
    el(brand, "mark", "div", { class = "pa-mark", ["aria-hidden"] = "true" })
    el(brand, "title", "h1", { text = "Panoptes" })

    if state.checkout then
        local locked = state.edit ~= nil or state.importing or state.preview ~= nil
        local label = if snap then snap.branch .. " · RO" else source_title(state.checkout)
        local sources = el(left, "sources", "div", { class = "pa-sources" })
        local trigger = el(sources, "picker", "button", {
            class = "pa-button pa-choice pa-picker pa-source-picker" .. (if snap then " pa-source-picker-readonly" else ""),
            ["aria-expanded"] = tostring(state.sources_open), ["aria-label"] = "Switch repository, branch or worktree: " .. label,
            title = state.checkout.path,
            disabled = if state.busy or locked then "" else nil, on = { click = send("toggle-sources") },
        })
        el(trigger, "dot", "span", {
            class = if snap then "pa-source-dot pa-source-dot-ro" else "pa-source-dot", ["aria-hidden"] = "true",
        })
        el(trigger, "label", "span", { class = "pa-picker-label", text = label })
        if state.sources_open and state.sources then sources_popover(sources, state) end

        local creating = state.edit ~= nil and state.edit.create
        local active = if state.skill then state.skill.slug else nil
        local skills = el(left, "skills", "div", { class = "pa-skills" })
        local picker = el(skills, "picker", "button", {
            class = "pa-button pa-choice pa-picker pa-skill-picker",
            ["aria-expanded"] = tostring(state.picker_open), ["aria-label"] = "Switch workflow",
            disabled = if state.busy then "" else nil, on = { click = send("toggle-picker") },
        })
        el(picker, "file", "span", { class = "pa-file-mark", ["aria-hidden"] = "true" })
        el(picker, "label", "span", {
            class = "pa-picker-label", text = active or (if creating then "Unsaved workflow" else "Select workflow"),
        })
        if state.picker_open then
            local pop = el(skills, "popover", "div", {
                class = "pa-popover pa-skill-popover", role = "region", ["aria-label"] = "Workflows",
            })
            local filter = el(pop, "filter", "input", {
                id = "pa-skill-query", class = "pa-filter", type = "text", value = state.skill_query, maxlength = "64",
                placeholder = "Filter workflows and skills…", ["aria-label"] = "Filter workflows",
                on = { input = send("skill-query") },
            })
            want_focus("skills", filter)
            skill_sections(pop, state.checkout, state.skill_query, active, state.busy)
        end
    end
    header_actions(el(bar, "actions", "div", { class = "pa-actions pa-header-actions" }), state, snap)
end

local function stage(parent, label)
    el(parent, "mode", "div", { class = "pa-stage", text = label })
end

local function welcome(parent, state, snap)
    local empty = el(parent, "empty", "div", { class = "pa-empty" })
    local art = el(empty, "art", "div", { class = "pa-empty-art", ["aria-hidden"] = "true" })
    el(art, "a", "span", { class = "pa-empty-pip" })
    el(art, "wire1", "span", { class = "pa-empty-wire" })
    el(art, "b", "span", { class = "pa-empty-pip pa-empty-pip-mid" })
    el(art, "wire2", "span", { class = "pa-empty-wire pa-empty-wire-late" })
    el(art, "c", "span", { class = "pa-empty-pip pa-empty-pip-end" })
    if not state.checkout then
        el(empty, "heading", "h2", { text = "Open a repository" })
        el(empty, "hint", "p", { class = "pa-muted", text = "Workflows live in the repository's .agents/skills folder." })
        folder_form(empty, state, state.busy)
        return
    end
    local any = #state.checkout.skills > 0
    el(empty, "heading", "h2", {
        text = if snap then (if any then "Pick a workflow to inspect" else "No workflows on this branch.")
            else (if any then "Pick a workflow or start a new one" else "Start a workflow"),
    })
    if any then
        skill_sections(el(empty, "welcome-skills", "div", { class = "pa-welcome-skills" }), state.checkout, "", nil, state.busy)
    else
        el(empty, "hint", "p", {
            class = "pa-muted",
            text = if snap then "Switch to another branch or worktree above."
                else "No workflows in this folder yet. Create one from scratch or with Carly.",
        })
    end
end

local function content(editor, state, snap, want_focus)
    local skills = if state.checkout then state.checkout.skills else {}
    local claude_skills = state.checkout and state.checkout.claude_skills
    local models = { catalog = state.models, loading = state.models_loading }
    if not graph_ui and (state.preview or state.edit or (state.skill and state.skill.graph)) then
        stage(editor, "Loading…")
    elseif state.preview then
        local draft, preview = state.edit, state.preview
        stage(editor, if state.convertible then "Check conversion" elseif draft.create then "Check & save" else "Check changes")
        -- The diff is what a person approves, so it comes before the graph.
        document(editor, ".agents/skills/" .. draft.slug:match("^%s*(.-)%s*$") .. "/SKILL.md",
            if draft.create then preview.markdown else preview.diff, not draft.create)
        graph_ui.preview(editor, preview.graph)
    elseif state.edit then
        local draft = state.edit
        graph_ui.studio(editor, draft.graph, {
            stage = if draft.create then "New workflow" elseif state.convertible then "Converting" else "Editing",
            draft = draft, view = state.view, selected = draft.selected, disabled = state.busy, sim = state.sim,
            experiment = state.experiment, experiment_status = state.experiment_status, experiment_gen = state.experiment_gen or 0,
            results_path = state.results_path, results_match_config = state.results_match_config == true,
            results_report = state.results_report,
            skills = skills, claude_skills = claude_skills, models = models, error = state.error, want_focus = want_focus,
        })
    elseif state.importing then
        stage(editor, "Convert " .. state.skill.slug)
        local form = el(editor, "import", "div", { class = "pa-conversion-form" })
        el(form, "hint", "p", {
            class = "pa-muted", text = "Paste the workflow as JSON (version 2). You will check the change before saving.",
        })
        local group = el(form, "group", "div", { class = "pa-field" })
        el(group, "label", "label", { text = "Workflow JSON", ["for"] = "pa-conversion-json" })
        el(group, "json", "textarea", {
            id = "pa-conversion-json", value = state.import_restored or "", maxlength = tostring(128 * 1024), spellcheck = "false",
            placeholder = '{\n  "version": 2\n}', ["aria-label"] = "Workflow JSON",
            on = { input = send("conversion-json") },
        })
    elseif state.skill and state.skill.graph then
        graph_ui.studio(el(editor, "saved-" .. controls.short_key(state.skill.slug), "div", { class = "pa-studio" }), state.skill.graph, {
            stage = if snap then "Read only" else "Saved",
            view = state.view, selected = state.inspect, disabled = state.busy, read_only = snap ~= nil, sim = state.sim,
            experiment = state.experiment, experiment_status = state.experiment_status, experiment_gen = state.experiment_gen or 0,
            results_path = state.results_path, results_match_config = state.results_match_config == true,
            results_report = state.results_report,
            skills = skills, claude_skills = claude_skills, models = models, want_focus = want_focus,
        })
    elseif state.skill then
        stage(editor, if state.skill.invalid then "Read only · invalid" else "Read only · legacy")
        if state.skill.invalid then el(editor, "invalid", "p", { class = "pa-error", text = state.skill.invalid }) end
        document(editor, state.skill.slug .. "/SKILL.md", state.skill.raw)
    else
        welcome(editor, state, snap)
    end
end

-- Fields that take focus once, when they first appear.
local focused = {}

local function render(ui, state)
    latest = state
    local wanted = {}
    local function want_focus(name, node) wanted[name] = node.key end
    view.render(ui, "", nil, function(root)
        local page = el(root, "page", "div", { class = "pa-page" })
        local snap = state.checkout and state.checkout.snapshot or nil
        header(page, state, snap, want_focus)
        local draft = if state.preview then nil else state.edit
        if draft and state.carly_open then carly_drawer(page, state, want_focus) end
        -- A missing short name or description is explained beside its own field.
        if state.error and not (draft and draft.prompt) then error_banner(page, state.error) end
        if state.notice then el(page, "notice", "div", { class = "pa-notice", role = "status", text = state.notice }) end
        if state.pull and not state.edit then pull_request(page, state.pull, state.busy) end

        local in_flow = (state.view == "flow" or state.view == "simulate")
            and not state.preview and (draft or (state.skill and state.skill.graph))
        local editor = el(page, "editor", "main", { class = if in_flow then "pa-editor pa-editor-flow" else "pa-editor" })
        content(editor, state, snap, want_focus)
    end)
    for name, key in pairs(wanted) do
        if focused[name] ~= key then ui.focus(key) end
    end
    focused = wanted
end

local function load_graph(ui)
    local name = table.remove(parts, 1)
    if not name then return render(ui, latest) end
    local part = require(name)
    if name == "graph-ui" then graph_ui = part end
    ui.after(0, load_graph)
end

local function mount(ui, state)
    render(ui, state)
    ui.after(0, load_graph)
end

return { mount = mount, update = render, event = view.event }
