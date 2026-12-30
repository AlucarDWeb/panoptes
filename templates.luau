-- Starting points for a new workflow. None names a model: those belong to the person who uses it.
-- A step without a model is done by the agent that runs the workflow.
local templates = {}

local function step(id, title, kind, role, instructions, grade, exit_kind)
    return {
        id = id, title = title, kind = kind, role = role, instructions = instructions, grade = grade, exit = exit_kind,
    }
end

local function link(id, from, to, outcome, grade, retries)
    return { id = id, from = from, to = to, outcome = outcome or "always", grade = grade, maxRounds = retries }
end

local function graph(title, steps, edges)
    return { version = 2, title = title, entry = steps[1].id, separateAuthors = true, steps = steps, edges = edges }
end

local function graph3(title, steps, edges, extra)
    local result = {
        version = 3, title = title, entry = steps[1].id, separateAuthors = true, steps = steps, edges = edges,
    }
    for key, value in pairs(extra or {}) do result[key] = value end
    return result
end

local build = "Implement only the planned scope. Add a test for each acceptance check and run it. Report what changed and the evidence."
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
        step("build", "Build", "author", nil, build),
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

local function arena()
    return graph3("Arena synthesis", {
        step("contract", "Contract", "task", "orchestrator",
            "Define one shared contract and explicit evaluation criteria before any candidate starts. State scope, constraints and what each criterion proves. Do not write the solution yourself."),
        step("candidate-a", "Candidate A", "author", "builder",
            "Implement the shared contract in isolation against the fixed criteria. Work only in your own worktree and do not read or depend on other candidates. Report what changed and evidence for every criterion."),
        step("candidate-b", "Candidate B", "author", "builder",
            "Implement the shared contract in isolation against the fixed criteria. Work only in your own worktree and do not read or depend on other candidates. Report what changed and evidence for every criterion."),
        step("judge", "Judge", "review", "reviewer",
            "Compare the candidate outputs blind and anonymously against the fixed criteria. Do not edit code. Return a motivated choice and the exact parts of each candidate to carry forward, with evidence."),
        step("synthesize", "Synthesize", "author", "builder",
            "Integrate the chosen solution with explicit provenance for every carried contribution. Keep only verified changes within scope and report what came from where."),
        step("verify", "Verify", "review", "reviewer",
            "Independently verify the synthesized diff against the original contract and its checks. Report pass or fail with file:line evidence and concrete findings on failure."),
        step("approved", "Approved", "task", "step",
            "Independent verification passed and the synthesized work is approved for a pull request or merge.", nil, "approved"),
        step("open-pr", "Open PR", "task", "step",
            "Stop without approval when the judge rejects the candidates or the review limit is exhausted. Report the evidence and leave the work for a pull request or hand-off.", nil, "open"),
        step("incomplete", "Incomplete", "task", "step",
            "Stop blocked when a required candidate fails, is cancelled or is missing. Report what completed and what stopped the run.", nil, "blocked"),
    }, {
        link("judge-pass", "judge", "synthesize", "pass"),
        link("judge-fail", "judge", "open-pr", "fail"),
        link("synthesize-verify", "synthesize", "verify", "always"),
        link("verify-pass", "verify", "approved", "pass"),
        link("verify-fail", "verify", "synthesize", "fail", nil, 1),
        link("verify-exhausted", "verify", "open-pr", "exhausted"),
    }, {
        maxReviewRounds = 3,
        reviewExhaustedTo = "open-pr",
        groups = {
            {
                id = "candidates", entry = "contract", join = "judge", onIncompleteTo = "incomplete",
                branches = {
                    { id = "candidate-a", steps = { "candidate-a" }, output = "arena/candidate-a", writeScope = "worktrees/candidate-a", required = true },
                    { id = "candidate-b", steps = { "candidate-b" }, output = "arena/candidate-b", writeScope = "worktrees/candidate-b", required = true },
                },
            },
        },
    })
end

local function adversarial_review()
    return graph3("Adversarial review", {
        step("scope", "Scope", "task", "orchestrator",
            "Provide one shared intent and the exact HEAD commit to each independent auditor without sharing findings between them."),
        step("auditor-a", "Auditor A", "task", "auditor",
            "Analyze the target independently, read-only. Classify each finding as reproducible proof (expected and observed result with command), static demonstration (reachable sequence), or hypothesis to verify. Cite file:line evidence."),
        step("auditor-b", "Auditor B", "task", "auditor",
            "Analyze the target independently, read-only. Classify each finding as reproducible proof (expected and observed result with command), static demonstration (reachable sequence), or hypothesis to verify. Cite file:line evidence."),
        step("consolidate", "Consolidate", "task", "coordinator",
            "Merge auditor findings by root cause, preserve disagreements and motivated exclusions, and list every contested finding with both sides. Do not edit code."),
        step("verify-contested", "Verify contested", "task", "auditor",
            "Verify contested findings in isolation, read-only. Reproduce each claim or check its static proof and report whether it holds, with evidence."),
        step("verdict", "Verdict", "review", "reviewer",
            "Render the final pass or fail verdict from verified evidence only. Never approve when a required proof is missing. Cite findings with file:line evidence."),
        step("approved", "Approved", "task", "step", "The review verdict passed on verified evidence; the review is approved.", nil, "approved"),
        step("open-review", "Open review", "task", "step",
            "Leave the review open without approval when findings block approval or the review budget is exhausted.", nil, "open"),
        step("incomplete", "Incomplete", "task", "step",
            "Stop blocked when a required auditor fails, is cancelled or is missing.", nil, "blocked"),
    }, {
        link("consolidate-verify", "consolidate", "verify-contested", "always"),
        link("verify-verdict", "verify-contested", "verdict", "always"),
        link("verdict-pass", "verdict", "approved", "pass"),
        link("verdict-fail", "verdict", "open-review", "fail"),
    }, {
        maxReviewRounds = 3,
        reviewExhaustedTo = "open-review",
        groups = {
            {
                id = "auditors", entry = "scope", join = "consolidate", onIncompleteTo = "incomplete",
                branches = {
                    { id = "auditor-a", steps = { "auditor-a" }, output = "review/auditor-a", required = true },
                    { id = "auditor-b", steps = { "auditor-b" }, output = "review/auditor-b", required = true },
                },
            },
        },
    })
end

local function research_council()
    return graph3("Research council", {
        step("frame", "Frame", "task", "orchestrator",
            "Frame the question, scope and the evidence that discriminates between hypotheses. Read-only: do not edit code."),
        step("hypothesis-a", "Hypothesis A", "task", "researcher",
            "Develop one independent hypothesis with discriminatory evidence and falsification checks. Read-only: do not edit code."),
        step("hypothesis-b", "Hypothesis B", "task", "researcher",
            "Develop one independent competing hypothesis with discriminatory evidence and falsification checks. Read-only: do not edit code."),
        step("synthesize", "Synthesize", "task", "researcher",
            "Synthesize findings across the branches while explicitly preserving dissents and open questions. Read-only: do not edit code."),
        step("incomplete", "Incomplete", "task", "step",
            "Stop blocked when a required hypothesis branch fails, is cancelled or is missing.", nil, "blocked"),
    }, {}, {
        groups = {
            {
                id = "hypotheses", entry = "frame", join = "synthesize", onIncompleteTo = "incomplete",
                branches = {
                    { id = "hypothesis-a", steps = { "hypothesis-a" }, output = "council/hypothesis-a", required = true },
                    { id = "hypothesis-b", steps = { "hypothesis-b" }, output = "council/hypothesis-b", required = true },
                },
            },
        },
    })
end

local function continuous_improvement()
    return graph3("Continuous improvement", {
        step("collect", "Collect", "task", "scout",
            "Collect recurring fixes and repeated user corrections, grouped by root cause and separating defects from preferences. Read-only: do not edit code or workflows."),
        step("design-prevention", "Design prevention", "task", "researcher",
            "Propose a prevention mechanism in priority order: architectural elimination, type constraint, automated check with remedy, behavioral test, or instruction only for judgment calls. Read-only: do not edit files."),
        step("counterproof", "Counterproof", "task", "auditor",
            "Test the proposed prevention mechanism against historical cases, read-only. Show that it catches the past bad case without breaking valid cases, with evidence."),
        step("proposal", "Proposal", "task", "coordinator",
            "Package the verified prevention proposal with sources and counterproof for explicit human approval. Never edit the workflow automatically.", nil, "open"),
        step("deferred", "Deferred", "task", "step",
            "Keep the item as an unapplied proposal when historical counterproof fails. Report the failed cases and what would need to change.", nil, "blocked"),
    }, {
        link("collect-design", "collect", "design-prevention", "always"),
        link("design-counterproof", "design-prevention", "counterproof", "always"),
        link("counterproof-pass", "counterproof", "proposal", "pass"),
        link("counterproof-fail", "counterproof", "design-prevention", "fail", nil, 1),
        link("counterproof-exhausted", "counterproof", "deferred", "exhausted"),
    })
end

local function audit()
    return graph3("Disjoint audit", {
        step("partition", "Partition", "task", "coordinator",
            "Split the codebase into disjoint audit areas with explicit criteria and coverage boundaries. Read-only: do not edit code."),
        step("area-a", "Area A", "task", "auditor",
            "Audit Area A independently and read-only. Report findings with file:line evidence, checked coverage and explicit gaps. Do not fix code or add tasks."),
        step("area-b", "Area B", "task", "auditor",
            "Audit Area B independently and read-only. Report findings with file:line evidence, checked coverage and explicit gaps. Do not fix code or add tasks."),
        step("consolidate", "Consolidate", "task", "coordinator",
            "Consolidate findings by root cause and severity with overall coverage and gaps. Never edit code or add tasks automatically."),
        step("incomplete", "Incomplete", "task", "step",
            "Stop blocked when a required audit area fails, is cancelled or is missing.", nil, "blocked"),
    }, {}, {
        groups = {
            {
                id = "areas", entry = "partition", join = "consolidate", onIncompleteTo = "incomplete",
                branches = {
                    { id = "area-a", steps = { "area-a" }, output = "audit/area-a", required = true },
                    { id = "area-b", steps = { "area-b" }, output = "audit/area-b", required = true },
                },
            },
        },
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
    { id = "arena", label = "Arena", slug = "arena-synthesis", graph = arena,
        summary = "Two isolated builders implement one contract, a blind judge chooses, synthesis integrates and a fresh reviewer verifies.",
        description = "Runs two isolated candidates against one shared contract, judges them anonymously, synthesizes the chosen work with provenance, and verifies the result independently." },
    { id = "adversarial-review", label = "Adversarial Review", slug = "adversarial-review", graph = adversarial_review,
        summary = "Two independent auditors analyze the same HEAD, consolidate findings, verify contested ones and render a verdict.",
        description = "Runs two independent read-only audits on the same commit, consolidates findings by root cause, verifies contested claims and returns a final verdict." },
    { id = "research-council", label = "Research Council", slug = "research-council", graph = research_council,
        summary = "Two competing research hypotheses with discriminatory evidence, synthesized with dissents. Changes no code.",
        description = "Frames a question, develops two competing hypotheses independently, and synthesizes the evidence with dissents and open questions. Changes no code." },
    { id = "continuous-improvement", label = "Continuous Improvement", slug = "continuous-improvement", graph = continuous_improvement,
        summary = "Collect recurring fixes, design prevention, counterproof it, and propose for human approval. Changes no code.",
        description = "Collects recurring fixes by root cause, designs a prevention mechanism, tests it against historical cases and packages an unapplied proposal for human approval." },
    { id = "audit", label = "Audit", slug = "disjoint-audit", graph = audit,
        summary = "Split the codebase into disjoint audit areas, audit independently and consolidate findings and gaps. Changes no code.",
        description = "Partitions the codebase into disjoint audit areas, audits them independently and read-only, and consolidates findings with coverage and gaps." },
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
