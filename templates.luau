-- Starting points for a new workflow. None names a model: those belong to the person who uses it.
-- A step without a model is done by the agent that runs the workflow.
local templates = {}

local function step(id, title, kind, role, instructions, grade)
    return { id = id, title = title, kind = kind, role = role, instructions = instructions, grade = grade }
end

local function link(id, from, to, outcome, grade, retries)
    return { id = id, from = from, to = to, outcome = outcome or "always", grade = grade, maxRounds = retries }
end

local function graph(title, steps, edges)
    return { version = 2, title = title, entry = steps[1].id, separateAuthors = true, steps = steps, edges = edges }
end

local check = "Run the tests and checks that the repository documents. For a visible change, look at the real screens too. Report pass or fail with the evidence, and give the builder concrete findings on a failure. Do not edit the code."
local review = "Read-only review of the diff. Give a verdict on each acceptance check with file:line evidence. Block only for defects in the agreed scope, and list the rest as notes."
local pull_request = "Check the diff for secrets and personal data. Create a branch from the main branch, commit, push it and open a pull request with what changes, the acceptance checks, the test and review results, and the known limits. Never push to the main branch. Give the user the link."
local handoff = "The work did not pass. Report what was done, why it stopped and what is still open. Leave the changes uncommitted and do not open a pull request."

-- Check and Review send failed work back to one step, then stop at the hand-off.
local function finish(steps, edges, back)
    for _, item in ipairs({
        step("pull-request", "Pull request", "task", nil, pull_request),
        step("handoff", "Hand-off", "task", nil, handoff),
    }) do table.insert(steps, item) end
    for _, from in ipairs({ "check", "review", "hard-review" }) do
        local present = false
        for _, item in ipairs(steps) do present = present or item.id == from end
        if not present then continue end
        if from ~= "check" then table.insert(edges, link(from .. "-pass", from, "pull-request", "pass")) end
        table.insert(edges, link(from .. "-fail", from, back, "fail", nil, 2))
        table.insert(edges, link(from .. "-exhausted", from, "handoff", "exhausted"))
    end
end

local function blank()
    return graph("New workflow", {
        step("step-1", "Prepare", "task"),
        step("step-2", "Review", "task"),
    }, { link("edge-1", "step-1", "step-2") })
end

local function feature()
    local steps = {
        step("plan", "Plan", "task", "orchestrator", "Define one task from the user's request: scope, what is left out, and acceptance checks as Given/When/Then scenarios. Ask the user only about choices that change the result."),
        step("build", "Build", "author", nil, "Implement only the planned scope. Add a test for each acceptance check and run it. Report what changed and the evidence."),
        step("check", "Check", "task", "auditor", check),
        step("review", "Review", "review", nil, review),
    }
    local edges = {
        link("plan-build", "plan", "build"),
        link("build-check", "build", "check"),
        link("check-pass", "check", "review", "pass"),
    }
    finish(steps, edges, "build")
    return graph("Build a feature", steps, edges)
end

local function bug_fix()
    local steps = {
        step("reproduce", "Reproduce", "task", "scout", "Reproduce the bug and find its cause. Report the exact steps, the expected and actual results, and the files involved. If it cannot be reproduced, stop and ask the user. Do not edit the code."),
        step("fix", "Fix", "author", nil, "Add a test that fails because of the bug, then fix the cause with the smallest change. Report the test failing before the fix and passing after it."),
        step("check", "Check", "task", "auditor", check),
        step("review", "Review", "review", nil, review),
    }
    local edges = {
        link("reproduce-fix", "reproduce", "fix"),
        link("fix-check", "fix", "check"),
        link("check-pass", "check", "review", "pass"),
    }
    finish(steps, edges, "fix")
    return graph("Fix a bug", steps, edges)
end

local function by_complexity()
    local build = "Implement only the planned scope. Add a test for each acceptance check and run it. Report what changed and the evidence."
    local steps = {
        step("plan", "Plan and rate", "task", "orchestrator", "Define one task from the user's request: scope, what is left out, and acceptance checks as Given/When/Then scenarios. Rate it easy, medium or hard and say why. When work comes back, pass on the findings and raise the rating if the task proved harder."),
        step("easy-build", "Build easy work", "author", nil, build, "easy"),
        step("medium-build", "Build medium work", "author", nil, build, "medium"),
        step("hard-build", "Build hard work", "author", nil, build, "hard"),
        step("check", "Check", "task", "auditor", check),
        step("review", "Review", "review", nil, review),
        step("hard-review", "Review hard work", "review", nil, review),
    }
    local edges = {}
    for _, grade in ipairs({ "easy", "medium", "hard" }) do
        table.insert(edges, link("plan-" .. grade, "plan", grade .. "-build", "always", grade))
        table.insert(edges, link(grade .. "-check", grade .. "-build", "check"))
        table.insert(edges, link("check-" .. grade, "check", if grade == "hard" then "hard-review" else "review", "pass", grade))
    end
    finish(steps, edges, "plan")
    return graph("Build by complexity", steps, edges)
end

local function research()
    return graph("Research a question", {
        step("scope", "Scope", "task", "orchestrator", "Turn the user's request into one question, what a useful answer must contain, and what is left out."),
        step("scout", "Map the code", "task", "scout", "Find the files, symbols and documents that matter for the question. Read-only: return exact paths and one line on each."),
        step("research", "Research", "task", "researcher", "Answer the question from primary sources and the mapped files. Compare the real options with their trade-offs, cite each claim, and say what is uncertain. Read-only."),
        step("report", "Report", "task", nil, "Check the citations, then give the user a short answer: recommendation, reasons, risks and open questions. Do not change the code."),
    }, {
        link("scope-scout", "scope", "scout"),
        link("scout-research", "scout", "research"),
        link("research-report", "research", "report"),
    })
end

templates.list = {
    { id = "blank", label = "Blank", slug = "", description = "", summary = "Two empty steps.", graph = blank },
    { id = "feature", label = "Feature", slug = "build-feature", graph = feature,
        summary = "Plan, build, check and review, then a pull request.",
        description = "Plans a feature, builds it, checks and reviews it, and opens a pull request." },
    { id = "bug-fix", label = "Bug fix", slug = "fix-bug", graph = bug_fix,
        summary = "Reproduce the bug, fix it with a test, check and review, then a pull request.",
        description = "Reproduces a bug, fixes it with a test, checks and reviews it, and opens a pull request." },
    { id = "by-complexity", label = "By complexity", slug = "build-by-complexity", graph = by_complexity,
        summary = "Easy, medium and hard work go to different builders, and hard work to its own reviewer.",
        description = "Rates a task and sends it to the builder and reviewer for its complexity, then opens a pull request." },
    { id = "research", label = "Research", slug = "research-question", graph = research,
        summary = "Map the code, compare the options and report. Changes no code.",
        description = "Researches a question in the code and its sources and reports back, without changing code." },
}

-- What the page needs to list them.
templates.choices = {}
for i, template in ipairs(templates.list) do
    templates.choices[i] = { id = template.id, label = template.label, summary = template.summary }
end

function templates.by_id(id)
    for _, template in ipairs(templates.list) do
        if template.id == id then return template end
    end
    return nil
end

return templates
