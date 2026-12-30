local harnesses = require("harnesses")

local outcomes = { always = "Always", pass = "Pass", fail = "Fail", exhausted = "Out of tries" }
local grades = { any = "Any", easy = "Easy", medium = "Medium", hard = "Hard" }
local exits = { approved = "Approved", open = "Open", blocked = "Blocked" }
local exit_kinds = { none = "Not set", approved = "Approved (mergeable)", open = "Open (unapproved)", blocked = "Blocked" }

local function short_model(selector)
    if type(selector) ~= "string" or selector == "" then return "" end
    return selector:match("([^/]+)$") or selector
end

-- A model on one line; omp is the default harness and goes without saying.
local function model_line(model, name)
    return name .. (if model.effort and model.effort ~= "" then " · " .. model.effort else "")
        .. (if model.harness then " · " .. harnesses.labels[model.harness] else "")
end

-- The condition on a link. Rules on a model only come from older files.
local function edge_rule(edge)
    if edge.grade then return grades[edge.grade] .. " complexity" end
    if edge.when then return (if edge.when == "with" then "With " else "Without ") .. (edge.author or "no model") end
    return nil
end

local function tries_label(edge)
    return if edge.maxRounds == "unlimited" then "Until pass"
        else tostring(edge.maxRounds) .. (if edge.maxRounds == 1 then " retry" else " retries")
end

local function step_name(step)
    return if step.title == "" then step.id else step.title
end

return {
    outcomes = outcomes, grades = grades, exits = exits, exit_kinds = exit_kinds,
    short_model = short_model, model_line = model_line,
    edge_rule = edge_rule, tries_label = tries_label, step_name = step_name,
}
