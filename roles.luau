local roles = {}

roles.order = {
    "step",
    "builder",
    "reviewer",
    "orchestrator",
    "coordinator",
    "researcher",
    "scout",
    "auditor",
}

roles.presets = {
    step = {
        id = "step",
        label = "Step",
        kind = "task",
        default_for_kind = true,
        summary = "General gate, decision or handoff.",
        model_hint = "Model optional",
        skill_hint = "Any check or routing skill",
        instructions = "Run the required check, report pass or fail with concrete evidence, and hand off cleanly.",
    },
    builder = {
        id = "builder",
        label = "Builder",
        kind = "author",
        default_for_kind = true,
        summary = "Writes code for an approved slice (tracked for self-review).",
        model_hint = "Exact model required",
        skill_hint = "Repo build, coding or framework skills",
        instructions = "Implement the approved slice within scope, run the required verification gates, and report concrete evidence. Do not expand scope.",
    },
    reviewer = {
        id = "reviewer",
        label = "Reviewer",
        kind = "review",
        default_for_kind = true,
        summary = "Independent blocking review (excluded from self-review).",
        model_hint = "Exact model required · cannot be an author",
        skill_hint = "Code review or checklist skills",
        instructions = "Review the diff independently against acceptance criteria. Cite findings with file:line evidence and return a clear pass/fail verdict.",
    },
    orchestrator = {
        id = "orchestrator",
        label = "Orchestrator",
        kind = "task",
        default_for_kind = false,
        summary = "Owns one approved task end to end and delegates work.",
        model_hint = "Recommended: strong reasoning model",
        skill_hint = "Task execution or repo conventions skills",
        instructions = "Own one approved task end to end: delegate discovery, implementation and review, verify the diff and gates, and close only with evidence.",
    },
    coordinator = {
        id = "coordinator",
        label = "Coordinator",
        kind = "task",
        default_for_kind = false,
        summary = "Manages queue, approvals and active sessions without coding.",
        model_hint = "Recommended: reliable planning model",
        skill_hint = "Run-level queue or governance skills",
        instructions = "Manage queue order, approvals and active sessions one at a time. Track status and handoffs without writing or reviewing code.",
    },
    researcher = {
        id = "researcher",
        label = "Researcher",
        kind = "task",
        default_for_kind = false,
        summary = "Deep read-only investigation and trade-off synthesis.",
        model_hint = "Recommended: strong synthesis model",
        skill_hint = "Documentation index or domain skills",
        instructions = "Gather primary facts and documentation, compare viable options with concrete trade-offs, and return a concise cited synthesis. Read-only.",
    },
    scout = {
        id = "scout",
        label = "Scout",
        kind = "task",
        default_for_kind = false,
        summary = "Fast read-only codebase reconnaissance and file mapping.",
        model_hint = "Recommended: fast, low-cost model",
        skill_hint = "Optional codebase search skills",
        instructions = "Map relevant files, symbols, dependencies and test entry points quickly. Read-only; return a compact handoff with exact paths.",
    },
    auditor = {
        id = "auditor",
        label = "Auditor",
        kind = "task",
        default_for_kind = false,
        summary = "Read-only audit against explicit security, perf or policy criteria.",
        model_hint = "Recommended: high-precision model",
        skill_hint = "Security, performance or compliance audit skills",
        instructions = "Audit against explicit criteria, report findings by severity with concrete file:line evidence, and make no edits.",
    },
}

local default_by_kind = {
    task = roles.presets.step,
    author = roles.presets.builder,
    review = roles.presets.reviewer,
}

function roles.by_id(id)
    if type(id) ~= "string" then return nil end
    return roles.presets[id]
end

function roles.of(step)
    if type(step) == "table" then
        if type(step.role) == "string" and roles.presets[step.role] then
            return roles.presets[step.role]
        end
        if type(step.kind) == "string" and default_by_kind[step.kind] then
            return default_by_kind[step.kind]
        end
    end
    return roles.presets.step
end

function roles.is_default_instructions(text)
    if text == nil or text == "" then return true end
    for _, id in ipairs(roles.order) do
        if roles.presets[id].instructions == text then return true end
    end
    return false
end

return roles
