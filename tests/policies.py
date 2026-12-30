"""Exercise P3 global policies, minimal counterexamples and Carly guards in isolated headless Tern."""

import json
from pathlib import Path
import re
import shutil

from p1 import sandbox, serve, until, without_commands
from p2 import menu_choice, select, select_edge

PROBE_MANIFEST = """schema = 1
id = "p3probe"
name = "P3 probe"
version = "0.1.0"
description = "Sandbox-only global policy semantics probe."
window = "window.luau"
"""

PROBE_WINDOW = r'''
local tern = require("tern")
local json = require("tern").json
local workflow = require("./workflow")
local proposal = require("./proposal")
local editor = require("./editor")
local commands = require("./commands")

local function eq(actual, expected, label)
    if actual ~= expected then
        error((label or "value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
end

local function truthy(value, label)
    if not value then error(label or "expected truthy value", 2) end
end

local function model(selector, effort, harness, backup)
    local row = { selector = selector, effort = effort or "medium" }
    if harness ~= nil then row.harness = harness end
    if backup ~= nil then row.backup = backup end
    return row
end

local function step(id, title, kind, m, extra)
    local row = { id = id, title = title, kind = kind or "task" }
    if m ~= nil then row.model = type(m) == "string" and model(m) or m end
    if extra then for k, v in pairs(extra) do row[k] = v end end
    return row
end

local function edge(id, from, to, outcome, opts)
    local row = { id = id, from = from, to = to, outcome = outcome or "always" }
    if opts then for k, v in pairs(opts) do row[k] = v end end
    return row
end

local function graph(title, steps, edges, entry, extra)
    local g = {
        version = 3, title = title, entry = entry or steps[1].id,
        separateAuthors = true, steps = steps, edges = edges,
    }
    if extra then for k, v in pairs(extra) do g[k] = v end end
    return g
end

local function v2_base()
    return {
        version = 2, title = "V2 baseline", entry = "build", separateAuthors = true,
        steps = {
            { id = "build", title = "Build", kind = "author",
              model = { selector = "fixture/claude-a", effort = "medium" } },
            { id = "review", title = "Review", kind = "review",
              model = { selector = "fixture/claude-b", effort = "high" } },
        },
        edges = { { id = "b-r", from = "build", to = "review", outcome = "always" } },
    }
end

local function find_transition(transitions, predicate)
    for _, transition in ipairs(transitions) do
        if predicate(transition) then return transition end
    end
    return nil
end

local function step_outcome(sim, state, outcome)
    local transitions = sim.transitions(state)
    local found
    for _, transition in ipairs(transitions) do
        if transition.outcome == outcome then
            if found then error("ambiguous outcome " .. tostring(outcome), 2) end
            found = transition
        end
    end
    truthy(found ~= nil, "transition " .. tostring(outcome))
    local next_state, err = sim.step(state, found)
    truthy(next_state ~= nil, "sim step: " .. tostring(err))
    return next_state, found
end

local function replay(graph, expected_stop)
    local session = editor.sim_start(graph, { source = "edit", revision = 1 })
    truthy(session.analysis ~= nil, "session analysis")
    local ok, err = editor.sim_replay_witness(session, graph)
    truthy(ok, "witness replay failed: " .. tostring(err))
    local last = session.history[#session.history] and session.history[#session.history].state
    truthy(last ~= nil, "replay state")
    if expected_stop ~= nil then eq(last.stop_reason, expected_stop, "replay stop_reason") end
    return session, last
end

local function path_ids(witness)
    local ids = {}
    for _, row in ipairs(witness.steps or {}) do ids[#ids + 1] = row.step_id end
    return table.concat(ids, ",")
end

local tests = {}

-- 1. Reviewer skipped before approved exit.
tests.negative_skipped_review = function()
    local g = graph("Skipped review", {
        step("build", "Build code", "author", "fixture/claude-a"),
        step("done", "Ship it", "task", nil, { exit = "approved" }),
    }, { edge("b-d", "build", "done") })
    local a = workflow.analyze(g)
    eq(a.ok, false, "ok")
    eq(a.complete, true, "complete")
    eq(a.status, "invalid", "status")
    eq(a.verdict, "violated", "verdict")
    eq(a.witness.kind, "unapproved_exit", "witness kind")
    truthy(a.error:find("Unapproved exit: Ship it", 1, true), "error text")
    eq(path_ids(a.witness), "build,done", "minimal witness path")
    local _, last = replay(g, "unapproved_exit")
    eq(last.step.id, "done", "replay exit step")
    return "P3 negative: skipping review before an approved exit yields violated unapproved_exit with minimal witness"
end

-- 2. Reviewer exists only in another branch.
tests.negative_other_branch_review = function()
    local g = graph("Other branch review", {
        step("start", "Start", "task"),
        step("review", "Review branch", "review", "fixture/claude-b"),
        step("approved", "Approved end", "task", nil, { exit = "approved" }),
        step("open", "Open end", "task", nil, { exit = "open" }),
    }, {
        edge("s-r", "start", "review", "pass"),
        edge("s-a", "start", "approved", "fail"),
        edge("r-a", "review", "approved", "pass"),
        edge("r-o", "review", "open", "fail"),
    })
    local a = workflow.analyze(g)
    eq(a.verdict, "violated", "verdict")
    eq(a.witness.kind, "unapproved_exit", "witness kind")
    eq(path_ids(a.witness), "start,approved", "unreviewed branch witness")
    eq(a.witness.steps[2].edge_id, "s-a", "unreviewed edge")
    eq(a.witness.steps[2].outcome, "fail", "unreviewed outcome")
    local _, last = replay(g, "unapproved_exit")
    eq(last.step.id, "approved", "replay exit")
    return "P3 negative: a reviewer only in another branch still fails the unreviewed branch with unapproved_exit"
end

-- 3. Author writes after review approval before approved exit.
tests.negative_write_after_approval = function()
    local g = graph("Write after approval", {
        step("build1", "First build", "author", "fixture/claude-a"),
        step("review", "Review", "review", "fixture/claude-b"),
        step("build2", "Second build", "author", "fixture/claude-c"),
        step("done", "Done", "task", nil, { exit = "approved" }),
        step("open", "Open", "task", nil, { exit = "open" }),
    }, {
        edge("b-r", "build1", "review"),
        edge("r-pass", "review", "build2", "pass"),
        edge("r-fail", "review", "open", "fail"),
        edge("b2-done", "build2", "done"),
    })
    local a = workflow.analyze(g)
    eq(a.verdict, "violated", "verdict")
    eq(a.witness.kind, "unapproved_exit", "witness kind")
    eq(path_ids(a.witness), "build1,review,build2,done", "witness path")
    local _, last = replay(g, "unapproved_exit")
    eq(last.step.id, "done", "replay exit")
    return "P3 negative: a builder writing after a review pass invalidates approval before the approved exit"
end

-- 4. Backup model conflict (self_review alias and same_family with backups).
tests.negative_backup_conflict = function()
    local self_review = graph("Backup self-review", {
        step("build", "Backup builder", "author",
            model("fixture/claude-prime", "medium", nil, model("fixture/shared-model", "high"))),
        step("review", "Alias reviewer", "review", model("other/shared-model", "high")),
    }, { edge("b-r", "build", "review") })
    local a = workflow.analyze(self_review)
    eq(a.verdict, "violated", "self-review verdict")
    eq(a.witness.kind, "self_review", "self-review witness kind")
    eq(a.witness.reviewer, "other/shared-model", "alias reviewer")
    truthy(a.error:find("backup fixture/shared-model", 1, true), "self-review lists backup")
    local session, last = replay(self_review, "self_review")
    eq(session.history[1].state.model.backup_used, true, "replay started on builder backup")
    eq(last.conflict, "other/shared-model", "replay conflict")

    local author_backup = graph("Author backup family", {
        step("build", "Family builder", "author",
            model("fixture/gpt-4", "medium", nil, model("fixture/claude-haiku", "high"))),
        step("review", "Family reviewer", "review", model("fixture/claude-opus", "high")),
    }, { edge("b-r", "build", "review") }, nil, { separateFamilies = true })
    local b = workflow.analyze(author_backup)
    eq(b.verdict, "violated", "author backup family verdict")
    eq(b.witness.kind, "same_family", "author backup family witness kind")
    eq(b.witness.reviewer, "fixture/claude-opus", "author backup family reviewer")
    eq(b.witness.family, "claude", "author backup family")
    truthy(b.error:find("Same model family:", 1, true), "family error")
    local _, family_last = replay(author_backup, "same_family")
    eq(family_last.model.selector, "fixture/claude-opus", "family replay reviewer")
    eq(family_last.conflict, "fixture/claude-opus", "family replay conflict")

    local review_backup = graph("Reviewer backup family", {
        step("build", "Claude builder", "author", "fixture/claude-haiku"),
        step("review", "Backup reviewer", "review",
            model("fixture/gemini-pro", "medium", nil, model("fixture/claude-sonnet", "high"))),
    }, { edge("b-r", "build", "review") }, nil, { separateFamilies = true })
    local c = workflow.analyze(review_backup)
    eq(c.verdict, "violated", "review backup family verdict")
    eq(c.witness.kind, "same_family", "review backup family witness kind")
    eq(c.witness.reviewer, "fixture/claude-sonnet", "review backup reviewer")
    local _, review_last = replay(review_backup, "same_family")
    eq(review_last.model.selector, "fixture/claude-sonnet", "replay chose reviewer backup")
    eq(review_last.stop_reason, "same_family", "review backup replay stop")
    return "P3 negative: backup models trigger both self_review aliases and same_family conflicts and replay cleanly"
end

-- 5. Indeterminable model family when separateFamilies is true.
tests.negative_unknown_family = function()
    local g = graph("Unknown family", {
        step("build", "Opaque builder", "author", "fixture/sol"),
        step("review", "Claude reviewer", "review", "fixture/claude-opus"),
    }, { edge("b-r", "build", "review") }, nil, { separateFamilies = true })
    local a = workflow.analyze(g)
    eq(a.ok, false, "ok")
    eq(a.complete, false, "complete")
    eq(a.status, "incomplete", "status")
    eq(a.verdict, "unverified", "verdict")
    eq(a.witness, nil, "unverified has no counterexample")
    eq(a.error, "Model family cannot be determined for fixture/sol on Opaque builder. "
        .. "Choose a recognized model family or turn off Family separation.", "unknown author error")
    local sim = assert(workflow.simulator(g))
    local initial = assert(sim.initial())
    eq(initial.stop_reason, "unverified_family", "simulator unknown author stop")
    truthy(initial.error:find("fixture/sol", 1, true), "simulator error names model")

    local g2 = graph("Unknown review backup", {
        step("build", "Known builder", "author", "fixture/gemini-pro"),
        step("review", "Mixed review", "review",
            model("fixture/claude-sonnet", "medium", nil, model("fixture/unknown-model", "high"))),
    }, { edge("b-r", "build", "review") }, nil, { separateFamilies = true })
    local b = workflow.analyze(g2)
    eq(b.verdict, "unverified", "unknown review backup verdict")
    eq(b.error, "Model family cannot be determined for fixture/unknown-model on Mixed review. "
        .. "Choose a recognized model family or turn off Family separation.", "unknown review backup error")
    local sim2 = assert(workflow.simulator(g2))
    local state = assert(sim2.initial())
    local backup_transition = find_transition(sim2.transitions(state), function(t) return t.use_backup end)
    truthy(backup_transition, "review backup transition")
    local after = assert(sim2.step(state, backup_transition))
    eq(after.stop_reason, "unverified_family", "simulator unknown review backup stop")
    truthy(after.error:find("fixture/unknown-model", 1, true), "simulator review backup error")

    local coord = graph("Custom coordinator entry", {
        step("coord", "Coordinator", "task", "fixture/custom-coord"),
        step("build", "Build", "author", "fixture/gpt-4"),
        step("review", "Review", "review", "fixture/claude-opus"),
        step("done", "Done", "task"),
    }, {
        edge("c-b", "coord", "build"),
        edge("b-r", "build", "review"),
        edge("r-d", "review", "done"),
    }, "coord", { separateFamilies = true })
    local coord_analysis = workflow.analyze(coord)
    eq(coord_analysis.ok, true, "custom coordinator entry valid: " .. tostring(coord_analysis.error))
    eq(coord_analysis.verdict, "verified", "custom coordinator entry verdict")
    local coord_sim = assert(workflow.simulator(coord))
    local coord_state = assert(coord_sim.initial())
    eq(coord_state.stop_reason, nil, "custom coordinator entry does not halt")
    eq(coord_state.error, nil, "custom coordinator entry has no error")
    truthy(#coord_sim.transitions(coord_state) > 0, "custom coordinator entry has transitions")
    coord_state = assert(step_outcome(coord_sim, coord_state, "always"))
    eq(coord_state.step.id, "build", "custom coordinator advances to builder")
    return "P3 negative: separateFamilies refuses unverified author/review families without halting task entries"
end

-- 6. Exhaustion reaching an approved exit.
tests.negative_exhausted_to_approved = function()
    local function invalid_target(target, label)
        local g = graph("Invalid shared exit " .. label, {
            step("build", "Build", "author", "fixture/claude-a"),
            step("review", "Review", "review", "fixture/claude-b"),
            step("done", "Approved end", "task", nil, { exit = "approved" }),
            step("blocked", "Blocked end", "task", nil, { exit = "blocked" }),
        }, {
            edge("b-r", "build", "review"),
            edge("r-pass", "review", "done", "pass"),
            edge("r-fail", "review", "build", "fail", { maxRounds = 1 }),
            edge("r-out", "review", "blocked", "exhausted"),
        }, nil, { maxReviewRounds = 2, reviewExhaustedTo = target })
        local a = workflow.analyze(g)
        eq(a.ok, false, label .. " ok")
        eq(a.verdict, "impossible", label .. " verdict")
        truthy(a.error ~= nil and a.error:find("Open or Blocked end step", 1, true), label .. " error")
        local sim, sim_err = workflow.simulator(g)
        eq(sim, nil, label .. " simulator nil")
        truthy(sim_err ~= nil, label .. " simulator error")
    end
    invalid_target("done", "approved")
    invalid_target("build", "builder")
    invalid_target("review", "reviewer")

    local g = graph("Link exhausted to approved", {
        step("build", "Build", "author", "fixture/claude-a"),
        step("review", "Review", "review", "fixture/claude-b"),
        step("done", "Approved end", "task", nil, { exit = "approved" }),
    }, {
        edge("b-r", "build", "review"),
        edge("r-pass", "review", "done", "pass"),
        edge("r-fail", "review", "build", "fail", { maxRounds = 1 }),
        edge("r-out", "review", "done", "exhausted"),
    })
    local a = workflow.analyze(g)
    eq(a.ok, false, "exhausted violation ok")
    eq(a.verdict, "violated", "exhausted violation verdict")
    eq(a.witness.kind, "unapproved_exit", "exhausted violation witness")
    local last_row = a.witness.steps[#a.witness.steps]
    eq(last_row.step_id, "done", "exhausted witness destination")
    eq(last_row.edge_id, "r-out", "exhausted witness edge")
    eq(last_row.outcome, "exhausted", "exhausted witness outcome")
    local _, last = replay(g, "unapproved_exit")
    eq(last.step.id, "done", "replay exhausted exit")

    local pass_g = graph("Pass link exhausted to approved", {
        step("build", "Build", "author", "fixture/claude-a"),
        step("review", "Review", "review", "fixture/claude-b"),
        step("check", "Check", "task"),
        step("done", "Approved end", "task", nil, { exit = "approved" }),
    }, {
        edge("b-r", "build", "review"),
        edge("r-pass", "review", "check", "pass", { maxRounds = 1 }),
        edge("r-fail", "review", "check", "fail", { maxRounds = "unlimited" }),
        edge("c-r", "check", "review"),
        edge("r-out", "review", "done", "exhausted"),
    })
    local pass_analysis = workflow.analyze(pass_g)
    eq(pass_analysis.ok, false, "pass exhaustion ok")
    eq(pass_analysis.verdict, "violated", "pass exhaustion verdict")
    eq(pass_analysis.witness.kind, "unapproved_exit", "pass exhaustion witness")
    local pass_sim = assert(workflow.simulator(pass_g))
    local pass_state = assert(pass_sim.initial())
    pass_state = assert(step_outcome(pass_sim, pass_state, "always"))
    eq(pass_state.step.id, "review", "pass exhaustion first review")
    pass_state = assert(step_outcome(pass_sim, pass_state, "pass"))
    eq(pass_state.step.id, "check", "pass exhaustion check")
    pass_state = assert(step_outcome(pass_sim, pass_state, "always"))
    eq(pass_state.step.id, "review", "pass exhaustion second review")
    local pass_next, pass_transition = step_outcome(pass_sim, pass_state, "pass")
    eq(pass_transition.reason.outcome, "exhausted", "pass exhaustion edge outcome")
    eq(pass_transition.edge_id, "r-out", "pass exhaustion edge")
    eq(pass_next.step.id, "done", "pass exhaustion destination")
    eq(pass_next.stop_reason, "unapproved_exit", "simulator matches analyze on pass exhaustion")
    eq(pass_next.approved, false, "pass exhaustion clears approval")
    local _, pass_last = replay(pass_g, "unapproved_exit")
    eq(pass_last.step.id, "done", "pass exhaustion replay")
    return "P3 negative: reviewExhaustedTo rejects approved/builder/reviewer exits; exhausted pass/links to approved fail unapproved_exit"
end

-- 7. Fourth review round after escalation and shared-limit priority.
tests.negative_review_limit = function()
    local g = graph("Fourth review", {
        step("build", "Build", "author", "fixture/claude-a"),
        step("r1", "Review 1", "review", "fixture/claude-b"),
        step("r2", "Review 2", "review", "fixture/claude-b"),
        step("r3", "Review 3", "review", "fixture/claude-b"),
        step("r4", "Review 4", "review", "fixture/claude-c"),
        step("open", "Open end", "task", nil, { exit = "open" }),
    }, {
        edge("b-r1", "build", "r1"),
        edge("r1-pass", "r1", "r2", "pass"),
        edge("r1-fail", "r1", "open", "fail"),
        edge("r2-pass", "r2", "r3", "pass"),
        edge("r2-fail", "r2", "open", "fail"),
        edge("r3-pass", "r3", "r4", "pass"),
        edge("r3-fail", "r3", "open", "fail"),
        edge("r4-pass", "r4", "open", "pass"),
        edge("r4-fail", "r4", "open", "fail"),
    }, nil, { maxReviewRounds = 3, reviewExhaustedTo = "open" })
    local a = workflow.analyze(g)
    eq(a.ok, false, "review limit ok")
    eq(a.verdict, "violated", "review limit verdict")
    eq(a.witness.kind, "review_limit", "review limit witness kind")
    truthy(a.error:find("Review limit exceeded: more than 3 review rounds reached on this path.", 1, true), "review limit error")
    eq(path_ids(a.witness), "build,r1,r2,r3,r4", "review limit witness path")
    local session, last = replay(g, "review_limit")
    eq(last.step.id, "r4", "replay stops at fourth review")
    eq(last.review_rounds.used, 4, "replay counts four reviews")
    eq(last.review_rounds.remaining, 0, "replay remaining clamps at zero")

    local shared = graph("Shared limit wins", {
        step("prep", "Prep", "task"),
        step("build", "Build", "author", "fixture/claude-a"),
        step("review", "Review", "review", "fixture/claude-b"),
        step("escalate", "Escalate builder", "author", "fixture/claude-c"),
        step("open", "Open end", "task", nil, { exit = "open" }),
    }, {
        edge("p-b", "prep", "build", "pass"),
        edge("p-e", "prep", "escalate", "fail"),
        edge("b-r", "build", "review"),
        edge("r-pass", "review", "open", "pass"),
        edge("r-fail", "review", "build", "fail", { maxRounds = 2 }),
        edge("r-out", "review", "escalate", "exhausted"),
    }, "prep", { maxReviewRounds = 3, reviewExhaustedTo = "open" })
    local shared_analysis = workflow.analyze(shared)
    eq(shared_analysis.ok, true, "shared limit graph valid: " .. tostring(shared_analysis.error))
    eq(shared_analysis.verdict, "verified", "shared limit graph verified")
    local sim = assert(workflow.simulator(shared))
    local state = assert(sim.initial())
    local visited = { state.step.id }
    local function record(next_state)
        state = next_state
        visited[#visited + 1] = state.step.id
        return state
    end
    record((step_outcome(sim, state, "pass")))
    record((step_outcome(sim, state, "always")))
    eq(state.step.id, "review", "review round 1")
    eq(state.review_rounds.used, 1, "used 1")
    record((step_outcome(sim, state, "fail")))
    eq(state.step.id, "build", "retry to build after first fail")
    record((step_outcome(sim, state, "always")))
    eq(state.review_rounds.used, 2, "used 2")
    record((step_outcome(sim, state, "fail")))
    record((step_outcome(sim, state, "always")))
    eq(state.review_rounds.used, 3, "used 3")
    local transitions = sim.transitions(state)
    truthy(find_transition(transitions, function(t) return t.outcome == "fail" and t.reason.to_step == "build" end) == nil,
        "no normal retry on third failure")
    truthy(find_transition(transitions, function(t) return t.reason.to_step == "escalate" end) == nil,
        "no escalation builder on third failure")
    local exhausted = find_transition(transitions, function(t) return t.reason.exhausted_scope == "global" end)
    truthy(exhausted, "global exhaustion transition")
    eq(exhausted.outcome, "exhausted", "global exhaustion outcome")
    eq(exhausted.reason.to_step, "open", "global exhaustion destination")
    eq(exhausted.reason.exhausted_on, "r-fail", "global exhaustion source link")
    eq(exhausted.reason.rounds.exhausted, true, "global rounds exhausted")
    eq(exhausted.reason.rounds.exhausted_scope, "global", "global rounds scope")
    local after = assert(sim.step(state, exhausted))
    eq(after.step.id, "open", "landed on open exit")
    eq(after.stop_reason, "end", "open exit terminal")
    eq(after.approved, false, "not approved after shared exhaustion")
    eq(after.review_rounds.used, 3, "no fourth review")
    visited[#visited + 1] = after.step.id
    truthy(not table.find(visited, "escalate"), "shared limit fired before escalation builder")
    local build_count = 0
    for _, id in ipairs(visited) do if id == "build" then build_count += 1 end end
    eq(build_count, 3, "no extra builder after the shared limit")

    local limit_and_self = graph("Review limit beats self-review", {
        step("build", "Build", "author", "fixture/claude-c"),
        step("r1", "Review 1", "review", "fixture/claude-b"),
        step("r2", "Review 2", "review", "fixture/claude-b"),
        step("r3", "Review 3", "review", "fixture/claude-b"),
        step("r4", "Review 4", "review", "fixture/claude-c"),
        step("open", "Open end", "task", nil, { exit = "open" }),
    }, {
        edge("b-r1", "build", "r1"),
        edge("r1-pass", "r1", "r2", "pass"),
        edge("r1-fail", "r1", "open", "fail"),
        edge("r2-pass", "r2", "r3", "pass"),
        edge("r2-fail", "r2", "open", "fail"),
        edge("r3-pass", "r3", "r4", "pass"),
        edge("r3-fail", "r3", "open", "fail"),
        edge("r4-pass", "r4", "open", "pass"),
        edge("r4-fail", "r4", "open", "fail"),
    }, nil, { maxReviewRounds = 3, reviewExhaustedTo = "open" })
    local lsa = workflow.analyze(limit_and_self)
    eq(lsa.ok, false, "review limit vs self-review ok")
    eq(lsa.verdict, "violated", "review limit vs self-review verdict")
    eq(lsa.witness.kind, "review_limit", "review limit wins witness kind")
    eq(path_ids(lsa.witness), "build,r1,r2,r3,r4", "review limit wins witness path")
    local _, lsa_last = replay(limit_and_self, "review_limit")
    eq(lsa_last.step.id, "r4", "review limit replay stops at r4")
    eq(lsa_last.conflict, nil, "review limit has no self-review conflict")
    return "P3 negative: a fourth review is review_limit (even with self-review) and the shared limit wins over retry/escalation"
end

-- 8. Graph over state budget is unverified, never verified.
tests.negative_state_budget = function()
    local g = graph("Budget chain", {
        step("s1", "Step 1", "task"),
        step("s2", "Step 2", "task"),
        step("s3", "Step 3", "task"),
        step("s4", "Step 4", "task", nil, { exit = "open" }),
    }, {
        edge("e1", "s1", "s2"),
        edge("e2", "s2", "s3"),
        edge("e3", "s3", "s4"),
    })
    local a = workflow.analyze(g, { state_limit = 2 })
    eq(a.ok, false, "budget ok")
    eq(a.complete, false, "budget complete")
    eq(a.status, "incomplete", "budget status")
    eq(a.verdict, "unverified", "budget verdict")
    eq(a.states_visited, 2, "budget visited")
    eq(a.error, "Too many paths to check. Simplify the links or limits.", "budget error")
    return "P3 negative: exceeding the state budget reports unverified/incomplete and never verified"
end

-- 9. Incompatible reader, no silent downgrade, unsupported versions.
tests.compatibility = function()
    local v2 = v2_base()
    local v2a = workflow.analyze(v2)
    truthy(v2a.ok and v2a.verdict == "verified", "v2 baseline valid")
    eq(v2.version, 2, "v2 untouched")
    local v2up = workflow.upgrade(v2)
    eq(v2up.version, 2, "v2 upgrade stays v2")
    eq(v2up.separateFamilies, nil, "no separateFamilies")
    eq(v2up.maxReviewRounds, nil, "no maxReviewRounds")
    eq(v2up.reviewExhaustedTo, nil, "no reviewExhaustedTo")
    eq(v2up.steps[1].exit, nil, "no step exit")
    local v3up = workflow.upgrade_to_v3(v2)
    eq(v3up.version, 3, "upgrade_to_v3 version")
    eq(v2.version, 2, "upgrade_to_v3 does not mutate original")
    eq(v2.steps[1].exit, nil, "original steps untouched")

    local v2auto = v2_base()
    v2auto.autoMerge = true
    truthy(workflow.analyze(v2auto).ok, "v2 autoMerge still only needs review + separateAuthors")

    local v3auto = graph("Auto v3 without exit", {
        step("build", "Build", "author", "fixture/gpt-4"),
        step("review", "Review", "review", "fixture/claude-opus"),
    }, { edge("b-r", "build", "review") })
    v3auto.autoMerge = true
    local v3auto_result = workflow.analyze(v3auto)
    eq(v3auto_result.ok, false, "v3 autoMerge needs approved exit")
    truthy(v3auto_result.error:find("Approved exit step", 1, true), "v3 autoMerge error")

    local function rejected_v2(field, mutate, label)
        local g = v2_base()
        mutate(g)
        local a = workflow.analyze(g)
        eq(a.ok, false, label .. " analyze")
        eq(a.verdict, "impossible", label .. " verdict")
        truthy(workflow.validate(g) ~= nil, label .. " validate")
        local sim, sim_err = workflow.simulator(g)
        eq(sim, nil, label .. " simulator nil")
        truthy(sim_err ~= nil, label .. " simulator error")
        local conv, conv_err = workflow.conversion_draft(json.encode(g))
        eq(conv, nil, label .. " conversion nil")
        truthy(conv_err ~= nil, label .. " conversion error")
        local markdown = "```panoptes-workflow\n" .. json.encode(g) .. "\n```\n"
        local parsed, parse_err = workflow.parse(markdown)
        eq(parsed, nil, label .. " parse nil")
        truthy(parse_err ~= nil, label .. " parse error")
        return field
    end
    rejected_v2("separateFamilies", function(g) g.separateFamilies = true end, "v2 with separateFamilies")
    rejected_v2("maxReviewRounds", function(g) g.maxReviewRounds = 2 end, "v2 with maxReviewRounds")
    rejected_v2("reviewExhaustedTo", function(g) g.reviewExhaustedTo = "build" end, "v2 with reviewExhaustedTo")
    rejected_v2("exit", function(g) g.steps[1].exit = "approved" end, "v2 with step exit")

    local v3 = graph("V3 compatible", {
        step("build", "Build", "author", "fixture/gpt-4"),
        step("review", "Review", "review", "fixture/claude-opus"),
        step("done", "Done", "task", nil, { exit = "approved" }),
        step("open", "Open", "task", nil, { exit = "open" }),
    }, {
        edge("b-r", "build", "review"),
        edge("r-pass", "review", "done", "pass"),
        edge("r-fail", "review", "open", "fail"),
    }, nil, { separateFamilies = true, maxReviewRounds = 2, reviewExhaustedTo = "open" })
    truthy(workflow.analyze(v3).ok, "v3 graph valid")
    local markdown = "```panoptes-workflow\n" .. json.encode(v3) .. "\n```\n"
    local parsed = assert(workflow.parse(markdown))
    eq(parsed.version, 3, "parse keeps v3")
    eq(parsed.separateFamilies, true, "parse keeps separateFamilies")
    eq(parsed.maxReviewRounds, 2, "parse keeps maxReviewRounds")
    eq(parsed.reviewExhaustedTo, "open", "parse keeps reviewExhaustedTo")
    local upgraded = workflow.upgrade(v3)
    eq(upgraded.version, 3, "upgrade keeps v3")
    eq(upgraded.steps[3].exit, "approved", "upgrade keeps exits")
    local conv = assert(workflow.conversion_draft(json.encode(v3)))
    eq(conv.version, 3, "conversion accepts v3")

    local section = commands.section(v2)
    truthy(section ~= nil, "v2 commands exist")
    truthy(section:find("**Policy.**", 1, true) == nil, "v2 commands have no policy block")
    local v3section = commands.section(v3)
    truthy(v3section ~= nil, "v3 commands exist")
    truthy(v3section:find("**Policy.**", 1, true) ~= nil, "v3 commands have policy block")
    truthy(v3section:find("Static checks do not replace verifying the actual HEAD commit before merging.", 1, true) ~= nil,
        "v3 commands runtime reminder")

    for _, version in ipairs({ 4, 99 }) do
        local bad = { version = version, title = "Future", entry = "a", separateAuthors = true,
            steps = { { id = "a", title = "A", kind = "task" } }, edges = {} }
        local bad_markdown = "```panoptes-workflow\n" .. json.encode(bad) .. "\n```\n"
        local graph_parsed, parse_err = workflow.parse(bad_markdown)
        eq(graph_parsed, nil, "version " .. version .. " parse nil")
        eq(parse_err, "This workflow version is not supported.", "version " .. version .. " parse error")
        local conv_bad, conv_bad_err = workflow.conversion_draft(json.encode(bad))
        eq(conv_bad, nil, "version " .. version .. " conversion nil")
        eq(conv_bad_err, "Only version 2 or 3 workflows are supported.", "version " .. version .. " conversion error")
        local ana_bad = workflow.analyze(bad)
        eq(ana_bad.ok, false, "version " .. version .. " analyze invalid")
        eq(ana_bad.verdict, "impossible", "version " .. version .. " verdict")
        local sim_bad, sim_bad_err = workflow.simulator(bad)
        eq(sim_bad, nil, "version " .. version .. " simulator nil")
        truthy(sim_bad_err ~= nil, "version " .. version .. " simulator error")
    end

    eq(workflow.model_family("anthropic/claude-sonnet-4-5"), "claude", "claude family")
    eq(workflow.model_family("openai/gpt-5.2"), "openai", "gpt family")
    eq(workflow.model_family("openai/o3-mini"), "openai", "o-series family")
    eq(workflow.model_family("openai/codex-mini"), "openai", "codex family")
    eq(workflow.model_family("google/gemini-2.5-pro"), "gemini", "gemini family")
    eq(workflow.model_family("deepseek/deepseek-r1"), "deepseek", "deepseek family")
    eq(workflow.model_family("meta/llama-4"), "meta", "llama family")
    eq(workflow.model_family("meta/muse-1"), "meta", "muse family")
    eq(workflow.model_family("mistral/mistral-large"), "mistral", "mistral family")
    eq(workflow.model_family("mistral/mixtral-8x7b"), "mistral", "mixtral family")
    eq(workflow.model_family("mistral/codestral"), "mistral", "codestral family")
    eq(workflow.model_family("mistral/devstral"), "mistral", "devstral family")
    eq(workflow.model_family("qwen/qwen-max"), "qwen", "qwen family")
    eq(workflow.model_family("qwen/qwq-32b"), "qwen", "qwq family")
    eq(workflow.model_family("xai/grok-4"), "xai", "grok family")
    eq(workflow.model_family("cohere/command-r"), "cohere", "command family")
    eq(workflow.model_family("moonshot/kimi-k2"), "moonshot", "kimi family")
    eq(workflow.model_family("zhipu/glm-4"), "zhipu", "glm family")
    eq(workflow.model_family("minimax/minimax-m1"), "minimax", "minimax family")
    eq(workflow.model_family("fixture/sol"), nil, "unknown family")
    return "P3 negative: v2 strictly rejects v3 fields, v3 does not degrade, and versions 4/99 are rejected everywhere"
end

-- 10. Carly cannot weaken protections or enable autoMerge.
tests.carly_guard = function()
    local g = graph("Carly guard", {
        step("build", "Build", "author", "fixture/gpt-4"),
        step("review", "Review", "review", "fixture/claude-opus"),
        step("done", "Approved end", "task", nil, { exit = "approved" }),
        step("open", "Open end", "task", nil, { exit = "open" }),
    }, {
        edge("b-r", "build", "review"),
        edge("r-pass", "review", "done", "pass"),
        edge("r-fail", "review", "open", "fail"),
    }, nil, { separateFamilies = true, maxReviewRounds = 3, reviewExhaustedTo = "open" })
    local draft = { graph = g, revision = 4, selected = "build" }
    local snap = proposal.snapshot(draft, "build")
    eq(snap.revision, 4, "snapshot revision")
    eq(snap.view.version, 3, "snapshot v3 version")
    eq(snap.view.separateFamilies, true, "snapshot separateFamilies")
    eq(snap.view.maxReviewRounds, 3, "snapshot maxReviewRounds")
    eq(snap.view.reviewExhaustedTo, "open", "snapshot reviewExhaustedTo")
    local by_id = {}
    for _, row in ipairs(snap.view.steps) do by_id[row.id] = row end
    eq(by_id.done.exit, "approved", "snapshot approved exit")
    eq(by_id.open.exit, "open", "snapshot open exit")
    eq(by_id.build.exit, nil, "snapshot no exit on builder")

    local v2snap = proposal.snapshot({ graph = v2_base(), revision = 1, selected = "build" }, "build")
    local view_keys = {}
    for key in pairs(v2snap.view) do view_keys[#view_keys + 1] = key end
    table.sort(view_keys)
    eq(table.concat(view_keys, ","), "edges,entry,selected,separateAuthors,steps", "v2 snapshot view keys")
    for _, row in ipairs(v2snap.view.steps) do
        for key in pairs(row) do
            truthy(key == "id" or key == "kind" or key == "role" or key == "grade" or key == "model",
                "v2 snapshot step key " .. key)
        end
    end

    local function rejected(ops, fragment)
        local out, changes, err = proposal.build(g, { version = 1, operations = ops })
        eq(out, nil, "rejected candidate")
        truthy(err ~= nil, "rejected error")
        if fragment then truthy(err:find(fragment, 1, true), "error text: " .. tostring(err)) end
        return changes
    end
    rejected({ { kind = "set_policy", autoMerge = true } }, "protected policy setting")
    rejected({ { kind = "set_edge", edge = "r-pass", separateAuthors = false } }, "protected policy setting")
    rejected({ { kind = "set_route", edge = "r-pass", separateFamilies = false } }, "protected policy setting")
    rejected({ { kind = "set_title", step = "build", title = "Build", autoMerge = true } }, "protected policy setting")
    rejected({ { kind = "set_route", edge = "r-pass", maxReviewRounds = 5 } }, "protected policy setting")
    rejected({ { kind = "set_route", edge = "r-pass", reviewExhaustedTo = "done" } }, "protected policy setting")
    rejected({ { kind = "set_title", step = "done", title = "X", exit = "approved" } }, "protected policy setting")
    rejected({ { kind = "remove_step", step = "open" } }, "cannot remove the shared review limit exit")
    rejected({ { kind = "remove_step", step = "done" } }, "protected policy setting")
    rejected({ { kind = "set_role", step = "done", role = "builder" } }, "Only a task step can have an exit kind")
    local attack_graph, attack_changes, attack_err = proposal.build(g, {
        version = 1,
        operations = {
            { kind = "rename_step", step = "done", id = "old-done" },
            { kind = "rename_step", step = "open", id = "old-open" },
            { kind = "add_step", id = "done", title = "Reused ID", role = "step" },
            { kind = "remove_step", step = "old-done" },
        },
    })
    eq(attack_graph, nil, "rename-reuse attack rejected")
    eq(attack_err, "The proposal cannot change protected policy settings.", "rename-reuse attack error")

    local candidate, changes, err = proposal.build(g, {
        version = 1, operations = { { kind = "set_title", step = "build", title = "Build v3" } },
    })
    truthy(candidate ~= nil and err == nil, "valid v3 proposal accepted: " .. tostring(err))
    eq(candidate.version, 3, "proposal keeps version 3")
    eq(candidate.separateFamilies, true, "proposal keeps separateFamilies")
    eq(candidate.maxReviewRounds, 3, "proposal keeps maxReviewRounds")
    eq(candidate.reviewExhaustedTo, "open", "proposal keeps reviewExhaustedTo")
    local done_step
    for _, row in ipairs(candidate.steps) do if row.id == "done" then done_step = row end end
    eq(done_step.exit, "approved", "proposal keeps approved exit")
    truthy(#changes == 1, "valid proposal change count")

    local renamed, _, rename_err = proposal.build(g, {
        version = 1, operations = { { kind = "rename_step", step = "open", id = "open-exit" } },
    })
    truthy(renamed ~= nil and rename_err == nil, "rename accepted: " .. tostring(rename_err))
    eq(renamed.reviewExhaustedTo, "open-exit", "rename follows reviewExhaustedTo")
    eq(renamed.version, 3, "rename keeps version 3")
    return "P3 negative: Carly proposals reject every protected policy change, keep v3 settings, and follow renames"
end

-- Positive 1. Third approval after escalation.
tests.positive_third_approval = function()
    local g = graph("Third approval", {
        step("build", "Build", "author", "fixture/claude-a"),
        step("easy-review", "Easy review", "review", "fixture/claude-b"),
        step("fix", "Fix", "task"),
        step("medium-build", "Medium build", "author", "fixture/claude-c"),
        step("medium-review", "Medium review", "review", "fixture/claude-b"),
        step("approved", "Approved end", "task", nil, { exit = "approved" }),
        step("open", "Open end", "task", nil, { exit = "open" }),
    }, {
        edge("b-er", "build", "easy-review"),
        edge("er-pass", "easy-review", "approved", "pass"),
        edge("er-fix", "easy-review", "fix", "fail", { maxRounds = 1 }),
        edge("er-out", "easy-review", "medium-build", "exhausted"),
        edge("fix-er", "fix", "easy-review"),
        edge("mb-mr", "medium-build", "medium-review"),
        edge("mr-pass", "medium-review", "approved", "pass"),
        edge("mr-fail", "medium-review", "open", "fail"),
    }, "build", { maxReviewRounds = 3, reviewExhaustedTo = "open" })
    local a = workflow.analyze(g)
    eq(a.ok, true, "third approval valid: " .. tostring(a.error))
    eq(a.verdict, "verified", "third approval verdict")
    local sim = assert(workflow.simulator(g))
    local state = assert(sim.initial())
    local ids = { state.step.id }
    local function record(next_state)
        state = next_state
        ids[#ids + 1] = state.step.id
        return state
    end
    record((step_outcome(sim, state, "always")))
    eq(state.step.id, "easy-review", "easy review 1")
    eq(state.review_rounds.used, 1, "used 1")
    record((step_outcome(sim, state, "fail")))
    eq(state.step.id, "fix", "fix after fail 1")
    record((step_outcome(sim, state, "always")))
    eq(state.review_rounds.used, 2, "used 2")
    local failed, transition = step_outcome(sim, state, "fail")
    eq(transition.reason.exhausted_on, "er-fix", "link exhaustion")
    record(failed)
    eq(state.step.id, "medium-build", "escalated to medium build")
    record((step_outcome(sim, state, "always")))
    eq(state.step.id, "medium-review", "medium review 3")
    eq(state.review_rounds.used, 3, "used 3")
    record((step_outcome(sim, state, "pass")))
    eq(state.step.id, "approved", "approved exit reached")
    eq(state.stop_reason, "end", "approved exit ends")
    eq(state.approved, true, "approved after pass")
    eq(state.review_rounds.remaining, 0, "limit fully used")
    eq(table.concat(ids, ","), "build,easy-review,fix,easy-review,medium-build,medium-review,approved", "full path")
    return "P3 positive: third review after escalation passes and reaches an approved exit verified"
end

-- Positive 2. Third rejection with open PR routes directly to the open exit.
tests.positive_third_rejection = function()
    local g = graph("Third rejection", {
        step("build", "Build", "author", "fixture/claude-a"),
        step("review", "Review", "review", "fixture/claude-b"),
        step("approved", "Approved end", "task", nil, { exit = "approved" }),
        step("open", "Open end", "task", nil, { exit = "open" }),
    }, {
        edge("b-r", "build", "review"),
        edge("r-pass", "review", "approved", "pass"),
        edge("r-fail", "review", "build", "fail", { maxRounds = "unlimited" }),
    }, "build", { maxReviewRounds = 3, reviewExhaustedTo = "open" })
    local a = workflow.analyze(g)
    eq(a.ok, true, "third rejection valid: " .. tostring(a.error))
    eq(a.verdict, "verified", "third rejection verdict")
    local sim = assert(workflow.simulator(g))
    local state = assert(sim.initial())
    local ids = { state.step.id }
    local function record(next_state)
        state = next_state
        ids[#ids + 1] = state.step.id
        return state
    end
    for round = 1, 2 do
        record((step_outcome(sim, state, "always")))
        eq(state.step.id, "review", "review round " .. round)
        eq(state.review_rounds.used, round, "used " .. round)
        record((step_outcome(sim, state, "fail")))
        eq(state.step.id, "build", "back to build after failure " .. round)
    end
    record((step_outcome(sim, state, "always")))
    eq(state.review_rounds.used, 3, "third review")
    local transitions = sim.transitions(state)
    truthy(find_transition(transitions, function(t) return t.outcome == "fail" and t.reason.to_step == "build" end) == nil,
        "third failure must not start a new builder")
    local exhausted = find_transition(transitions, function(t) return t.reason.exhausted_scope == "global" end)
    truthy(exhausted, "shared exhaustion transition")
    eq(exhausted.reason.to_step, "open", "third rejection goes to open exit")
    eq(exhausted.reason.exhausted_on, "r-fail", "exhausted_on fail link")
    eq(exhausted.outcome, "exhausted", "exhausted outcome")
    record((assert(sim.step(state, exhausted))))
    eq(state.step.id, "open", "open exit reached")
    eq(state.stop_reason, "end", "open exit ends")
    eq(state.approved, false, "not approved")
    eq(state.review_rounds.used, 3, "no fourth review")
    eq(table.concat(ids, ","), "build,review,build,review,build,review,open", "no extra builder or reviewer")
    return "P3 positive: third rejection hits the shared limit and routes directly to the open exit"
end

-- Positive 3. Simple v3 workflow without publishing.
tests.positive_simple_v3 = function()
    local g = graph("Simple v3", {
        step("plan", "Plan", "task"),
        step("build", "Build", "author", "fixture/claude-a"),
        step("review", "Review", "review", "fixture/claude-b"),
        step("done", "Done", "task"),
    }, {
        edge("p-b", "plan", "build"),
        edge("b-r", "build", "review"),
        edge("r-d", "review", "done"),
    }, "plan")
    eq(g.autoMerge, nil, "autoMerge off")
    local a = workflow.analyze(g)
    eq(a.ok, true, "simple v3 valid: " .. tostring(a.error))
    eq(a.verdict, "verified", "simple v3 verdict")
    local sim = assert(workflow.simulator(g))
    local state = assert(sim.initial())
    state = assert(step_outcome(sim, state, "always"))
    eq(state.step.id, "build", "build")
    state = assert(step_outcome(sim, state, "always"))
    eq(state.step.id, "review", "review")
    state = assert(step_outcome(sim, state, "always"))
    eq(state.step.id, "done", "done")
    eq(state.stop_reason, "end", "terminal end")
    return "P3 positive: a simple v3 workflow without exits or autoMerge stays verified and simulates cleanly"
end

-- Positive 4. Existing v2 workflow stays version 2 with no policy block.
tests.positive_v2_stable = function()
    local g = v2_base()
    local a = workflow.analyze(g)
    eq(a.ok, true, "v2 valid")
    eq(a.verdict, "verified", "v2 verdict")
    eq(g.version, 2, "v2 stays 2")
    local section = commands.section(g)
    truthy(section ~= nil, "v2 section")
    truthy(section:find("**Policy.**", 1, true) == nil, "v2 no policy block")
    local markdown = "prefix\n\n```panoptes-workflow\n" .. json.encode(g) .. "\n```\n\nsuffix\n"
    local parsed, err = workflow.parse(markdown)
    truthy(parsed ~= nil and err == nil, "v2 parse: " .. tostring(err))
    eq(parsed.version, 2, "v2 parse stays 2")
    return "P3 positive: an existing v2 workflow remains version 2 without any v3 policy block"
end

tern.carly.export("run", {
    sig = "(name: string) -> {ok: boolean, message: string}",
    doc = "Run one Panoptes P3 policy test case in this sandbox.",
}, function(name, _cx, _call)
    local fn = tests[name]
    if not fn then return { ok = false, message = "unknown test: " .. tostring(name) } end
    local ok, result = pcall(fn)
    if not ok then return { ok = false, message = tostring(result) } end
    return { ok = true, message = result or name }
end)
'''

CASES = [
    "negative_skipped_review",
    "negative_other_branch_review",
    "negative_write_after_approval",
    "negative_backup_conflict",
    "negative_unknown_family",
    "negative_exhausted_to_approved",
    "negative_review_limit",
    "negative_state_budget",
    "compatibility",
    "carly_guard",
    "positive_third_approval",
    "positive_third_rejection",
    "positive_simple_v3",
    "positive_v2_stable",
]

STABLE = "p3-v2-stable"
UPGRADE = "p3-v2-upgrade"
COMMANDS_RE = re.compile(rb"<!-- panoptes:commands.*?<!-- /panoptes:commands -->\n", re.S)


def v2_graph(title):
    return {
        "version": 2,
        "title": title,
        "entry": "build",
        "separateAuthors": True,
        "steps": [
            {"id": "build", "title": "Build module", "kind": "author",
             "model": {"selector": "fixture/gpt-4", "effort": "medium"}},
            {"id": "gate", "title": "Gate checks", "kind": "task"},
            {"id": "review", "title": "Claude review", "kind": "review",
             "model": {"selector": "fixture/claude-opus", "effort": "high"}},
            {"id": "done", "title": "Done", "kind": "task"},
            {"id": "rejected", "title": "Rejected", "kind": "task"},
            {"id": "blocked", "title": "Blocked", "kind": "task"},
        ],
        "edges": [
            {"id": "b-g", "from": "build", "to": "gate", "outcome": "always"},
            {"id": "g-pass", "from": "gate", "to": "review", "outcome": "pass"},
            {"id": "g-fail", "from": "gate", "to": "blocked", "outcome": "fail"},
            {"id": "r-pass", "from": "review", "to": "done", "outcome": "pass"},
            {"id": "r-fail", "from": "review", "to": "rejected", "outcome": "fail"},
        ],
    }


def document(graph, slug):
    prefix = (
        f"---\nname: {slug}\ndescription: \"Synthetic P3 workflow\"\n---\n\n"
        "Keep this intro prose.\n\n"
    ).encode()
    payload = json.dumps(graph, indent=2, sort_keys=True).encode()
    suffix = b"```\n\nKeep this outro prose.\n"
    return prefix + b"```panoptes-workflow\n" + payload + b"\n" + suffix


def parse_block(data):
    match = re.search(rb"```panoptes-workflow\n(.*?)\n```", data, re.S)
    assert match, data
    return json.loads(match[1])


def commands_part(data):
    matches = COMMANDS_RE.findall(data)
    assert len(matches) == 1, matches
    return matches[0]


def install_probe(work):
    probe = work / "probe"
    probe.mkdir(mode=0o700)
    for name in ("workflow.luau", "roles.luau", "harnesses.luau", "commands.luau", "guide.luau",
                 "proposal.luau", "editor.luau"):
        shutil.copyfile(work / "package" / name, probe / name)
    (probe / "plugin.toml").write_text(PROBE_MANIFEST, "utf-8")
    (probe / "window.luau").write_text(PROBE_WINDOW, "utf-8")
    return probe


def run_probe_case(t, name):
    marker = "P3_RESULT "
    code = f'print("{marker}" .. tern.json.encode(await(plugins.p3probe.run({json.dumps(name)}))))'
    t.ctl("carly lua " + json.dumps(code))
    result = t.ctl("state")["carly"]["last_tool"]
    assert not result["error"], result
    line = next((line for line in result["text"].splitlines() if line.startswith(marker)), None)
    assert line, result
    payload = json.loads(line[len(marker):])
    assert payload["ok"], f"{name}: {payload['message']}"
    print(payload["message"])
    t.ctl("carly close")


def open_slug(t, slug, title):
    t.open_skill(slug)
    t.expect(".pa-editor", "Saved", title)


def clean_edit_save(t, title, slug, commits_previous=None):
    t.click(".pa-action-edit")
    t.view("settings")
    t.fill("workflow-title", title)
    t.click(".pa-action-preview")
    t.expect(".pa-editor", "Check changes")
    t.click(".pa-action-save")
    t.expect(".pa-notice", f"Saved {slug}")
    t.expect(".pa-editor", "Saved")


def drive_ui(t, checkout, stable_target, upgrade_target):
    t.ctl("size 1420 1240 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance light")
    t.ctl("plugins load " + json.dumps(str(checkout.parent / "package")))
    t.ctl("plugins run plugin.panoptes.open")
    t.expect(".pa-header", "Panoptes")
    t.fill("path", checkout)
    t.click(".pa-action-choose")
    t.expect(".pa-skills-workflows", STABLE, UPGRADE)

    # Existing v2 stays untouched unless the user explicitly upgrades.
    stable_original = stable_target.read_bytes()
    open_slug(t, STABLE, "Stable v2")
    t.click(".pa-action-edit")
    t.view("settings")
    t.expect(".pa-settings", "Version 3 policies")
    t.expect(".pa-action-upgrade-v3", "Upgrade draft to v3")
    assert t.ctl("tree #pa-max-review-rounds")["count"] == 0
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    assert stable_target.read_bytes() == stable_original

    clean_edit_save(t, "Stable v2 one", STABLE)
    first = stable_target.read_bytes()
    first_graph = parse_block(first)
    assert first_graph["version"] == 2 and "separateFamilies" not in first_graph
    assert "maxReviewRounds" not in first_graph and "reviewExhaustedTo" not in first_graph
    assert all("exit" not in step for step in first_graph["steps"])
    assert b"**Policy.**" not in first
    first_commands = commands_part(first)
    assert b"panoptes:commands" in first_commands
    assert without_commands(first) == document(first_graph, STABLE)

    clean_edit_save(t, "Stable v2 two", STABLE)
    second = stable_target.read_bytes()
    assert parse_block(second)["version"] == 2
    assert commands_part(second) == first_commands, "v2 commands must be byte-identical across saves"
    assert without_commands(second) == document(parse_block(second), STABLE)
    assert b"Keep this intro prose." in second and b"Keep this outro prose." in second
    print("Tern P3: existing v2 workflow stayed version 2 with byte-identical commands and untouched prose.")

    # Explicit v2 -> v3 upgrade, settings and exit kinds, diff preview, save, and reopen.
    upgrade_original = upgrade_target.read_bytes()
    open_slug(t, UPGRADE, "Upgrade v2")
    t.click(".pa-action-edit")
    t.view("settings")
    t.expect(".pa-settings", "Version 3 policies")
    t.click(".pa-action-upgrade-v3")
    t.expect(".pa-settings", "Version 3", "Static checks do not replace verifying the actual HEAD commit before merging.")
    until(lambda: t.ctl('tree .pa-action-toggle-separate-families[aria-checked="false"]')["count"] == 1,
          "family separation switch off")
    until(lambda: t.ctl("tree #pa-max-review-rounds")["count"] == 1, "shared review limit input")
    until(lambda: t.ctl("tree #pa-review-exhausted-to")["count"] == 1, "shared review limit exit menu")
    assert upgrade_target.read_bytes() == upgrade_original

    t.view("flow")
    select(t, "step", "done")
    t.expect(".pa-inspector", "Exit kind")
    menu_choice(t, "step-exit", "Approved (mergeable)")
    t.expect('[data-pa-step="done"] .pa-node-pill-exit-approved', "Approved")
    select(t, "step", "rejected")
    menu_choice(t, "step-exit", "Open (unapproved)")
    t.expect('[data-pa-step="rejected"] .pa-node-pill-exit-open', "Open")
    select(t, "step", "blocked")
    menu_choice(t, "step-exit", "Blocked")
    t.expect('[data-pa-step="blocked"] .pa-node-pill-exit-blocked', "Blocked")

    t.view("settings")
    t.fill("max-review-rounds", "3")
    t.expect("#pa-review-exhausted-to", "Rejected · Open")
    menu_choice(t, "review-exhausted-to", "Blocked · Blocked")
    t.expect("#pa-review-exhausted-to", "Blocked · Blocked")
    menu_choice(t, "review-exhausted-to", "Rejected · Open")
    t.expect("#pa-review-exhausted-to", "Rejected · Open")
    t.click(".pa-action-toggle-separate-families")
    until(lambda: t.ctl('tree .pa-action-toggle-separate-families[aria-checked="true"]')["count"] == 1,
          "family separation switch on")

    t.click(".pa-action-preview")
    t.expect(".pa-editor", "Check changes")
    t.expect(".pa-markdown", '"version": 3', '"maxReviewRounds": 3', '"reviewExhaustedTo": "rejected"',
             '"separateFamilies": true', '"exit": "approved"')
    assert upgrade_target.read_bytes() == upgrade_original, "Preview must not write"
    t.click(".pa-action-save")
    t.expect(".pa-notice", f"Saved {UPGRADE}")
    t.expect(".pa-editor", "Saved")

    saved = upgrade_target.read_bytes()
    graph = parse_block(saved)
    assert graph["version"] == 3
    assert graph["separateAuthors"] is True
    assert graph["separateFamilies"] is True
    assert graph["maxReviewRounds"] == 3
    assert graph["reviewExhaustedTo"] == "rejected"
    steps = {row["id"]: row for row in graph["steps"]}
    assert steps["done"]["exit"] == "approved"
    assert steps["rejected"]["exit"] == "open"
    assert steps["blocked"]["exit"] == "blocked"
    assert "exit" not in steps["build"] and "exit" not in steps["review"]
    assert without_commands(saved) == document(graph, UPGRADE)
    saved_commands = commands_part(saved)
    assert b"**Policy.**" in saved_commands
    assert b"Shared review limit" in saved_commands and b"Family separation" in saved_commands
    assert b"Static checks do not replace verifying the actual HEAD commit before merging." in saved_commands
    print("Tern P3: explicit upgrade previewed version 3, saved losslessly with policy block, and kept surrounding prose.")

    open_slug(t, UPGRADE, "Upgrade v2")
    t.view("settings")
    t.expect(".pa-settings", "Version 3", "Family separation", "On", "Shared review limit",
             "3 review rounds shared across the run", "When review limit is reached: Rejected",
             "Static checks do not replace verifying the actual HEAD commit before merging.")
    assert t.ctl("tree .pa-action-toggle-separate-families")["count"] == 0
    assert t.ctl("tree .pa-switch")["count"] == 0
    t.view("flow")
    t.expect('[data-pa-step="done"] .pa-node-pill-exit-approved', "Approved")
    t.expect('[data-pa-step="rejected"] .pa-node-pill-exit-open', "Open")
    t.expect('[data-pa-step="blocked"] .pa-node-pill-exit-blocked', "Blocked")
    t.click('[data-pa-step="rejected"]')
    t.expect(".pa-inspector", "Exit kind", "Open (unapproved)")

    t.view("simulate")
    t.expect(".pa-sim-panel", "Simulator", "Verified")
    t.expect(".pa-sim-mode", "Read only")
    assert upgrade_target.read_bytes() == saved, "Saved simulation must not write"

    # Make the fail route land on the approved exit in the draft only; replay its witness.
    t.click(".pa-action-edit")
    t.expect(".pa-editor", "Editing")
    select_edge(t, "review", "r-fail")
    menu_choice(t, "destination", "Done")
    t.expect(".pa-inspector", "Done")
    t.view("simulate")
    t.expect(".pa-sim-panel", "Simulator", "Violated", "Unapproved exit")
    t.expect(".pa-sim-issue", "Unapproved exit", "Done")
    t.expect(".pa-sim-witness", "Done", "Claude review")
    t.click(".pa-action-sim-witness")
    t.expect(".pa-sim-stop", "Stopped: unapproved exit at Done")
    t.expect(".pa-sim-current", "Done", "Not approved")
    t.expect('[data-pa-step="done"].pa-node-sim-conflict', "Done")
    assert upgrade_target.read_bytes() == saved, "Simulation must not write"
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    assert upgrade_target.read_bytes() == saved, "Cancelling the violating draft must keep the saved file"
    print("Tern P3: reopened v3 settings and pills persisted; the simulator replayed the unapproved-exit witness.")


def main():
    with sandbox() as (work, checkout, env):
        probe = install_probe(work)
        with serve(work, checkout, env) as t:
            t.ctl("plugins load " + json.dumps(str(probe)))
            for name in CASES:
                run_probe_case(t, name)
    with sandbox() as (work, checkout, env):
        skills = checkout / ".agents" / "skills"
        stable_target = skills / STABLE / "SKILL.md"
        upgrade_target = skills / UPGRADE / "SKILL.md"
        stable_target.parent.mkdir(parents=True)
        stable_target.write_bytes(document(v2_graph("Stable v2"), STABLE))
        upgrade_target.parent.mkdir(parents=True)
        upgrade_target.write_bytes(document(v2_graph("Upgrade v2"), UPGRADE))
        with serve(work, checkout, env) as t:
            drive_ui(t, checkout, stable_target, upgrade_target)
    print("P3 policies: global policies, minimal counterexamples, simulator replay and Carly guards verified.")


if __name__ == "__main__":
    main()
