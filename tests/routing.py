"""Exercise the shared validator/simulator routing semantics in isolated headless Tern."""

import json
import shutil
from pathlib import Path

from p1 import sandbox, serve

PROBE_MANIFEST = """schema = 1
id = "p1probe"
name = "P1 probe"
version = "0.1.0"
description = "Sandbox-only workflow semantics probe."
window = "window.luau"
"""

PROBE_WINDOW = r'''
local tern = require("tern")
local workflow = require("./workflow")
local templates = require("./templates")

local function eq(actual, expected, label)
    if actual ~= expected then
        error((label or "value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
end

local function truthy(value, label)
    if not value then error(label or "expected truthy value", 2) end
end

local function has(list, value)
    return table.find(list, value) ~= nil
end

local function model(selector, effort, harness, backup)
    local row = { selector = selector, effort = effort or "medium" }
    if harness ~= nil then row.harness = harness end
    if backup ~= nil then row.backup = backup end
    return row
end

local function step(id, title, kind, m, grade)
    local row = { id = id, title = title, kind = kind or "task" }
    if m ~= nil then row.model = type(m) == "string" and model(m) or m end
    if grade ~= nil then row.grade = grade end
    return row
end

local function edge(id, from, to, outcome, opts)
    local row = { id = id, from = from, to = to, outcome = outcome or "always" }
    if opts then for k, v in pairs(opts) do row[k] = v end end
    return row
end

local function graph(title, steps, edges, entry)
    return { version = 2, title = title, entry = entry or steps[1].id, separateAuthors = true, steps = steps, edges = edges }
end

local function clone_table(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for k, v in pairs(value) do copy[k] = clone_table(v) end
    return copy
end

local function find_transition(transitions, predicate)
    for _, transition in ipairs(transitions) do
        if predicate(transition) then return transition end
    end
    return nil
end

local function sim_reach(sim, options)
    local start = assert(sim.initial(options))
    local seen, reached, transitions = {}, {}, {}
    local queue = { start }
    seen[start.key] = true
    reached[start.step.id] = true
    local head = 1
    while head <= #queue do
        local state = queue[head]
        head += 1
        for _, transition in ipairs(sim.transitions(state)) do
            transitions[#transitions + 1] = transition
            if not transition.blocked then
                local next_state, err = sim.step(state, transition)
                truthy(next_state and not err, "simulator reach step")
                reached[next_state.step.id] = true
                if not seen[next_state.key] then
                    seen[next_state.key] = true
                    queue[#queue + 1] = next_state
                end
            end
        end
    end
    return reached, transitions
end

local tests = {}

tests.model_identity = function()
    eq(workflow.model_identity("openai/gpt-5.2"), "gpt-5-2", "provider + dot")
    eq(workflow.model_identity("azure/gpt-5.2"), "gpt-5-2", "other provider")
    eq(workflow.model_identity("anthropic/claude-sonnet-4-5-20250929"), workflow.model_identity("anthropic/claude-sonnet-4-5"), "dated suffix")
    eq(workflow.model_identity("provider/model-20250101"), "model", "compact date")
    eq(workflow.model_identity("openrouter/anthropic/claude-sonnet-4.5:free"), workflow.model_identity("anthropic/claude-sonnet-4-5"), "openrouter free + tag")
    eq(workflow.model_identity("provider/model:beta"), "model:beta", "non-openrouter tag stays")
    eq(workflow.raise_grade(nil, "easy"), "easy", "raise nil")
    eq(workflow.raise_grade("easy", "medium"), "medium", "raise up")
    eq(workflow.raise_grade("hard", "easy"), "hard", "never lower")
    eq(workflow.raise_grade("medium", nil), "medium", "nil keeps")
    local route = { edge("e", "a", "b", "always", { grade = "easy" }), edge("h", "a", "b", "always", { grade = "hard" }) }
    eq(workflow.match_grade(route, "easy").id, "e", "easy picks lowest")
    eq(workflow.match_grade(route, "medium").id, "h", "medium jumps to hard")
    eq(workflow.match_grade(route, "hard").id, "h", "hard picks hard")
    local lower = { edge("e", "a", "b", "always", { grade = "easy" }) }
    local matched, err = workflow.match_grade(lower, "medium", { title = "Plan" })
    eq(matched, nil, "no higher link")
    eq(err, "From Plan, add a link for medium complexity.", "missing grade error")
    local bad_level, bad_level_err = workflow.match_grade(route, "extreme", { title = "Plan" })
    eq(bad_level, nil, "invalid level rejected")
    eq(bad_level_err, "Choose a complexity: easy, medium or hard.", "invalid level error")
    local bad_number, bad_number_err = workflow.match_grade(route, 9)
    eq(bad_number, nil, "invalid numeric level rejected")
    eq(bad_number_err, "Choose a complexity: easy, medium or hard.", "invalid numeric level error")
    local frozen_ok = pcall(function() workflow.grades[1] = "tiny" end)
    truthy(not frozen_ok, "grades frozen")
    local g = graph("Aliases", {
        step("build", "Build", "author", model("stencil/anthropic/claude-opus-5.6", "medium", "pi")),
        step("review", "Review", "review", model("anthropic/claude-opus-5-6", "high", "claude-code")),
    }, { edge("e", "build", "review") })
    local result = workflow.analyze(g)
    truthy(not result.ok, "alias graph conflicts")
    eq(result.witness and result.witness.kind, "self_review", "alias conflict witness")
    eq(result.witness and result.witness.reviewer, "anthropic/claude-opus-5-6", "reviewer selector")
    return "P1 routing: model identity aliases, grade helpers, and cross-provider/harness self-review"
end

tests.grades = function()
    local g = graph("Grades", {
        step("plan", "Plan", "task"),
        step("e", "Easy done", "task"),
        step("m", "Medium done", "task"),
        step("h", "Hard done", "task"),
    }, {
        edge("p-e", "plan", "e", "always", { grade = "easy" }),
        edge("p-m", "plan", "m", "always", { grade = "medium" }),
        edge("p-h", "plan", "h", "always", { grade = "hard" }),
    })
    local result = workflow.analyze(g)
    truthy(result.ok and result.complete and result.status == "valid", "three-grade graph valid")
    local sim = assert(workflow.simulator(g))
    local unrated = assert(sim.initial())
    local transitions = sim.transitions(unrated)
    eq(#transitions, 3, "unrated graded route emits one transition per grade")
    local by_grade = {}
    for _, transition in ipairs(transitions) do by_grade[transition.grade] = transition end
    eq(by_grade.easy.reason.to_step, "e", "easy target")
    eq(by_grade.medium.reason.to_step, "m", "medium target")
    eq(by_grade.hard.reason.to_step, "h", "hard target")
    for _, name in ipairs(workflow.grades) do
        local transition = by_grade[name]
        eq(transition.hypothetical, true, name .. " hypothetical")
        eq(transition.reason.hypothetical, true, name .. " reason hypothetical")
        eq(transition.reason.grade_before, nil, name .. " grade before nil")
        eq(transition.reason.grade_after, name, name .. " grade after")
        eq(transition.reason.matched_grade, name, name .. " matched grade")
        eq(transition.reason.jumped_grade, false, name .. " no jump")
        truthy(has(transition.hypotheses, "grade:" .. name), name .. " hypothesis")
    end
    for _, name in ipairs(workflow.grades) do
        local state = assert(sim.initial({ grade = name }))
        eq(state.grade, name, "initial grade " .. name)
        eq(state.reason.step, "plan", "initial reason step")
        eq(state.reason["end"], false, "initial not end")
        local list = sim.transitions(state)
        eq(#list, 1, "rated decision one transition for " .. name)
        eq(list[1].grade, name, "matched effective grade " .. name)
        eq(list[1].reason.matched_grade, name, "matched grade " .. name)
        eq(list[1].reason.jumped_grade, false, "no jump " .. name)
        eq(list[1].hypothetical, false, "rated no hypothesis")
        local next_state, err = sim.step(state, list[1])
        truthy(next_state and not err, "step " .. name)
        eq(next_state.stop_reason, "end", "terminal " .. name)
        eq(next_state.step.id, list[1].reason.to_step, "destination " .. name)
    end
    return "P1 routing: all three grades resolve and unrated decisions emit grade hypotheses"
end

tests.jumps_and_missing_grade = function()
    local only_hard = { edge("h", "plan", "h", "always", { grade = "hard" }) }
    eq(workflow.match_grade(only_hard, "easy").id, "h", "helper jumps easy to hard")

    local medium_hard = graph("Jump medium", {
        step("plan", "Plan", "task"), step("m", "Medium", "task"), step("h", "Hard", "task"),
    }, {
        edge("p-m", "plan", "m", "always", { grade = "medium" }),
        edge("p-h", "plan", "h", "always", { grade = "hard" }),
    })
    local sim_mh = assert(workflow.simulator(medium_hard))
    local easy_state = assert(sim_mh.initial({ grade = "easy" }))
    local jump_medium = sim_mh.transitions(easy_state)[1]
    eq(jump_medium.grade, "easy", "effective easy")
    eq(jump_medium.reason.matched_grade, "medium", "easy jumps to medium")
    eq(jump_medium.reason.jumped_grade, true, "easy-to-medium jump flag")
    eq(jump_medium.reason.to_step, "m", "easy-to-medium target")
    local medium_state = assert(sim_mh.initial({ grade = "medium" }))
    local exact_medium = sim_mh.transitions(medium_state)[1]
    eq(exact_medium.reason.matched_grade, "medium", "medium matches medium")
    eq(exact_medium.reason.jumped_grade, false, "medium exact no jump")

    local easy_hard = graph("Jump hard", {
        step("plan", "Plan", "task"), step("e", "Easy", "task"), step("h", "Hard", "task"),
    }, {
        edge("p-e", "plan", "e", "always", { grade = "easy" }),
        edge("p-h", "plan", "h", "always", { grade = "hard" }),
    })
    local sim_eh = assert(workflow.simulator(easy_hard))
    local med_state = assert(sim_eh.initial({ grade = "medium" }))
    local jump_hard = sim_eh.transitions(med_state)[1]
    eq(jump_hard.grade, "medium", "effective medium")
    eq(jump_hard.reason.matched_grade, "hard", "medium jumps to hard")
    eq(jump_hard.reason.jumped_grade, true, "medium-to-hard jump flag")
    eq(jump_hard.reason.to_step, "h", "medium-to-hard target")

    local missing = graph("Missing hard", {
        step("plan", "Plan", "task"), step("e", "Easy", "task"), step("m", "Medium", "task"),
    }, {
        edge("p-e", "plan", "e", "always", { grade = "easy" }),
        edge("p-m", "plan", "m", "always", { grade = "medium" }),
    })
    local analysis = workflow.analyze(missing)
    eq(analysis.ok, false, "missing hard invalid")
    eq(analysis.complete, true, "missing hard complete")
    eq(analysis.status, "invalid", "missing hard status")
    eq(analysis.error, "From Plan, add a link for hard complexity.", "missing hard exact error")
    eq(analysis.witness.kind, "missing_grade", "missing witness kind")
    eq(analysis.witness.grade, "hard", "missing witness grade")
    eq(analysis.witness.error, analysis.error, "missing witness error")
    eq(#analysis.witness.steps, 1, "missing witness path length")
    eq(analysis.witness.steps[1].step_id, "plan", "missing witness step")
    eq(workflow.validate(missing), analysis.error, "validate delegates missing hard")
    local sim = assert(workflow.simulator(missing))
    local unrated = assert(sim.initial())
    local transitions = sim.transitions(unrated)
    local blocked = find_transition(transitions, function(t) return t.blocked and t.grade == "hard" end)
    truthy(blocked, "blocked hard transition")
    eq(blocked.blocked, true, "blocked flag")
    eq(blocked.stop_reason, "missing_grade", "blocked stop reason")
    eq(blocked.error, "From Plan, add a link for hard complexity.", "blocked exact error")
    eq(blocked.reason.blocked, true, "blocked reason flag")
    eq(blocked.reason.from_step, "plan", "blocked reason from")
    eq(blocked.reason.to_step, nil, "blocked reason to")
    truthy(has(blocked.hypotheses, "grade:hard"), "blocked grade hypothesis")
    truthy(blocked.hypotheses ~= blocked.reason.hypotheses, "blocked fresh hypotheses")
    local stopped, step_err = sim.step(unrated, blocked)
    truthy(stopped and not step_err, "blocked step stops cleanly")
    eq(stopped.stop_reason, "missing_grade", "stopped missing grade")
    eq(stopped.error, blocked.error, "stopped error")
    eq(stopped.reason.blocked, true, "stopped reason")
    eq(#sim.transitions(stopped), 0, "missing grade stops transitions")
    local rated = assert(sim.initial({ grade = "hard" }))
    local only = sim.transitions(rated)
    eq(#only, 1, "rated hard single blocked transition")
    eq(only[1].blocked, true, "rated hard blocked")
    eq(only[1].grade, "hard", "rated hard grade")
    eq(only[1].hypothetical, false, "rated blocked no hypothesis")

    local jumped_witness = graph("Jumped witness", {
        step("plan", "Plan", "task"),
        step("build", "Build", "author", "fixture/x"),
        step("alt", "Alt", "task"),
        step("review", "Review", "review", "fixture/x"),
    }, {
        edge("p-m", "plan", "build", "always", { grade = "medium" }),
        edge("p-h", "plan", "alt", "always", { grade = "hard" }),
        edge("b-r", "build", "review"),
    })
    local jumped = workflow.analyze(jumped_witness)
    eq(jumped.ok, false, "jumped witness invalid")
    eq(jumped.witness.kind, "self_review", "jumped witness kind")
    eq(jumped.witness.steps[2].step_id, "build", "jumped witness step 2")
    eq(jumped.witness.steps[2].edge_id, "p-m", "jumped witness edge")
    eq(jumped.witness.steps[2].matched_grade, "medium", "jumped witness matched grade")
    eq(jumped.witness.steps[2].effective_grade, "easy", "jumped witness effective grade")
    eq(jumped.witness.steps[2].grade, "easy", "jumped witness state grade")
    return "P1 routing: higher-grade jumps resolve and lower-only links block with the exact error"
end

tests.escalation = function()
    local raised = graph("Escalation", {
        step("build", "Build", "author", model("fixture/builder", "medium"), "medium"),
        step("low", "Low", "task"), step("mid", "Mid", "task"), step("high", "High", "task"),
    }, {
        edge("b-e", "build", "low", "always", { grade = "easy" }),
        edge("b-m", "build", "mid", "always", { grade = "medium" }),
        edge("b-h", "build", "high", "always", { grade = "hard" }),
    })
    local sim = assert(workflow.simulator(raised))
    local init_easy = assert(sim.initial({ grade = "easy" }))
    eq(init_easy.grade, "medium", "builder raises easy to medium")
    eq(init_easy.reason.grade_raised_by_step, true, "reason grade raised")
    local transitions = sim.transitions(init_easy)
    eq(#transitions, 1, "rated after builder")
    eq(transitions[1].grade, "medium", "resolves medium")
    eq(transitions[1].reason.to_step, "mid", "goes to medium link")
    local init_hard = assert(sim.initial({ grade = "hard" }))
    eq(init_hard.grade, "hard", "builder never lowers hard")
    eq(init_hard.reason.grade_raised_by_step, false, "not raised when already hard")

    local hard_only = graph("Build hard", {
        step("build", "Build", "author", model("fixture/builder", "medium"), "hard"),
        step("low", "Low", "task"), step("mid", "Mid", "task"),
    }, {
        edge("b-e", "build", "low", "always", { grade = "easy" }),
        edge("b-m", "build", "mid", "always", { grade = "medium" }),
    })
    local analysis = workflow.analyze(hard_only)
    eq(analysis.error, "From Build, add a link for hard complexity.", "builder hard raises to missing")
    local sim2 = assert(workflow.simulator(hard_only))
    local state = assert(sim2.initial())
    eq(state.grade, "hard", "entry builder grade applied")
    local list = sim2.transitions(state)
    eq(#list, 1, "hard rated blocked")
    eq(list[1].blocked, true, "blocked hard")
    eq(list[1].grade, "hard", "missing hard grade")

    local into = graph("Into builder", {
        step("plan", "Plan", "task"),
        step("build", "Build", "author", model("fixture/builder", "medium"), "medium"),
        step("alt", "Alt", "task"),
    }, {
        edge("p-e", "plan", "build", "always", { grade = "easy" }),
        edge("p-h", "plan", "alt", "always", { grade = "hard" }),
    })
    local sim3 = assert(workflow.simulator(into))
    local plan = assert(sim3.initial({ grade = "easy" }))
    local to_builder = find_transition(sim3.transitions(plan), function(t) return t.reason.to_step == "build" end)
    truthy(to_builder, "transition to builder")
    eq(to_builder.reason.grade_before, "easy", "grade before builder")
    eq(to_builder.reason.grade_after, "medium", "builder raises grade after")
    local next_state = assert(sim3.step(plan, to_builder))
    eq(next_state.grade, "medium", "state grade raised by builder")
    return "P1 routing: builder grades raise complexity monotonically and never lower it"
end

tests.backups = function()
    local cases = {
        { "author backup vs reviewer primary", "fixture/a1", "fixture/b1", "fixture/b1", "fixture/c1", "fixture/b1" },
        { "author primary vs reviewer backup", "fixture/a2", "fixture/b2", "fixture/c2", "fixture/a2", "fixture/a2" },
        { "author backup vs reviewer backup", "fixture/a3", "fixture/b3", "fixture/c3", "fixture/b3", "fixture/b3" },
    }
    local function backup_case(author_primary, author_backup, review_primary, review_backup)
        return graph("Backup", {
            step("build", "Build", "author", model(author_primary, "medium", nil, model(author_backup, "high"))),
            step("review", "Review", "review", model(review_primary, "medium", nil, model(review_backup, "high"))),
        }, { edge("b-r", "build", "review") })
    end
    for _, case in ipairs(cases) do
        local label = case[1]
        local g = backup_case(case[2], case[3], case[4], case[5])
        local analysis = workflow.analyze(g)
        eq(analysis.ok, false, label .. " invalid")
        eq(analysis.status, "invalid", label .. " status")
        eq(analysis.witness and analysis.witness.kind, "self_review", label .. " witness")
        eq(analysis.witness.reviewer, case[6], label .. " reviewer")
        eq(analysis.witness.error, analysis.error, label .. " witness error")
        truthy(analysis.error:find("backup ", 1, true) ~= nil, label .. " witness lists backups")
        local sim = assert(workflow.simulator(g))

        local primary_author = assert(sim.initial())
        eq(primary_author.model.selector, case[2], label .. " primary initial selector")
        eq(primary_author.model.backup_used, false, label .. " primary backup_used")
        eq(primary_author.model.backup, nil, label .. " no nested backup exposed")
        local author_count = 0
        for _ in pairs(primary_author.authors) do author_count += 1 end
        eq(author_count, 1, label .. " only chosen author identity")
        truthy(primary_author.authors[workflow.model_identity(case[2])], label .. " primary author added")
        truthy(not primary_author.authors[workflow.model_identity(case[3])], label .. " backup author not added")

        local transitions = sim.transitions(primary_author)
        truthy(#transitions >= 2, label .. " emits primary and backup transitions")
        local primary_transition, backup_transition = transitions[1], transitions[2]
        eq(primary_transition.use_backup, false, label .. " primary first")
        eq(backup_transition.use_backup, true, label .. " backup second")
        eq(primary_transition.hypothetical, false, label .. " fresh primary not hypothetical")
        eq(backup_transition.hypothetical, true, label .. " backup hypothetical")
        eq(primary_transition.reason.target_model.selector, case[4], label .. " primary target model")
        eq(backup_transition.reason.target_model.selector, case[5], label .. " backup target model")
        truthy(has(backup_transition.hypotheses, "backup:review"), label .. " backup hypothesis")
        truthy(primary_transition.reason.rounds ~= backup_transition.reason.rounds, label .. " fresh round reasons")
        truthy(primary_transition.hypotheses ~= primary_transition.reason.hypotheses, label .. " fresh primary hypotheses")
        truthy(backup_transition.hypotheses ~= backup_transition.reason.hypotheses, label .. " fresh backup hypotheses")

        local primary_path = assert(sim.step(primary_author, primary_transition))
        eq(primary_path.conflict, nil, label .. " primary-only path passes")
        eq(primary_path.stop_reason, "end", label .. " primary-only path ends")
        eq(primary_path.model.selector, case[4], label .. " primary path shows chosen model")
        eq(primary_path.model.backup_used, false, label .. " primary path backup_used")

        local backup_review = assert(sim.step(primary_author, backup_transition))
        local backup_conflict_expected = case[5] == case[2]
        if backup_conflict_expected then
            eq(backup_review.stop_reason, "self_review", label .. " reviewer backup self-review")
            eq(backup_review.conflict, case[5], label .. " reviewer backup conflict model")
        else
            eq(backup_review.conflict, nil, label .. " reviewer backup passes")
            eq(backup_review.stop_reason, "end", label .. " reviewer backup end")
        end

        local backup_author = assert(sim.initial({ use_backup = true }))
        eq(backup_author.model.selector, case[3], label .. " backup initial selector")
        eq(backup_author.model.backup_used, true, label .. " backup initial flag")
        eq(backup_author.hypothetical, true, label .. " backup initial hypothetical")
        truthy(has(backup_author.hypotheses, "backup:build"), label .. " backup initial hypothesis")
        local backup_author_count = 0
        for _ in pairs(backup_author.authors) do backup_author_count += 1 end
        eq(backup_author_count, 1, label .. " backup author only chosen")
        truthy(backup_author.authors[workflow.model_identity(case[3])], label .. " backup author added")
        truthy(not backup_author.authors[workflow.model_identity(case[2])], label .. " primary author not added")

        local backup_state_transitions = sim.transitions(backup_author)
        local from_backup_primary = backup_state_transitions[1]
        local from_backup_backup = backup_state_transitions[2]
        local primary_conflict_expected = case[4] == case[3]
        local state_after_primary = assert(sim.step(backup_author, from_backup_primary))
        if primary_conflict_expected then
            eq(state_after_primary.stop_reason, "self_review", label .. " author backup vs reviewer primary self-review")
            eq(state_after_primary.conflict, case[4], label .. " author backup conflict model")
        else
            eq(state_after_primary.conflict, nil, label .. " author backup vs reviewer primary passes")
        end
        local state_after_backup = assert(sim.step(backup_author, from_backup_backup))
        if case[5] == case[3] then
            eq(state_after_backup.stop_reason, "self_review", label .. " author backup vs reviewer backup self-review")
            eq(state_after_backup.conflict, case[5], label .. " both backups conflict model")
            truthy(has(from_backup_backup.hypotheses, "backup:build"), label .. " both backups build hypothesis")
            truthy(has(from_backup_backup.hypotheses, "backup:review"), label .. " both backups review hypothesis")
        else
            eq(state_after_backup.conflict, nil, label .. " both backups branch passes")
        end
    end
    return "P1 routing: static checks every backup while simulator exposes only the chosen model and flags backup branches"
end

tests.unlimited = function()
    local g = graph("Unlimited", {
        step("build", "Build", "author", "fixture/builder"),
        step("check", "Check", "task"),
        step("done", "Done", "task"),
    }, {
        edge("b-c", "build", "check"),
        edge("c-pass", "check", "done", "pass"),
        edge("c-fail", "check", "build", "fail", { maxRounds = "unlimited" }),
    })
    local analysis = workflow.analyze(g)
    truthy(analysis.ok and analysis.complete and analysis.status == "valid", "unlimited fail graph valid")
    eq(workflow.validate(g), nil, "validate unlimited clean")
    local sim = assert(workflow.simulator(g))
    local state = assert(sim.initial())
    state = assert(sim.step(state, { outcome = "always" }))
    eq(state.step.id, "check", "reached check")
    local fail = find_transition(sim.transitions(state), function(t) return t.outcome == "fail" end)
    truthy(fail, "unlimited fail transition")
    eq(fail.reason.rounds.unlimited, true, "unlimited flag")
    eq(fail.reason.rounds.exhausted, false, "unlimited never exhausts")
    eq(fail.reason.rounds.limit, "unlimited", "unlimited limit label")
    eq(fail.reason.rounds.remaining, nil, "unlimited no remaining")
    eq(fail.reason.will_repeat, true, "transition will repeat")
    local next_state = assert(sim.step(state, { outcome = "fail" }))
    eq(next_state.step.id, "build", "unlimited loops back")
    eq(next_state.repeated, true, "repeated state detected")
    eq(next_state.stop_reason, "repeated_state", "repeated stop reason")
    eq(next(next_state.rounds), nil, "unlimited adds no bounded rounds")
    truthy(#sim.transitions(next_state) > 0, "repeated state can still be inspected")
    return "P1 routing: unlimited fail links validate cleanly and simulator detects repetition"
end

tests.retries = function()
    local function retry_graph(max)
        return graph("Retries " .. tostring(max), {
            step("build", "Build", "author", "fixture/builder"),
            step("check", "Check", "task"),
            step("done", "Done", "task"),
            step("handoff", "Hand-off", "task"),
        }, {
            edge("b-c", "build", "check"),
            edge("c-pass", "check", "done", "pass"),
            edge("c-fail", "check", "build", "fail", { maxRounds = max }),
            edge("c-out", "check", "handoff", "exhausted"),
        })
    end
    for _, max in ipairs({ 1, 2 }) do
        local g = retry_graph(max)
        local analysis = workflow.analyze(g)
        truthy(analysis.ok and analysis.status == "valid", "retry max " .. max .. " valid")
        local sim = assert(workflow.simulator(g))
        local state = assert(sim.initial())
        eq(state.rounds["c-fail"].used, 0, "initial used")
        eq(state.rounds["c-fail"].limit, max, "initial limit")
        eq(state.rounds["c-fail"].remaining, max, "initial remaining")
        state = assert(sim.step(state, { outcome = "always" }))
        for attempt = 1, max do
            local fail = find_transition(sim.transitions(state), function(t) return t.outcome == "fail" end)
            truthy(fail, "fail attempt " .. attempt)
            eq(fail.reason.edge_id, "c-fail", "fail edge id")
            eq(fail.reason.exhausted_on, nil, "not exhausted yet")
            eq(fail.reason.rounds.exhausted, false, "round not exhausted")
            eq(fail.reason.rounds.used, attempt, "round used after take")
            eq(fail.reason.rounds.limit, max, "round limit")
            eq(fail.reason.rounds.remaining, max - attempt, "round remaining")
            eq(fail.reason.rounds.edge_id, "c-fail", "rounds edge id")
            state = assert(sim.step(state, fail))
            eq(state.rounds["c-fail"].used, attempt, "state used")
            eq(state.rounds["c-fail"].remaining, max - attempt, "state remaining")
            eq(state.stop_reason, nil, "retry continues")
            state = assert(sim.step(state, { outcome = "always" }))
        end
        local exhausted = find_transition(sim.transitions(state), function(t) return t.outcome == "fail" end)
        truthy(exhausted, "exhaustion transition")
        eq(exhausted.edge_outcome, "exhausted", "exhaustion picks exhausted link")
        eq(exhausted.reason.outcome, "exhausted", "reason outcome exhausted")
        eq(exhausted.reason.edge_id, "c-out", "exhausted link id")
        eq(exhausted.reason.exhausted_on, "c-fail", "exhausted_on original edge")
        eq(exhausted.reason.to_step, "handoff", "exhausted destination")
        eq(exhausted.reason.rounds.exhausted, true, "round exhausted flag")
        eq(exhausted.reason.rounds.unlimited, false, "not unlimited")
        eq(exhausted.reason.rounds.used, max, "exhausted used")
        eq(exhausted.reason.rounds.limit, max, "exhausted limit")
        eq(exhausted.reason.rounds.remaining, 0, "exhausted remaining")
        eq(exhausted.reason.rounds.edge_id, "c-fail", "exhausted rounds edge id")
        local final = assert(sim.step(state, exhausted))
        eq(final.rounds["c-fail"].used, max, "exhaustion keeps round count")
        eq(final.step.id, "handoff", "at handoff")
        eq(final.stop_reason, "end", "handoff ends")
    end
    return "P1 routing: maxRounds 1 and 2 count retries and redirect exhausted links exactly"
end

tests.state_limit = function()
    local function chain_graph(n)
        local steps, edges = {}, {}
        for i = 1, n do
            local id = "s" .. i
            steps[i] = step(id, "Step " .. i, "task")
            if i > 1 then edges[i - 1] = edge("e" .. (i - 1), "s" .. (i - 1), id) end
        end
        return graph("Chain", steps, edges, "s1")
    end
    local chain = chain_graph(4)
    local defaults = workflow.analyze(chain)
    truthy(defaults.ok and defaults.complete and defaults.status == "valid", "default limit valid")
    eq(defaults.state_limit, 16384, "default state_limit")
    eq(defaults.states_visited, 4, "states visited chain")
    local tiny = workflow.analyze(chain, { state_limit = 2 })
    eq(tiny.ok, false, "tiny limit not ok")
    eq(tiny.complete, false, "tiny limit incomplete")
    eq(tiny.status, "incomplete", "tiny limit status")
    eq(tiny.error, "Too many paths to check. Simplify the links or limits.", "tiny limit error")
    eq(tiny.state_limit, 2, "tiny limit reported")
    eq(tiny.states_visited, 2, "tiny limit visited")
    local zero = workflow.analyze(chain, { state_limit = 0 })
    eq(zero.ok, false, "zero limit not ok")
    eq(zero.complete, false, "zero limit incomplete")
    eq(zero.status, "incomplete", "zero limit status")
    eq(zero.states_visited, 0, "zero limit visited")
    eq(zero.error, "Too many paths to check. Simplify the links or limits.", "zero limit error")
    for _, bad in ipairs({ "10", -1, 1.5, math.huge, -math.huge }) do
        local invalid_limit = workflow.analyze(chain, { state_limit = bad })
        eq(invalid_limit.ok, false, "invalid state_limit not ok")
        eq(invalid_limit.status, "invalid", "invalid state_limit status")
        eq(invalid_limit.error, "State limit must be a whole number zero or greater.", "invalid state_limit error")
        eq(invalid_limit.states_visited, 0, "invalid state_limit visited")
    end
    local nan_limit = workflow.analyze(chain, { state_limit = 0 / 0 })
    eq(nan_limit.ok, false, "nan state_limit not ok")
    eq(nan_limit.status, "invalid", "nan state_limit status")
    eq(nan_limit.error, "State limit must be a whole number zero or greater.", "nan state_limit error")

    local chain_sim = assert(workflow.simulator(chain))
    eq(#chain_sim.transitions({ step = { id = "s1" }, authors = nil, rounds = nil }), 0, "malformed transitions state")
    local good_state = assert(chain_sim.initial())
    local bad_visited = clone_table(good_state)
    bad_visited.visited = nil
    local bad_next, bad_err = chain_sim.step(bad_visited, { outcome = "always" })
    eq(bad_next, nil, "malformed visited rejected")
    truthy(bad_err ~= nil, "malformed visited error")
    local bad_authors = clone_table(good_state)
    bad_authors.authors = nil
    local bad_authors_next, bad_authors_err = chain_sim.step(bad_authors, { outcome = "always" })
    eq(bad_authors_next, nil, "malformed authors rejected")
    truthy(bad_authors_err ~= nil, "malformed authors error")

    local diamond = graph("Diamond", {
        step("start", "Start", "task"), step("join", "Join", "task"),
    }, {
        edge("p", "start", "join", "pass"), edge("f", "start", "join", "fail"),
    })
    local dedup = workflow.analyze(diamond)
    truthy(dedup.ok and dedup.status == "valid", "diamond valid")
    eq(dedup.states_visited, 2, "BFS deduplicates converging states")

    local conflict = graph("Shortest", {
        step("start", "Start", "author", "fixture/x"),
        step("mid", "Mid", "task"),
        step("long1", "Long 1", "task"),
        step("long2", "Long 2", "task"),
        step("review", "Review", "review", "fixture/x"),
    }, {
        edge("sp", "start", "mid", "pass"),
        edge("sf", "start", "long1", "fail"),
        edge("mr", "mid", "review"),
        edge("l1", "long1", "long2"),
        edge("l2", "long2", "review"),
    })
    local shortest = workflow.analyze(conflict)
    eq(shortest.ok, false, "shortest conflict invalid")
    eq(shortest.status, "invalid", "shortest status")
    eq(shortest.witness.kind, "self_review", "shortest witness kind")
    local ids = {}
    for _, row in ipairs(shortest.witness.steps) do ids[#ids + 1] = row.step_id end
    eq(table.concat(ids, ","), "start,mid,review", "BFS shortest counterexample")
    local limited = workflow.analyze(conflict, { state_limit = 2 })
    eq(limited.ok, false, "limited before conflict not ok")
    eq(limited.complete, false, "limited before conflict incomplete")
    eq(limited.status, "incomplete", "limited before conflict status")
    eq(limited.error, "Too many paths to check. Simplify the links or limits.", "limited before conflict error")
    return "P1 routing: state limits mark the visit incomplete while BFS dedups and finds shortest counterexamples"
end

tests.bitset = function()
    local steps, edges = {}, {}
    local function selector(i)
        return string.format("fixture/model-%02d", i)
    end
    for i = 1, 17 do
        local primary = selector((i - 1) * 2 + 1)
        local backup = selector((i - 1) * 2 + 2)
        steps[i] = step("a" .. i, "Author " .. i, "author", model(primary, "medium", nil, model(backup, "high")))
        local next_step = if i < 17 then "a" .. (i + 1) else "review"
        if i < 17 then
            edges[#edges + 1] = edge("p" .. i .. "-with", "a" .. i, next_step, "pass", { when = "with", author = primary })
            edges[#edges + 1] = edge("p" .. i .. "-without", "a" .. i, next_step, "pass", { when = "without", author = primary })
            edges[#edges + 1] = edge("f" .. i .. "-with", "a" .. i, next_step, "fail", { when = "with", author = backup })
            edges[#edges + 1] = edge("f" .. i .. "-without", "a" .. i, next_step, "fail", { when = "without", author = backup })
        else
            edges[#edges + 1] = edge("w17", "a17", next_step, "always", { when = "with", author = primary })
            edges[#edges + 1] = edge("wo17", "a17", next_step, "always", { when = "without", author = primary })
        end
    end
    steps[18] = step("review", "Review 34", "review", "fixture/model-34")
    local g = graph("Bitset", steps, edges, "a1")
    local analysis = workflow.analyze(g)
    eq(#edges, 66, "legacy edge count")
    eq(analysis.ok, false, "34th author model conflicts")
    eq(analysis.witness and analysis.witness.kind, "self_review", "bitset witness kind")
    eq(analysis.witness.reviewer, "fixture/model-34", "34th model reviewer")
    eq(#analysis.witness.steps, 18, "witness includes 17 authors and review")
    eq(analysis.witness.steps[18].step_id, "review", "final witness step")
    return "P1 routing: author bitset handles 34 observed models, including the high 32-bit half"
end

tests.unobserved_authors = function()
    local g = graph("Unobserved authors", {
        step("start", "Start", "task"),
        step("a", "A", "author", "fixture/unseen-a"),
        step("b", "B", "author", "fixture/unseen-b"),
        step("join", "Join", "task"),
    }, {
        edge("sp", "start", "a", "pass"),
        edge("sf", "start", "b", "fail"),
        edge("aj", "a", "join"),
        edge("bj", "b", "join"),
    })
    local analysis = workflow.analyze(g)
    truthy(analysis.ok and analysis.status == "valid", "unobserved author graph valid")
    eq(analysis.states_visited, 4, "unobserved author models do not multiply states")
    return "P1 routing: unobserved author models are pruned from the BFS author bitset"
end

tests.parity = function()
    local function p2_fixture()
        return graph("Synthetic review policy", {
            step("build", "DeepSeek builds", "author", "fixture/deepseek"),
            step("gate", "Gate checks"),
            step("takeover", "Sol takes over", "author", "fixture/sol"),
            step("route", "Review routing"),
            step("sol", "Sol reviews", "review", "fixture/sol"),
            step("astra", "Astra reviews", "review", "fixture/old-review"),
        }, {
            edge("build-gate", "build", "gate"),
            edge("pass", "gate", "route", "pass"),
            edge("retry", "gate", "build", "fail", { maxRounds = 2 }),
            edge("escalate", "gate", "takeover", "exhausted"),
            edge("takeover-route", "takeover", "route"),
            edge("mixed", "route", "sol", "always", { when = "with", author = "fixture/sol" }),
            edge("solo", "route", "sol", "always", { when = "without", author = "fixture/sol" }),
        }, "build")
    end
    local function grades_policy()
        local g = p2_fixture()
        g.steps[6].model.selector = "fixture/astra"
        for _, row in ipairs(g.edges) do
            if row.id == "mixed" then row.to = "astra" end
        end
        return g
    end

    local exact = graph("Exact witness", {
        step("build", "Build", "author", "fixture/deepseek"),
        step("review", "Review", "review", "fixture/deepseek"),
    }, { edge("b-r", "build", "review") })
    local exact_analysis = workflow.analyze(exact)
    eq(exact_analysis.ok, false, "exact witness invalid")
    eq(exact_analysis.error,
        "Self-review: fixture/deepseek also wrote this code on this path.\n"
        .. "Build [author: fixture/deepseek]\n"
        .. "→ always · Review [review: fixture/deepseek]",
        "exact self-review witness format")
    eq(exact_analysis.witness.kind, "self_review", "exact witness kind")
    eq(exact_analysis.witness.reviewer, "fixture/deepseek", "exact witness reviewer")
    eq(exact_analysis.witness.error, exact_analysis.error, "exact witness error")
    eq(#exact_analysis.witness.steps, 2, "exact witness steps")
    eq(exact_analysis.witness.steps[1].step_id, "build", "exact step 1 id")
    eq(exact_analysis.witness.steps[1].title, "Build", "exact step 1 title")
    eq(exact_analysis.witness.steps[1].kind, "author", "exact step 1 kind")
    eq(exact_analysis.witness.steps[1].edge_id, nil, "exact step 1 edge")
    eq(exact_analysis.witness.steps[2].step_id, "review", "exact step 2 id")
    eq(exact_analysis.witness.steps[2].edge_id, "b-r", "exact step 2 edge")
    eq(exact_analysis.witness.steps[2].outcome, "always", "exact step 2 outcome")
    eq(exact_analysis.witness.steps[2].matched_grade, nil, "exact step 2 grade")

    local fixture = p2_fixture()
    local analysis = workflow.analyze(fixture)
    eq(analysis.ok, false, "p2 fixture invalid")
    eq(analysis.status, "invalid", "p2 fixture status")
    eq(workflow.validate(fixture), analysis.error, "p2 validate matches analyze")
    eq(analysis.witness.kind, "self_review", "p2 witness kind")
    eq(analysis.witness.reviewer, "fixture/sol", "p2 witness reviewer")
    eq(analysis.witness.error, analysis.error, "p2 witness error")
    local sim = assert(workflow.simulator(fixture))
    local state = assert(sim.initial())
    for i = 2, #analysis.witness.steps do
        local row = analysis.witness.steps[i]
        local transition = find_transition(sim.transitions(state), function(t)
            return t.reason.edge_id == row.edge_id and t.reason.to_step == row.step_id
                and (row.exhausted_on == nil or t.reason.exhausted_on == row.exhausted_on)
                and t.reason.outcome == row.outcome
        end)
        truthy(transition, "p2 replay transition at " .. i .. " " .. tostring(row.edge_id))
        local next_state, err = sim.step(state, transition)
        truthy(next_state and not err, "p2 replay step " .. i)
        state = next_state
    end
    eq(state.stop_reason, "self_review", "p2 replay reaches self-review")
    eq(state.conflict, "fixture/sol", "p2 replay conflict model")

    local policy = grades_policy()
    local policy_analysis = workflow.analyze(policy)
    truthy(policy_analysis.ok and policy_analysis.complete and policy_analysis.status == "valid", "grades policy valid")
    eq(workflow.validate(policy), nil, "grades policy validate nil")
    local policy_sim = assert(workflow.simulator(policy))
    local reached, transitions = sim_reach(policy_sim)
    for _, row in ipairs(policy.steps) do
        eq(reached[row.id] == true, policy_analysis.reached[row.id] == true, "grades policy reach parity " .. row.id)
    end
    local legacy_false, legacy_true = false, false
    for _, transition in ipairs(transitions) do
        local rule = transition.reason.legacy_rule
        if rule then
            eq(rule.author, "fixture/sol", "legacy author")
            eq(rule.when, "with", "legacy when")
            if rule.matched then
                legacy_true = true
                eq(transition.reason.to_step, "astra", "legacy with matches astra")
            else
                legacy_false = true
                eq(transition.reason.to_step, "sol", "legacy without matches sol")
            end
        end
    end
    truthy(legacy_false and legacy_true, "legacy rules resolve both branches")

    local template_errors = {
        feature = "Add a model (provider/model) and effort for Build.",
        ["bug-fix"] = "Add a model (provider/model) and effort for Fix.",
        ["by-complexity"] = "Add a model (provider/model) and effort for Build easy work.",
    }
    for _, id in ipairs({ "blank", "feature", "bug-fix", "by-complexity", "research" }) do
        local template = templates.by_id(id)
        truthy(template, "template " .. id)
        local raw = template.graph()
        local raw_analysis = workflow.analyze(raw)
        local raw_sim, raw_err = workflow.simulator(raw)
        if template_errors[id] then
            eq(raw_analysis.ok, false, id .. " raw invalid")
            eq(raw_analysis.error, template_errors[id], id .. " raw error")
            eq(workflow.validate(raw), template_errors[id], id .. " validate raw error")
            eq(raw_sim, nil, id .. " raw simulator rejects")
            eq(raw_err, template_errors[id], id .. " simulator raw error")
        else
            truthy(raw_analysis.ok, id .. " raw valid")
            truthy(raw_sim ~= nil, id .. " raw simulator loads")
        end
        local filled_graph = clone_table(raw)
        for _, row in ipairs(filled_graph.steps) do
            if (row.kind == "author" or row.kind == "review") and row.model == nil then
                row.model = model("fixture/" .. row.id, "high")
            end
        end
        local filled = workflow.analyze(filled_graph)
        truthy(filled.ok, id .. " filled valid: " .. tostring(filled.error))
        eq(workflow.validate(filled_graph), nil, id .. " filled validate nil")
        local filled_sim = assert(workflow.simulator(filled_graph))
        local filled_reached = sim_reach(filled_sim)
        for _, row in ipairs(filled_graph.steps) do
            eq(filled_reached[row.id] == true, filled.reached[row.id] == true, id .. " reach parity " .. row.id)
        end
    end

    local version_one = { version = 1, title = "Old", entry = "a", steps = {}, edges = {} }
    eq(workflow.analyze(version_one).error, "Only version 2 workflows can be edited.", "v1 analyze error")
    eq(workflow.validate(version_one), "Only version 2 workflows can be edited.", "v1 validate error")
    local v1_sim, v1_err = workflow.simulator(version_one)
    eq(v1_sim, nil, "v1 simulator nil")
    eq(v1_err, "Only version 2 workflows can be edited.", "v1 simulator error")
    return "P1 routing: analyze, validate and simulator agree on fixtures, templates, diagnostics and witness replay"
end

tern.carly.export("run", {
    sig = "(name: string) -> {ok: boolean, message: string}",
    doc = "Run one Panoptes P1 routing test case in this sandbox.",
}, function(name, _cx, _call)
    local fn = tests[name]
    if not fn then return { ok = false, message = "unknown test: " .. tostring(name) } end
    local ok, result = pcall(fn)
    if not ok then return { ok = false, message = tostring(result) } end
    return { ok = true, message = result or name }
end)
'''

CASES = [
    "model_identity",
    "grades",
    "jumps_and_missing_grade",
    "escalation",
    "backups",
    "unlimited",
    "retries",
    "state_limit",
    "bitset",
    "unobserved_authors",
    "parity",
]


def install_probe(work):
    probe = work / "probe"
    probe.mkdir(mode=0o700)
    for name in ("workflow.luau", "roles.luau", "harnesses.luau", "commands.luau", "guide.luau", "templates.luau"):
        shutil.copyfile(work / "package" / name, probe / name)
    (probe / "plugin.toml").write_text(PROBE_MANIFEST, "utf-8")
    (probe / "window.luau").write_text(PROBE_WINDOW, "utf-8")
    return probe


def run_case(t, name):
    marker = "P1_RESULT "
    code = f'print("{marker}" .. tern.json.encode(await(plugins.p1probe.run({json.dumps(name)}))))'
    t.ctl("carly lua " + json.dumps(code))
    result = t.ctl("state")["carly"]["last_tool"]
    assert not result["error"], result
    line = next((line for line in result["text"].splitlines() if line.startswith(marker)), None)
    assert line, result
    payload = json.loads(line[len(marker):])
    assert payload["ok"], f"{name}: {payload['message']}"
    print(payload["message"])
    t.ctl("carly close")


def main():
    with sandbox() as (work, checkout, env):
        probe = install_probe(work)
        with serve(work, checkout, env) as t:
            t.ctl("plugins load " + json.dumps(str(probe)))
            for name in CASES:
                run_case(t, name)
    print("P1 routing: shared validator/simulator semantics verified.")


if __name__ == "__main__":
    main()
