local roles = require("roles")

-- A standalone picture of the flowchart: no theme variables, scripts, links or outside resources, so any viewer can open it.
local HEAD = 64
local PAD = 16

-- { light, dark }; viewers that ignore the dark media query show the light one.
local colors = {
    bg = { "#f7f8f9", "#14171c" }, card = { "#ffffff", "#20242c" }, line = { "#d5d9de", "#3a404b" },
    ink = { "#1c2127", "#eef1f5" }, soft = { "#5b6470", "#a3adba" }, chip = { "#eceff2", "#2d333d" },
    always = { "#0b7285", "#22b8cf" }, pass = { "#2b8a3e", "#51cf66" }, fail = { "#c92a2a", "#ff6b6b" },
    exhausted = { "#b35c00", "#ffa94d" },
    step = { "#7a8491", "#8d97a5" }, builder = { "#1971c2", "#4dabf7" }, reviewer = { "#c2410c", "#ff922b" },
    orchestrator = { "#5f3dc4", "#9775fa" }, coordinator = { "#2b8a3e", "#51cf66" },
    researcher = { "#946200", "#fcc419" }, scout = { "#087f5b", "#38d9a9" }, auditor = { "#a61e4d", "#f783ac" },
}

local function style()
    local light, dark = {}, {}
    for name, pair in pairs(colors) do
        for i, out in ipairs({ light, dark }) do
            out[#out + 1] = string.format(".f-%s{fill:%s}.s-%s{stroke:%s}", name, pair[i], name, pair[i])
        end
    end
    table.sort(light)
    table.sort(dark)
    return "text{font-family:system-ui,-apple-system,'Segoe UI',Roboto,sans-serif}"
        .. ".mono{font-family:ui-monospace,'SF Mono',Menlo,Consolas,monospace}"
        .. table.concat(light) .. "@media (prefers-color-scheme:dark){" .. table.concat(dark) .. "}"
end

local entities = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&apos;" }

local function escape(value)
    if not utf8.len(value) then return "?" end
    -- XML has no way to write these, not even escaped.
    return (value:gsub("[%z\1-\31\127]", " "):gsub("\239\191[\190\191]", ""):gsub("[&<>\"']", entities))
end

return function(graph, layout, outgoing, o)
    local out = {}
    local function add(format, ...) out[#out + 1] = string.format(format, ...) end
    local function width(value, size) return o.text_width(value) * size / 10 end
    local function text(x, y, value, size, weight, class, anchor)
        add('<text x="%.1f" y="%.1f" font-size="%s" font-weight="%d" class="%s"%s>%s</text>', x, y, tostring(size), weight, class,
            if anchor then ' text-anchor="' .. anchor .. '"' else "", escape(value))
    end
    local function mono_width(value, size) return (utf8.len(value) or #value) * size * 0.62 end
    -- Cut whole characters until the text fits.
    local function fit(value, size, room, measure)
        if not utf8.len(value) then return "?" end
        if measure(value, size) <= room then return value end
        local kept = ""
        for _, code in utf8.codes(value) do
            local more = kept .. utf8.char(code)
            if measure(more .. "…", size) > room then break end
            kept = more
        end
        return (kept:gsub("%s+$", "")) .. "…"
    end
    local function chip(x, y, label, fill, ink)
        local w = width(label, 9.5) + 12
        add('<rect x="%.1f" y="%.1f" width="%.1f" height="16" rx="8" class="f-%s"%s/>', x, y, w, fill,
            if fill == "chip" then "" else ' fill-opacity="0.16"')
        text(x + w * 0.5, y + 11.4, label, 9.5, 700, "f-" .. ink, "middle")
        return w
    end
    local function lines(title, room)
        if width(title, 12.5) <= room then return { title } end
        local first = ""
        for word in title:gmatch("%S+") do
            local more = if first == "" then word else first .. " " .. word
            if width(more, 12.5) > room then break end
            first = more
        end
        if first == "" then return { fit(title, 12.5, room, width) } end
        return { first, fit(title:sub(#first + 1):gsub("^%s+", ""), 12.5, room, width) }
    end

    -- The header may need more room than a narrow diagram.
    local raw_title = if graph.title == "" then "Untitled workflow" else graph.title
    local counts = #graph.steps .. (if #graph.steps == 1 then " step · " else " steps · ")
        .. #graph.edges .. (if #graph.edges == 1 then " link" else " links")
    local used, legend = {}, {}
    for _, edge in ipairs(graph.edges) do used[edge.outcome or "always"] = true end
    local legend_w = 0
    for _, key in ipairs({ "always", "pass", "fail", "exhausted" }) do
        if used[key] then
            legend[#legend + 1] = { key = key, x = legend_w, label = o.outcomes[key] }
            legend_w += width(o.outcomes[key], 10.5) + 26
        end
    end
    local w = math.max(layout.width, 360, width(counts, 10.5) + legend_w + 24) + 2 * PAD
    local h = layout.height + HEAD + PAD
    local title = fit(raw_title, 17, w - 2 * PAD, width)

    add('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d" role="img" aria-labelledby="t">',
        math.ceil(w), math.ceil(h), math.ceil(w), math.ceil(h))
    add('<title id="t">%s</title><style>%s</style>', escape(raw_title), style())
    add('<rect width="100%%" height="100%%" class="f-bg"/>')
    text(PAD, 30, title, 17, 700, "f-ink")
    text(PAD, 50, counts, 10.5, 500, "f-soft")
    for _, item in ipairs(legend) do
        local x = w - PAD - legend_w + item.x
        add('<circle cx="%.1f" cy="46.5" r="3.5" class="f-%s"/>', x + 12, item.key)
        text(x + 20, 50, item.label, 10.5, 600, "f-soft")
    end

    add('<g transform="translate(%.1f %d)">', (w - layout.width) * 0.5, HEAD)
    for _, item in ipairs(layout.paths) do
        local tone = item.edge.outcome or "always"
        add('<path d="%s" fill="none" stroke-width="1.6" class="s-%s"%s/>', item.d, tone,
            if item.back then ' stroke-dasharray="6 4"' else "")
        add('<circle cx="%.1f" cy="%.1f" r="3" class="f-%s"/><polygon points="%s" class="f-%s"/>', item.sx, item.sy, tone, item.arrow, tone)
    end
    for i, step in ipairs(graph.steps) do
        local box = layout.slots[step.id]
        if not box then continue end
        local preset = roles.of(step)
        local x, y, bw, bh = box.left, box.top, box.right - box.left, box.bottom - box.top
        local left, room = x + 12, bw - 22
        add('<clipPath id="c%d"><rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" rx="10"/></clipPath>', i, x, y, bw, bh)
        add('<rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" rx="10" class="f-card s-line"/>', x, y, bw, bh)
        add('<g clip-path="url(#c%d)"><rect x="%.1f" y="%.1f" width="4" height="%.1f" class="f-%s"/>', i, x, y, bh, preset.id)
        local at = left + chip(left, y + 9, preset.label, preset.id, "ink") + 3
        if graph.entry == step.id then
            at += chip(at, y + 9, "Start", "pass", "ink") + 3
        elseif #outgoing[step.id] == 0 then
            at += chip(at, y + 9, "End", "chip", "soft") + 3
        end
        if not layout.reachable[step.id] then
            chip(at, y + 9, "Not reachable", "fail", "ink")
        elseif step.skills and #step.skills > 0 then
            local label = #step.skills .. (if #step.skills == 1 then " skill" else " skills")
            local cw = width(label, 9.5) + 12
            if at + cw <= x + bw - 10 then chip(x + bw - 10 - cw, y + 9, label, "chip", "soft") end
        end
        local rows = lines(if step.title == "" then "Untitled step" else step.title, room)
        for n, row in ipairs(rows) do text(left, y + (if #rows == 1 then 47 else 41) + (n - 1) * 15, row, 12.5, 650, "f-ink") end
        -- The ID, then the model lines the pane draws: already wrapped to the card, so never cut.
        local last = y + bh - 11
        text(left, last - #box.lines * o.line_h, fit(step.id, 9.5, room, mono_width), 9.5, 400, "mono f-soft")
        for n, line in ipairs(box.lines) do
            text(left, last - (#box.lines - n) * o.line_h, line, 9.5, 400, "mono f-soft")
        end
        add("</g>")
    end
    -- Labels go last so no wire or card covers them.
    for _, item in ipairs(layout.paths) do
        local pill = item.pill
        if not pill then continue end
        add('<rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" rx="11" class="f-card s-line"/>', pill.x, pill.y, pill.w, pill.h)
        add('<circle cx="%.1f" cy="%.1f" r="3" class="f-%s"/>', pill.x + 10, pill.y + 11, item.edge.outcome or "always")
        text(pill.x + 17, pill.y + 14.6, item.label, 10.5, 600, "f-ink")
    end
    add("</g></svg>\n")
    return table.concat(out)
end
