local el = tern.kit.el
local controls = {}

function controls.send(action, value)
    return function(ui, ev) ui.send(ev.key, action, value or ev.value) end
end

-- Tern limits a node's whole key path to 128 bytes, and step IDs alone may take 64.
function controls.short_key(id)
    if #id <= 16 then return id end
    local hash = 5381
    for i = 1, #id do hash = (hash * 33 + id:byte(i)) % 4294967296 end
    return string.format("%s-%08x", id:sub(1, 7), hash)
end

function controls.button(parent, key, label, action, value, disabled, primary)
    return el(parent, key, "button", {
        class = "pa-button pa-action-" .. action .. (if primary then " pa-primary" else ""),
        text = label, disabled = if disabled then "" else nil,
        on = { click = controls.send(action, value) },
    })
end

-- gen remounts the field when something other than typing changes its value; Enter sends submit.
function controls.field(parent, key, label, value, action, limit, disabled, placeholder, gen, submit)
    local row = el(parent, key .. "-field-" .. tostring(gen or 0), "div", { class = "pa-field" })
    el(row, "label", "label", { text = label, ["for"] = "pa-" .. key })
    local input = el(row, key, "input", {
        id = "pa-" .. key, type = "text", value = value, maxlength = tostring(limit),
        placeholder = placeholder, ["aria-label"] = label, disabled = if disabled then "" else nil,
        on = { input = controls.send(action), submit = if submit then controls.send(submit) else nil },
    })
    return row, input
end

return controls
