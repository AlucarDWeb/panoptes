"""Exercise P6 experiment definitions, separated local exports and storage safety in headless Tern."""

import json
import os
from pathlib import Path
import shutil
import stat
import subprocess

from p1 import ROOT, sandbox, serve, until

PROBE_MANIFEST = """schema = 1
id = "p6probe"
name = "P6 experiments probe"
version = "0.1.0"
description = "Sandbox-only experiment validation and bundle probe."
window = "window.luau"
"""

PROBE_WINDOW = r'''
local tern = require("tern")
local json = require("tern").json
local experiment = require("./experiment")

local function eq(actual, expected, label)
    if actual ~= expected then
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

local function clone(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = clone(v) end
    return out
end

local function base_config()
    local cfg = experiment.default("synthetic-experiment", "abcdef1")
    cfg.baseline.id = "base-variant"
    cfg.baseline.model = "synthetic/model-a"
    cfg.baseline.instructionsRef = "instructions/baseline.md"
    cfg.alternatives[1].model = "synthetic/model-a"
    cfg.alternatives[1].instructionsRef = "instructions/alternative.md"
    return cfg
end

local function judged_config()
    local cfg = base_config()
    cfg.judge = {
        required = true,
        model = "synthetic/judge-model",
        rubric = "Compare the anonymous outputs against the task requirements.",
        swapPairOrder = true,
        treatOrderFlipAsTie = true,
    }
    return cfg
end

local function expect_valid(cfg, label)
    local err = experiment.validate(cfg)
    eq(err, nil, label or "valid config")
end

local function expect_error(cfg, needle, label)
    local err = experiment.validate(cfg)
    truthy(err, (label or "config") .. " should be rejected")
    if needle then contains(err, needle, label or "error") end
end

local tests = {}

function tests.defaults()
    local cfg = experiment.default("synthetic-exp", "abcdef1")
    expect_valid(cfg, "default config")
    eq(cfg.version, 1, "version")
    eq(cfg.id, "synthetic-exp", "id")
    eq(cfg.baseCommit, "abcdef1", "base commit")
    eq(experiment.validate(experiment.default()), nil, "default placeholders")
    eq(#experiment.factors, 5, "factor count")
    local id = experiment.config_id(cfg)
    truthy(id:match("^cfg%-[0-9a-f]+$") ~= nil and #id == 20, "config id format: " .. tostring(id))
    eq(experiment.config_id(cfg), id, "stable config id")
    local changed = clone(cfg)
    changed.title = "Different title"
    truthy(experiment.config_id(changed) ~= id, "title changes config id")
    changed = clone(cfg)
    changed.tasks[1].prompt = "Another prompt."
    truthy(experiment.config_id(changed) ~= id, "prompt changes config id")
    changed = clone(cfg)
    changed.judge = {
        required = true, model = "synthetic/judge-model", rubric = "Compare outputs.",
        swapPairOrder = true, treatOrderFlipAsTie = true,
    }
    truthy(experiment.config_id(changed) ~= id, "judge changes config id")
    return "P6 defaults and deterministic config fingerprint verified"
end

function tests.with_judge()
    local cfg = judged_config()
    cfg.checks[2] = { id = "check-public", label = "Public smoke", command = "true", hidden = false }
    cfg.tasks[2] = { id = "task-2", title = "Second synthetic task", prompt = "Summarize the result.", inputRef = "inputs/task-2.txt" }
    cfg.replicates = 2
    cfg.baseline.harness = "pi"
    cfg.alternatives[1].harness = "pi"
    expect_valid(cfg, "judge config")
    local bundle, err = experiment.build_bundle(cfg)
    eq(err, nil, "build judge bundle error")
    truthy(bundle ~= nil, "bundle")
    local again, again_err = experiment.build_bundle(clone(cfg))
    eq(again_err, nil, "second build error")
    eq(bundle.id, cfg.id, "bundle id")
    eq(bundle.configId, experiment.config_id(cfg), "bundle config id")
    eq(again.configId, bundle.configId, "stable bundle config id")
    local names = {}
    for name in pairs(bundle.files) do names[#names + 1] = name end
    table.sort(names)
    eq(#names, 5, "file count with judge")
    eq(names[1], "candidate-package.json", "file 1")
    eq(names[2], "evaluator-key.json", "file 2")
    eq(names[3], "judge-package.json", "file 3")
    eq(names[4], "manifest.json", "file 4")
    eq(names[5], "reserved-checks.json", "file 5")
    local manifest = json.decode(bundle.files["manifest.json"])
    local candidate = json.decode(bundle.files["candidate-package.json"])
    local reserved = json.decode(bundle.files["reserved-checks.json"])
    local evaluator = json.decode(bundle.files["evaluator-key.json"])
    local judge = json.decode(bundle.files["judge-package.json"])
    eq(manifest.version, 1, "manifest version")
    eq(manifest.experimentId, cfg.id, "manifest experiment id")
    eq(manifest.configId, bundle.configId, "manifest config id")
    eq(manifest.execution.mode, "external-only", "execution mode")
    eq(manifest.execution.authorizationRequired, true, "authorizationRequired")
    eq(manifest.execution.isolatedEnvironments, true, "isolatedEnvironments")
    eq(manifest.execution.panoptesExecutes, false, "panoptesExecutes")
    eq(manifest.judgeRequired, true, "judgeRequired")
    eq(#manifest.variantCodes, 2, "variant codes")
    eq(manifest.variantCodes[1], "V1", "V1")
    eq(manifest.variantCodes[2], "V2", "V2")
    eq(#manifest.evaluationOrder, 2, "evaluation order length")
    eq(manifest.evaluationOrder[1], "deterministic_checks", "first evaluation")
    eq(manifest.evaluationOrder[2], "independent_judge", "second evaluation")
    eq(manifest.resultContract.version, 1, "result contract version")
    eq(#manifest.resultContract.requiredFields, 13, "required fields count")
    eq(manifest.resultContract.requiredFields[1], "experimentId", "required field 1")
    eq(manifest.resultContract.requiredFields[13], "confirmedDefects", "required field 13")
    eq(evaluator.variants[1].code, "V1", "evaluator V1 code")
    eq(evaluator.variants[1].role, "baseline", "evaluator baseline role")
    eq(evaluator.variants[1].id, "base-variant", "evaluator baseline id")
    eq(evaluator.variants[1].harness, "pi", "evaluator baseline harness")
    eq(evaluator.variants[2].code, "V2", "evaluator V2 code")
    eq(evaluator.variants[2].role, "alternative", "evaluator alternative role")
    eq(evaluator.judge.model, "synthetic/judge-model", "evaluator judge model")
    eq(evaluator.judge.swapPairOrder, true, "evaluator swap")
    eq(evaluator.judge.treatOrderFlipAsTie, true, "evaluator tie")
    eq(#candidate.publicChecks, 1, "public checks count")
    eq(candidate.publicChecks[1].id, "check-public", "public check id")
    eq(candidate.publicChecks[1].label, "Public smoke", "public check label")
    truthy(candidate.publicChecks[1].command == nil, "public check has no command")
    eq(#candidate.tasks, 2, "candidate tasks")
    eq(candidate.tasks[1].inputRef, "inputs/task-1.txt", "candidate inputRef")
    eq(#reserved.checks, 2, "reserved checks")
    eq(reserved.checks[1].command, "true", "reserved command")
    eq(reserved.checks[2].hidden, false, "reserved hidden flag")
    eq(judge.deterministicChecksFirst, true, "judge checks first")
    eq(judge.orderFlipPolicy, "tie", "judge order flip policy")
    eq(judge.rubric, cfg.judge.rubric, "judge rubric")
    eq(#judge.variantCodes, 2, "judge variant codes")
    eq(#judge.tasks, 2, "judge tasks")
    truthy(judge.tasks[1].inputRef == nil, "judge tasks omit inputRef")
    eq(#judge.pairwiseSchedule, 8, "schedule length")
    local forward, swapped
    for _, row in ipairs(judge.pairwiseSchedule) do
        if row.taskId == "task-2" and row.replicate == 2 and row.alternativeCode == "V2" then
            if row.order == "forward" then forward = row end
            if row.order == "swapped" then swapped = row end
        end
    end
    truthy(forward and swapped, "both pair orders present")
    eq(forward.first, "V1", "forward first")
    eq(forward.second, "V2", "forward second")
    eq(swapped.first, "V2", "swapped first")
    eq(swapped.second, "V1", "swapped second")
    local judge_raw = bundle.files["judge-package.json"]
    local candidate_raw = bundle.files["candidate-package.json"]
    for _, needle in ipairs({
        "synthetic/model-a", "model-a", "synthetic/judge-model", "judge-model",
        "base-variant", "alternative-1", "harness", "Synthetic check",
    }) do
        truthy(not judge_raw:find(needle, 1, true), "judge package leaked " .. needle)
        truthy(not candidate_raw:find(needle, 1, true), "candidate package leaked " .. needle)
    end
    return "P6 judge bundle: 5 separated files, anonymous schedule and zero leaks verified"
end

function tests.without_judge()
    local cfg = base_config()
    expect_valid(cfg, "no judge config")
    local bundle, err = experiment.build_bundle(cfg)
    eq(err, nil, "build no judge bundle error")
    truthy(bundle ~= nil, "bundle")
    eq(bundle.files["judge-package.json"], nil, "no judge package")
    local count = 0
    for _ in pairs(bundle.files) do count += 1 end
    eq(count, 4, "file count without judge")
    local manifest = json.decode(bundle.files["manifest.json"])
    local evaluator = json.decode(bundle.files["evaluator-key.json"])
    local candidate = json.decode(bundle.files["candidate-package.json"])
    eq(manifest.judgeRequired, false, "judgeRequired false")
    eq(#manifest.evaluationOrder, 1, "single evaluation order")
    eq(manifest.evaluationOrder[1], "deterministic_checks", "deterministic only")
    truthy(evaluator.judge == nil, "no evaluator judge")
    eq(#candidate.publicChecks, 0, "public checks empty")
    local raw = bundle.files["candidate-package.json"]
    truthy(raw:match('"publicChecks"%s*:%s*%[%]') ~= nil, "publicChecks must encode as []")
    truthy(not raw:find("check-1", 1, true), "hidden check id excluded from candidate package")
    truthy(not raw:find("Synthetic check", 1, true), "hidden check label excluded from candidate package")
    return "P6 no-judge bundle: 4 files, empty public checks array and no judge package verified"
end

function tests.undeclared()
    local cfg = base_config()
    cfg.alternatives[1].model = "synthetic/model-b"
    expect_error(cfg, "alternative-1", "instructions factor model")
    expect_error(cfg, "model", "instructions factor model field")
    cfg = base_config()
    cfg.alternatives[1].effort = "high"
    expect_error(cfg, "alternative-1", "instructions factor effort")
    expect_error(cfg, "effort", "instructions factor effort field")

    cfg = base_config()
    cfg.factor = "model"
    cfg.alternatives[1].instructionsRef = cfg.baseline.instructionsRef
    cfg.alternatives[1].model = "synthetic/model-b"
    expect_valid(cfg, "model factor")
    cfg.alternatives[1].harness = "pi"
    expect_valid(cfg, "model factor with harness change")
    cfg.alternatives[1].instructionsRef = "instructions/other.md"
    expect_error(cfg, "alternative-1", "model factor instructionsRef")
    expect_error(cfg, "instructionsRef", "model factor instructionsRef field")

    cfg = base_config()
    cfg.factor = "effort"
    cfg.alternatives[1].instructionsRef = cfg.baseline.instructionsRef
    cfg.alternatives[1].effort = "high"
    expect_valid(cfg, "effort factor")
    cfg.alternatives[1].model = "synthetic/model-b"
    expect_error(cfg, "alternative-1", "effort factor model")
    expect_error(cfg, "model", "effort factor model field")

    cfg = base_config()
    cfg.factor = "workflow"
    cfg.alternatives[1].instructionsRef = cfg.baseline.instructionsRef
    cfg.alternatives[1].workflowRef = "workflows/alternative"
    expect_valid(cfg, "workflow factor")
    cfg.alternatives[1].policyRef = "policies/alternative.md"
    expect_error(cfg, "alternative-1", "workflow factor policyRef")
    expect_error(cfg, "policyRef", "workflow factor policyRef field")

    cfg = base_config()
    cfg.factor = "policy"
    cfg.alternatives[1].instructionsRef = cfg.baseline.instructionsRef
    cfg.alternatives[1].policyRef = "policies/alternative.md"
    expect_valid(cfg, "policy factor")
    cfg.alternatives[1].workflowRef = "workflows/alternative"
    expect_error(cfg, "alternative-1", "policy factor workflowRef")
    expect_error(cfg, "workflowRef", "policy factor workflowRef field")

    cfg = base_config()
    cfg.alternatives[1] = clone(cfg.baseline)
    cfg.alternatives[1].id = "alternative-1"
    expect_error(cfg, "alternative-1", "identical alternative")
    expect_error(cfg, "instructionsRef", "identical alternative declared field")

    cfg = base_config()
    cfg.alternatives[2] = clone(cfg.alternatives[1])
    cfg.alternatives[2].id = "alternative-2"
    expect_error(cfg, "alternative-2", "duplicate alternative")
    expect_error(cfg, "alternative-1", "duplicate alternative other id")
    expect_error(cfg, "duplicates", "duplicate alternative message")

    cfg = base_config()
    cfg.alternatives[1].id = cfg.baseline.id
    expect_error(cfg, "baseline id", "alternative reuses baseline id")
    return "P6 undeclared variables rejected across all five factors"
end

function tests.incompatible()
    local cfg = base_config()
    cfg.baseCommit = "xyz"
    expect_error(cfg, "baseCommit", "bad base commit")
    cfg = base_config(); cfg.baseCommit = "abc123"; expect_error(cfg, "baseCommit", "short base commit")
    cfg = base_config(); cfg.replicates = 0; expect_error(cfg, "replicates", "replicates 0")
    cfg = base_config(); cfg.replicates = 21; expect_error(cfg, "replicates", "replicates 21")
    cfg = base_config(); cfg.replicates = 1.5; expect_error(cfg, "replicates", "replicates float")
    cfg = base_config(); cfg.checks = {}; expect_error(cfg, "checks", "empty checks")
    cfg = base_config(); cfg.exclusions = {}; expect_error(cfg, "exclusions", "empty exclusions")
    cfg = base_config(); cfg.budget.maxCostUsd = 0; expect_error(cfg, "maxCostUsd", "budget min cost")
    cfg = base_config(); cfg.budget.maxCostUsd = 10001; expect_error(cfg, "maxCostUsd", "budget max cost")
    cfg = base_config(); cfg.budget.maxTokens = 0; expect_error(cfg, "maxTokens", "budget tokens")
    cfg = base_config(); cfg.budget.maxWallMinutes = 1.5; expect_error(cfg, "maxWallMinutes", "budget minutes")
    cfg = base_config(); cfg.promotion.minPassDelta = -0.1; expect_error(cfg, "minPassDelta", "promotion delta")
    cfg = base_config(); cfg.promotion.maxRegression = 0.6; expect_error(cfg, "maxRegression", "promotion regression")
    cfg = base_config(); cfg.promotion.minCompletedRate = 0; expect_error(cfg, "minCompletedRate", "promotion completed")
    cfg = base_config(); cfg.promotion.requireChecksPass = "yes"; expect_error(cfg, "requireChecksPass", "promotion checks")
    cfg = base_config(); cfg.inconclusive.minSamplesPerVariant = 0
    expect_error(cfg, "minSamplesPerVariant", "inconclusive samples")
    cfg = base_config(); cfg.inconclusive.maxTieRate = 1.1; expect_error(cfg, "maxTieRate", "inconclusive tie")
    cfg = base_config(); cfg.inconclusive.minEffectSize = -0.1; expect_error(cfg, "minEffectSize", "inconclusive effect")
    cfg = base_config(); cfg.inconclusive.requireBalancedPairs = nil
    expect_error(cfg, "requireBalancedPairs", "inconclusive pairs")

    cfg = judged_config(); cfg.judge.swapPairOrder = false; expect_error(cfg, "swapPairOrder", "swap false")
    cfg = judged_config(); cfg.judge.treatOrderFlipAsTie = false
    expect_error(cfg, "treatOrderFlipAsTie", "tie false")
    cfg = judged_config(); cfg.judge.swapPairOrder = nil; expect_error(cfg, "swapPairOrder", "swap missing")
    cfg = judged_config(); cfg.judge.treatOrderFlipAsTie = nil
    expect_error(cfg, "treatOrderFlipAsTie", "tie missing")
    cfg = judged_config(); cfg.judge.model = "other/model-a"; expect_error(cfg, "independent", "self judge identity")
    cfg = judged_config(); cfg.judge.model = "synthetic/model-a"; expect_error(cfg, "independent", "self judge exact")
    cfg = judged_config(); cfg.judge.required = false; expect_error(cfg, "judge.model", "model with judge off")
    cfg = judged_config(); cfg.judge.required = false; cfg.judge.model = ""
    expect_error(cfg, "judge.rubric", "rubric with judge off")

    cfg = judged_config(); cfg.tasks[1].prompt = "Use synthetic/model-a for this task."
    expect_error(cfg, "Model name cannot appear in candidate or judge materials.", "prompt selector leak")
    cfg = judged_config(); cfg.tasks[1].title = "MODEL-A task"
    expect_error(cfg, "Model name cannot appear in candidate or judge materials.", "prompt identity leak")
    cfg = judged_config(); cfg.judge.rubric = "Prefer synthetic/judge-model answers."
    expect_error(cfg, "Model name cannot appear in candidate or judge materials.", "rubric judge selector leak")
    cfg = judged_config(); cfg.judge.rubric = "Prefer judge-model answers."
    expect_error(cfg, "Model name cannot appear in candidate or judge materials.", "rubric judge identity leak")
    cfg = judged_config(); cfg.baseline.model = "synthetic/gpt-5.4"; cfg.alternatives[1].model = "synthetic/gpt-5.4"
    cfg.tasks[1].prompt = "Use gpt-5.4 for this task."
    expect_error(cfg, "Model name cannot appear in candidate or judge materials.", "dot version prompt leak")
    cfg.tasks[1].prompt = "Complete the synthetic task and report the result."
    cfg.judge.rubric = "Prefer gpt-5.4 answers."
    expect_error(cfg, "Model name cannot appear in candidate or judge materials.", "dot version rubric leak")

    cfg = base_config(); cfg.baseline.workflowRef = "../escape"; expect_error(cfg, "workflowRef", "ref traversal")
    cfg = base_config(); cfg.baseline.instructionsRef = "/absolute"; expect_error(cfg, "instructionsRef", "ref absolute")
    cfg = base_config(); cfg.baseline.policyRef = "a\nb"; expect_error(cfg, "policyRef", "ref control")
    cfg = base_config(); cfg.tasks[1].inputRef = "../secret"; expect_error(cfg, "inputRef", "task inputRef")
    cfg = base_config(); cfg.baseline.model = "not-a-selector"; expect_error(cfg, "model", "bad selector")
    cfg = base_config(); cfg.baseline.harness = "omp"; expect_error(cfg, "harness", "omp harness")
    cfg = base_config(); cfg.baseline.harness = "claude-code"; expect_error(cfg, "Claude Code", "claude code rule")
    cfg = base_config(); cfg.judge = { required = false, model = "", rubric = "" }
    expect_valid(cfg, "empty judge fields when off")

    cfg = base_config(); cfg.baseCommit = "bad"
    local bundle, err = experiment.build_bundle(cfg)
    eq(bundle, nil, "invalid bundle must be nil")
    truthy(err ~= nil, "invalid bundle must fail")
    cfg = base_config(); cfg.budget.maxCostUsd = math.huge
    expect_error(cfg, "maxCostUsd", "infinite maxCostUsd")
    cfg = base_config(); cfg.budget.maxTokens = math.huge
    expect_error(cfg, "maxTokens", "infinite maxTokens")
    cfg = base_config(); cfg.budget.maxTokens = 1e12 + 1
    expect_error(cfg, "maxTokens", "oversized maxTokens")
    cfg = base_config(); cfg.replicates = math.huge - math.huge
    expect_error(cfg, "replicates", "nan replicates")
    return "P6 incompatible configurations rejected across all invariants"
end

function tests.defense_leak()
    local cfg = judged_config()
    cfg.tasks[1].title = "base-variant"
    local bundle, err = experiment.build_bundle(cfg)
    eq(bundle, nil, "variant id leak must fail")
    truthy(err ~= nil and err:find("leak", 1, true) ~= nil, "variant id leak error: " .. tostring(err))

    cfg = judged_config()
    cfg.tasks[1].prompt = "Never reveal base-variant in the output."
    bundle, err = experiment.build_bundle(cfg)
    eq(bundle, nil, "embedded variant id leak must fail")
    truthy(err ~= nil and err:find("leak", 1, true) ~= nil, "embedded variant id error: " .. tostring(err))

    cfg = base_config()
    cfg.checks[2] = { id = "check-public", label = "uses model-a", command = "true", hidden = false }
    expect_valid(cfg, "check label model leak passes validator")
    bundle, err = experiment.build_bundle(cfg)
    eq(bundle, nil, "model name leak in checks must fail bundle")
    truthy(err ~= nil and err:find("leak", 1, true) ~= nil, "model leak error: " .. tostring(err))
    return "P6 defense-in-depth bundle leak assertions verified"
end

function tests.short_ids()
    local cfg = judged_config()
    cfg.baseline.id = "a"
    cfg.alternatives[1].id = "tie"
    expect_valid(cfg, "short variant ids")
    local bundle, err = experiment.build_bundle(cfg)
    eq(err, nil, "short id bundle error")
    truthy(bundle ~= nil, "short id bundle")
    truthy(bundle.files["judge-package.json"] ~= nil, "short id judge package present")
    eq(json.decode(bundle.files["manifest.json"]).judgeRequired, true, "short id manifest judgeRequired")
    return "P6 short variant ids (a, tie) succeed in build_bundle"
end

function tests.draft_valid()
    local cfg = experiment.default("synthetic-exp", "abcdef1")
    truthy(experiment.draft_valid(cfg), "default draft is valid")
    truthy(not experiment.draft_valid(nil), "nil draft rejected")
    truthy(not experiment.draft_valid({}), "empty draft rejected")
    local partial = clone(cfg); partial.tasks = nil
    truthy(not experiment.draft_valid(partial), "missing tasks rejected")
    partial = clone(cfg); partial.promotion = "bad"
    truthy(not experiment.draft_valid(partial), "bad promotion rejected")
    partial = clone(cfg); partial.baseline = "bad"
    truthy(not experiment.draft_valid(partial), "bad baseline rejected")
    partial = clone(cfg); partial.alternatives = { "bad" }
    truthy(not experiment.draft_valid(partial), "bad alternative item rejected")
    partial = clone(cfg); partial.checks = { 42 }
    truthy(not experiment.draft_valid(partial), "bad check item rejected")
    partial = clone(cfg); partial.exclusions = { 42 }
    truthy(not experiment.draft_valid(partial), "bad exclusion item rejected")
    partial = clone(cfg); partial.judge = { required = "yes" }
    truthy(not experiment.draft_valid(partial), "bad judge required rejected")
    partial = clone(cfg); partial.tasks = {}
    truthy(experiment.draft_valid(partial), "empty task list structurally valid")
    return "P6 draft_valid accepts complete drafts and rejects malformed or partial ones"
end

tern.carly.export("run", {
    sig = "(name: string) -> {ok: boolean, message: string}",
    doc = "Run one Panoptes P6 experiment test case in this sandbox.",
}, function(name, _cx, _call)
    local fn = tests[name]
    if not fn then return { ok = false, message = "unknown test: " .. tostring(name) } end
    local ok, result = pcall(fn)
    if not ok then return { ok = false, message = tostring(result) } end
    return { ok = true, message = result or name }
end)
'''

PROBE_CASES = [
    "defaults", "with_judge", "without_judge", "undeclared", "incompatible",
    "defense_leak", "short_ids", "draft_valid",
]

UI_SLUG = "synthetic-experiment-workflow"
UI_GRAPH = {
    "version": 2,
    "title": "Synthetic experiment workflow",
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
    for name in ("experiment.luau", "workflow.luau", "roles.luau", "harnesses.luau", "commands.luau", "guide.luau"):
        shutil.copyfile(work / "package" / name, probe / name)
    (probe / "plugin.toml").write_text(PROBE_MANIFEST, "utf-8")
    (probe / "window.luau").write_text(PROBE_WINDOW, "utf-8")
    return probe


def run_probe_case(t, name):
    marker = "P6_RESULT "
    code = f'print("{marker}" .. tern.json.encode(await(plugins.p6probe.run({json.dumps(name)}))))'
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
    slug = "synthetic-exp"
    valid_files = {
        "manifest.json": '{"version": 1}',
        "candidate-package.json": '{"version": 1}',
        "reserved-checks.json": '{"version": 1}',
        "evaluator-key.json": '{"version": 1}',
    }

    def request(files=None, slug_value=slug):
        return {"op": "export-experiment", "slug": slug_value, "files": valid_files if files is None else files}

    reply = storage_call(request(slug_value="../bad"), home)
    assert "error" in reply, reply
    reply = storage_call(request(files={"manifest.json": "{}", "notes.txt": "x"}), home)
    assert "error" in reply, reply
    reply = storage_call(request(files={"manifest.json": "{}", "../evil": "x"}), home)
    assert "error" in reply, reply
    reply = storage_call(request(files={"manifest.json": ["{}"]}), home)
    assert "error" in reply, reply
    reply = storage_call(request(files={"manifest.json": "x" * (512 * 1024 + 1)}), home)
    assert "error" in reply, reply
    big = "x" * (420 * 1024)
    reply = storage_call(request(files={
        name: big for name in (
            "manifest.json", "candidate-package.json", "reserved-checks.json",
            "evaluator-key.json", "judge-package.json",
        )
    }), home)
    assert "error" in reply, reply
    downloads = home / "Downloads"
    assert not downloads.exists() or not any(downloads.iterdir()), "refused exports must write nothing"

    downloads.mkdir(mode=0o700)
    existing = downloads / f"panoptes-experiment-{slug}"
    existing.mkdir(mode=0o700)
    marker = existing / "marker.txt"
    marker.write_text("mine", "utf-8")
    reply = storage_call(request(), home)
    assert "error" not in reply, reply
    folder = Path(reply["path"])
    assert folder == downloads / f"panoptes-experiment-{slug}-2", reply
    assert reply["files"] == sorted(valid_files), reply
    assert marker.read_text("utf-8") == "mine"
    assert sorted(path.name for path in existing.iterdir()) == ["marker.txt"]
    assert stat.S_IMODE(folder.stat().st_mode) == 0o700
    for name, text in valid_files.items():
        target = folder / name
        assert target.read_text("utf-8") == text
        assert stat.S_IMODE(target.stat().st_mode) == 0o600

    link_home = work / "storage-link-home"
    link_home.mkdir(mode=0o700)
    outside = work / "storage-outside"
    outside.mkdir(mode=0o700)
    (link_home / "Downloads").symlink_to(outside, target_is_directory=True)
    reply = storage_call(request(), link_home)
    assert "error" in reply, reply
    assert not any(outside.iterdir()), "export followed a symlinked Downloads folder"
    traverse_home = work / "storage-traverse-home"
    traverse_config = traverse_home / ".config"
    traverse_config.mkdir(parents=True, mode=0o700)
    (traverse_config / "user-dirs.dirs").write_text('XDG_DOWNLOAD_DIR="$HOME/../storage-traverse-outside"\n', "utf-8")
    reply = storage_call(request(), traverse_home)
    assert "error" in reply, reply
    assert not (work / "storage-traverse-outside").exists(), "export followed a traversal Downloads path"
    print("Storage P6: invalid slugs/files/sizes refused, existing folders kept, -2 created 0700/0600, symlinks refused.")


def write_ui_fixture(checkout):
    target = checkout / ".agents" / "skills" / UI_SLUG / "SKILL.md"
    target.parent.mkdir(parents=True)
    body = (
        f"---\nname: {UI_SLUG}\ndescription: \"Synthetic experiment workflow\"\n---\n\n"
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


def drive_ui(t, work, checkout):
    t.ctl("size 1220 900 1")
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

    before = snapshot_tree(checkout)
    downloads = work / "home" / "Downloads"

    tab = '[data-pa-view="experiment"]'
    t.ctl("a11y scroll-into-view " + json.dumps(tab))
    t.ctl("a11y focus " + json.dumps(tab))
    t.ctl("key Enter")
    t.expect('[data-pa-view="experiment"][aria-selected="true"]', "Experiments")
    t.expect(
        ".pa-experiment-view", "Experiment definition", "Baseline (V1)", "Alternatives", "Tasks", "Checks",
        "Independent judge", "never runs experiments",
    )
    for key in (
        "exp-field-id", "exp-field-title", "exp-field-baseCommit", "exp-field-replicates",
        "exp-baseline-model", "exp-alt-1-model", "exp-task-1-prompt", "exp-check-1-command",
        "exp-policy-minPassDelta", "exp-policy-maxCostUsd", "exp-exclusion-1", "exp-judge-toggle",
    ):
        assert t.ctl(f"tree #pa-{key}")["count"] == 1, key

    t.ctl('a11y focus "#pa-exp-field-id"')
    t.ctl("key Tab")
    title_node = t.ctl("tree #pa-exp-field-title")["nodes"][0]
    assert title_node.get("focused"), title_node

    t.ctl("size 610 980 1")
    t.ctl("wait 200")
    view_rect = t.rect(".pa-experiment-view")
    assert view_rect[0] >= -0.5 and view_rect[0] + view_rect[2] <= 610.5, view_rect
    id_rect = t.rect("#pa-exp-field-id")
    title_rect = t.rect("#pa-exp-field-title")
    assert title_rect[1] >= id_rect[1] + id_rect[3] - 0.5, (id_rect, title_rect)
    assert id_rect[0] + id_rect[2] <= 610.5 and title_rect[0] + title_rect[2] <= 610.5
    t.ctl("size 1440 1000 1")
    t.ctl("wait 120")

    t.fill("exp-alt-1-model", "synthetic/model-b")
    t.click(".pa-action-exp-validate")
    t.expect(".pa-error", "alternative-1", "model")
    t.click(".pa-action-exp-export")
    t.expect(".pa-error", "alternative-1", "model")
    assert not downloads.exists() or not any(downloads.iterdir()), "invalid export wrote to Downloads"

    t.fill("exp-alt-1-model", "synthetic/model-a")
    t.fill("exp-field-replicates", "nan")
    t.click(".pa-action-exp-validate")
    t.expect(".pa-error", "replicates")
    t.fill("exp-field-replicates", "inf")
    t.click(".pa-action-exp-validate")
    t.expect(".pa-error", "replicates")
    t.fill("exp-field-replicates", "1")
    until(lambda: t.ctl("tree .pa-error")["count"] == 0, "cleared numeric error")
    t.click(".pa-action-exp-judge-toggle")
    t.expect(".pa-experiment-view", "Judge model")
    t.fill("exp-judge-model", "synthetic/judge-model")
    t.fill("exp-judge-rubric", "Compare the anonymous outputs against the task requirements.")
    t.click(".pa-action-exp-validate")
    t.expect(".pa-notice", "Experiment configuration is valid (cfg-")
    t.click(".pa-action-exp-export")
    expected_folder = downloads / f"panoptes-experiment-{UI_SLUG}"
    t.expect(".pa-notice", "Exported experiment bundle to " + str(expected_folder))
    assert sorted(path.name for path in expected_folder.iterdir()) == [
        "candidate-package.json", "evaluator-key.json", "judge-package.json", "manifest.json", "reserved-checks.json",
    ]
    files = {path.name: json.loads(path.read_text("utf-8")) for path in expected_folder.iterdir()}
    manifest = files["manifest.json"]
    assert manifest["judgeRequired"] is True
    assert manifest["evaluationOrder"] == ["deterministic_checks", "independent_judge"]
    assert manifest["execution"]["panoptesExecutes"] is False
    judge = files["judge-package.json"]
    assert judge["orderFlipPolicy"] == "tie"
    schedule = judge["pairwiseSchedule"]
    assert any(row["order"] == "forward" and row["first"] == "V1" and row["second"] == "V2" for row in schedule)
    assert any(row["order"] == "swapped" and row["first"] == "V2" and row["second"] == "V1" for row in schedule)
    assert files["candidate-package.json"]["publicChecks"] == []
    judge_raw = (expected_folder / "judge-package.json").read_text("utf-8")
    candidate_raw = (expected_folder / "candidate-package.json").read_text("utf-8")
    for needle in (
        "synthetic/model-a", "model-a", "synthetic/judge-model", "judge-model",
        "baseline-v1", "alternative-1", "harness", "Synthetic check", "check-1",
    ):
        assert needle not in judge_raw, (needle, judge_raw)
        assert needle not in candidate_raw, (needle, candidate_raw)
    assert snapshot_tree(checkout) == before

    t.click(".pa-action-exp-judge-toggle")
    t.expect(".pa-experiment-view", "No independent judge required")
    t.click(".pa-action-exp-export")
    second_folder = downloads / f"panoptes-experiment-{UI_SLUG}-2"
    t.expect(".pa-notice", "Exported experiment bundle to " + str(second_folder))
    assert sorted(path.name for path in second_folder.iterdir()) == [
        "candidate-package.json", "evaluator-key.json", "manifest.json", "reserved-checks.json",
    ]
    assert not (second_folder / "judge-package.json").exists()
    manifest2 = json.loads((second_folder / "manifest.json").read_text("utf-8"))
    assert manifest2["judgeRequired"] is False
    assert manifest2["evaluationOrder"] == ["deterministic_checks"]
    assert len(list(expected_folder.iterdir())) == 5
    assert snapshot_tree(checkout) == before
    print("Tern P6 UI: keyboard and 610px layout, invalid export blocked, 5-file judge export and 4-file -2 export verified.")


def main():
    with sandbox() as (work, checkout, env):
        probe = install_probe(work)
        with serve(work, checkout, env) as t:
            t.ctl("plugins load " + json.dumps(str(probe)))
            for name in PROBE_CASES:
                run_probe_case(t, name)
        verify_storage_security(work)
    with sandbox() as (work, checkout, env):
        write_ui_fixture(checkout)
        with serve(work, checkout, env) as t:
            drive_ui(t, work, checkout)
    print("P6 experiments: probe, storage security and headless Tern UI checks passed.")


if __name__ == "__main__":
    main()
