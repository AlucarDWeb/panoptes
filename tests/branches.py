"""Exercise P4 parallel branch groups and explicit joins in isolated headless Tern."""

import json
from pathlib import Path
import re
import shutil

from p1 import sandbox, serve, until, without_commands

PROBE_MANIFEST = """schema = 1
id = "p4branchesprobe"
name = "P4 branches probe"
version = "0.1.0"
description = "Sandbox-only parallel branch semantics probe."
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

local function branch(id, steps, output, scope, required)
    local row = { id = id, steps = steps, output = output }
    if scope ~= nil then row.writeScope = scope end
    if required ~= nil then row.required = required end
    return row
end

local function group(id, entry, join, branches, extra)
    local row = { id = id, entry = entry, join = join, branches = branches }
    if extra then for k, v in pairs(extra) do row[k] = v end end
    return row
end

local function base_graph(opts)
    opts = opts or {}
    local scope_b = "src/b"
    if opts.scope_b ~= nil then
        if opts.scope_b == false then scope_b = nil else scope_b = opts.scope_b end
    end
    local steps = {
        step("plan", "Plan branches", "task"),
        step("a-build", "Build module A", "author", model("fixture/author-a", "medium"), { grade = "medium" }),
        step("a-review", "Review module A", "review", model("fixture/review-a", "high")),
        step("b-build", "Build module B", "author", model("fixture/author-b", "low"), { grade = "easy" }),
        step("b-review", "Review module B", "review", model("fixture/review-b", "medium")),
        step("synth", "Synthesize results", "task"),
        step("final-review", "Final review", "review", model(opts.judge or "fixture/judge", "high")),
        step("done", "Done", "task", nil, { exit = "approved" }),
        step("rejected", "Rejected", "task", nil, { exit = "open" }),
    }
    if opts.author_a_backup then
        steps[2].model.backup = model(opts.author_a_backup, "low")
    end
    if opts.author_a_selector then steps[2].model.selector = opts.author_a_selector end
    if opts.judge_backup then steps[7].model.backup = model(opts.judge_backup, "low") end
    local edges = {
        edge("a-int", "a-build", "a-review"),
        edge("b-int", "b-build", "b-review"),
        edge("synth-final", "synth", "final-review"),
        edge("final-pass", "final-review", "done", "pass"),
        edge("final-fail", "final-review", "rejected", "fail"),
    }
    local branches = {
        branch("a", { "a-build", "a-review" }, "out/a", opts.scope_a or "src/a"),
        branch("b", { "b-build", "b-review" }, opts.output_b or "out/b", scope_b, opts.required_b),
    }
    local group_extra = { exclusive = opts.exclusive or { "build-lock" } }
    if opts.on_incomplete ~= nil then group_extra.onIncompleteTo = opts.on_incomplete end
    local extra = {
        version = 3, title = "Parallel branches", entry = "plan", separateAuthors = true,
        maxReviewRounds = opts.max_rounds or 5, reviewExhaustedTo = "rejected",
        steps = steps, edges = edges,
        groups = { group("g1", "plan", "synth", branches, group_extra) },
    }
    if opts.no_review_limit then
        extra.maxReviewRounds, extra.reviewExhaustedTo = nil, nil
    end
    return extra
end

local function find_trans(transitions, predicate)
    for _, transition in ipairs(transitions) do
        if predicate(transition) then return transition end
    end
    return nil
end

local function sim_start(graph)
    local sim, err = workflow.simulator(graph)
    truthy(sim ~= nil, "simulator: " .. tostring(err))
    local state, init_err = sim.initial({})
    truthy(state ~= nil, "sim.initial: " .. tostring(init_err))
    return sim, state
end

local function apply(sim, state, predicate, label)
    local transitions = sim.transitions(state)
    local transition = find_trans(transitions, predicate)
    truthy(transition ~= nil, "transition: " .. tostring(label))
    local next_state, err = sim.step(state, transition)
    truthy(next_state ~= nil, "sim.step: " .. tostring(err))
    return next_state, transition
end

local function branch_complete(branch_id, status, use_backup)
    return function(t)
        return t.action == "branch_complete" and t.branch_id == branch_id
            and t.branch_status == (status or "ok") and t.use_backup == (use_backup == true)
    end
end

local tests = {}

tests.reversed_completion = function()
    local g = base_graph()
    local a = workflow.analyze(g)
    eq(a.status, "valid", "analyze status")
    eq(a.verdict, "verified", "analyze verdict")

    local function run(order)
        local sim, state = sim_start(g)
        state = apply(sim, state, function(t) return t.action == "group_start" end, "group_start")
        eq(state.group.id, "g1", "active group")
        eq(table.concat(state.group.order, ","), "a,b", "declared order")
        for _, bid in ipairs(order) do
            state = apply(sim, state, branch_complete(bid, "ok", false), "branch " .. bid)
        end
        eq(table.concat(state.group.arrival_order, ","), table.concat(order, ","), "arrival order")
        state = apply(sim, state, function(t) return t.action == "group_join" end, "group_join")
        eq(state.step.id, "synth", "join step")
        eq(state.group, nil, "group cleared")
        eq(table.concat(state.delivered, ","), "a,b", "declared delivery order")
        eq(state.grade, "medium", "max branch grade")
        eq(state.review_rounds.used, 2, "shared review rounds")
        eq(state.authors["author-a"], true, "author a in authors")
        eq(state.authors["author-b"], true, "author b in authors")
        eq(state.stop_reason, nil, "open after join")
        return state
    end

    local s1 = run({ "a", "b" })
    local s2 = run({ "b", "a" })
    eq(s1.key, s2.key, "same key regardless of arrival order")
    eq(s1.grade, s2.grade, "same grade")
    eq(s1.stop_reason, s2.stop_reason, "same stop reason")
    eq(s1.review_rounds.used, s2.review_rounds.used, "same review rounds")
    eq(s1.review_rounds.remaining, s2.review_rounds.remaining, "same review remaining")
    eq(table.concat(s1.delivered, ","), table.concat(s2.delivered, ","), "same delivered")
    for identity in pairs(s1.authors) do eq(s2.authors[identity], true, "same author " .. identity) end
    for identity in pairs(s2.authors) do eq(s1.authors[identity], true, "same author " .. identity) end
    eq(table.concat(s1.reason.delivered, ","), "a,b", "reason delivered")
    eq(table.concat(s2.reason.delivered, ","), "a,b", "reason delivered reversed")

    local sim = workflow.simulator(g)
    local to_review = apply(sim, s1, function(t) return t.reason and t.reason.to_step == "final-review" end, "to final review")
    local done = apply(sim, to_review, function(t) return t.outcome == "pass" and t.reason.to_step == "done" end, "pass final review")
    eq(done.step.id, "done", "done step")
    eq(done.stop_reason, "end", "end stop")
    eq(done.approved, true, "approved end")
    return "P4 branch: reversed branch completion delivers in declared order with an identical post-join state."
end

tests.duplicate_output = function()
    local g = base_graph()
    local sim, state = sim_start(g)
    state = apply(sim, state, function(t) return t.action == "group_start" end, "group_start")
    state = apply(sim, state, branch_complete("a", "ok", false), "branch a")
    eq(state.group.branches.a.deliveries, 1, "first delivery count")
    eq(state.group.branches.a.review_rounds, 1, "branch a review rounds")
    local key_before, step_before = state.key, state.step.id
    local dup, err = sim.step(state, { outcome = "branch", branch_id = "a", branch_status = "ok", use_backup = false })
    truthy(dup ~= nil, "duplicate accepted: " .. tostring(err))
    eq(dup.group.branches.a.deliveries, 2, "duplicate delivery count")
    eq(dup.group.branches.a.duplicate_ignored, true, "duplicate flag")
    eq(dup.group.branches.a.status, "ok", "status unchanged")
    eq(dup.group.branches.a.review_rounds, 1, "review rounds not double counted")
    eq(dup.group.branches.a.authors["author-a"], true, "author unchanged")
    eq(next(dup.group.branches.a.authors, next(dup.group.branches.a.authors)), nil, "only one author")
    eq(dup.reason.duplicate_ignored, true, "reason duplicate flag")
    eq(dup.key, key_before, "key unchanged")
    eq(dup.step.id, step_before, "step unchanged")
    eq(#dup.group.arrival_order, 1, "arrival recorded once")

    local s2 = apply(sim, dup, branch_complete("b", "ok", false), "branch b")
    local post = apply(sim, s2, function(t) return t.action == "group_join" end, "group_join")
    eq(table.concat(post.delivered, ","), "a,b", "delivered once in order")
    eq(#post.delivered, 2, "two delivered")
    eq(post.review_rounds.used, 2, "shared rounds not doubled")
    return "P4 branch: duplicate branch delivery is ignored without double counting rounds or changing the state."
end

tests.incomplete_branches = function()
    for _, status in ipairs({ "failed", "cancelled", "missing" }) do
        local g = base_graph({ on_incomplete = "rejected" })
        eq(workflow.analyze(g).status, "valid", "valid incomplete route graph")
        local sim, state = sim_start(g)
        state = apply(sim, state, function(t) return t.action == "group_start" end, "group_start")
        state = apply(sim, state, branch_complete("a", "ok", false), "branch a")
        state = apply(sim, state, branch_complete("b", status, false), "branch b " .. status)
        local post = apply(sim, state, function(t) return t.action == "group_join" end, "group_join")
        eq(post.step.id, "rejected", "incomplete exit for " .. status)
        eq(post.approved, false, "not approved for " .. status)
        eq(post.stop_reason, "end", "terminal exit for " .. status)
        eq(post.reason.incomplete_branches[1], "b", "missing branch for " .. status)
        eq(table.concat(post.delivered, ","), "a", "only ok delivered for " .. status)
    end

    local g = base_graph()
    eq(workflow.analyze(g).status, "valid", "valid incomplete join graph")
    local sim, state = sim_start(g)
    state = apply(sim, state, function(t) return t.action == "group_start" end, "group_start")
    state = apply(sim, state, branch_complete("a", "ok", false), "branch a")
    state = apply(sim, state, branch_complete("b", "missing", false), "branch b missing")
    local post = apply(sim, state, function(t) return t.action == "group_join" end, "group_join")
    eq(post.stop_reason, "incomplete_join", "incomplete join stop")
    eq(post.step.id, "synth", "stops at join")
    eq(post.approved, false, "not approved")
    eq(post.error, "Group g1 cannot approve synthesis: missing required branch result (b).", "exact incomplete error")
    eq(#sim.transitions(post), 0, "no transitions after incomplete join")
    local refused, refusal = sim.step(post, { outcome = "always" })
    truthy(refused == nil and refusal ~= nil, "incomplete join refuses transitions")

    local go = base_graph({ required_b = false })
    eq(workflow.analyze(go).status, "valid", "valid optional branch graph")
    local simo, so = sim_start(go)
    so = apply(simo, so, function(t) return t.action == "group_start" end, "group_start")
    so = apply(simo, so, branch_complete("a", "ok", false), "branch a")
    so = apply(simo, so, branch_complete("b", "missing", false), "optional branch missing")
    local posto = apply(simo, so, function(t) return t.action == "group_join" end, "group_join")
    eq(posto.step.id, "synth", "optional missing still joins")
    eq(posto.stop_reason, nil, "optional join stays open")
    eq(posto.reason.incomplete_branches, nil, "no incomplete branches recorded")

    local bad = {
        version = 3, title = "Bad approved join", entry = "plan", separateAuthors = true,
        steps = {
            step("plan", "Plan", "task"),
            step("a", "Author A", "author", model("fixture/author-a"), { grade = "easy" }),
            step("b", "Author B", "author", model("fixture/author-b"), { grade = "easy" }),
            step("join", "Join", "task", nil, { exit = "approved" }),
        },
        edges = {},
        groups = { group("g1", "plan", "join", {
            branch("a", { "a" }, "out/a", "src/a"),
            branch("b", { "b" }, "out/b", "src/b"),
        }) },
    }
    local ba = workflow.analyze(bad)
    eq(ba.status, "invalid", "approved incomplete join rejected")
    eq(ba.verdict, "violated", "approved incomplete join verdict")
    truthy(ba.witness ~= nil and ba.witness.kind == "unapproved_exit", "unapproved exit witness")
    local session = editor.sim_start(bad, { source = "edit", revision = 1 })
    local ok, rerr = editor.sim_replay_witness(session, bad)
    truthy(ok, "incomplete replay failed: " .. tostring(rerr))
    local last = session.history[#session.history].state
    eq(last.stop_reason, "incomplete_join", "replay incomplete join")
    eq(last.step.id, "join", "replay stops at join")
    return "P4 branch: failed, cancelled and missing branches never approve synthesis; incomplete routes and joins are enforced."
end

tests.judge_one_branch = function()
    local g = base_graph({ judge = "fixture/author-a" })
    local a = workflow.analyze(g)
    eq(a.status, "invalid", "single branch self review rejected")
    eq(a.verdict, "violated", "single branch verdict")
    eq(a.witness.kind, "self_review", "witness kind")
    eq(a.witness.reviewer, "fixture/author-a", "witness reviewer")
    local has_branch = false
    for _, row in ipairs(a.witness.steps) do if row.group_branch then has_branch = true end end
    truthy(has_branch, "witness includes branch rows")
    eq(a.witness.steps[#a.witness.steps].step_id, "final-review", "witness ends at final review")
    local session = editor.sim_start(g, { source = "edit", revision = 1 })
    local ok, err = editor.sim_replay_witness(session, g)
    truthy(ok, "single branch replay failed: " .. tostring(err))
    local last = session.history[#session.history].state
    eq(last.stop_reason, "self_review", "replay self review")
    eq(last.step.id, "final-review", "replay review step")
    eq(last.conflict, "fixture/author-a", "replay conflict model")

    local gj = {
        version = 3, title = "Join review", entry = "plan", separateAuthors = true,
        steps = {
            step("plan", "Plan", "task"),
            step("a", "Author A", "author", model("fixture/author-a"), { grade = "easy" }),
            step("b", "Author B", "author", model("fixture/author-b"), { grade = "easy" }),
            step("join", "Join review", "review", model("fixture/author-a", "high")),
            step("done", "Done", "task", nil, { exit = "approved" }),
            step("rejected", "Rejected", "task", nil, { exit = "open" }),
        },
        edges = {
            edge("j-pass", "join", "done", "pass"),
            edge("j-fail", "join", "rejected", "fail"),
        },
        groups = { group("g1", "plan", "join", {
            branch("a", { "a" }, "out/a", "src/a"),
            branch("b", { "b" }, "out/b", "src/b"),
        }) },
    }
    local ja = workflow.analyze(gj)
    eq(ja.status, "invalid", "join review self review rejected")
    eq(ja.witness.kind, "self_review", "join witness kind")
    eq(ja.witness.reviewer, "fixture/author-a", "join witness reviewer")
    local jsession = editor.sim_start(gj, { source = "edit", revision = 1 })
    local jok, jerr = editor.sim_replay_witness(jsession, gj)
    truthy(jok, "join replay failed: " .. tostring(jerr))
    local jlast = jsession.history[#jsession.history].state
    eq(jlast.stop_reason, "self_review", "join replay self review")
    eq(jlast.step.id, "join", "join replay step")
    eq(jlast.conflict, "fixture/author-a", "join replay conflict")
    return "P4 branch: an author from a single branch blocks the join and downstream reviewer statically and in the simulator."
end

tests.backup_conflicts = function()
    local g = base_graph({ author_a_backup = "fixture/judge" })
    local a = workflow.analyze(g)
    eq(a.status, "invalid", "author backup rejected")
    eq(a.verdict, "violated", "author backup verdict")
    eq(a.witness.kind, "self_review", "author backup witness kind")
    eq(a.witness.reviewer, "fixture/judge", "author backup reviewer")

    local sim, state = sim_start(g)
    state = apply(sim, state, function(t) return t.action == "group_start" end, "group_start")
    local trs = sim.transitions(state)
    local a_ok = find_trans(trs, branch_complete("a", "ok", false))
    local a_bak = find_trans(trs, branch_complete("a", "ok", true))
    truthy(a_ok ~= nil and a_bak ~= nil, "primary and backup branch transitions")
    eq(a_bak.hypothetical, true, "backup branch hypothetical")
    eq(a_bak.hypotheses[1], "backup:a", "backup branch hypothesis")

    local primary, err = sim.step(state, a_ok)
    truthy(primary ~= nil, "primary branch step: " .. tostring(err))
    primary = apply(sim, primary, branch_complete("b", "ok", false), "branch b primary")
    primary = apply(sim, primary, function(t) return t.action == "group_join" end, "join primary")
    local review = apply(sim, primary, function(t) return t.reason and t.reason.to_step == "final-review" end, "to final review")
    eq(review.stop_reason, nil, "primary path passes final review")
    local done = apply(sim, review, function(t) return t.outcome == "pass" and t.reason.to_step == "done" end, "pass final review")
    eq(done.step.id, "done", "primary path ends")
    eq(done.stop_reason, "end", "primary path stop")
    eq(done.approved, true, "primary path approved")

    local backup, berr = sim.step(state, a_bak)
    truthy(backup ~= nil, "backup branch step: " .. tostring(berr))
    eq(backup.hypothetical, true, "backup state hypothetical")
    backup = apply(sim, backup, branch_complete("b", "ok", false), "branch b after backup")
    backup = apply(sim, backup, function(t) return t.action == "group_join" end, "join backup")
    eq(backup.hypothetical, true, "hypothetical survives join")
    backup = apply(sim, backup, function(t) return t.reason and t.reason.to_step == "final-review" end, "to final review backup")
    eq(backup.stop_reason, "self_review", "backup path self review")
    eq(backup.conflict, "fixture/judge", "backup conflict model")

    local session = editor.sim_start(g, { source = "edit", revision = 1 })
    local ok, rerr = editor.sim_replay_witness(session, g)
    truthy(ok, "backup replay failed: " .. tostring(rerr))
    local last = session.history[#session.history].state
    eq(last.stop_reason, "self_review", "backup replay stop")
    eq(last.hypothetical, true, "backup replay hypothetical")
    eq(last.conflict, "fixture/judge", "backup replay conflict")

    local gj = base_graph({ judge_backup = "fixture/author-a" })
    local ja = workflow.analyze(gj)
    eq(ja.status, "invalid", "judge backup rejected")
    eq(ja.witness.kind, "self_review", "judge backup witness kind")
    eq(ja.witness.reviewer, "fixture/author-a", "judge backup reviewer")
    local jsession = editor.sim_start(gj, { source = "edit", revision = 1 })
    local jok, jerr = editor.sim_replay_witness(jsession, gj)
    truthy(jok, "judge backup replay failed: " .. tostring(jerr))
    local jlast = jsession.history[#jsession.history].state
    eq(jlast.stop_reason, "self_review", "judge backup replay stop")
    eq(jlast.conflict, "fixture/author-a", "judge backup replay conflict")
    return "P4 branch: author and judge backups are counted in static analysis, primary simulator paths pass, backup paths replay to self-review."
end

tests.validation = function()
    local function invalid(opts, needle)
        local a = workflow.analyze(base_graph(opts))
        eq(a.status, "invalid", "expected invalid for " .. needle)
        truthy(a.error ~= nil and a.error:find(needle, 1, true),
            "error '" .. tostring(a.error) .. "' missing '" .. needle .. "'")
    end
    invalid({ scope_b = "src/a" }, "Write conflict in group g1: branches a and b overlap on src/a.")
    invalid({ scope_a = "src", scope_b = "src/b" }, "Write conflict in group g1: branches a and b overlap on src.")
    invalid({ scope_b = false }, "writeScope")
    invalid({ output_b = "out/a/nested" }, "overlapping output folders")
    invalid({ scope_b = "../escape" }, "writeScope")
    invalid({ output_b = "../escape" }, "output folder")
    invalid({ scope_b = "out/a" }, "writeScope overlaps another branch's output folder")
    invalid({ on_incomplete = "done" }, "incomplete exit must be an Open or Blocked end task step")
    invalid({ on_incomplete = "a-review" }, "incomplete exit")

    local function broken(mutate, needle)
        local g = base_graph()
        mutate(g)
        local a = workflow.analyze(g)
        eq(a.status, "invalid", "expected invalid for " .. needle)
        truthy(a.error ~= nil and a.error:find(needle, 1, true),
            "error '" .. tostring(a.error) .. "' missing '" .. needle .. "'")
    end
    broken(function(g) table.insert(g.edges, edge("plan-a", "plan", "a-build")) end, "activation is explicit")
    broken(function(g) table.insert(g.edges, edge("fr-synth", "final-review", "synth")) end,
        "cannot have ordinary incoming links")
    broken(function(g) table.insert(g.edges, edge("cross", "a-review", "b-build")) end, "cannot cross between branches")
    broken(function(g) table.insert(g.edges, edge("enter", "final-review", "a-build")) end, "cannot enter branch a from outside")
    broken(function(g) table.insert(g.edges, edge("leave", "a-review", "done")) end, "cannot leave branch a")
    broken(function(g)
        for i = #g.edges, 1, -1 do
            if g.edges[i].id == "a-int" then table.remove(g.edges, i) end
        end
    end, "not reachable from its first step")
    broken(function(g) g.groups[1].branches[2].steps = { "a-build", "b-build" } end, "can only belong to one branch")
    broken(function(g) g.groups[1].branches[1].steps = { "plan", "a-build", "a-review" } end,
        "cannot be inside a branch")
    broken(function(g) g.groups[1].branches[1].steps = { "a-build", "a-review", "synth" } end,
        "cannot be inside a branch and a group join")
    broken(function(g) g.groups[1].id = "plan" end, "Group ID plan is already used")
    broken(function(g) g.steps[2].model.harness = "bogus" end, "can only be pi or claude-code")
    broken(function(g) g.steps[2].model.backup = model("fixture/backup-a", "low", "claude-code") end,
        "Claude Code can't run fixture/backup-a")

    local two = {
        version = 3, title = "Two groups", entry = "plan", separateAuthors = true,
        steps = {
            step("plan", "Plan", "task"),
            step("a", "A", "author", model("fixture/author-a"), { grade = "easy" }),
            step("b", "B", "author", model("fixture/author-b"), { grade = "easy" }),
            step("j1", "Join 1", "task"),
            step("entry2", "Entry 2", "task"),
            step("c", "C", "author", model("fixture/author-c"), { grade = "easy" }),
            step("d", "D", "author", model("fixture/author-d"), { grade = "easy" }),
            step("j2", "Join 2", "task", nil, { exit = "open" }),
        },
        edges = { edge("j1-entry2", "j1", "entry2") },
        groups = {
            group("g1", "plan", "j1", {
                branch("a", { "a" }, "out/a", "src/a"),
                branch("b", { "b" }, "out/b", "src/b"),
            }),
            group("g2", "entry2", "j2", {
                branch("c", { "c" }, "out/c", "src/c"),
                branch("d", { "d" }, "out/d", "src/d"),
            }),
        },
    }
    eq(workflow.analyze(two).status, "valid", "two groups valid")
    two.groups[2].entry = "plan"
    eq(workflow.analyze(two).status, "invalid", "shared group entry rejected")
    return "P4 branch: write conflicts, folder isolation, traversal, implicit activation, crossing links and invalid exits are rejected."
end

tests.shared_budget_and_grade = function()
    local function budget_graph(extra_review)
        local steps = {
            step("plan", "Plan", "task"),
            step("ra", "Review A", "review", model("fixture/review-a", "high")),
            step("rb", "Review B", "review", model("fixture/review-b", "high")),
            step("synth", "Synthesize", "task"),
            step("join-review", "Join review", "review", model("fixture/judge", "high")),
        }
        local edges = {
            edge("synth-jr", "synth", "join-review"),
            edge("jr-fail", "join-review", "rejected", "fail"),
        }
        if extra_review then
            steps[#steps + 1] = step("second-review", "Second review", "review", model("fixture/judge-2", "high"))
            steps[#steps + 1] = step("done", "Done", "task", nil, { exit = "approved" })
            steps[#steps + 1] = step("rejected", "Rejected", "task", nil, { exit = "open" })
            edges[#edges + 1] = edge("jr-pass", "join-review", "second-review", "pass")
            edges[#edges + 1] = edge("sr-pass", "second-review", "done", "pass")
            edges[#edges + 1] = edge("sr-fail", "second-review", "rejected", "fail")
        else
            steps[#steps + 1] = step("done", "Done", "task", nil, { exit = "approved" })
            steps[#steps + 1] = step("rejected", "Rejected", "task", nil, { exit = "open" })
            edges[#edges + 1] = edge("jr-pass", "join-review", "done", "pass")
        end
        return {
            version = 3, title = extra_review and "Shared budget exceeded" or "Shared budget closing",
            entry = "plan", separateAuthors = true,
            maxReviewRounds = 3, reviewExhaustedTo = "rejected",
            steps = steps, edges = edges,
            groups = { group("g1", "plan", "synth", {
                branch("a", { "ra" }, "out/a"),
                branch("b", { "rb" }, "out/b"),
            }) },
        }
    end

    local closing = budget_graph(false)
    local ca = workflow.analyze(closing)
    eq(ca.status, "valid", "closing budget graph valid")
    local sim, state = sim_start(closing)
    state = apply(sim, state, function(t) return t.action == "group_start" end, "group_start")
    state = apply(sim, state, branch_complete("a", "ok", false), "review branch a")
    state = apply(sim, state, branch_complete("b", "ok", false), "review branch b")
    state = apply(sim, state, function(t) return t.action == "group_join" end, "group_join")
    eq(state.review_rounds.used, 2, "branch reviews summed once")
    local at_join_review = apply(sim, state, function(t) return t.reason and t.reason.to_step == "join-review" end, "to join review")
    eq(at_join_review.review_rounds.used, 3, "third review hits shared limit")
    local exhausted = apply(sim, at_join_review, function(t)
        return t.reason and t.reason.rounds and t.reason.rounds.exhausted_scope == "global"
    end, "exhausted route")
    eq(exhausted.step.id, "rejected", "exhaustion routes to reviewExhaustedTo")
    eq(exhausted.stop_reason, "end", "exhausted terminal")
    eq(exhausted.approved, false, "exhausted unapproved")

    local exceeded = budget_graph(true)
    local ea = workflow.analyze(exceeded)
    eq(ea.status, "invalid", "fourth review rejected")
    eq(ea.verdict, "violated", "fourth review verdict")
    eq(ea.witness.kind, "review_limit", "fourth review witness kind")
    local esession = editor.sim_start(exceeded, { source = "edit", revision = 1 })
    local eok, eerr = editor.sim_replay_witness(esession, exceeded)
    truthy(eok, "review limit replay failed: " .. tostring(eerr))
    local elast = esession.history[#esession.history].state
    eq(elast.stop_reason, "review_limit", "review limit replay stop")
    eq(elast.step.id, "second-review", "review limit replay step")

    local gg = {
        version = 3, title = "Grade max", entry = "plan", separateAuthors = true,
        steps = {
            step("plan", "Plan", "task"),
            step("a", "Author A", "author", model("fixture/author-a"), { grade = "easy" }),
            step("b", "Author B", "author", model("fixture/author-b"), { grade = "hard" }),
            step("synth", "Synth", "task"),
            step("done", "Done", "task", nil, { exit = "open" }),
        },
        edges = { edge("s-d", "synth", "done") },
        groups = { group("g1", "plan", "synth", {
            branch("a", { "a" }, "out/a", "src/a"),
            branch("b", { "b" }, "out/b", "src/b"),
        }) },
    }
    eq(workflow.analyze(gg).status, "valid", "grade graph valid")
    local gsim, gstate = sim_start(gg)
    gstate = apply(gsim, gstate, function(t) return t.action == "group_start" end, "grade start")
    gstate = apply(gsim, gstate, branch_complete("b", "ok", false), "grade branch b")
    gstate = apply(gsim, gstate, branch_complete("a", "ok", false), "grade branch a")
    gstate = apply(gsim, gstate, function(t) return t.action == "group_join" end, "grade join")
    eq(gstate.grade, "hard", "grade takes max across branches")
    return "P4 branch: shared review rounds are summed once across branches, exhaustion routes to reviewExhaustedTo, and grade takes the max."
end

tests.v2_and_carly = function()
    local v2_bad = {
        version = 2, title = "V2 with groups", entry = "a", separateAuthors = true,
        steps = { step("a", "A", "task"), step("b", "B", "task") },
        edges = { edge("ab", "a", "b") },
        groups = { group("g1", "a", "b", {
            branch("x", { "a" }, "out/a"),
            branch("y", { "b" }, "out/b"),
        }) },
    }
    local va = workflow.analyze(v2_bad)
    eq(va.status, "invalid", "v2 groups invalid")
    eq(va.error, "Some workflow fields are not valid.", "v2 strict error")
    local vsim, verr = workflow.simulator(v2_bad)
    truthy(vsim == nil and verr ~= nil, "v2 simulator rejects groups")
    local converted, cerr = workflow.conversion_draft(json.encode(v2_bad))
    truthy(converted == nil and cerr ~= nil, "v2 conversion rejects groups")

    local v2oks = {
        version = 2, title = "V2", entry = "a", separateAuthors = true,
        steps = {
            step("a", "A", "author", model("fixture/author-a")),
            step("b", "B", "review", model("fixture/review-a")),
        },
        edges = { edge("ab", "a", "b") },
    }
    local v2draft = editor.new(v2oks, "v2")
    local v2snap = proposal.snapshot(v2draft, "a")
    eq(v2snap.view.groups, nil, "v2 snapshot has no groups")
    local v2commands = commands.section(v2oks)
    truthy(v2commands ~= nil and not v2commands:find("**Parallel groups.**", 1, true), "v2 commands unchanged")

    local g = base_graph({ on_incomplete = "rejected", no_review_limit = true })
    local cg = commands.section(g)
    truthy(cg ~= nil, "group commands section")
    for _, needle in ipairs({
        "**Parallel groups.**", "Group `g1`", "entry `plan`", "join `synth`",
        "`a-build`", "`a-review`", "`b-build`", "`b-review`",
        "output `out/a`", "writeScope `src/a`", "output `out/b`", "writeScope `src/b`",
        "`build-lock`", "`rejected`", "declared delivery order", "deduplicate",
        "incomplete", "share one review-round budget", "`omp`", "`pi`", "`claude-code`",
    }) do
        truthy(cg:find(needle, 1, true), "commands missing " .. needle)
    end
    local ng = base_graph()
    ng.groups = nil
    local nc = commands.section(ng)
    truthy(nc ~= nil and not nc:find("**Parallel groups.**", 1, true), "v3 without groups commands unchanged")

    local dg = editor.new(g, "v3")
    local sg = proposal.snapshot(dg, "plan")
    truthy(type(sg.view.groups) == "table" and #sg.view.groups == 1, "v3 snapshot groups")
    local sgroup = sg.view.groups[1]
    eq(sgroup.id, "g1", "snapshot group id")
    eq(sgroup.entry, "plan", "snapshot entry")
    eq(sgroup.join, "synth", "snapshot join")
    eq(sgroup.title, nil, "snapshot title")
    eq(sgroup.branches[1].output, "out/a", "snapshot output")
    eq(sgroup.branches[1].writeScope, "src/a", "snapshot writeScope")
    eq(sgroup.exclusive[1], "build-lock", "snapshot exclusive")
    eq(sgroup.onIncompleteTo, "rejected", "snapshot incomplete exit")

    local function reject_patch(operations, needle)
        local _, _, err = proposal.build(g, { version = 1, operations = operations })
        truthy(err ~= nil, "patch should fail: " .. needle)
        if needle then
            truthy(err:find(needle, 1, true), "error '" .. tostring(err) .. "' missing '" .. needle .. "'")
        end
    end
    reject_patch({ { kind = "remove_step", step = "a-build" } }, "parallel group")
    reject_patch({ { kind = "remove_step", step = "plan" } }, "parallel group")
    reject_patch({ { kind = "remove_step", step = "synth" } }, "parallel group")
    reject_patch({ { kind = "remove_step", step = "rejected" } }, "parallel group")
    reject_patch({ { kind = "add_edge", id = "cross", from = "final-review", to = "a-build", outcome = "always" } },
        "cannot enter branch")
    reject_patch({ { kind = "add_edge", id = "cross2", from = "a-review", to = "b-build", outcome = "always" } },
        "cannot cross")
    reject_patch({ { kind = "remove_edge", edge = "a-int" } }, "not reachable")

    local candidate, _, rerr = proposal.build(g, {
        version = 1, operations = { { kind = "rename_step", step = "a-build", id = "a-maker" } },
    })
    truthy(candidate ~= nil and rerr == nil, "rename works: " .. tostring(rerr))
    eq(candidate.groups[1].branches[1].steps[1], "a-maker", "rename updates branch steps")
    eq(workflow.validate(candidate), nil, "renamed graph valid")
    eq(g.groups[1].branches[1].steps[1], "a-build", "original graph groups untouched")
    return "P4 branch: v2 rejects groups strictly, commands include group contracts, and Carly cannot remove group steps or break isolation."
end

tests.review_regressions = function()
    local function group_step_sim(sim, state, branch_ids)
        if state.group == nil then
            state = apply(sim, state, function(t) return t.action == "group_start" end, "group_start")
        end
        for _, bid in ipairs(branch_ids) do
            state = apply(sim, state, branch_complete(bid, "ok", false), "branch " .. bid)
        end
        return apply(sim, state, function(t) return t.action == "group_join" end, "group_join")
    end

    -- Ordinary edges into a non-initial group entry, and sequential groups.
    local enter = {
        version = 3, title = "Enter group", entry = "start", separateAuthors = true,
        steps = {
            step("start", "Start", "task"), step("plan", "Plan", "task"),
            step("a", "A", "task"), step("b", "B", "task"),
            step("join", "Join", "task"), step("done", "Done", "task", nil, { exit = "open" }),
        },
        edges = { edge("s-p", "start", "plan"), edge("j-d", "join", "done") },
        groups = { group("g1", "plan", "join", {
            branch("a", { "a" }, "out/a"), branch("b", { "b" }, "out/b"),
        }) },
    }
    eq(workflow.analyze(enter).status, "valid", "ordinary entry graph valid")
    local esim, estate = sim_start(enter)
    estate = apply(esim, estate, function(t) return t.reason and t.reason.to_step == "plan" end, "start to plan")
    eq(estate.stop_reason, nil, "ordinary edge into group entry does not stop")
    truthy(find_trans(esim.transitions(estate), function(t) return t.action == "group_start" end) ~= nil,
        "non-initial group entry offers group_start")
    estate = group_step_sim(esim, estate, { "a", "b" })
    eq(estate.step.id, "join", "single group joined")

    local seq = {
        version = 3, title = "Sequential groups", entry = "start", separateAuthors = true,
        steps = {
            step("start", "Start", "task"),
            step("plan1", "Plan 1", "task"), step("a", "A", "task"), step("b", "B", "task"),
            step("join1", "Join 1", "task"),
            step("plan2", "Plan 2", "task"), step("c", "C", "task"), step("d", "D", "task"),
            step("join2", "Join 2", "task"),
        },
        edges = { edge("s-p1", "start", "plan1"), edge("j1-p2", "join1", "plan2") },
        groups = {
            group("g1", "plan1", "join1", {
                branch("a", { "a" }, "out/a"), branch("b", { "b" }, "out/b"),
            }),
            group("g2", "plan2", "join2", {
                branch("c", { "c" }, "out/c"), branch("d", { "d" }, "out/d"),
            }),
        },
    }
    eq(workflow.analyze(seq).status, "valid", "sequential groups valid")
    local ssim, sstate = sim_start(seq)
    sstate = apply(ssim, sstate, function(t) return t.reason and t.reason.to_step == "plan1" end, "start to plan1")
    sstate = group_step_sim(ssim, sstate, { "a", "b" })
    eq(sstate.step.id, "join1", "first sequential group joined")
    sstate = apply(ssim, sstate, function(t) return t.reason and t.reason.to_step == "plan2" end, "join1 to plan2")
    eq(sstate.stop_reason, nil, "ordinary edge into second group does not stop")
    truthy(find_trans(ssim.transitions(sstate), function(t) return t.action == "group_start" end) ~= nil,
        "second group offers group_start")
    sstate = group_step_sim(ssim, sstate, { "c", "d" })
    eq(sstate.step.id, "join2", "second sequential group joined")
    eq(sstate.stop_reason, "end", "last join ends")

    -- Unbounded cycles through a group entry are rejected.
    local cyc = {
        version = 3, title = "Group loop", entry = "plan", separateAuthors = true,
        steps = {
            step("plan", "Plan", "task"), step("a", "A", "task"),
            step("b", "B", "task"), step("join", "Join", "task"),
        },
        edges = { edge("j-p", "join", "plan") },
        groups = { group("g1", "plan", "join", {
            branch("a", { "a" }, "out/a"), branch("b", { "b" }, "out/b"),
        }) },
    }
    local ca = workflow.analyze(cyc)
    eq(ca.status, "invalid", "group join to entry loop rejected")
    truthy(ca.error and ca.error:find("Loop from Plan has no exit.", 1, true), tostring(ca.error))

    local cyc2 = {
        version = 3, title = "Group cycle", entry = "plan1", separateAuthors = true,
        steps = {
            step("plan1", "Plan 1", "task"), step("a", "A", "task"),
            step("b", "B", "task"), step("join1", "Join 1", "task"),
            step("plan2", "Plan 2", "task"), step("c", "C", "task"),
            step("d", "D", "task"), step("join2", "Join 2", "task"),
        },
        edges = { edge("j1-p2", "join1", "plan2"), edge("j2-p1", "join2", "plan1") },
        groups = {
            group("g1", "plan1", "join1", {
                branch("a", { "a" }, "out/a"), branch("b", { "b" }, "out/b"),
            }),
            group("g2", "plan2", "join2", {
                branch("c", { "c" }, "out/c"), branch("d", { "d" }, "out/d"),
            }),
        },
    }
    eq(workflow.analyze(cyc2).status, "invalid", "two group loop rejected")

    -- Unlimited review loop without a shared review limit validates and simulates cleanly.
    local loop = {
        version = 3, title = "Unlimited branch review", entry = "plan", separateAuthors = true,
        steps = {
            step("plan", "Plan", "task"),
            step("build", "Build", "author", model("fixture/author-a", "medium"), { grade = "easy" }),
            step("review", "Review", "review", model("fixture/review-a", "high")),
            step("wrap", "Wrap up", "task"),
            step("other", "Other branch", "task"),
            step("synth", "Synthesize", "task"),
            step("done", "Done", "task"),
        },
        edges = {
            edge("b-r", "build", "review"),
            edge("r-wrap", "review", "wrap", "pass"),
            edge("r-loop", "review", "build", "fail", { maxRounds = "unlimited" }),
            edge("s-d", "synth", "done"),
        },
        groups = { group("g1", "plan", "synth", {
            branch("a", { "build", "review", "wrap" }, "out/a", "src/a"),
            branch("b", { "other" }, "out/b"),
        }) },
    }
    local la = workflow.analyze(loop)
    eq(la.status, "valid", "unlimited review loop valid: " .. tostring(la.error))
    local lsim, lstate = sim_start(loop)
    lstate = group_step_sim(lsim, lstate, { "a", "b" })
    eq(lstate.step.id, "synth", "unlimited review loop joins")
    lstate = apply(lsim, lstate, function(t) return t.reason and t.reason.to_step == "done" end, "to done")
    eq(lstate.stop_reason, "end", "unlimited review loop finishes")

    -- Sibling branch authors and reviewers are isolated until the join.
    local isolated = {
        version = 3, title = "Isolated siblings", entry = "plan", separateAuthors = true,
        steps = {
            step("plan", "Plan", "task"),
            step("a-build", "Build X", "author", model("fixture/model-x"), { grade = "easy" }),
            step("a-review", "Review Y", "review", model("fixture/model-y")),
            step("b-build", "Build Y", "author", model("fixture/model-y"), { grade = "easy" }),
            step("b-review", "Review X", "review", model("fixture/model-x")),
            step("synth", "Synthesize", "task"),
            step("done", "Done", "task", nil, { exit = "open" }),
        },
        edges = {
            edge("a-int", "a-build", "a-review"), edge("b-int", "b-build", "b-review"),
            edge("s-d", "synth", "done"),
        },
        groups = { group("g1", "plan", "synth", {
            branch("a", { "a-build", "a-review" }, "out/a", "src/a"),
            branch("b", { "b-build", "b-review" }, "out/b", "src/b"),
        }) },
    }
    local ia = workflow.analyze(isolated)
    eq(ia.status, "valid", "isolated sibling branches valid: " .. tostring(ia.error))
    local isim, istate = sim_start(isolated)
    istate = group_step_sim(isim, istate, { "a", "b" })
    eq(istate.stop_reason, nil, "isolated sibling branches join cleanly")

    -- Case-only writeScope collisions are rejected.
    local csa = workflow.analyze(base_graph({ scope_a = "src/A", scope_b = "src/a" }))
    eq(csa.status, "invalid", "case-insensitive writeScope collision rejected")
    truthy(csa.error and csa.error:find("Write conflict in group g1: branches a and b overlap on src/A.", 1, true),
        tostring(csa.error))

    -- Exit kinds on group entries and branch steps, and reviewExhaustedTo inside a group, are rejected.
    local entry_exit = base_graph()
    for _, s in ipairs(entry_exit.steps) do if s.id == "plan" then s.exit = "open" end end
    local ee = workflow.analyze(entry_exit)
    eq(ee.status, "invalid", "exit kind on group entry rejected")
    truthy(ee.error and ee.error:find("entry step cannot have an exit kind", 1, true), tostring(ee.error))

    local branch_exit = base_graph()
    table.insert(branch_exit.steps, step("b-end", "Branch end", "task", nil, { exit = "open" }))
    for _, br in ipairs(branch_exit.groups[1].branches) do
        if br.id == "b" then table.insert(br.steps, "b-end") end
    end
    table.insert(branch_exit.edges, edge("b-int2", "b-review", "b-end"))
    local be = workflow.analyze(branch_exit)
    eq(be.status, "invalid", "exit kind on branch step rejected")
    truthy(be.error and be.error:find("cannot have an exit kind", 1, true), tostring(be.error))

    local rex = base_graph()
    rex.reviewExhaustedTo = "a-review"
    local re = workflow.analyze(rex)
    eq(re.status, "invalid", "reviewExhaustedTo inside branch rejected")
    truthy(re.error and re.error:find("cannot be inside a branch", 1, true), tostring(re.error))
    local rex2 = base_graph()
    rex2.reviewExhaustedTo = "plan"
    local re2 = workflow.analyze(rex2)
    eq(re2.status, "invalid", "reviewExhaustedTo on group entry rejected")
    truthy(re2.error and re2.error:find("cannot be a group entry", 1, true), tostring(re2.error))

    -- Optional first branch plus required second branch on an approved join replays as incomplete.
    local opt = {
        version = 3, title = "Optional first branch", entry = "plan", separateAuthors = true,
        steps = {
            step("plan", "Plan", "task"), step("a", "Optional A", "task"),
            step("b", "Required B", "task"), step("join", "Join", "task", nil, { exit = "approved" }),
        },
        edges = {},
        groups = { group("g1", "plan", "join", {
            branch("a", { "a" }, "out/a", nil, false),
            branch("b", { "b" }, "out/b"),
        }) },
    }
    local oa = workflow.analyze(opt)
    eq(oa.status, "invalid", "optional first approved join rejected")
    eq(oa.witness.kind, "unapproved_exit", "optional first witness kind")
    local missing_row
    for _, row in ipairs(oa.witness.steps) do
        if row.group_branch and row.branch_status == "missing" then missing_row = row end
    end
    truthy(missing_row ~= nil and missing_row.branch_id == "b", "required second branch marked missing")
    local osession = editor.sim_start(opt, { source = "edit", revision = 1 })
    local ook, oerr = editor.sim_replay_witness(osession, opt)
    truthy(ook, "optional first replay failed: " .. tostring(oerr))
    local olast = osession.history[#osession.history].state
    eq(olast.stop_reason, "incomplete_join", "optional first replay stop")
    eq(olast.step.id, "join", "optional first replay join step")

    -- Internal branch violations are surfaced on branch_complete and replay cleanly.
    local internal = {
        version = 3, title = "Internal branch conflict", entry = "plan", separateAuthors = true,
        steps = {
            step("plan", "Plan", "task"),
            step("build", "Build", "author", model("fixture/author-a"), { grade = "easy" }),
            step("review", "Review", "review", model("fixture/author-a")),
            step("other", "Other branch", "task"),
            step("synth", "Synth", "task"),
            step("done", "Done", "task", nil, { exit = "open" }),
        },
        edges = { edge("b-r", "build", "review"), edge("s-d", "synth", "done") },
        groups = { group("g1", "plan", "synth", {
            branch("a", { "build", "review" }, "out/a", "src/a"),
            branch("b", { "other" }, "out/b"),
        }) },
    }
    local ina = workflow.analyze(internal)
    eq(ina.status, "invalid", "internal branch conflict rejected")
    eq(ina.witness.kind, "self_review", "internal branch witness kind")
    eq(ina.witness.reviewer, "fixture/author-a", "internal branch reviewer")
    local tagged = false
    for _, row in ipairs(ina.witness.steps) do
        if row.group_id == "g1" and row.branch_id == "a" and row.step_id == "review" then tagged = true end
    end
    truthy(tagged, "internal branch witness rows tagged")
    local insession = editor.sim_start(internal, { source = "edit", revision = 1 })
    local inok, inerr = editor.sim_replay_witness(insession, internal)
    truthy(inok, "internal branch replay failed: " .. tostring(inerr))
    local inlast = insession.history[#insession.history].state
    eq(inlast.stop_reason, "self_review", "internal branch replay stop")
    eq(inlast.conflict, "fixture/author-a", "internal branch replay conflict")
    return "P4 branch: non-initial group entries, sequential groups, group cycles, unlimited reviews, sibling isolation, case conflicts, exits and optional branches verified."
end

tern.carly.export("run", {
    sig = "(name: string) -> {ok: boolean, message: string}",
    doc = "Run one Panoptes P4 parallel branch test case in this sandbox.",
}, function(name, _cx, _call)
    local fn = tests[name]
    if not fn then return { ok = false, message = "unknown test: " .. tostring(name) } end
    local ok, result = pcall(fn)
    if ok then return { ok = true, message = tostring(result) } end
    return { ok = false, message = tostring(result) }
end)
'''

CASES = [
    "reversed_completion",
    "duplicate_output",
    "incomplete_branches",
    "judge_one_branch",
    "backup_conflicts",
    "validation",
    "shared_budget_and_grade",
    "v2_and_carly",
    "review_regressions",
]

SLUG = "p4-parallel-branches"
COMMANDS_RE = re.compile(rb"<!-- panoptes:commands.*?<!-- /panoptes:commands -->\n", re.S)


def model(selector, effort, harness=None):
    row = {"selector": selector, "effort": effort}
    if harness is not None:
        row["harness"] = harness
    return row


def step(id_, title, kind="task", m=None, **extra):
    row = {"id": id_, "title": title, "kind": kind}
    if m is not None:
        row["model"] = m
    row.update(extra)
    return row


def edge(id_, source, target, outcome="always", **extra):
    row = {"id": id_, "from": source, "to": target, "outcome": outcome}
    row.update(extra)
    return row


def branch(id_, steps, output, write_scope=None, required=None):
    row = {"id": id_, "steps": steps, "output": output}
    if write_scope is not None:
        row["writeScope"] = write_scope
    if required is not None:
        row["required"] = required
    return row


def ui_graph():
    return {
        "version": 3,
        "title": "Parallel branches",
        "entry": "plan",
        "separateAuthors": True,
        "maxReviewRounds": 5,
        "reviewExhaustedTo": "rejected",
        "steps": [
            step("plan", "Plan branches", "task"),
            step("a-build", "Build module A", "author",
                 model("fixture/author-a", "medium", "pi"), grade="medium"),
            step("a-review", "Review module A", "review", model("fixture/review-a", "high")),
            step("b-build", "Build module B", "author",
                 model("anthropic/claude-sonnet-5-6", "low", "claude-code"), grade="easy"),
            step("b-review", "Review module B", "review", model("fixture/review-b", "medium", "pi")),
            step("synth", "Synthesize results", "task"),
            step("final-review", "Final review", "review", model("fixture/judge", "high")),
            step("done", "Done", "task", exit="approved"),
            step("rejected", "Rejected", "task", exit="open"),
        ],
        "edges": [
            edge("a-int", "a-build", "a-review"),
            edge("b-int", "b-build", "b-review"),
            edge("synth-final", "synth", "final-review"),
            edge("final-pass", "final-review", "done", "pass"),
            edge("final-fail", "final-review", "rejected", "fail"),
        ],
        "groups": [{
            "id": "g1",
            "title": "Build modules",
            "entry": "plan",
            "join": "synth",
            "branches": [
                branch("a", ["a-build", "a-review"], "out/a", "src/a"),
                branch("b", ["b-build", "b-review"], "out/b", "src/b"),
            ],
            "exclusive": ["build-lock"],
            "onIncompleteTo": "rejected",
        }],
    }


def document(graph, slug):
    prefix = (
        f"---\nname: {slug}\ndescription: \"Synthetic P4 parallel workflow\"\n---\n\n"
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
    marker = "P4_BRANCH_RESULT "
    code = f'print("{marker}" .. tern.json.encode(await(plugins.p4branchesprobe.run({json.dumps(name)}))))'
    t.ctl("carly lua " + json.dumps(code))
    result = t.ctl("state")["carly"]["last_tool"]
    assert not result["error"], result
    line = next((line for line in result["text"].splitlines() if line.startswith(marker)), None)
    assert line, result
    payload = json.loads(line[len(marker):])
    assert payload["ok"], f"{name}: {payload['message']}"
    print(payload["message"])
    t.ctl("carly close")


def reloads(work):
    log = work / "unloads.log"
    return len(log.read_text("utf-8").splitlines()) if log.exists() else 0


def reloaded(t, work, before):
    until(lambda: reloads(work) > before, "a plugin reload", timeout=10)
    t.ctl("wait 600")
    t.settle()


def touch(t, work):
    before = reloads(work)
    (work / "package" / "note.txt").write_text(f"{before}\n", "utf-8")
    reloaded(t, work, before)


def add_unload_probe(work):
    with (work / "package" / "host.luau").open("a", encoding="utf-8") as host:
        host.write(f"""
tern.on("unload", function()
    tern.process.run({{ "sh", "-c", "echo x >> '{work / 'unloads.log'}'" }}, {{}}, function() end)
end)
""")


def verify_layout(t):
    grid = t.expect(".pa-map", "Plan branches", "Build module A", "Build module B", "Synthesize results")
    assert "Not reachable" not in grid, grid
    assert t.ctl("tree .pa-node-pill-orphan")["count"] == 0
    r_plan = t.rect('[data-pa-step="plan"]')
    r_a = t.rect('[data-pa-step="a-build"]')
    r_b = t.rect('[data-pa-step="b-build"]')
    r_synth = t.rect('[data-pa-step="synth"]')
    assert abs(r_a[1] - r_b[1]) < 4 and r_a[0] != r_b[0], (r_a, r_b)
    assert r_plan[1] < r_a[1] < r_synth[1], (r_plan, r_a, r_synth)
    t.expect('[data-pa-step="plan"]', "Group")
    t.expect('[data-pa-step="a-build"]', "Branch: a")
    t.expect('[data-pa-step="b-build"]', "Branch: b")
    t.expect('[data-pa-step="synth"]', "Join")
    lines = t.ctl("dump .pa-flow-group-line")["elements"]
    assert len(lines) >= 5, lines


def verify_settings(t):
    t.view("settings")
    t.expect(
        ".pa-parallel-groups",
        "Parallel groups", "Group g1", "Build modules",
        "Entry: Plan branches (plan)", "Branch a", "out/a", "src/a",
        "Branch b", "out/b", "src/b", "Exclusive resources: build-lock",
        "Join: Synthesize results (synth)", "On incomplete: Rejected (rejected)",
    )


def drive_ui(t, work, checkout, target):
    t.ctl("size 1440 1200 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance light")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    t.ctl("plugins run plugin.panoptes.open")
    t.expect(".pa-header", "Panoptes")
    t.fill("path", checkout)
    t.click(".pa-action-choose")
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved", "Parallel branches")

    verify_layout(t)
    verify_settings(t)
    print("Tern P4: branches render side by side with group connectors and pills, without false unreachable labels.")

    t.view("flow")
    t.click(".pa-action-edit")
    t.view("settings")
    t.fill("workflow-title", "Parallel branches saved")
    t.click(".pa-action-preview")
    t.expect(".pa-editor", "Check changes")
    t.expect(".pa-markdown", "Parallel branches saved", "title")
    t.click(".pa-action-save")
    t.expect(".pa-notice", f"Saved {SLUG}")
    t.expect(".pa-editor", "Saved")

    saved = target.read_bytes()
    stored = parse_block(saved)
    expected = ui_graph()
    expected["title"] = "Parallel branches saved"
    assert stored == expected, stored
    assert without_commands(saved) == document(expected, SLUG)
    commands = commands_part(saved).decode("utf-8")
    for needle in (
        "**Parallel groups.**", "Group `g1`", "entry `plan`", "join `synth`",
        "declared delivery order", "`a-build`", "`a-review`", "`b-build`", "`b-review`",
        "output `out/a`", "writeScope `src/a`", "output `out/b`", "writeScope `src/b`",
        "`build-lock`", "`rejected`", "wait", "deduplicate", "incomplete", "review-round budget",
        "`omp`", "`pi`", "`claude-code`",
        "| `a-build` | Pi |", "| `b-build` | Claude Code |", "| `final-review` | omp |",
    ):
        assert needle in commands, (needle, commands)
    print("Tern P4: saved file keeps exact groups and writes the Parallel groups commands block with all three harnesses.")

    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved", "Parallel branches saved")
    verify_layout(t)
    verify_settings(t)

    # Interruption and resume mid-group in the UI simulator.
    t.view("simulate")
    t.expect(".pa-sim-panel", "Simulator")
    t.expect(".pa-sim-current", "Plan branches")
    t.expect('[data-pa-sim-action="group_start"]', "Start group", "Group g1")
    t.click('[data-pa-sim-action="group_start"]')
    t.expect(".pa-sim-group", "Parallel group g1", "Exclusive locks: build-lock",
             "Declared order: a → b", "Arrival order: none yet",
             "a · pending · output out/a", "b · pending · output out/b")
    t.click('[data-pa-sim-action="branch_complete"][data-pa-branch="a"][data-pa-branch-status="ok"]')
    t.expect(".pa-sim-group", "a · ok", "deliveries 1", "Arrival order: a", "b · pending")

    touch(t, work)
    t.expect('[data-pa-view="simulate"][aria-selected="true"]')
    t.expect(".pa-sim-group", "Parallel group g1", "a · ok", "deliveries 1", "Arrival order: a", "b · pending")
    t.expect(".pa-sim-trace", "Start group")
    print("Tern P4: a plugin reload mid-group keeps branch A completed and branch B pending.")

    t.click('[data-pa-sim-action="branch_complete"][data-pa-branch="b"][data-pa-branch-status="ok"]')
    t.expect(".pa-sim-group", "b · ok", "Arrival order: a → b")
    t.click('[data-pa-sim-action="group_join"]')
    t.expect(".pa-sim-current", "Synthesize results")
    t.expect(".pa-sim-rule", "Join group g1", "delivered a, b")
    assert t.ctl("tree .pa-sim-group")["count"] == 0
    t.click('[data-pa-sim-transition="1"]')
    t.expect(".pa-sim-current", "Final review")
    t.expect(".pa-sim-rule", "Always", "synth-final")
    t.click('[data-pa-sim-transition="1"]')
    t.expect(".pa-sim-current", "Done")
    t.expect(".pa-sim-stop", "Workflow finished")
    t.expect(".pa-sim-current", "Approved")
    assert target.read_bytes() == saved, "Simulation must not write"
    print("Tern P4: branch B completes after reload, the join merges once, and the workflow finishes approved.")


def main():
    with sandbox() as (work, checkout, env):
        probe = install_probe(work)
        with serve(work, checkout, env) as t:
            t.ctl("plugins load " + json.dumps(str(probe)))
            for name in CASES:
                run_probe_case(t, name)
    with sandbox() as (work, checkout, env):
        target = checkout / ".agents" / "skills" / SLUG / "SKILL.md"
        target.parent.mkdir(parents=True)
        target.write_bytes(document(ui_graph(), SLUG))
        add_unload_probe(work)
        with serve(work, checkout, env) as t:
            drive_ui(t, work, checkout, target)
    print("P4 branches: parallel groups, isolation, joins, shared budgets, reload, commands and Carly guards verified.")


if __name__ == "__main__":
    main()
