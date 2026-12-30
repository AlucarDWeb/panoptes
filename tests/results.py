"""Exercise P7 read-only result import, honest comparison and storage safety in headless Tern."""

import json
import os
from pathlib import Path
import shutil
import subprocess

from p1 import ROOT, sandbox, serve, until

PROBE_MANIFEST = """schema = 1
id = "p7probe"
name = "P7 results probe"
version = "0.1.0"
description = "Sandbox-only results comparison validation probe."
window = "window.luau"
"""

PROBE_WINDOW = r'''
local tern = require("tern")
local json = require("tern").json
local results = require("./results")

local function eq(actual, expected, label)
    if actual ~= expected then
        error((label or "value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
end

local function approx(actual, expected, label)
    if type(actual) ~= "number" or math.abs(actual - expected) > 1e-9 then
        error((label or "value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
end

local function truthy(value, label)
    if not value then error(label or "expected truthy value", 2) end
end

local function contains(text, needle, label)
    if type(text) ~= "string" or not text:find(needle, 1, true) then
        error((label or "text") .. ": expected '" .. tostring(needle) .. "' in " .. tostring(text), 2)
    end
end

local function has(list, needle)
    for _, item in ipairs(list) do
        if item == needle then return true end
    end
    return false
end

local function arr(items)
    json.array(items)
    return items
end

local function base_record(task, variant, extra)
    local record = {
        experimentId = "synthetic-exp",
        configId = "cfg-abc123",
        taskId = task,
        variantCode = variant,
        replicate = 1,
        status = "completed",
        reviewRounds = 1,
        correctionRounds = 0,
        tokens = 100,
        activeSeconds = 10,
        waitSeconds = 0,
        wallSeconds = 10,
        followUp = { status = "closed", confirmedDefects = 0 },
    }
    for key, value in pairs(extra or {}) do record[key] = value end
    return record
end

local function doc(records, extra)
    local value = {
        version = 1,
        experimentId = "synthetic-exp",
        configId = "cfg-abc123",
        assigned = {
            tasks = arr({ "task-1", "task-2" }),
            variants = arr({ "V1", "V2" }),
            replicates = 1,
        },
        baselineCode = "V1",
        followUpWindowDays = 14,
        records = arr(records),
    }
    for key, item in pairs(extra or {}) do value[key] = item end
    return value
end

local function single(extra)
    local record = base_record("task-1", "V1", extra or {})
    return doc(arr({ record }), {
        assigned = { tasks = arr({ "task-1" }), variants = arr({ "V1", "V2" }), replicates = 1 },
    }), record
end

local function parse(value, expected)
    return results.parse_and_compare(json.encode(value), expected)
end

local function reject_doc(value, needle, label)
    local report, err = parse(value)
    eq(report, nil, (label or "doc") .. " report")
    truthy(err ~= nil, (label or "doc") .. " error")
    if needle ~= nil then contains(err, needle, label or "error") end
    return err
end

local function complete_records()
    return {
        base_record("task-1", "V1", {
            checks = { passed = true, total = 3, failed = 0 },
            correctionRounds = 0, reviewRounds = 1, escalated = false,
            tokens = 100, activeSeconds = 10, waitSeconds = 2, wallSeconds = 12,
        }),
        base_record("task-2", "V1", {
            checks = { passed = true, total = 3, failed = 0 },
            correctionRounds = 0, reviewRounds = 3, escalated = false,
            tokens = 300, activeSeconds = 30, waitSeconds = 4, wallSeconds = 34,
        }),
        base_record("task-1", "V2", {
            firstPass = true, checks = { passed = true, total = 3, failed = 0 },
            correctionRounds = 0, reviewRounds = 2, escalated = true,
            tokens = 500, activeSeconds = 50, waitSeconds = 1, wallSeconds = 51,
            followUp = { status = "closed", confirmedDefects = 1 },
        }),
        base_record("task-2", "V2", {
            checks = { passed = false, total = 3, failed = 1 },
            correctionRounds = 2, reviewRounds = 4, escalated = false,
            tokens = 700, activeSeconds = 70, waitSeconds = 3, wallSeconds = 73,
        }),
    }
end

local function complete_pairs()
    return arr({
        { taskId = "task-1", replicate = 1, first = "V1", second = "V2", order = "forward", winner = "first" },
        { taskId = "task-1", replicate = 1, first = "V2", second = "V1", order = "swapped", winner = "second" },
        { taskId = "task-2", replicate = 1, first = "V1", second = "V2", order = "forward", winner = "second" },
        { taskId = "task-2", replicate = 1, first = "V2", second = "V1", order = "swapped", winner = "first" },
    })
end

local tests = {}

function tests.tie()
    local report, err = parse(doc(arr({
        base_record("task-1", "V1", { firstPass = true }),
        base_record("task-2", "V1", { firstPass = true }),
        base_record("task-1", "V2", { firstPass = true }),
        base_record("task-2", "V2", { firstPass = true }),
    })))
    eq(err, nil, "tie parse error")
    truthy(report, "tie report")
    eq(report.conclusion.status, "inconclusive", "tie status")
    eq(report.conclusion.sharpRanking, false, "tie sharpRanking")
    eq(report.conclusion.autoPromotion, false, "tie autoPromotion")
    eq(#report.conclusion.reasons, 1, "tie reason count")
    eq(report.conclusion.reasons[1], "Variants are tied on first-pass success rate.", "tie reason")
    eq(report.variants[1].firstPass.numerator, 2, "V1 first-pass numerator")
    eq(report.variants[1].firstPass.denominator, 2, "V1 first-pass denominator")
    eq(report.variants[1].firstPass.rate, 1, "V1 first-pass rate")
    eq(report.variants[2].firstPass.rate, 1, "V2 first-pass rate")
    eq(report.variants[1].isBaseline, true, "V1 baseline")
    eq(report.variants[2].isBaseline, false, "V2 not baseline")
    return "P7 tie: balanced equal variants are inconclusive with no sharp ranking or auto-promotion"
end

function tests.reversed_order()
    local flipped = doc(complete_records(), { pairwise = arr({
        { taskId = "task-1", replicate = 1, first = "V1", second = "V2", order = "forward", winner = "first" },
        { taskId = "task-1", replicate = 1, first = "V2", second = "V1", order = "swapped", winner = "first" },
    }) })
    local report, err = parse(flipped)
    eq(err, nil, "flipped parse error")
    truthy(report, "flipped report")
    eq(report.pairwise.paired, 1, "flipped paired")
    eq(report.pairwise.orderFlipTies, 1, "flipped orderFlipTies")
    eq(report.pairwise.ties, 1, "flipped ties")
    eq(report.pairwise.unpaired, 0, "flipped unpaired")
    eq(report.pairwise.wins.V1, 0, "flipped V1 wins")
    eq(report.pairwise.wins.V2, 0, "flipped V2 wins")
    eq(report.conclusion.status, "inconclusive", "flipped status")
    eq(#report.conclusion.reasons, 1, "flipped reason count")
    eq(report.conclusion.reasons[1], "Pairwise comparisons are tied or flipped when order was reversed.", "flip reason")

    local agreeing = doc(complete_records(), { pairwise = arr({
        { taskId = "task-1", replicate = 1, first = "V1", second = "V2", order = "forward", winner = "first" },
        { taskId = "task-1", replicate = 1, first = "V2", second = "V1", order = "swapped", winner = "second" },
    }) })
    report, err = parse(agreeing)
    eq(err, nil, "agreeing parse error")
    eq(report.pairwise.paired, 1, "agreeing paired")
    eq(report.pairwise.wins.V1, 1, "agreeing V1 win")
    eq(report.pairwise.ties, 0, "agreeing ties")
    eq(report.pairwise.orderFlipTies, 0, "agreeing flips")
    eq(report.conclusion.status, "review_ready", "agreeing status")
    eq(#report.conclusion.reasons, 0, "agreeing reasons")

    local tied = doc(complete_records(), { pairwise = arr({
        { taskId = "task-1", replicate = 1, first = "V1", second = "V2", order = "forward", winner = "tie" },
        { taskId = "task-1", replicate = 1, first = "V2", second = "V1", order = "swapped", winner = "tie" },
    }) })
    report, err = parse(tied)
    eq(err, nil, "tied parse error")
    eq(report.pairwise.ties, 1, "double tie ties")
    eq(report.pairwise.orderFlipTies, 0, "double tie flips")
    eq(report.conclusion.status, "inconclusive", "double tie status")

    local mixed = doc(complete_records(), { pairwise = arr({
        { taskId = "task-1", replicate = 1, first = "V1", second = "V2", order = "forward", winner = "tie" },
        { taskId = "task-1", replicate = 1, first = "V2", second = "V1", order = "swapped", winner = "first" },
    }) })
    report, err = parse(mixed)
    eq(err, nil, "mixed parse error")
    eq(report.pairwise.ties, 1, "mixed tie count")
    eq(report.pairwise.orderFlipTies, 1, "mixed flip count")

    local unpaired_doc = doc(complete_records(), { pairwise = arr({
        { taskId = "task-1", replicate = 1, first = "V1", second = "V2", order = "forward", winner = "first" },
    }) })
    report, err = parse(unpaired_doc)
    eq(err, nil, "unpaired parse error")
    eq(report.pairwise.paired, 0, "unpaired paired")
    eq(report.pairwise.unpaired, 1, "unpaired count")
    eq(report.pairwise.wins.V1, 0, "unpaired V1 wins")
    eq(report.pairwise.wins.V2, 0, "unpaired V2 wins")
    eq(report.conclusion.status, "inconclusive", "unpaired status")
    eq(report.conclusion.reasons[1], "Pairwise comparisons have unpaired entries.", "unpaired reason")
    return "P7 reversed order: flipped verdict becomes a tie, agreeing pairs count wins, unpaired entries never win"
end

function tests.incomplete_variant()
    local report, err = parse(doc(arr({
        base_record("task-1", "V1", { replicate = 1, firstPass = true }),
        base_record("task-2", "V1", { replicate = 1, firstPass = true }),
        base_record("task-1", "V1", { replicate = 2, status = "partial" }),
        base_record("task-1", "V2", { replicate = 1, firstPass = true }),
        base_record("task-2", "V2", { replicate = 1, status = "failed" }),
        base_record("task-1", "V2", { replicate = 2, status = "abandoned" }),
        base_record("task-2", "V2", { replicate = 2, status = "excluded" }),
    }), {
        assigned = {
            tasks = arr({ "task-1", "task-2" }),
            variants = arr({ "V1", "V2" }),
            replicates = 2,
        },
    }))
    eq(err, nil, "incomplete parse error")
    truthy(report, "incomplete report")
    local v1, v2 = report.variants[1], report.variants[2]
    eq(v1.assigned, 4, "V1 assigned")
    eq(v1.present, 3, "V1 present")
    eq(v1.completed, 2, "V1 completed")
    eq(v1.failed, 0, "V1 failed")
    eq(v1.abandoned, 0, "V1 abandoned")
    eq(v1.excluded, 0, "V1 excluded")
    eq(v1.partial, 1, "V1 partial")
    eq(v1.missing, 1, "V1 missing")
    eq(v1.nonExcludedAssigned, 4, "V1 non-excluded assigned")
    eq(v2.assigned, 4, "V2 assigned")
    eq(v2.present, 4, "V2 present")
    eq(v2.completed, 1, "V2 completed")
    eq(v2.failed, 1, "V2 failed")
    eq(v2.abandoned, 1, "V2 abandoned")
    eq(v2.excluded, 1, "V2 excluded")
    eq(v2.partial, 0, "V2 partial")
    eq(v2.missing, 0, "V2 missing")
    eq(v2.nonExcludedAssigned, 3, "V2 non-excluded assigned")
    approx(v1.firstPass.rate, 0.5, "V1 rate")
    approx(v2.firstPass.rate, 1 / 3, "V2 rate")
    truthy(has(report.conclusion.reasons, "Variant V1 has 1 missing assigned run(s)."), "missing reason")
    truthy(has(report.conclusion.reasons, "Variant V1 has 1 partial run(s)."), "partial reason")
    truthy(has(report.conclusion.reasons, "Uneven non-excluded sample counts across variants."), "uneven reason")
    eq(#report.conclusion.reasons, 3, "incomplete reason count")
    eq(report.conclusion.status, "inconclusive", "incomplete status")
    return "P7 incomplete variant: missing, partial, failed, abandoned and excluded counts stay explicit"
end

function tests.no_completions()
    local report, err = parse(doc(arr({
        base_record("task-1", "V1", { status = "failed" }),
        base_record("task-1", "V2", { status = "failed" }),
    }), {
        assigned = { tasks = arr({ "task-1" }), variants = arr({ "V1", "V2" }), replicates = 1 },
    }))
    eq(err, nil, "no completions parse error")
    truthy(report, "no completions report")
    for _, variant in ipairs(report.variants) do
        eq(variant.completed, 0, variant.code .. " completed")
        eq(variant.tokensPerCompleted.count, 0, variant.code .. " token count")
        eq(variant.tokensPerCompleted.median, nil, variant.code .. " token median")
        eq(variant.tokensPerCompleted.iqr, nil, variant.code .. " token IQR")
        eq(variant.tokensPerCompleted.denominator, 0, variant.code .. " token denominator")
        eq(variant.escapedDefects.estimateAvailable, false, variant.code .. " defect estimate")
        eq(variant.escapedDefects.rate, nil, variant.code .. " defect rate")
    end
    truthy(has(report.conclusion.reasons, "Variant V1 has no completed runs."), "V1 no completions")
    truthy(has(report.conclusion.reasons, "Variant V2 has no completed runs."), "V2 no completions")
    eq(report.conclusion.status, "inconclusive", "no completions status")
    eq(report.conclusion.sharpRanking, false, "no completions sharpRanking")
    local encoded = json.encode(report):lower()
    truthy(not encoded:find("nan", 1, true), "no NaN in report")
    return "P7 no completions: zero completed runs produce N/A statistics, no NaN and inconclusive"
end

function tests.missing_tokens()
    local v1a = base_record("task-1", "V1", { firstPass = true, tokens = 100 })
    local v1b = base_record("task-2", "V1", { firstPass = true })
    v1b.tokens = nil
    local v2a = base_record("task-1", "V2", { firstPass = true, tokens = 50 })
    local v2b = base_record("task-2", "V2", {
        checks = { passed = false, total = 2, failed = 1 }, correctionRounds = 1, tokens = 300,
    })
    local report, err = parse(doc(arr({ v1a, v1b, v2a, v2b })))
    eq(err, nil, "missing tokens parse error")
    truthy(report, "missing tokens report")
    local v1, v2 = report.variants[1], report.variants[2]
    eq(v1.tokensPerCompleted.count, 1, "V1 token count")
    eq(v1.tokensPerCompleted.median, 100, "V1 token median")
    eq(v1.tokensPerCompleted.denominator, 2, "V1 token denominator")
    eq(v1.tokensPerCompleted.missing, 1, "V1 token missing")
    eq(v2.tokensPerCompleted.count, 2, "V2 token count")
    eq(v2.tokensPerCompleted.median, 175, "V2 token median")
    eq(v2.tokensPerCompleted.p25, 112.5, "V2 token p25")
    eq(v2.tokensPerCompleted.p75, 237.5, "V2 token p75")
    eq(v2.tokensPerCompleted.iqr, 125, "V2 token IQR")
    eq(v2.tokensPerCompleted.missing, 0, "V2 token missing")
    truthy(has(report.conclusion.reasons, "Token counts are missing on one or more completed runs."), "token reason")
    eq(report.conclusion.status, "inconclusive", "missing tokens status")

    local all_absent = arr({
        base_record("task-1", "V1", { firstPass = true }),
        base_record("task-2", "V1", { firstPass = true }),
        base_record("task-1", "V2", { firstPass = true }),
        base_record("task-2", "V2", { firstPass = true }),
    })
    for _, record in ipairs(all_absent) do record.tokens = nil end
    report, err = parse(doc(all_absent))
    eq(err, nil, "all absent tokens parse error")
    for _, variant in ipairs(report.variants) do
        eq(variant.tokensPerCompleted.count, 0, variant.code .. " all absent count")
        eq(variant.tokensPerCompleted.median, nil, variant.code .. " all absent median")
        eq(variant.tokensPerCompleted.missing, 2, variant.code .. " all absent missing")
    end

    local no_correction = doc(arr({
        base_record("task-1", "V1", { checks = { passed = true, total = 1, failed = 0 } }),
        base_record("task-1", "V2", { firstPass = true }),
    }), {
        assigned = { tasks = arr({ "task-1" }), variants = arr({ "V1", "V2" }), replicates = 1 },
    })
    no_correction.records[1].correctionRounds = nil
    report, err = parse(no_correction)
    eq(err, nil, "absent correctionRounds parse error")
    eq(report.variants[1].firstPass.numerator, 0, "absent correctionRounds not treated as zero")
    eq(report.variants[2].firstPass.numerator, 1, "explicit firstPass counted")
    return "P7 missing tokens: absent tokens are never zero; all-absent is N/A; absent correction rounds do not count as first pass"
end

function tests.overlapping_times()
    local _, err = parse(doc(arr({
        base_record("task-1", "V1", { activeSeconds = 10, waitSeconds = 5, wallSeconds = 12 }),
    })))
    eq(err, "Overlapping time in record task-1/V1/1: active + wait exceeds wall time.", "wall overlap error")

    local _, cross_err = parse(doc(arr({
        base_record("task-1", "V1", {
            activeSeconds = 6, waitSeconds = 6, wallSeconds = 12,
            activeIntervals = arr({ { start = 0, ["end"] = 10 } }),
            waitIntervals = arr({ { start = 9, ["end"] = 15 } }),
        }),
    })))
    eq(cross_err, "Overlapping time intervals in record task-1/V1/1.", "cross interval overlap")

    local _, active_err = parse(doc(arr({
        base_record("task-1", "V1", {
            activeIntervals = arr({ { start = 0, ["end"] = 5 }, { start = 4, ["end"] = 8 } }),
        }),
    })))
    eq(active_err, "Overlapping time intervals in record task-1/V1/1.", "active interval overlap")

    local _, wait_err = parse(doc(arr({
        base_record("task-1", "V1", {
            waitIntervals = arr({ { start = 2, ["end"] = 6 }, { start = 5, ["end"] = 7 } }),
        }),
    })))
    eq(wait_err, "Overlapping time intervals in record task-1/V1/1.", "wait interval overlap")

    local valid = doc(arr({
        base_record("task-1", "V1", {
            activeSeconds = 3, waitSeconds = 2, wallSeconds = 5,
            activeIntervals = arr({ { start = 0, ["end"] = 2 }, { start = 5, ["end"] = 6 } }),
            waitIntervals = arr({ { start = 2, ["end"] = 4 } }),
        }),
        base_record("task-1", "V2"),
    }), {
        assigned = { tasks = arr({ "task-1" }), variants = arr({ "V1", "V2" }), replicates = 1 },
    })
    local report, ok_err = parse(valid)
    eq(ok_err, nil, "touching intervals accepted")
    truthy(report, "touching report")

    local _, bad_interval = parse(doc(arr({
        base_record("task-1", "V1", {
            activeIntervals = arr({ { start = 5, ["end"] = 4 } }),
        }),
    })))
    truthy(bad_interval and bad_interval:find("Invalid activeIntervals", 1, true), "bad interval error")
    return "P7 overlapping times: active + wait over wall and overlapping intervals are rejected explicitly"
end

function tests.unconcluded_followup()
    local r1 = base_record("task-1", "V1", { firstPass = true })
    r1.followUp = { status = "closed", confirmedDefects = 1 }
    local r2 = base_record("task-2", "V1", { firstPass = true })
    r2.followUp = { status = "open" }
    local r3 = base_record("task-1", "V2", { firstPass = true })
    r3.followUp = nil
    local r4 = base_record("task-2", "V2", {
        checks = { passed = false, total = 2, failed = 1 }, correctionRounds = 1,
    })
    r4.followUp = { status = "not_started" }
    local report, err = parse(doc(arr({ r1, r2, r3, r4 })))
    eq(err, nil, "unconcluded parse error")
    truthy(report, "unconcluded report")
    local v1, v2 = report.variants[1].escapedDefects, report.variants[2].escapedDefects
    eq(v1.concluded, 1, "V1 concluded")
    eq(v1.pending, 1, "V1 pending")
    eq(v1.runsWithDefects, 1, "V1 runs with defects")
    eq(v1.totalDefects, 1, "V1 total defects")
    eq(v1.estimateAvailable, false, "V1 estimate available")
    eq(v1.rate, nil, "V1 rate")
    eq(v2.concluded, 0, "V2 concluded")
    eq(v2.pending, 2, "V2 pending")
    eq(v2.estimateAvailable, false, "V2 estimate available")
    eq(v2.rate, nil, "V2 rate")
    truthy(has(report.conclusion.reasons,
        "Follow-up observation is not concluded for all completed runs (no escaped-defect estimate)."), "follow-up reason")
    eq(report.conclusion.status, "inconclusive", "unconcluded status")

    local d = single()
    d.records[1].followUp = { status = "open", confirmedDefects = 0 }
    eq(reject_doc(d, "Unconcluded follow-up cannot report final confirmedDefects in record task-1/V1/1."),
        "Unconcluded follow-up cannot report final confirmedDefects in record task-1/V1/1.", "open defects error")

    d = single()
    d.records[1].followUp = { status = "closed" }
    eq(reject_doc(d, "Closed follow-up must report confirmedDefects in record task-1/V1/1."),
        "Closed follow-up must report confirmedDefects in record task-1/V1/1.", "closed missing defects error")

    d = single()
    d.records[1].followUp = { status = "closed", windowDays = 7, confirmedDefects = 0 }
    eq(reject_doc(d, "Incompatible follow-up window in record task-1/V1/1."),
        "Incompatible follow-up window in record task-1/V1/1.", "window mismatch error")
    return "P7 unconcluded follow-up: no escaped-defect estimate while pending, and exact follow-up errors"
end

function tests.malformed_incompatible()
    for _, raw in ipairs({ "{", "null", "\"text\"", "42", "true", "[]" }) do
        local report, err = results.parse_and_compare(raw)
        eq(report, nil, "raw rejected: " .. raw)
        truthy(err ~= nil, "raw error: " .. raw)
    end
    local nil_report, nil_err = results.parse_and_compare(nil)
    eq(nil_report, nil, "nil raw report")
    truthy(nil_err ~= nil, "nil raw error")

    local d, record = single({ firstPass = true })
    d.version = 2
    reject_doc(d, "version", "bad version")
    d = single()
    d.experimentId = "Bad Slug"
    reject_doc(d, "experimentId", "bad experiment id")
    d = single()
    d.configId = "cfg-XYZ"
    reject_doc(d, "configId", "bad config id")
    d = single()
    d.configId = "cfg-" .. string.rep("a", 61)
    reject_doc(d, "configId", "long config id")

    d = single({ firstPass = true })
    local report, err = results.parse_and_compare(json.encode(d), {
        experimentId = "synthetic-exp", configId = "cfg-abc123",
    })
    eq(err, nil, "expected match error")
    truthy(report, "expected match report")
    local _, exp_err = results.parse_and_compare(json.encode(single()), { experimentId = "other" })
    contains(exp_err, "experimentId", "expected experiment mismatch")
    local _, cfg_err = results.parse_and_compare(json.encode(single()), { configId = "cfg-000" })
    contains(cfg_err, "configId", "expected config mismatch")

    d = single()
    d.assigned.tasks = arr({})
    reject_doc(d, "assigned.tasks", "empty tasks")
    d = single()
    d.assigned.tasks = arr({ "task-1", "task-1" })
    reject_doc(d, "unique", "duplicate tasks")
    d = single()
    d.assigned.tasks = arr({ "Bad Task" })
    reject_doc(d, "valid task id", "invalid task id")
    d = single()
    d.assigned.variants = arr({ "V1" })
    reject_doc(d, "assigned.variants", "single variant")
    d = single()
    d.assigned.variants = arr({ "V1", "V2", "V2" })
    reject_doc(d, "unique", "duplicate variants")
    d = single()
    d.assigned.variants = arr({ "V1", "bad code" })
    reject_doc(d, "invalid variant", "invalid variant code")
    d = single()
    d.baselineCode = "V9"
    reject_doc(d, "baselineCode", "bad baseline")
    for _, replicates in ipairs({ 0, 21, 1.5 }) do
        d = single()
        d.assigned.replicates = replicates
        reject_doc(d, "replicates", "bad replicates " .. tostring(replicates))
    end
    for _, window in ipairs({ 0, 3651, 1.5 }) do
        d = single()
        d.followUpWindowDays = window
        reject_doc(d, "followUpWindowDays", "bad follow-up window " .. tostring(window))
    end

    d = single()
    d.records[1].experimentId = "other"
    reject_doc(d, "experimentId", "record experiment mismatch")
    d = single()
    d.records[1].configId = "cfg-000"
    reject_doc(d, "configId", "record config mismatch")
    d = single()
    d.records[1].taskId = "task-9"
    reject_doc(d, "taskId", "unknown task")
    d = single()
    d.records[1].variantCode = "V9"
    reject_doc(d, "variantCode", "unknown variant")
    d = single()
    d.records[1].replicate = 2
    reject_doc(d, "replicate", "bad replicate")
    d = single()
    d.records[1].replicate = 0
    reject_doc(d, "replicate", "zero replicate")
    d = single()
    table.insert(d.records, base_record("task-1", "V1", { firstPass = true }))
    reject_doc(d, "Duplicate result record task-1/V1/1.", "duplicate record")
    d = single()
    d.records[1].status = "unknown"
    reject_doc(d, "status", "bad status")

    d = single()
    d.records[1].checks = { passed = true, total = 3, failed = 1 }
    reject_doc(d, "checks", "passed with failures")
    d = single()
    d.records[1].checks = { passed = false, total = 3, failed = 0 }
    reject_doc(d, "checks", "failed without failures")
    d = single()
    d.records[1].checks = { passed = true, total = 10001, failed = 0 }
    reject_doc(d, "checks", "huge total")
    d = single()
    d.records[1].checks = { passed = false, total = 3, failed = 4 }
    reject_doc(d, "checks", "failed over total")
    d = single()
    d.records[1].checks = { passed = "yes", total = 1, failed = 0 }
    reject_doc(d, "checks", "non-boolean passed")

    d = single()
    d.records[1].status = "failed"
    d.records[1].firstPass = true
    reject_doc(d, "firstPass", "firstPass on failed")
    d = single()
    d.records[1].firstPass = true
    d.records[1].checks = { passed = false, total = 1, failed = 1 }
    reject_doc(d, "firstPass", "firstPass with failed checks")
    d = single()
    d.records[1].firstPass = true
    d.records[1].correctionRounds = 1
    reject_doc(d, "firstPass", "firstPass with correction rounds")
    d = single()
    d.records[1].firstPass = "yes"
    reject_doc(d, "firstPass", "non-boolean firstPass")
    d = single()
    d.records[1].reviewRounds = 101
    reject_doc(d, "reviewRounds", "review rounds high")
    d = single()
    d.records[1].correctionRounds = -1
    reject_doc(d, "correctionRounds", "correction rounds negative")
    d = single()
    d.records[1].escalated = "yes"
    reject_doc(d, "escalated", "non-boolean escalated")

    for _, tokens in ipairs({ -1, 1.5, 1e12 + 1 }) do
        d = single()
        d.records[1].tokens = tokens
        reject_doc(d, "tokens", "bad tokens " .. tostring(tokens))
    end
    d = single()
    d.records[1].activeSeconds = -1
    reject_doc(d, "activeSeconds", "negative activeSeconds")
    d = single()
    d.records[1].waitSeconds = 1e8 + 1
    reject_doc(d, "waitSeconds", "huge waitSeconds")
    d = single()
    d.records[1].wallSeconds = 1e9
    reject_doc(d, "wallSeconds", "huge wallSeconds")
    d = single()
    d.records[1].activeIntervals = "x"
    reject_doc(d, "activeIntervals", "intervals not array")
    d = single()
    d.records[1].activeIntervals = arr({ { start = 0 } })
    reject_doc(d, "activeIntervals", "interval missing end")
    d = single()
    d.records[1].waitIntervals = arr({ { start = -1, ["end"] = 2 } })
    reject_doc(d, "waitIntervals", "negative interval")

    d = single()
    d.records[1].followUp = { status = "done" }
    reject_doc(d, "followUp", "bad follow-up status")
    d = single()
    d.records[1].followUp = { status = "closed", windowDays = 0, confirmedDefects = 0 }
    reject_doc(d, "windowDays", "zero follow-up window")
    d = single()
    d.records[1].followUp = { status = "open", confirmedDefects = 0 }
    reject_doc(d, "confirmedDefects", "open follow-up defects")

    local pair = function(extra)
        local item = { taskId = "task-1", replicate = 1, first = "V1", second = "V2", order = "forward", winner = "first" }
        for key, value in pairs(extra or {}) do item[key] = value end
        return item
    end
    d = single()
    d.pairwise = arr({ pair({ second = "V1" }) })
    reject_doc(d, "itself", "self comparison")
    d = single()
    d.pairwise = arr({ pair({ second = "V9" }) })
    reject_doc(d, "second", "unknown second variant")
    d = single()
    d.pairwise = arr({ pair({ taskId = "task-2" }) })
    reject_doc(d, "taskId", "unknown pair task")
    d = single()
    d.pairwise = arr({ pair({ replicate = 2 }) })
    reject_doc(d, "replicate", "bad pair replicate")
    d = single()
    d.pairwise = arr({ pair({ order = "sideways" }) })
    reject_doc(d, "order", "bad pair order")
    d = single()
    d.pairwise = arr({ pair({ winner = "draw" }) })
    reject_doc(d, "winner", "bad pair winner")
    d = single()
    d.pairwise = arr({ pair(), pair() })
    reject_doc(d, "Duplicate pairwise record task-1/1/V1/V2.", "duplicate pairwise")
    d = single()
    d.pairwise = "x"
    reject_doc(d, "pairwise", "pairwise not array")

    local extra_record = base_record("task-1", "V1", {
        firstPass = true,
        externalRef = "/nonexistent/secret",
        url = "https://example.invalid/never-open",
        path = "/etc/passwd",
        command = "touch should-not-exist",
    })
    d = doc(arr({ extra_record }), {
        assigned = { tasks = arr({ "task-1" }), variants = arr({ "V1", "V2" }), replicates = 1 },
    })
    report, err = parse(d)
    eq(err, nil, "extra fields ignored parse error")
    local encoded = json.encode(report)
    truthy(not encoded:find("externalRef", 1, true) and not encoded:find("example.invalid", 1, true)
        and not encoded:find("should-not-exist", 1, true), "extra fields must not enter the report")
    return "P7 malformed and incompatible files rejected with exact keys; extra references are ignored"
end

function tests.balanced_complete()
    local report, err = parse(doc(complete_records(), { pairwise = complete_pairs() }))
    eq(err, nil, "balanced parse error")
    truthy(report, "balanced report")
    eq(report.experimentId, "synthetic-exp", "experiment id")
    eq(report.configId, "cfg-abc123", "config id")
    eq(report.followUpWindowDays, 14, "follow-up window")
    local v1, v2 = report.variants[1], report.variants[2]
    eq(v1.firstPass.numerator, 2, "V1 first pass numerator")
    eq(v1.firstPass.denominator, 2, "V1 first pass denominator")
    eq(v1.firstPass.rate, 1, "V1 first pass rate")
    eq(v1.firstPass.missing, 0, "V1 first pass missing")
    eq(v2.firstPass.numerator, 1, "V2 first pass numerator")
    eq(v2.firstPass.denominator, 2, "V2 first pass denominator")
    eq(v2.firstPass.rate, 0.5, "V2 first pass rate")

    eq(v1.correctionRounds.count, 2, "V1 correction count")
    eq(v1.correctionRounds.median, 0, "V1 correction median")
    eq(v1.correctionRounds.iqr, 0, "V1 correction IQR")
    eq(v1.correctionRounds.denominator, 2, "V1 correction denominator")
    eq(v1.correctionRounds.missing, 0, "V1 correction missing")
    eq(v2.correctionRounds.count, 2, "V2 correction count")
    eq(v2.correctionRounds.median, 1, "V2 correction median")
    eq(v2.correctionRounds.p25, 0.5, "V2 correction p25")
    eq(v2.correctionRounds.p75, 1.5, "V2 correction p75")
    eq(v2.correctionRounds.iqr, 1, "V2 correction IQR")

    eq(v1.reviewRounds.count, 2, "V1 review count")
    eq(v1.reviewRounds.median, 2, "V1 review median")
    eq(v1.reviewRounds.p25, 1.5, "V1 review p25")
    eq(v1.reviewRounds.p75, 2.5, "V1 review p75")
    eq(v1.reviewRounds.iqr, 1, "V1 review IQR")
    eq(v2.reviewRounds.median, 3, "V2 review median")
    eq(v2.reviewRounds.iqr, 1, "V2 review IQR")

    eq(v1.escalations.numerator, 0, "V1 escalations numerator")
    eq(v1.escalations.denominator, 2, "V1 escalations denominator")
    eq(v1.escalations.rate, 0, "V1 escalations rate")
    eq(v1.escalations.missing, 0, "V1 escalations missing")
    eq(v2.escalations.numerator, 1, "V2 escalations numerator")
    eq(v2.escalations.denominator, 2, "V2 escalations denominator")
    eq(v2.escalations.rate, 0.5, "V2 escalations rate")

    eq(v1.escapedDefects.concluded, 2, "V1 defects concluded")
    eq(v1.escapedDefects.pending, 0, "V1 defects pending")
    eq(v1.escapedDefects.runsWithDefects, 0, "V1 runs with defects")
    eq(v1.escapedDefects.totalDefects, 0, "V1 total defects")
    eq(v1.escapedDefects.rate, 0, "V1 defects rate")
    eq(v1.escapedDefects.estimateAvailable, true, "V1 defects estimate")
    eq(v1.escapedDefects.windowDays, 14, "V1 defects window")
    eq(v2.escapedDefects.runsWithDefects, 1, "V2 runs with defects")
    eq(v2.escapedDefects.totalDefects, 1, "V2 total defects")
    eq(v2.escapedDefects.rate, 0.5, "V2 defects rate")
    eq(v2.escapedDefects.estimateAvailable, true, "V2 defects estimate")

    eq(v1.tokensPerCompleted.count, 2, "V1 token count")
    eq(v1.tokensPerCompleted.median, 200, "V1 token median")
    eq(v1.tokensPerCompleted.p25, 150, "V1 token p25")
    eq(v1.tokensPerCompleted.p75, 250, "V1 token p75")
    eq(v1.tokensPerCompleted.iqr, 100, "V1 token IQR")
    eq(v1.tokensPerCompleted.min, 100, "V1 token min")
    eq(v1.tokensPerCompleted.max, 300, "V1 token max")
    eq(v1.tokensPerCompleted.denominator, 2, "V1 token denominator")
    eq(v1.tokensPerCompleted.missing, 0, "V1 token missing")
    eq(v2.tokensPerCompleted.median, 600, "V2 token median")
    eq(v2.tokensPerCompleted.iqr, 100, "V2 token IQR")
    eq(v2.tokensPerCompleted.denominator, 2, "V2 token denominator")

    eq(v1.activeSeconds.median, 20, "V1 active median")
    eq(v1.activeSeconds.p25, 15, "V1 active p25")
    eq(v1.activeSeconds.p75, 25, "V1 active p75")
    eq(v1.activeSeconds.iqr, 10, "V1 active IQR")
    eq(v1.activeSeconds.denominator, 2, "V1 active denominator")
    eq(v1.waitSeconds.median, 3, "V1 wait median")
    eq(v1.waitSeconds.p25, 2.5, "V1 wait p25")
    eq(v1.waitSeconds.p75, 3.5, "V1 wait p75")
    eq(v1.waitSeconds.iqr, 1, "V1 wait IQR")
    eq(v1.waitSeconds.denominator, 2, "V1 wait denominator")
    eq(v2.activeSeconds.median, 60, "V2 active median")
    eq(v2.activeSeconds.iqr, 10, "V2 active IQR")
    eq(v2.waitSeconds.median, 2, "V2 wait median")
    eq(v2.waitSeconds.iqr, 1, "V2 wait IQR")

    eq(report.pairwise.present, true, "pairwise present")
    eq(report.pairwise.entries, 4, "pairwise entries")
    eq(report.pairwise.paired, 2, "pairwise paired")
    eq(report.pairwise.ties, 0, "pairwise ties")
    eq(report.pairwise.orderFlipTies, 0, "pairwise flips")
    eq(report.pairwise.unpaired, 0, "pairwise unpaired")
    eq(report.pairwise.wins.V1, 1, "pairwise V1 wins")
    eq(report.pairwise.wins.V2, 1, "pairwise V2 wins")

    eq(report.conclusion.status, "review_ready", "balanced status")
    eq(report.conclusion.sharpRanking, true, "balanced sharpRanking")
    eq(report.conclusion.autoPromotion, false, "balanced autoPromotion")
    eq(report.conclusion.note, "No automatic promotion — human decision required.", "balanced note")
    eq(#report.conclusion.reasons, 0, "balanced reasons")

    truthy(results.report_valid(report), "balanced report_valid")
    local roundtrip = json.decode(json.encode(report))
    truthy(results.report_valid(roundtrip), "report_valid after JSON roundtrip")
    eq(results.report_valid({}), false, "empty report invalid")
    eq(results.report_valid(json.decode("[]")), false, "array report invalid")
    return "P7 balanced complete: exact rates, medians, IQR, separate active/wait times, escaped defects and review_ready"
end

function tests.review_fixes()
    local mixed = doc(arr({
        base_record("task-1", "V1", {
            firstPass = true, followUp = { status = "closed", windowDays = 7, confirmedDefects = 0 },
        }),
        base_record("task-2", "V1", {
            firstPass = true, followUp = { status = "closed", confirmedDefects = 0 },
        }),
        base_record("task-1", "V2", {
            firstPass = true, followUp = { status = "closed", windowDays = 7, confirmedDefects = 0 },
        }),
        base_record("task-2", "V2", {
            firstPass = true, followUp = { status = "closed", windowDays = 7, confirmedDefects = 0 },
        }),
    }))
    mixed.followUpWindowDays = nil
    reject_doc(mixed, "Incompatible follow-up window in record task-2/V1/1.", "mixed unset window")
    local mixed_reverse = doc(arr({
        base_record("task-1", "V1", {
            firstPass = true, followUp = { status = "closed", confirmedDefects = 0 },
        }),
        base_record("task-2", "V1", {
            firstPass = true, followUp = { status = "closed", windowDays = 7, confirmedDefects = 0 },
        }),
        base_record("task-1", "V2", {
            firstPass = true, followUp = { status = "closed", windowDays = 7, confirmedDefects = 0 },
        }),
        base_record("task-2", "V2", {
            firstPass = true, followUp = { status = "closed", windowDays = 7, confirmedDefects = 0 },
        }),
    }))
    mixed_reverse.followUpWindowDays = nil
    reject_doc(mixed_reverse, "Incompatible follow-up window in record task-2/V1/1.", "mixed set window")

    local no_window = doc(complete_records())
    no_window.followUpWindowDays = nil
    local report, err = parse(no_window)
    eq(err, nil, "no window parse error")
    eq(report.followUpWindowDays, nil, "no window report nil")
    eq(report.variants[1].escapedDefects.windowDays, nil, "no window variant nil")
    eq(report.variants[1].escapedDefects.estimateAvailable, false, "no window no estimate")
    eq(report.conclusion.status, "inconclusive", "no window status")
    truthy(has(report.conclusion.reasons, "No follow-up observation window was declared."), "no window reason")

    local resolved = doc(complete_records())
    resolved.followUpWindowDays = nil
    for _, record in ipairs(resolved.records) do record.followUp.windowDays = 7 end
    report, err = parse(resolved)
    eq(err, nil, "resolved window parse error")
    eq(report.followUpWindowDays, 7, "resolved window report")
    eq(report.variants[1].escapedDefects.windowDays, 7, "resolved window variant")
    eq(report.variants[1].escapedDefects.estimateAvailable, true, "resolved window estimate")
    eq(report.conclusion.status, "review_ready", "resolved window status")

    local unknown = doc(arr({
        base_record("task-1", "V1"),
        base_record("task-2", "V1", { firstPass = true }),
        base_record("task-1", "V2", { firstPass = true }),
        base_record("task-2", "V2", { firstPass = true }),
    }))
    report, err = parse(unknown)
    eq(err, nil, "unknown firstPass parse error")
    local v1 = report.variants[1]
    eq(v1.firstPass.numerator, 1, "unknown firstPass numerator")
    eq(v1.firstPass.denominator, 1, "unknown firstPass denominator")
    eq(v1.firstPass.unknown, 1, "unknown firstPass count")
    eq(v1.firstPass.rate, nil, "unknown firstPass rate")
    truthy(v1.firstPass.missing > 0, "unknown firstPass missing")
    truthy(has(report.conclusion.reasons,
        "First-pass status is missing on one or more completed runs."), "unknown firstPass reason")
    eq(report.conclusion.status, "inconclusive", "unknown firstPass status")
    eq(report.conclusion.sharpRanking, false, "unknown firstPass sharpRanking")

    local d = single({ activeSeconds = 12, wallSeconds = 10 })
    d.records[1].waitSeconds = nil
    reject_doc(d, "Overlapping time in record task-1/V1/1: active + wait exceeds wall time.", "single active over wall")
    d = single({ waitSeconds = 12, wallSeconds = 10 })
    d.records[1].activeSeconds = nil
    reject_doc(d, "Overlapping time in record task-1/V1/1: active + wait exceeds wall time.", "single wait over wall")

    local forward = { taskId = "task-1", replicate = 1, first = "V1", second = "V2", order = "forward", winner = "first" }
    local forward_reversed = {
        taskId = "task-1", replicate = 1, first = "V2", second = "V1", order = "forward", winner = "first",
    }
    d = single()
    d.pairwise = arr({ forward, forward_reversed })
    reject_doc(d, "Duplicate pairwise forward entry for task-1/1/V1/V2.", "duplicate forward")
    local swapped = { taskId = "task-1", replicate = 1, first = "V2", second = "V1", order = "swapped", winner = "first" }
    local swapped_reversed = {
        taskId = "task-1", replicate = 1, first = "V1", second = "V2", order = "swapped", winner = "first",
    }
    d = single()
    d.pairwise = arr({ swapped, swapped_reversed })
    reject_doc(d, "Duplicate pairwise swapped entry for task-1/1/V1/V2.", "duplicate swapped")
    return "P7 review fixes: shared follow-up window, absent firstPass unknown, single-sided wall overlap, duplicate pairwise order"
end

tern.carly.export("run", {
    sig = "(name: string) -> {ok: boolean, message: string}",
    doc = "Run one Panoptes P7 results test case in this sandbox.",
}, function(name, _cx, _call)
    local fn = tests[name]
    if not fn then return { ok = false, message = "unknown test: " .. tostring(name) } end
    local ok, result = pcall(fn)
    if not ok then return { ok = false, message = tostring(result) } end
    return { ok = true, message = result or name }
end)
'''

PROBE_CASES = [
    "tie", "reversed_order", "incomplete_variant", "no_completions", "missing_tokens",
    "overlapping_times", "unconcluded_followup", "malformed_incompatible", "balanced_complete",
    "review_fixes",
]

UI_SLUG = "synthetic-results-workflow"
UI_GRAPH = {
    "version": 2,
    "title": "Synthetic results workflow",
    "entry": "step-1",
    "separateAuthors": True,
    "steps": [
        {"id": "step-1", "title": "Inspect input", "kind": "task"},
        {"id": "step-2", "title": "Review output", "kind": "task"},
    ],
    "edges": [{"id": "edge-1", "from": "step-1", "to": "step-2", "outcome": "always"}],
}


def install_probe(work):
    probe = work / "probe"
    probe.mkdir(mode=0o700)
    for name in (
        "results.luau", "workflow.luau", "roles.luau", "harnesses.luau", "commands.luau", "guide.luau",
    ):
        shutil.copyfile(work / "package" / name, probe / name)
    (probe / "plugin.toml").write_text(PROBE_MANIFEST, "utf-8")
    (probe / "window.luau").write_text(PROBE_WINDOW, "utf-8")
    return probe


def run_probe_case(t, name):
    marker = "P7_RESULT "
    code = f'print("{marker}" .. tern.json.encode(await(plugins.p7probe.run({json.dumps(name)}))))'
    t.ctl("carly lua " + json.dumps(code))
    result = t.ctl("state")["carly"]["last_tool"]
    assert not result["error"], result
    line = next((line for line in result["text"].splitlines() if line.startswith(marker)), None)
    assert line, result
    payload = json.loads(line[len(marker):])
    assert payload["ok"], f"{name}: {payload['message']}"
    print(payload["message"])
    t.ctl("carly close")


def storage_call(request, home):
    env = {"PATH": os.environ.get("PATH", ""), "HOME": str(home), "XDG_CONFIG_HOME": str(home / ".config")}
    proc = subprocess.run(
        ["python3", "-I", str(ROOT / "storage.py")],
        input=json.dumps(request),
        text=True,
        capture_output=True,
        env=env,
    )
    assert proc.returncode == 0, proc.stderr
    return json.loads(proc.stdout)


def verify_storage_security(work):
    home = work / "storage-home"
    home.mkdir(mode=0o700)
    outside = work / "outside"
    valid = outside / "results-valid.json"
    valid_text = '{"version": 1, "records": []}\n'
    valid.write_text(valid_text, "utf-8")
    invalid_utf8 = outside / "invalid-utf8.json"
    invalid_utf8.write_bytes(b"\xff\xfe\x00")
    huge = outside / "results-huge.json"
    huge.write_bytes(b"x" * (2 * 1024 * 1024 + 1))
    link_file = outside / "results-link.json"
    link_file.symlink_to(valid)
    link_dir = work / "outside-link"
    link_dir.symlink_to(outside, target_is_directory=True)
    directory = outside / "results-folder"
    directory.mkdir(mode=0o700)
    fifo = outside / "results-pipe.json"
    os.mkfifo(fifo)
    before = {
        str(path.relative_to(outside)): path.read_bytes()
        for path in sorted(outside.rglob("*"))
        if path.is_file() and not path.is_symlink() and path.stat().st_mode & 0o170000 == 0o100000
    }

    def call(request):
        return storage_call(request, home)

    reply = call({"op": "read-results", "path": str(valid)})
    assert reply.get("raw") == valid_text and reply.get("path") == str(valid), reply
    for request, label in (
        ({"op": "read-results"}, "missing path"),
        ({"op": "read-results", "path": 123}, "non-string path"),
        ({"op": "read-results", "path": "outside/results-valid.json"}, "relative path"),
        ({"op": "read-results", "path": str(outside / ".." / "outside" / "results-valid.json")}, "dot-dot path"),
        ({"op": "read-results", "path": str(valid) + "\n"}, "control character path"),
        ({"op": "read-results", "path": str(invalid_utf8)}, "invalid UTF-8"),
        ({"op": "read-results", "path": str(huge)}, "oversized file"),
        ({"op": "read-results", "path": str(link_file)}, "symlink file"),
        ({"op": "read-results", "path": str(link_dir / "results-valid.json")}, "symlink directory"),
        ({"op": "read-results", "path": str(directory)}, "directory path"),
        ({"op": "read-results", "path": str(fifo)}, "FIFO path"),
    ):
        reply = call(request)
        assert "error" in reply, (label, reply)
    reply = call({
        "op": "read-results", "path": str(valid),
        "snapshot": {"branch": "main", "oid": "0" * 40},
    })
    assert reply.get("raw") == valid_text, reply
    after = {
        str(path.relative_to(outside)): path.read_bytes()
        for path in sorted(outside.rglob("*"))
        if path.is_file() and not path.is_symlink() and path.stat().st_mode & 0o170000 == 0o100000
    }
    assert after == before, "read-results wrote or changed files"
    print("Storage P7: relative, dot-dot, control, invalid UTF-8, oversized, symlink, directory and FIFO reads refused; read-only snapshot allowed.")


def write_ui_fixture(checkout):
    target = checkout / ".agents" / "skills" / UI_SLUG / "SKILL.md"
    target.parent.mkdir(parents=True)
    body = (
        f"---\nname: {UI_SLUG}\ndescription: \"Synthetic results workflow\"\n---\n\n"
        f"```panoptes-workflow\n{json.dumps(UI_GRAPH, indent=2, sort_keys=True)}\n```\n"
    )
    target.write_text(body, "utf-8")
    return target


def snapshot_tree(root):
    return {
        str(path.relative_to(root)): path.read_bytes()
        for path in sorted(root.rglob("*"))
        if path.is_file() and ".git" not in path.relative_to(root).parts
    }


def base_record(task, variant, **extra):
    record = {
        "experimentId": "synthetic-exp",
        "configId": "cfg-abc123",
        "taskId": task,
        "variantCode": variant,
        "replicate": 1,
        "status": "completed",
        "reviewRounds": 1,
        "correctionRounds": 0,
        "tokens": 100,
        "activeSeconds": 10,
        "waitSeconds": 2,
        "wallSeconds": 12,
        "followUp": {"status": "closed", "confirmedDefects": 0},
    }
    record.update(extra)
    return record


def complete_results(extra_fields):
    records = [
        base_record("task-1", "V1", checks={"passed": True, "total": 3, "failed": 0}, reviewRounds=1,
                    tokens=100, activeSeconds=10, waitSeconds=2, wallSeconds=12),
        base_record("task-2", "V1", checks={"passed": True, "total": 3, "failed": 0}, reviewRounds=3,
                    tokens=300, activeSeconds=30, waitSeconds=4, wallSeconds=34),
        base_record("task-1", "V2", firstPass=True, checks={"passed": True, "total": 3, "failed": 0},
                    reviewRounds=2, escalated=True, tokens=500, activeSeconds=50, waitSeconds=1,
                    wallSeconds=51, followUp={"status": "closed", "confirmedDefects": 1}),
        base_record("task-2", "V2", checks={"passed": False, "total": 3, "failed": 1}, correctionRounds=2,
                    reviewRounds=4, escalated=False, tokens=700, activeSeconds=70, waitSeconds=3,
                    wallSeconds=73),
    ]
    records[0].update(extra_fields)
    return {
        "version": 1,
        "experimentId": "synthetic-exp",
        "configId": "cfg-abc123",
        "assigned": {
            "tasks": ["task-1", "task-2"],
            "variants": ["V1", "V2"],
            "replicates": 1,
        },
        "baselineCode": "V1",
        "followUpWindowDays": 14,
        "records": records,
        "pairwise": [
            {"taskId": "task-1", "replicate": 1, "first": "V1", "second": "V2", "order": "forward", "winner": "first"},
            {"taskId": "task-1", "replicate": 1, "first": "V2", "second": "V1", "order": "swapped", "winner": "second"},
            {"taskId": "task-2", "replicate": 1, "first": "V1", "second": "V2", "order": "forward", "winner": "second"},
            {"taskId": "task-2", "replicate": 1, "first": "V2", "second": "V1", "order": "swapped", "winner": "first"},
        ],
    }


def tie_results():
    first = base_record("task-1", "V1", firstPass=True, followUp={"status": "open"})
    second = base_record("task-1", "V2", firstPass=True, followUp={"status": "open"})
    first.pop("tokens")
    second.pop("tokens")
    return {
        "version": 1,
        "experimentId": "synthetic-exp",
        "configId": "cfg-abc123",
        "assigned": {"tasks": ["task-1"], "variants": ["V1", "V2"], "replicates": 1},
        "baselineCode": "V1",
        "followUpWindowDays": 14,
        "records": [first, second],
        "pairwise": [
            {"taskId": "task-1", "replicate": 1, "first": "V1", "second": "V2", "order": "forward", "winner": "first"},
        ],
    }


def section_text(t, selector=".pa-results-section"):
    nodes = t.ctl("tree " + selector + ", " + selector + " *")["nodes"]
    return "\n".join(node.get("text", "") for node in nodes)


def drive_ui(t, work, checkout):
    target = write_ui_fixture(checkout)
    original = target.read_bytes()
    before = snapshot_tree(checkout)
    outside = work / "outside"
    fifo = outside / "external-ref.fifo"
    os.mkfifo(fifo)
    command_marker = work / "results-command-marker"
    malformed = outside / "results-malformed.json"
    malformed.write_text("{not valid json", "utf-8")
    valid = outside / "results-complete.json"
    valid.write_text(json.dumps(complete_results({
        "externalRef": str(fifo),
        "url": "https://example.invalid/never-open",
        "path": str(outside / "never-open.txt"),
        "command": "touch " + str(command_marker),
    })), "utf-8")
    inconclusive = outside / "results-tie.json"
    inconclusive.write_text(json.dumps(tie_results()), "utf-8")

    t.ctl("size 1440 1000 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance light")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    t.ctl("plugins run plugin.panoptes.open")
    t.expect(".pa-header", "Panoptes")
    t.fill("path", checkout)
    t.click(".pa-action-choose")
    t.expect(".pa-editor", UI_SLUG)
    t.open_skill(UI_SLUG)
    t.expect(".pa-editor", "Saved")

    t.click(".pa-action-edit")
    t.expect(".pa-editor", "Editing")
    t.click('[data-pa-step="step-1"]')
    t.expect(".pa-inspector", "Step", "step-1")
    t.fill("step-title", "Edited draft title")
    t.expect('[data-pa-step="step-1"]', "Edited draft title")

    tab = '[data-pa-view="experiment"]'
    t.ctl("a11y scroll-into-view " + json.dumps(tab))
    t.ctl("a11y focus " + json.dumps(tab))
    t.ctl("key Enter")
    t.expect('[data-pa-view="experiment"][aria-selected="true"]', "Experiments")
    t.expect(
        ".pa-results-section",
        "Compare imported results (read-only)",
        "Read-only import: never modifies skills, models, or policies, and never opens external references.",
        "Import results",
        "Clear",
    )
    assert t.ctl("tree #pa-results-path")["count"] == 1
    assert t.ctl("tree .pa-action-results-import")["count"] == 1
    assert t.ctl("tree .pa-action-results-clear")["count"] == 1
    assert t.ctl("tree .pa-action-results-toggle-match")["count"] == 1

    t.fill("results-path", str(malformed))
    t.click(".pa-action-results-import")
    t.expect(".pa-error", "not valid JSON")
    assert t.ctl("tree .pa-results-verdict")["count"] == 0

    t.fill("results-path", str(valid))
    t.click(".pa-action-results-toggle-match")
    until(lambda: t.ctl('tree .pa-action-results-toggle-match[aria-checked="true"]')["count"] == 1,
          "match config toggle on")
    t.click(".pa-action-results-import")
    t.expect(".pa-error", "does not match the current experiment")
    assert t.ctl("tree .pa-results-verdict")["count"] == 0
    t.click(".pa-action-results-toggle-match")
    until(lambda: t.ctl('tree .pa-action-results-toggle-match[aria-checked="false"]')["count"] == 1,
          "match config toggle off")

    t.ctl('a11y focus "#pa-results-path"')
    t.ctl("key Enter")
    t.expect(".pa-notice", "Imported results (read-only).")
    t.expect(
        ".pa-results-verdict",
        "Ready for human review — no automatic promotion",
    )
    t.expect(
        ".pa-results-coverage",
        "V1 (baseline)", "V2",
        "assigned 2", "completed 2", "missing 0",
    )
    t.expect(
        ".pa-results-table",
        "First-pass success", "2/2", "1/2",
        "Correction rounds", "Review rounds", "Escalations",
        "Escaped defects", "0/2 (14 days)", "1/2 (14 days)",
        "Tokens / completed task", "200 median", "600 median", "IQR 100",
        "Active time", "Wait time", "20 median", "3 median",
    )
    t.expect(
        ".pa-results-pairwise",
        "paired 2", "wins V1: 1, V2: 1", "ties 0", "order-flip ties 0", "unpaired 0",
    )
    text = section_text(t)
    assert str(fifo) not in text and "example.invalid" not in text and "should-not-exist" not in text, text
    assert not command_marker.exists(), "results command field must never run"

    t.ctl("size 610 980 1")
    t.ctl("wait 200")
    view_rect = t.rect(".pa-experiment-view")
    assert view_rect[0] >= -0.5 and view_rect[0] + view_rect[2] <= 610.5, view_rect
    for selector in (".pa-results-section", "#pa-results-path", ".pa-action-results-import", ".pa-results-scroll"):
        rect = t.rect(selector)
        assert rect[0] >= -0.5 and rect[0] + rect[2] <= 610.5, (selector, rect)
    t.ctl("size 1440 1000 1")
    t.ctl("wait 120")

    t.click(".pa-action-results-clear")
    until(lambda: t.ctl("tree .pa-results-verdict")["count"] == 0, "cleared results report")
    assert t.ctl("tree .pa-error")["count"] == 0

    t.fill("results-path", str(inconclusive))
    t.click(".pa-action-results-import")
    t.expect(".pa-notice", "Imported results (read-only).")
    t.expect(".pa-results-verdict", "Inconclusive — no sharp ranking or automatic promotion",
             "Variants are tied on first-pass success rate.",
             "Pairwise comparisons have unpaired entries.")
    t.expect(".pa-results-table", "Not concluded (0/1) — no estimate", "N/A · missing 1")
    t.expect(".pa-results-pairwise", "paired 0", "unpaired 1")

    t.view("flow")
    t.expect('[data-pa-step="step-1"]', "Edited draft title")
    assert target.read_bytes() == original, "draft edits must not touch SKILL.md"
    assert snapshot_tree(checkout) == before, "read-only results import must not change the checkout"
    assert not command_marker.exists(), "results import must never execute commands"
    assert sorted(path.name for path in outside.iterdir()) == sorted([
        "results-malformed.json", "results-complete.json", "results-tie.json", "external-ref.fifo",
    ]), sorted(path.name for path in outside.iterdir())
    print("Tern P7 UI: keyboard + Enter import, 610px layout, malformed/mismatch banners, valid/inconclusive reports, clear and preserved draft verified.")


def main():
    with sandbox() as (work, checkout, env):
        probe = install_probe(work)
        with serve(work, checkout, env) as t:
            t.ctl("plugins load " + json.dumps(str(probe)))
            for name in PROBE_CASES:
                run_probe_case(t, name)
        verify_storage_security(work)
    with sandbox() as (work, checkout, env):
        with serve(work, checkout, env) as t:
            drive_ui(t, work, checkout)
    print("P7 results: comparison probes, storage security and headless Tern UI checks passed.")


if __name__ == "__main__":
    main()
