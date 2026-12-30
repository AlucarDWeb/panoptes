-- Versioned experiment definitions and separated local bundles. Host-only: UI modules must never require this file.
local json = require("tern").json
local workflow = require("./workflow")
local harnesses = require("./harnesses")

local experiment = {}
experiment.factors = { "instructions", "model", "workflow", "effort", "policy" }

local factor_set = {}
for _, name in ipairs(experiment.factors) do factor_set[name] = true end

local factor_field = {
    instructions = "instructionsRef",
    model = "model",
    workflow = "workflowRef",
    effort = "effort",
    policy = "policyRef",
}
local controlled = { "model", "effort", "harness", "workflowRef", "instructionsRef", "policyRef" }

local root_fields = {
    version = true, id = true, title = true, factor = true, baseCommit = true, baseline = true,
    alternatives = true, tasks = true, replicates = true, checks = true, promotion = true,
    exclusions = true, budget = true, inconclusive = true, judge = true,
}
local variant_fields = {
    id = true, label = true, model = true, effort = true, harness = true,
    workflowRef = true, instructionsRef = true, policyRef = true,
}
local task_fields = { id = true, title = true, prompt = true, inputRef = true }
local check_fields = { id = true, label = true, command = true, hidden = true }
local promotion_fields = { minPassDelta = true, maxRegression = true, minCompletedRate = true, requireChecksPass = true }
local budget_fields = { maxCostUsd = true, maxTokens = true, maxWallMinutes = true }
local inconclusive_fields = {
    minSamplesPerVariant = true, maxTieRate = true, minEffectSize = true, requireBalancedPairs = true,
}
local judge_fields = { required = true, model = true, rubric = true, swapPairOrder = true, treatOrderFlipAsTie = true }

local function list(items)
    json.array(items)
    return items
end

local function is_object(value, fields)
    if type(value) ~= "table" then return false, "must be an object" end
    for key in pairs(value) do
        if not fields[key] then return false, "has unknown field '" .. tostring(key) .. "'" end
    end
    return true
end

local function is_array(value, min, max)
    if type(value) ~= "table" then return false end
    local count, length = 0, #value
    if length < min or length > max then return false end
    for key in pairs(value) do
        if type(key) ~= "number" or key < 1 or key > length or key % 1 ~= 0 then return false end
        count += 1
    end
    return count == length
end

local function is_text(value, min, max)
    if type(value) ~= "string" then return false end
    local len = #value
    if len < (min or 1) or (max and len > max) then return false end
    if utf8.len(value) == nil then return false end
    if not value:find("%S") then return false end
    if value:find("%c") then return false end
    return true
end

local function is_multiline(value, max)
    if type(value) ~= "string" then return false end
    if #value < 1 or #value > max then return false end
    if utf8.len(value) == nil then return false end
    if not value:find("%S") then return false end
    if value:find("[%z\1-\8\11\12\14-\31\127]") then return false end
    return true
end

local function is_commit(value)
    return type(value) == "string" and #value >= 7 and #value <= 40 and value:match("^[0-9a-f]+$") ~= nil
end

local function is_selector(value)
    return type(value) == "string" and #value <= 160 and utf8.len(value) ~= nil
        and value:match("^[^/%s%c]+/[^%s%c]+$") ~= nil
        and not value:find("//", 1, true) and value:sub(-1) ~= "/"
end

local function is_ref(value)
    if type(value) ~= "string" or #value < 1 or #value > 160 or utf8.len(value) == nil then return false end
    if value:find("[%z\1-\31\127]") or value:find("\\", 1, true) then return false end
    if value:sub(1, 1) == "/" or value:find("..", 1, true) then return false end
    if not value:find("%S") then return false end
    for part in (value .. "/"):gmatch("([^/]*)/") do
        if part == "" or part == "." then return false end
    end
    return true
end

local function is_number(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function is_integer(value)
    return is_number(value) and value % 1 == 0
end

local model_dates = {
    "%-20%d%d%-?%d%d%-?%d%d$", "%-%d%d%-20%d%d$", "%-%d%d%-%d%d$", "%-%d%d%d%d$",
}

local function add_model_needles(needles, selector)
    if type(selector) ~= "string" or selector == "" then return end
    local function add(value)
        if type(value) == "string" and #value >= 3 then
            local lower = value:lower()
            if not table.find(needles, lower) then needles[#needles + 1] = lower end
        end
    end
    add(selector)
    local raw = selector:match("([^/]+)$")
    if raw then
        add(raw)
        local name = raw:lower()
        if selector:sub(1, 11) == "openrouter/" then name = name:gsub(":.*$", "") end
        for _, date in ipairs(model_dates) do name = name:gsub(date, "") end
        add(name)
        add(name:gsub("%.", "-"))
    end
    add(workflow.model_identity(selector))
end

local function normalize_variant(raw, name)
    local ok, structure_err = is_object(raw, variant_fields)
    if not ok then return nil, name .. " " .. structure_err .. "." end
    if not workflow.valid_id(raw.id) then return nil, name .. " needs a valid id." end
    if not is_text(raw.label, 1, 80) then return nil, name .. " needs a label (1-80 characters, one line)." end
    if not is_selector(raw.model) then return nil, name .. " needs a model selector (provider/model)." end
    if raw.harness ~= nil and harnesses.stored(raw.harness) ~= raw.harness then
        return nil, name .. " harness must be pi, claude-code or omitted for omp."
    end
    if raw.harness == "claude-code" and not raw.model:match("^anthropic/claude%-[a-z0-9%-]+$") then
        return nil, name .. " cannot use Claude Code with " .. raw.model .. "."
    end
    if not is_text(raw.effort, 1, 32) then return nil, name .. " needs an effort (1-32 characters, one line)." end
    if not is_ref(raw.workflowRef) then return nil, name .. " needs a safe relative workflowRef." end
    if not is_ref(raw.instructionsRef) then return nil, name .. " needs a safe relative instructionsRef." end
    if raw.policyRef ~= nil and not is_ref(raw.policyRef) then
        return nil, name .. " needs a safe relative policyRef."
    end
    return {
        id = raw.id, label = raw.label, model = raw.model, effort = raw.effort,
        harness = raw.harness, workflowRef = raw.workflowRef,
        instructionsRef = raw.instructionsRef, policyRef = raw.policyRef,
    }
end

local function normalize(config)
    if type(config) ~= "table" then return nil, "Experiment config must be an object." end
    local root_ok, root_err = is_object(config, root_fields)
    if not root_ok then return nil, "Experiment config " .. root_err .. "." end
    if config.version ~= 1 then return nil, "Experiment version must be 1." end
    if not workflow.valid_slug(config.id) then return nil, "Experiment id must be a valid slug." end
    if not is_text(config.title, 1, 120) then return nil, "Experiment title must be 1-120 single-line characters." end
    if type(config.factor) ~= "string" or not factor_set[config.factor] then
        return nil, "Experiment factor must be one of: " .. table.concat(experiment.factors, ", ") .. "."
    end
    if not is_commit(config.baseCommit) then return nil, "baseCommit must be 7-40 lowercase hex characters." end
    if not is_integer(config.replicates) or config.replicates < 1 or config.replicates > 20 then
        return nil, "replicates must be an integer from 1 to 20."
    end

    local baseline, baseline_err = normalize_variant(config.baseline, "Baseline")
    if not baseline then return nil, baseline_err end

    if not is_array(config.alternatives, 1, 8) then return nil, "alternatives must contain 1 to 8 variants." end
    local alternatives = {}
    local seen_ids = { [baseline.id] = true }
    for idx, raw in ipairs(config.alternatives) do
        local hint = if type(raw) == "table" and workflow.valid_id(raw.id)
            then "Alternative '" .. raw.id .. "'"
            else "Alternative " .. tostring(idx)
        local alt, alt_err = normalize_variant(raw, hint)
        if not alt then return nil, alt_err end
        if alt.id == baseline.id then
            return nil, "Alternative '" .. alt.id .. "' cannot reuse the baseline id."
        end
        if seen_ids[alt.id] then
            return nil, "Alternative ids must be unique ('" .. alt.id .. "' is repeated)."
        end
        seen_ids[alt.id] = true
        alternatives[#alternatives + 1] = alt
    end

    local declared = factor_field[config.factor]
    for _, alt in ipairs(alternatives) do
        local changed = {}
        for _, field in ipairs(controlled) do
            if field ~= declared and not (config.factor == "model" and field == "harness") then
                if alt[field] ~= baseline[field] then changed[#changed + 1] = field end
            end
        end
        if #changed > 0 then
            local label = if #changed == 1
                then "field '" .. changed[1] .. "'"
                else "fields '" .. table.concat(changed, "', '") .. "'"
            return nil, "Alternative '" .. alt.id .. "' changes undeclared " .. label .. " for factor '" .. config.factor .. "'."
        end
        if alt[declared] == baseline[declared] then
            return nil, "Alternative '" .. alt.id .. "' must change '" .. declared .. "' for factor '" .. config.factor .. "'."
        end
    end

    for i = 1, #alternatives do
        for j = i + 1, #alternatives do
            local same = true
            for _, field in ipairs(controlled) do
                if alternatives[i][field] ~= alternatives[j][field] then
                    same = false
                    break
                end
            end
            if same then
                return nil, "Alternative '" .. alternatives[j].id .. "' duplicates alternative '" .. alternatives[i].id .. "'."
            end
        end
    end

    if not is_array(config.tasks, 1, 64) then return nil, "tasks must contain 1 to 64 tasks." end
    local tasks = {}
    local task_ids = {}
    for idx, raw in ipairs(config.tasks) do
        local name = "Task " .. tostring(idx)
        local task_ok, task_err = is_object(raw, task_fields)
        if not task_ok then return nil, name .. " " .. task_err .. "." end
        if not workflow.valid_id(raw.id) then return nil, name .. " needs a valid id." end
        if task_ids[raw.id] then return nil, "Task ids must be unique ('" .. raw.id .. "' is repeated)." end
        if not is_text(raw.title, 1, 120) then
            return nil, "Task '" .. raw.id .. "' needs a title (1-120 characters, one line)."
        end
        if not is_multiline(raw.prompt, 4096) then
            return nil, "Task '" .. raw.id .. "' needs a prompt (1-4096 characters)."
        end
        if raw.inputRef ~= nil and not is_ref(raw.inputRef) then
            return nil, "Task '" .. raw.id .. "' has an unsafe inputRef."
        end
        task_ids[raw.id] = true
        tasks[#tasks + 1] = { id = raw.id, title = raw.title, prompt = raw.prompt, inputRef = raw.inputRef }
    end

    if not is_array(config.checks, 1, 16) then return nil, "checks must contain 1 to 16 checks." end
    local checks = {}
    local check_ids = {}
    for idx, raw in ipairs(config.checks) do
        local name = "Check " .. tostring(idx)
        local check_ok, check_err = is_object(raw, check_fields)
        if not check_ok then return nil, name .. " " .. check_err .. "." end
        if not workflow.valid_id(raw.id) then return nil, name .. " needs a valid id." end
        if check_ids[raw.id] then return nil, "Check ids must be unique ('" .. raw.id .. "' is repeated)." end
        if not is_text(raw.label, 1, 120) then
            return nil, "Check '" .. raw.id .. "' needs a label (1-120 characters, one line)."
        end
        if not is_text(raw.command, 1, 512) then
            return nil, "Check '" .. raw.id .. "' needs a command (1-512 single-line characters)."
        end
        local hidden = raw.hidden
        if hidden == nil then
            hidden = true
        elseif type(hidden) ~= "boolean" then
            return nil, "Check '" .. raw.id .. "' hidden must be true or false."
        end
        check_ids[raw.id] = true
        checks[#checks + 1] = { id = raw.id, label = raw.label, command = raw.command, hidden = hidden }
    end

    local promotion_ok, promotion_err = is_object(config.promotion, promotion_fields)
    if not promotion_ok then return nil, "promotion " .. promotion_err .. "." end
    local promotion = config.promotion
    if not is_number(promotion.minPassDelta) or promotion.minPassDelta < 0 or promotion.minPassDelta > 1 then
        return nil, "promotion.minPassDelta must be a number between 0 and 1."
    end
    if not is_number(promotion.maxRegression) or promotion.maxRegression < 0 or promotion.maxRegression > 0.5 then
        return nil, "promotion.maxRegression must be a number between 0 and 0.5."
    end
    if not is_number(promotion.minCompletedRate) or promotion.minCompletedRate <= 0 or promotion.minCompletedRate > 1 then
        return nil, "promotion.minCompletedRate must be greater than 0 and at most 1."
    end
    if type(promotion.requireChecksPass) ~= "boolean" then
        return nil, "promotion.requireChecksPass must be true or false."
    end

    if not is_array(config.exclusions, 1, 16) then return nil, "exclusions must contain 1 to 16 entries." end
    local exclusions = {}
    local seen_exclusions = {}
    for idx, value in ipairs(config.exclusions) do
        if type(value) ~= "string" or #value < 1 or #value > 512 or utf8.len(value) == nil
            or value:find("%c") or not value:find("%S") then
            return nil, "Exclusion " .. tostring(idx) .. " must be non-empty single-line text (max 512 characters)."
        end
        if seen_exclusions[value] then return nil, "Exclusions must be unique." end
        seen_exclusions[value] = true
        exclusions[#exclusions + 1] = value
    end

    local budget_ok, budget_err = is_object(config.budget, budget_fields)
    if not budget_ok then return nil, "budget " .. budget_err .. "." end
    local budget = config.budget
    if not is_number(budget.maxCostUsd) or budget.maxCostUsd <= 0 or budget.maxCostUsd > 10000 then
        return nil, "budget.maxCostUsd must be greater than 0 and at most 10000."
    end
    if not is_integer(budget.maxTokens) or budget.maxTokens < 1 or budget.maxTokens > 1e12 then
        return nil, "budget.maxTokens must be an integer from 1 to 1000000000000."
    end
    if not is_integer(budget.maxWallMinutes) or budget.maxWallMinutes < 1 or budget.maxWallMinutes > 1e6 then
        return nil, "budget.maxWallMinutes must be an integer from 1 to 1000000."
    end

    local inconclusive_ok, inconclusive_err = is_object(config.inconclusive, inconclusive_fields)
    if not inconclusive_ok then return nil, "inconclusive " .. inconclusive_err .. "." end
    local inconclusive = config.inconclusive
    if not is_integer(inconclusive.minSamplesPerVariant) or inconclusive.minSamplesPerVariant < 1
        or inconclusive.minSamplesPerVariant > 1e6 then
        return nil, "inconclusive.minSamplesPerVariant must be an integer from 1 to 1000000."
    end
    if not is_number(inconclusive.maxTieRate) or inconclusive.maxTieRate < 0 or inconclusive.maxTieRate > 1 then
        return nil, "inconclusive.maxTieRate must be a number between 0 and 1."
    end
    if not is_number(inconclusive.minEffectSize) or inconclusive.minEffectSize < 0 or inconclusive.minEffectSize > 1 then
        return nil, "inconclusive.minEffectSize must be a number between 0 and 1."
    end
    if type(inconclusive.requireBalancedPairs) ~= "boolean" then
        return nil, "inconclusive.requireBalancedPairs must be true or false."
    end

    local judge_ok, judge_err = is_object(config.judge, judge_fields)
    if not judge_ok then return nil, "judge " .. judge_err .. "." end
    local raw_judge = config.judge
    if type(raw_judge.required) ~= "boolean" then return nil, "judge.required must be true or false." end
    local judge
    if not raw_judge.required then
        if raw_judge.model ~= nil and raw_judge.model ~= "" then
            return nil, "judge.model must be empty when judge.required is false."
        end
        if raw_judge.rubric ~= nil and raw_judge.rubric ~= "" then
            return nil, "judge.rubric must be empty when judge.required is false."
        end
        if raw_judge.swapPairOrder ~= nil and type(raw_judge.swapPairOrder) ~= "boolean" then
            return nil, "judge.swapPairOrder must be true or false."
        end
        if raw_judge.treatOrderFlipAsTie ~= nil and type(raw_judge.treatOrderFlipAsTie) ~= "boolean" then
            return nil, "judge.treatOrderFlipAsTie must be true or false."
        end
        judge = { required = false }
    else
        if not is_selector(raw_judge.model) then
            return nil, "judge.model must be a valid provider/model selector."
        end
        if not is_multiline(raw_judge.rubric, 4096) then
            return nil, "judge.rubric must be 1-4096 characters of text."
        end
        if raw_judge.swapPairOrder ~= true then return nil, "judge.swapPairOrder must be true." end
        if raw_judge.treatOrderFlipAsTie ~= true then return nil, "judge.treatOrderFlipAsTie must be true." end
        local judge_identity = workflow.model_identity(raw_judge.model)
        local candidates = { baseline }
        for _, alt in ipairs(alternatives) do candidates[#candidates + 1] = alt end
        for _, variant in ipairs(candidates) do
            if workflow.model_identity(variant.model) == judge_identity then
                return nil, "judge.model must be independent from every candidate variant model."
            end
        end
        judge = {
            required = true, model = raw_judge.model, rubric = raw_judge.rubric,
            swapPairOrder = true, treatOrderFlipAsTie = true,
        }
    end

    local needles = {}
    add_model_needles(needles, baseline.model)
    for _, alt in ipairs(alternatives) do
        add_model_needles(needles, alt.model)
    end
    if judge.required then
        add_model_needles(needles, judge.model)
    end
    local function leaks_material(text)
        local lower = text:lower()
        for _, needle in ipairs(needles) do
            if lower:find(needle, 1, true) then return true end
        end
        return false
    end
    for _, task in ipairs(tasks) do
        if leaks_material(task.title) or leaks_material(task.prompt) then
            return nil, "Model name cannot appear in candidate or judge materials."
        end
    end
    if judge.required and leaks_material(judge.rubric) then
        return nil, "Model name cannot appear in candidate or judge materials."
    end

    return {
        version = 1,
        id = config.id,
        title = config.title,
        factor = config.factor,
        baseCommit = config.baseCommit,
        baseline = baseline,
        alternatives = alternatives,
        tasks = tasks,
        replicates = config.replicates,
        checks = checks,
        promotion = {
            minPassDelta = promotion.minPassDelta,
            maxRegression = promotion.maxRegression,
            minCompletedRate = promotion.minCompletedRate,
            requireChecksPass = promotion.requireChecksPass,
        },
        exclusions = exclusions,
        budget = {
            maxCostUsd = budget.maxCostUsd,
            maxTokens = budget.maxTokens,
            maxWallMinutes = budget.maxWallMinutes,
        },
        inconclusive = {
            minSamplesPerVariant = inconclusive.minSamplesPerVariant,
            maxTieRate = inconclusive.maxTieRate,
            minEffectSize = inconclusive.minEffectSize,
            requireBalancedPairs = inconclusive.requireBalancedPairs,
        },
        judge = judge,
    }
end

-- Two independent 32-bit FNV-1a hashes over sorted, canonical JSON.
local FNV_OFFSET_1 = 2166136261 -- standard FNV-1a 32-bit offset basis (0x811c9dc5)
local FNV_OFFSET_2 = 2654435769 -- independent second seed (0x9e3779b9)
local FNV_PRIME = 16777619 -- 0x01000193

local function mul32(a, b)
    local a0 = a % 65536
    local a1 = (a - a0) / 65536
    local b0 = b % 65536
    local b1 = (b - b0) / 65536
    local low = (a0 * b0) % 4294967296
    local cross = (a0 * b1 + a1 * b0) % 65536
    return (low + cross * 65536) % 4294967296
end

local function fnv1a32(bytes, offset)
    local hash = offset
    for i = 1, #bytes do
        hash = bit32.bxor(hash, bytes:byte(i))
        hash = mul32(hash, FNV_PRIME)
    end
    return hash
end

local function hex32(value)
    local digits = "0123456789abcdef"
    local chars = {}
    local n = value % 4294967296
    for i = 8, 1, -1 do
        local digit = n % 16
        chars[i] = digits:sub(digit + 1, digit + 1)
        n = (n - digit) / 16
    end
    return table.concat(chars)
end

local function canonical(value)
    local kind = type(value)
    if kind == "nil" then return "null" end
    if kind == "boolean" then return if value then "true" else "false" end
    if kind == "number" then
        if value ~= value or value == math.huge or value == -math.huge then return "null" end
        if value == 0 then value = 0 end
        if math.floor(value) == value then return string.format("%.0f", value) end
        return tostring(value)
    end
    if kind == "string" then return json.encode(value) end
    if kind == "table" then
        local length = #value
        local is_list = length > 0
        if is_list then
            for key in pairs(value) do
                if type(key) ~= "number" or key < 1 or key > length or key % 1 ~= 0 then
                    is_list = false
                    break
                end
            end
        end
        if is_list then
            local parts = {}
            for i = 1, length do parts[i] = canonical(value[i]) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        if next(value) == nil then return "{}" end
        local keys = {}
        for key in pairs(value) do
            if type(key) ~= "string" then return "null" end
            keys[#keys + 1] = key
        end
        table.sort(keys)
        local parts = {}
        for i, key in ipairs(keys) do
            parts[i] = json.encode(key) .. ":" .. canonical(value[key])
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return "null"
end

local function fingerprint(normalized)
    local payload = canonical(normalized)
    local first = fnv1a32(payload, FNV_OFFSET_1)
    local second = fnv1a32(payload, FNV_OFFSET_2)
    return "cfg-" .. hex32(first) .. hex32(second)
end

function experiment.config_id(config)
    local normalized = normalize(config)
    return fingerprint(normalized or config or {})
end

function experiment.validate(config)
    local _, err = normalize(config)
    return err
end

function experiment.default(slug, base_commit)
    local id = if workflow.valid_slug(slug) then slug else "synthetic-experiment"
    local base = if is_commit(base_commit) then base_commit else "0000000"
    return {
        version = 1,
        id = id,
        title = "Synthetic experiment",
        factor = "instructions",
        baseCommit = base,
        baseline = {
            id = "baseline-v1",
            label = "Baseline",
            model = "synthetic/model-a",
            effort = "medium",
            workflowRef = "workflows/baseline",
            instructionsRef = "instructions/baseline.md",
            policyRef = "policies/baseline.md",
        },
        alternatives = list({
            {
                id = "alternative-1",
                label = "Alternative 1",
                model = "synthetic/model-a",
                effort = "medium",
                workflowRef = "workflows/baseline",
                instructionsRef = "instructions/alternative.md",
                policyRef = "policies/baseline.md",
            },
        }),
        tasks = list({
            {
                id = "task-1",
                title = "Synthetic task",
                prompt = "Complete the synthetic task and report the result.",
                inputRef = "inputs/task-1.txt",
            },
        }),
        replicates = 1,
        checks = list({
            { id = "check-1", label = "Synthetic check", command = "true", hidden = true },
        }),
        promotion = {
            minPassDelta = 0.05,
            maxRegression = 0.05,
            minCompletedRate = 0.9,
            requireChecksPass = true,
        },
        exclusions = list({ "Synthetic exclusion" }),
        budget = { maxCostUsd = 10, maxTokens = 100000, maxWallMinutes = 30 },
        inconclusive = {
            minSamplesPerVariant = 1,
            maxTieRate = 0.3,
            minEffectSize = 0.05,
            requireBalancedPairs = true,
        },
        judge = { required = false },
    }
end

local function is_draft_list(value)
    if type(value) ~= "table" then return false end
    local count = 0
    for key in pairs(value) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return false end
        count += 1
    end
    for i = 1, count do
        if value[i] == nil then return false end
    end
    return true
end

local function has_strings(value, names)
    for _, name in ipairs(names) do
        if type(value[name]) ~= "string" then return false end
    end
    return true
end

local function optional_string(value, name)
    return value[name] == nil or type(value[name]) == "string"
end

local function number_or_string(value)
    return type(value) == "number" or type(value) == "string"
end

function experiment.draft_valid(value)
    if type(value) ~= "table" or value.version ~= 1 then return false end
    if type(value.id) ~= "string" or type(value.title) ~= "string" or type(value.factor) ~= "string"
        or type(value.baseCommit) ~= "string" or not number_or_string(value.replicates) then
        return false
    end
    local function variant_ok(v)
        return type(v) == "table"
            and has_strings(v, { "id", "label", "model", "effort", "workflowRef", "instructionsRef" })
            and optional_string(v, "harness") and optional_string(v, "policyRef")
    end
    if not variant_ok(value.baseline) then return false end
    if not is_draft_list(value.alternatives) then return false end
    for _, alt in ipairs(value.alternatives) do
        if not variant_ok(alt) then return false end
    end
    if not is_draft_list(value.tasks) then return false end
    for _, task in ipairs(value.tasks) do
        if type(task) ~= "table" or not has_strings(task, { "id", "title", "prompt" })
            or not optional_string(task, "inputRef") then
            return false
        end
    end
    if not is_draft_list(value.checks) then return false end
    for _, check in ipairs(value.checks) do
        if type(check) ~= "table" or not has_strings(check, { "id", "label", "command" })
            or (check.hidden ~= nil and type(check.hidden) ~= "boolean") then
            return false
        end
    end
    local promotion = value.promotion
    if type(promotion) ~= "table" then return false end
    for _, name in ipairs({ "minPassDelta", "maxRegression", "minCompletedRate" }) do
        if not number_or_string(promotion[name]) then return false end
    end
    if type(promotion.requireChecksPass) ~= "boolean" then return false end
    if not is_draft_list(value.exclusions) then return false end
    for _, item in ipairs(value.exclusions) do
        if type(item) ~= "string" then return false end
    end
    local budget = value.budget
    if type(budget) ~= "table" then return false end
    for _, name in ipairs({ "maxCostUsd", "maxTokens", "maxWallMinutes" }) do
        if not number_or_string(budget[name]) then return false end
    end
    local inconclusive = value.inconclusive
    if type(inconclusive) ~= "table" then return false end
    for _, name in ipairs({ "minSamplesPerVariant", "maxTieRate", "minEffectSize" }) do
        if not number_or_string(inconclusive[name]) then return false end
    end
    if type(inconclusive.requireBalancedPairs) ~= "boolean" then return false end
    local judge = value.judge
    if type(judge) ~= "table" or type(judge.required) ~= "boolean" then return false end
    if not optional_string(judge, "model") or not optional_string(judge, "rubric") then return false end
    if judge.swapPairOrder ~= nil and type(judge.swapPairOrder) ~= "boolean" then return false end
    if judge.treatOrderFlipAsTie ~= nil and type(judge.treatOrderFlipAsTie) ~= "boolean" then return false end
    return true
end

local function variant_record(variant, code, role)
    return {
        code = code, role = role, id = variant.id, label = variant.label, model = variant.model,
        effort = variant.effort, harness = variant.harness, workflowRef = variant.workflowRef,
        instructionsRef = variant.instructionsRef, policyRef = variant.policyRef,
    }
end

function experiment.build_bundle(config)
    local normalized, err = normalize(config)
    if not normalized then return nil, err end
    local config_id = fingerprint(normalized)

    local codes = {}
    local records = {}
    codes[1] = "V1"
    records[1] = variant_record(normalized.baseline, "V1", "baseline")
    for i, alt in ipairs(normalized.alternatives) do
        local code = "V" .. tostring(i + 1)
        codes[i + 1] = code
        records[i + 1] = variant_record(alt, code, "alternative")
    end

    local judge_required = normalized.judge.required == true

    local function copy_list(source)
        local out = {}
        for i, value in ipairs(source) do out[i] = value end
        return list(out)
    end
    local function copy_map(source)
        local out = {}
        for key, value in pairs(source) do out[key] = value end
        return out
    end

    local task_ids, check_ids = {}, {}
    for i, task in ipairs(normalized.tasks) do task_ids[i] = task.id end
    for i, check in ipairs(normalized.checks) do check_ids[i] = check.id end

    local evaluation_order = if judge_required
        then list({ "deterministic_checks", "independent_judge" })
        else list({ "deterministic_checks" })

    local manifest = {
        version = 1,
        experimentId = normalized.id,
        configId = config_id,
        title = normalized.title,
        factor = normalized.factor,
        baseCommit = normalized.baseCommit,
        replicates = normalized.replicates,
        variantCodes = copy_list(codes),
        taskIds = copy_list(task_ids),
        checkIds = copy_list(check_ids),
        evaluationOrder = evaluation_order,
        promotion = copy_map(normalized.promotion),
        exclusions = copy_list(normalized.exclusions),
        budget = copy_map(normalized.budget),
        inconclusive = copy_map(normalized.inconclusive),
        judgeRequired = judge_required,
        execution = {
            mode = "external-only",
            authorizationRequired = true,
            isolatedEnvironments = true,
            panoptesExecutes = false,
        },
        resultContract = {
            version = 1,
            requiredFields = list({
                "experimentId", "configId", "taskId", "variantCode", "replicate", "status",
                "checks", "reviewRounds", "escalated", "tokens", "activeSeconds", "waitSeconds",
                "confirmedDefects",
            }),
        },
    }

    local candidate_tasks = {}
    for i, task in ipairs(normalized.tasks) do
        candidate_tasks[i] = { id = task.id, title = task.title, prompt = task.prompt, inputRef = task.inputRef }
    end
    local public_checks = {}
    for _, check in ipairs(normalized.checks) do
        if not check.hidden then
            public_checks[#public_checks + 1] = { id = check.id, label = check.label }
        end
    end
    local candidate_package = {
        version = 1,
        experimentId = normalized.id,
        configId = config_id,
        baseCommit = normalized.baseCommit,
        tasks = list(candidate_tasks),
        publicChecks = list(public_checks),
    }

    local reserved_rows = {}
    for i, check in ipairs(normalized.checks) do
        reserved_rows[i] = { id = check.id, label = check.label, command = check.command, hidden = check.hidden }
    end
    local reserved_checks = {
        version = 1,
        experimentId = normalized.id,
        configId = config_id,
        baseCommit = normalized.baseCommit,
        checks = list(reserved_rows),
    }

    local evaluator_variants = {}
    for i, record in ipairs(records) do
        evaluator_variants[i] = variant_record(record, record.code, record.role)
    end
    local evaluator_key = {
        version = 1,
        experimentId = normalized.id,
        configId = config_id,
        variants = list(evaluator_variants),
    }
    if judge_required then
        evaluator_key.judge = {
            model = normalized.judge.model,
            swapPairOrder = true,
            treatOrderFlipAsTie = true,
        }
    end

    local judge_package
    if judge_required then
        local judge_tasks = {}
        for i, task in ipairs(normalized.tasks) do
            judge_tasks[i] = { id = task.id, title = task.title, prompt = task.prompt }
        end
        local schedule = {}
        for _, task in ipairs(normalized.tasks) do
            for replicate = 1, normalized.replicates do
                for i = 2, #codes do
                    schedule[#schedule + 1] = {
                        taskId = task.id, replicate = replicate,
                        baselineCode = codes[1], alternativeCode = codes[i],
                        order = "forward", first = codes[1], second = codes[i],
                    }
                    schedule[#schedule + 1] = {
                        taskId = task.id, replicate = replicate,
                        baselineCode = codes[1], alternativeCode = codes[i],
                        order = "swapped", first = codes[i], second = codes[1],
                    }
                end
            end
        end
        judge_package = {
            version = 1,
            experimentId = normalized.id,
            configId = config_id,
            deterministicChecksFirst = true,
            orderFlipPolicy = "tie",
            rubric = normalized.judge.rubric,
            variantCodes = copy_list(codes),
            tasks = list(judge_tasks),
            pairwiseSchedule = list(schedule),
        }
    end

    local model_needles, variant_ids = {}, {}
    for _, record in ipairs(records) do
        add_model_needles(model_needles, record.model)
        if record.id:lower() ~= record.code:lower() and #record.id >= 3 then
            local lower = record.id:lower()
            if not table.find(variant_ids, lower) then variant_ids[#variant_ids + 1] = lower end
        end
    end
    if judge_required then
        add_model_needles(model_needles, normalized.judge.model)
    end
    local function leak_error(name, strings)
        for _, text in ipairs(strings) do
            local lower = text:lower()
            for _, needle in ipairs(model_needles) do
                if lower:find(needle, 1, true) then
                    return "Experiment bundle leak check failed: model name found in " .. name .. "."
                end
            end
            for _, id in ipairs(variant_ids) do
                if lower:find(id, 1, true) then
                    return "Experiment bundle leak check failed: variant id found in " .. name .. "."
                end
            end
        end
        return nil
    end
    local candidate_strings = { normalized.id }
    for _, task in ipairs(normalized.tasks) do
        candidate_strings[#candidate_strings + 1] = task.id
        candidate_strings[#candidate_strings + 1] = task.title
        candidate_strings[#candidate_strings + 1] = task.prompt
        if type(task.inputRef) == "string" then candidate_strings[#candidate_strings + 1] = task.inputRef end
    end
    for _, check in ipairs(normalized.checks) do
        if not check.hidden then
            candidate_strings[#candidate_strings + 1] = check.id
            candidate_strings[#candidate_strings + 1] = check.label
        end
    end
    local judge_strings = { normalized.id }
    for _, task in ipairs(normalized.tasks) do
        judge_strings[#judge_strings + 1] = task.id
        judge_strings[#judge_strings + 1] = task.title
        judge_strings[#judge_strings + 1] = task.prompt
    end
    if judge_required then judge_strings[#judge_strings + 1] = normalized.judge.rubric end
    local candidate_leak = leak_error("candidate-package", candidate_strings)
    if candidate_leak then return nil, candidate_leak end
    if judge_package then
        local judge_leak = leak_error("judge-package", judge_strings)
        if judge_leak then return nil, judge_leak end
    end

    local files = {
        ["manifest.json"] = json.encode(manifest, true),
        ["candidate-package.json"] = json.encode(candidate_package, true),
        ["reserved-checks.json"] = json.encode(reserved_checks, true),
        ["evaluator-key.json"] = json.encode(evaluator_key, true),
    }
    if judge_package then
        files["judge-package.json"] = json.encode(judge_package, true)
    end
    return { id = normalized.id, configId = config_id, files = files }
end

return experiment
