local tern = require("tern")
local storage = require("./storage")
require("./carly-window")

tern.command({
    id = "open",
    title = "Open Panoptes",
    icon = "workflow",
    run = function(cx)
        local host = cx.hosts:current()
        if host and host.address and host.address ~= "" then
            cx:toast("error", "Panoptes needs a local Tern session")
            return
        end
        local focused = cx.session:focused()
        local pane = focused and cx.session:pane(focused)
        local _, err = cx.layout:tab({
            name = "Panoptes",
            launch = { block = "panoptes.workflow", args = { pane and pane.cwd or "" } },
        })
        if err then cx:toast("error", "Could not open Panoptes", err) end
    end,
})

local function complete(cx, key, err)
    cx.hosts:send("local", { op = "complete", key = key, error = err }):next(function(reply, failure, next_cx)
        if failure or reply.error then next_cx:toast("error", "Panoptes", failure or reply.error) end
    end)
end

local function open_in_editor(cx, target)
    for _, pane in ipairs(cx.session:panes()) do
        if pane.path == target then return true end
    end
    return false
end

local function write_preview(cx, key, request)
    local target = request.path .. "/.agents/skills/" .. request.slug .. "/SKILL.md"
    local open_error = "The file is open in an editor. Close it before saving."
    if open_in_editor(cx, target) then
        complete(cx, key, open_error)
        return
    end
    storage({ op = "stage" }, function(stage, err, next_cx)
        next_cx = next_cx or cx -- A process that could not start reports synchronously.
        if err then
            complete(next_cx, key, err)
            return
        end
        local function discard(context, failure)
            storage({ op = "discard", stage = stage.directory }, function(_, _, fresh)
                complete(fresh or context, key, failure)
            end)
        end
        -- Tern edits a private document; the worker publishes only the checked bytes in the selected checkout.
        next_cx.docs:edit(stage.path, { find = stage.marker, replace = request.markdown }):next(function(_, edit_err, edit_cx)
            if edit_err then
                discard(edit_cx, edit_err)
                return
            end
            edit_cx.docs:save(stage.path):next(function(saved, save_err, save_cx)
                if save_err or not saved then
                    discard(save_cx, save_err or "Tern did not confirm the document save.")
                    return
                end
                if open_in_editor(save_cx, target) then
                    discard(save_cx, open_error)
                    return
                end
                request.stage = stage.directory
                storage(request, function(_, publish_err, fresh)
                    complete(fresh or save_cx, key, publish_err)
                end)
            end)
        end)
    end)
end

tern.route.link(function(link, cx)
    local key = link.url:match("^panoptes%-save://request/(%d+/%d+)$")
    if not key then return nil end
    cx.hosts:send("local", { op = "claim", key = key }):next(function(reply, err, fresh)
        if err or reply.error then
            fresh:toast("error", "Panoptes", err or reply.error)
        else
            write_preview(fresh, key, reply.request)
        end
    end)
    return { handled = true }
end)
