-- Read-only result validation and honest local comparison. Host-only: UI modules must never require this file.
local tern = require("tern")
local json = tern.json
local workflow = require("./workflow")

local results = {}

local status_set = {
    completed = true, failed = true, abandoned = true, excluded = true, partial = true,
}
local follow_up_set = { closed = true, open = true, not_started = true }
local order_set = { forward = true, swapped = true }
local winner_set = { first = true, second = true, tie = true }

local function is_array(value, min, max)
    if type(value) ~= "table" then return false end
    local length = #value
    if length < (min or 0) or (max ~= nil and length > max) then return false end
    local count = 0
    for key in pairs(value) do
        if type(key) ~= "number" or key < 1 or key > length or key % 1 ~= 0 then return false end
        count += 1
    end
    return count == length
end

local function is_number(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function is_integer(value)
    return is_number(value) and value % 1 == 0
end

local function int_between(value, low, high)
    return is_integer(value) and value >= low and value <= high
end

local function seconds_ok(value)
    return is_number(value) and value >= 0 and value <= 1e8
end

local function config_id_ok(value)
    return type(value) == "string" and #value <= 64 and value:match("^cfg%-[0-9a-f]+$") ~= nil
end

local function variant_code_ok(value)
    return type(value) == "string" and value ~= "" and value:match("^[A-Za-z0-9][A-Za-z0-9_%-]*$") ~= nil
end

local function quantile(sorted, p)
    local n = #sorted
    if n == 1 then return sorted[1] end
    local pos = (n - 1) * p
    local lower = math.floor(pos)
    local upper = math.ceil(pos)
    if lower == upper then return sorted[lower + 1] end
    local weight = pos - lower
    return sorted[lower + 1] * (1 - weight) + sorted[upper + 1] * weight
end

function results.summary_stats(values)
    local sorted = {}
    if type(values) == "table" then
        for _, value in ipairs(values) do
            if is_number(value) then sorted[#sorted + 1] = value end
        end
    end
    local count = #sorted
    if count == 0 then return { count = 0 } end
    table.sort(sorted)
    local median = quantile(sorted, 0.5)
    local p25 = quantile(sorted, 0.25)
    local p75 = quantile(sorted, 0.75)
    return {
        count = count, median = median, p25 = p25, p75 = p75,
        iqr = p75 - p25, min = sorted[1], max = sorted[count],
    }
end

local function parse_intervals(value, label, key)
    if value == nil then return {} end
    if not is_array(value, 0) then return nil, "Invalid " .. label .. " in record " .. key .. "." end
    local parsed = {}
    for _, item in ipairs(value) do
        if type(item) ~= "table" then return nil, "Invalid " .. label .. " in record " .. key .. "." end
        local start, finish = item.start, item["end"]
        if not is_number(start) or start < 0 or not is_number(finish) or finish < start then
            return nil, "Invalid " .. label .. " in record " .. key .. "."
        end
        parsed[#parsed + 1] = { start = start, ["end"] = finish }
    end
    return parsed
end

-- Any overlap within active, within wait, or between them is rejected.
local function intervals_overlap(active, wait)
    local all = {}
    for _, item in ipairs(active) do all[#all + 1] = item end
    for _, item in ipairs(wait) do all[#all + 1] = item end
    if #all < 2 then return false end
    table.sort(all, function(a, b)
        if a.start ~= b.start then return a.start < b.start end
        return a["end"] < b["end"]
    end)
    local max_end = all[1]["end"]
    for i = 2, #all do
        if all[i].start < max_end then return true end
        if all[i]["end"] > max_end then max_end = all[i]["end"] end
    end
    return false
end

local function validate_record(raw, root, info, index)
    if type(raw) ~= "table" then return nil, "Record " .. tostring(index) .. " must be an object." end
    if raw.experimentId ~= root.experimentId then
        return nil, "Record experimentId does not match the results envelope."
    end
    if raw.configId ~= root.configId then
        return nil, "Record configId does not match the results envelope."
    end
    if type(raw.taskId) ~= "string" or not info.task_set[raw.taskId] then
        return nil, "Record taskId is not in assigned.tasks."
    end
    if type(raw.variantCode) ~= "string" or not info.variant_set[raw.variantCode] then
        return nil, "Record variantCode is not in assigned.variants."
    end
    if not int_between(raw.replicate, 1, info.replicates) then
        return nil, "Record replicate must be an integer from 1 to assigned.replicates."
    end
    local key = raw.taskId .. "/" .. raw.variantCode .. "/" .. tostring(raw.replicate)
    if info.seen[key] then return nil, "Duplicate result record " .. key .. "." end
    info.seen[key] = true

    if not status_set[raw.status] then
        return nil, "Invalid status in record " .. key .. "."
    end

    local checks = nil
    if raw.checks ~= nil then
        local c = raw.checks
        if type(c) ~= "table" or type(c.passed) ~= "boolean"
            or not int_between(c.total, 0, 10000) or not int_between(c.failed, 0, c.total) then
            return nil, "Invalid checks in record " .. key .. "."
        end
        if c.passed == true and c.failed > 0 then
            return nil, "Inconsistent checks in record " .. key .. ": passed with failed checks."
        end
        if c.passed == false and c.total > 0 and c.failed == 0 then
            return nil, "Inconsistent checks in record " .. key .. ": not passed with no failed checks."
        end
        checks = { passed = c.passed, total = c.total, failed = c.failed }
    end

    local review_rounds = nil
    if raw.reviewRounds ~= nil then
        if not int_between(raw.reviewRounds, 0, 100) then
            return nil, "reviewRounds must be an integer from 0 to 100 in record " .. key .. "."
        end
        review_rounds = raw.reviewRounds
    end
    local correction_rounds = nil
    if raw.correctionRounds ~= nil then
        if not int_between(raw.correctionRounds, 0, 100) then
            return nil, "correctionRounds must be an integer from 0 to 100 in record " .. key .. "."
        end
        correction_rounds = raw.correctionRounds
    end
    if raw.firstPass ~= nil and type(raw.firstPass) ~= "boolean" then
        return nil, "firstPass must be a boolean in record " .. key .. "."
    end
    if raw.firstPass == true and (
        raw.status ~= "completed"
        or (checks ~= nil and not checks.passed)
        or (correction_rounds ~= nil and correction_rounds > 0)
    ) then
        return nil, "Impossible firstPass in record " .. key .. "."
    end
    if raw.escalated ~= nil and type(raw.escalated) ~= "boolean" then
        return nil, "escalated must be a boolean in record " .. key .. "."
    end

    local tokens = nil
    if raw.tokens ~= nil then
        if not int_between(raw.tokens, 0, 1e12) then
            return nil, "tokens must be an integer from 0 to 1000000000000 in record " .. key .. "."
        end
        tokens = raw.tokens
    end
    for _, field in ipairs({ "activeSeconds", "waitSeconds", "wallSeconds" }) do
        if raw[field] ~= nil and not seconds_ok(raw[field]) then
            return nil, field .. " must be a finite number from 0 to 1e8 in record " .. key .. "."
        end
    end
    if raw.wallSeconds ~= nil
        and (raw.activeSeconds or 0) + (raw.waitSeconds or 0) > raw.wallSeconds + 1e-6 then
        return nil, "Overlapping time in record " .. key .. ": active + wait exceeds wall time."
    end

    local active_intervals, active_err = parse_intervals(raw.activeIntervals, "activeIntervals", key)
    if not active_intervals then return nil, active_err end
    local wait_intervals, wait_err = parse_intervals(raw.waitIntervals, "waitIntervals", key)
    if not wait_intervals then return nil, wait_err end
    if intervals_overlap(active_intervals, wait_intervals) then
        return nil, "Overlapping time intervals in record " .. key .. "."
    end

    local follow_up = nil
    if raw.followUp ~= nil then
        local f = raw.followUp
        if type(f) ~= "table" or not follow_up_set[f.status] then
            return nil, "Invalid followUp in record " .. key .. "."
        end
        if f.windowDays ~= nil then
            if not int_between(f.windowDays, 1, 3650) then
                return nil, "followUp.windowDays must be an integer from 1 to 3650 in record " .. key .. "."
            end
            if (info.window.value ~= nil and f.windowDays ~= info.window.value)
                or (info.window.value == nil and info.window.omitted) then
                return nil, "Incompatible follow-up window in record " .. key .. "."
            end
            info.window.value = f.windowDays
        else
            if info.window.value ~= nil and not info.window.root_set then
                return nil, "Incompatible follow-up window in record " .. key .. "."
            end
            if info.window.value == nil then info.window.omitted = true end
        end
        if f.confirmedDefects ~= nil and not int_between(f.confirmedDefects, 0, 10000) then
            return nil, "confirmedDefects must be an integer from 0 to 10000 in record " .. key .. "."
        end
        if f.status == "closed" and f.confirmedDefects == nil then
            return nil, "Closed follow-up must report confirmedDefects in record " .. key .. "."
        end
        if f.status ~= "closed" and f.confirmedDefects ~= nil then
            return nil, "Unconcluded follow-up cannot report final confirmedDefects in record " .. key .. "."
        end
        follow_up = {
            status = f.status, windowDays = f.windowDays, confirmedDefects = f.confirmedDefects,
        }
    end

    -- Extra fields such as externalRef, url, path or command are never read or copied.
    return {
        taskId = raw.taskId, variantCode = raw.variantCode, replicate = raw.replicate,
        status = raw.status, checks = checks, reviewRounds = review_rounds,
        correctionRounds = correction_rounds, firstPass = raw.firstPass, escalated = raw.escalated,
        tokens = tokens, activeSeconds = raw.activeSeconds, waitSeconds = raw.waitSeconds,
        wallSeconds = raw.wallSeconds, followUp = follow_up,
    }
end

local function validate_pairwise(list, info, variants)
    local report = {
        present = list ~= nil, entries = 0, paired = 0, ties = 0, orderFlipTies = 0, unpaired = 0,
        wins = {},
    }
    for _, code in ipairs(variants) do report.wins[code] = 0 end
    if list == nil then return report end
    if not is_array(list, 0, 8192) then
        return nil, "pairwise must be an array of up to 8192 entries."
    end
    report.entries = #list
    local seen = {}
    local groups = {}
    for index, item in ipairs(list) do
        if type(item) ~= "table" then
            return nil, "Pairwise entry " .. tostring(index) .. " must be an object."
        end
        if type(item.taskId) ~= "string" or not info.task_set[item.taskId] then
            return nil, "Pairwise entry " .. tostring(index) .. " has an unknown taskId."
        end
        if not int_between(item.replicate, 1, info.replicates) then
            return nil, "Pairwise entry " .. tostring(index) .. " has an invalid replicate."
        end
        if type(item.first) ~= "string" or not info.variant_set[item.first] then
            return nil, "Pairwise entry " .. tostring(index) .. " has an unknown first variant."
        end
        if type(item.second) ~= "string" or not info.variant_set[item.second] then
            return nil, "Pairwise entry " .. tostring(index) .. " has an unknown second variant."
        end
        if item.first == item.second then
            return nil, "Pairwise entry " .. tostring(index) .. " compares a variant with itself."
        end
        if not order_set[item.order] then
            return nil, "Pairwise entry " .. tostring(index) .. " has an invalid order."
        end
        if not winner_set[item.winner] then
            return nil, "Pairwise entry " .. tostring(index) .. " has an invalid winner."
        end
        local duplicate_key = item.taskId .. "/" .. tostring(item.replicate) .. "/"
            .. item.first .. "/" .. item.second
        if seen[duplicate_key] then
            return nil, "Duplicate pairwise record " .. duplicate_key .. "."
        end
        seen[duplicate_key] = true
        local low, high = item.first, item.second
        if low > high then low, high = high, low end
        local group_key = item.taskId .. "/" .. tostring(item.replicate) .. "/" .. low .. "/" .. high
        local group = groups[group_key]
        if not group then group = {}; groups[group_key] = group end
        local entry = { first = item.first, second = item.second, winner = item.winner }
        if item.order == "forward" then
            if group.forward ~= nil then
                return nil, "Duplicate pairwise forward entry for " .. group_key .. "."
            end
            group.forward = entry
        else
            if group.swapped ~= nil then
                return nil, "Duplicate pairwise swapped entry for " .. group_key .. "."
            end
            group.swapped = entry
        end
    end
    local function winner_of(entry)
        if entry.winner == "tie" then return nil end
        return if entry.winner == "first" then entry.first else entry.second
    end
    for _, group in pairs(groups) do
        local forward, swapped = group.forward, group.swapped
        if forward and swapped then
            report.paired += 1
            local first_win, second_win = winner_of(forward), winner_of(swapped)
            if first_win == nil and second_win == nil then
                report.ties += 1
            elseif first_win ~= nil and second_win ~= nil and first_win == second_win then
                report.wins[first_win] += 1
            else
                report.orderFlipTies += 1
                report.ties += 1
            end
        else
            if forward then report.unpaired += 1 end
            if swapped then report.unpaired += 1 end
        end
    end
    return report
end

function results.parse_and_compare(raw, expected)
    if type(raw) ~= "string" then return nil, "Results must be JSON text." end
    local ok, root = pcall(json.decode, raw)
    if not ok then return nil, "Results are not valid JSON." end
    if type(root) ~= "table" then return nil, "Results JSON root must be an object." end
    if root.version ~= 1 then return nil, "Unsupported results version." end
    if not workflow.valid_slug(root.experimentId) then
        return nil, "Results experimentId must be a valid slug."
    end
    if not config_id_ok(root.configId) then
        return nil, "Results configId must match cfg-<hex>."
    end
    if expected ~= nil then
        if type(expected) ~= "table" then return nil, "Expected experiment must be an object." end
        if expected.experimentId ~= nil and expected.experimentId ~= root.experimentId then
            return nil, "Results experimentId does not match the current experiment."
        end
        if expected.configId ~= nil and expected.configId ~= root.configId then
            return nil, "Results configId does not match the current experiment."
        end
    end

    local assigned = root.assigned
    if type(assigned) ~= "table" then return nil, "assigned must be an object." end
    if not is_array(assigned.tasks, 1, 256) then
        return nil, "assigned.tasks must contain 1 to 256 task ids."
    end
    local tasks, task_set = {}, {}
    for _, id in ipairs(assigned.tasks) do
        if not workflow.valid_id(id) then
            return nil, "assigned.tasks contains an invalid task id."
        end
        if task_set[id] then return nil, "assigned.tasks must be unique." end
        task_set[id] = true
        tasks[#tasks + 1] = id
    end
    if not is_array(assigned.variants, 2, 16) then
        return nil, "assigned.variants must contain 2 to 16 variant codes."
    end
    local variants, variant_set = {}, {}
    for _, code in ipairs(assigned.variants) do
        if not variant_code_ok(code) then
            return nil, "assigned.variants contains an invalid variant code."
        end
        if variant_set[code] then return nil, "assigned.variants must be unique." end
        variant_set[code] = true
        variants[#variants + 1] = code
    end
    if not int_between(assigned.replicates, 1, 20) then
        return nil, "assigned.replicates must be an integer from 1 to 20."
    end
    if type(root.baselineCode) ~= "string" or not variant_set[root.baselineCode] then
        return nil, "baselineCode must be one of assigned.variants."
    end
    local follow_up_window = root.followUpWindowDays
    if follow_up_window ~= nil and not int_between(follow_up_window, 1, 3650) then
        return nil, "followUpWindowDays must be an integer from 1 to 3650."
    end
    if not is_array(root.records, 0, 4096) then
        return nil, "records must be an array of up to 4096 results."
    end

    local info = {
        task_set = task_set, variant_set = variant_set, replicates = assigned.replicates, seen = {},
        window = { value = follow_up_window, root_set = follow_up_window ~= nil, omitted = false },
    }
    local records_by_variant = {}
    for _, code in ipairs(variants) do records_by_variant[code] = {} end
    for index, raw_record in ipairs(root.records) do
        local record, err = validate_record(raw_record, root, info, index)
        if not record then return nil, err end
        local list = records_by_variant[record.variantCode]
        list[#list + 1] = record
    end
    follow_up_window = info.window.value

    local pairwise, pairwise_err = validate_pairwise(root.pairwise, info, variants)
    if not pairwise then return nil, pairwise_err end

    local variant_summaries = {}
    local assigned_count = #tasks * assigned.replicates
    for _, code in ipairs(variants) do
        local list = records_by_variant[code]
        local counts = { completed = 0, failed = 0, abandoned = 0, excluded = 0, partial = 0 }
        local first_pass_num, first_pass_unknown = 0, 0
        local correction_values, review_values, token_values = {}, {}, {}
        local active_values, wait_values = {}, {}
        local escalated_defined, escalated_true = 0, 0
        local concluded, runs_with_defects, total_defects = 0, 0, 0
        for _, record in ipairs(list) do
            counts[record.status] += 1
            if record.correctionRounds ~= nil then
                correction_values[#correction_values + 1] = record.correctionRounds
            end
            if record.reviewRounds ~= nil then
                review_values[#review_values + 1] = record.reviewRounds
            end
            if record.escalated ~= nil then
                escalated_defined += 1
                if record.escalated == true then escalated_true += 1 end
            end
            if record.activeSeconds ~= nil then
                active_values[#active_values + 1] = record.activeSeconds
            end
            if record.waitSeconds ~= nil then
                wait_values[#wait_values + 1] = record.waitSeconds
            end
            if record.status == "completed" then
                if record.tokens ~= nil then
                    token_values[#token_values + 1] = record.tokens
                end
                if record.firstPass == true then
                    first_pass_num += 1
                elseif record.firstPass == false
                    or (record.checks ~= nil and record.checks.passed == false)
                    or (record.correctionRounds ~= nil and record.correctionRounds > 0) then
                    -- Explicit failure: not counted in the numerator.
                elseif record.checks ~= nil and record.checks.passed == true
                    and record.correctionRounds == 0 then
                    first_pass_num += 1
                else
                    first_pass_unknown += 1
                end
                if record.followUp ~= nil and record.followUp.status == "closed" then
                    concluded += 1
                    local defects = record.followUp.confirmedDefects or 0
                    if defects > 0 then
                        runs_with_defects += 1
                        total_defects += defects
                    end
                end
            end
        end
        local present = #list
        local missing = assigned_count - present
        local non_excluded = assigned_count - counts.excluded
        local correction = results.summary_stats(correction_values)
        correction.denominator, correction.missing = present, present - correction.count
        local review = results.summary_stats(review_values)
        review.denominator, review.missing = present, present - review.count
        local tokens = results.summary_stats(token_values)
        tokens.denominator, tokens.missing = counts.completed, counts.completed - tokens.count
        local active = results.summary_stats(active_values)
        active.denominator, active.missing = present, present - active.count
        local wait = results.summary_stats(wait_values)
        wait.denominator, wait.missing = present, present - wait.count
        local pending = counts.completed - concluded
        local estimate = concluded > 0 and pending == 0 and follow_up_window ~= nil
        variant_summaries[#variant_summaries + 1] = {
            code = code,
            isBaseline = code == root.baselineCode,
            assigned = assigned_count,
            present = present,
            missing = missing,
            completed = counts.completed,
            failed = counts.failed,
            abandoned = counts.abandoned,
            excluded = counts.excluded,
            partial = counts.partial,
            nonExcludedAssigned = non_excluded,
            firstPass = {
                numerator = first_pass_num,
                denominator = non_excluded - first_pass_unknown,
                rate = if first_pass_unknown == 0 and non_excluded - first_pass_unknown > 0
                    then first_pass_num / (non_excluded - first_pass_unknown) else nil,
                missing = missing + first_pass_unknown,
                unknown = first_pass_unknown,
            },
            correctionRounds = correction,
            reviewRounds = review,
            escalations = {
                numerator = escalated_true,
                denominator = escalated_defined,
                missing = present - escalated_defined,
                rate = if escalated_defined > 0 then escalated_true / escalated_defined else nil,
            },
            escapedDefects = {
                windowDays = follow_up_window,
                concluded = concluded,
                pending = pending,
                runsWithDefects = runs_with_defects,
                totalDefects = total_defects,
                rate = if estimate then runs_with_defects / concluded else nil,
                estimateAvailable = estimate,
            },
            tokensPerCompleted = tokens,
            activeSeconds = active,
            waitSeconds = wait,
        }
    end

    local reasons = {}
    for _, variant in ipairs(variant_summaries) do
        if variant.missing > 0 then
            reasons[#reasons + 1] = "Variant " .. variant.code .. " has " .. tostring(variant.missing)
                .. " missing assigned run(s)."
        end
        if variant.partial > 0 then
            reasons[#reasons + 1] = "Variant " .. variant.code .. " has " .. tostring(variant.partial)
                .. " partial run(s)."
        end
        if variant.completed == 0 then
            reasons[#reasons + 1] = "Variant " .. variant.code .. " has no completed runs."
        end
    end
    local uneven = false
    for i = 2, #variant_summaries do
        if variant_summaries[i].nonExcludedAssigned ~= variant_summaries[1].nonExcludedAssigned then
            uneven = true
            break
        end
    end
    if uneven then reasons[#reasons + 1] = "Uneven non-excluded sample counts across variants." end
    local followup_blocked = false
    for _, variant in ipairs(variant_summaries) do
        if not variant.escapedDefects.estimateAvailable then
            followup_blocked = true
            break
        end
    end
    if followup_blocked then
        reasons[#reasons + 1] = "Follow-up observation is not concluded for all completed runs (no escaped-defect estimate)."
    end
    local window_missing = false
    if follow_up_window == nil then
        for _, variant in ipairs(variant_summaries) do
            if variant.escapedDefects.concluded > 0 then
                window_missing = true
                break
            end
        end
    end
    if window_missing then reasons[#reasons + 1] = "No follow-up observation window was declared." end
    local first_pass_missing = false
    for _, variant in ipairs(variant_summaries) do
        if variant.firstPass.unknown > 0 then
            first_pass_missing = true
            break
        end
    end
    if first_pass_missing then
        reasons[#reasons + 1] = "First-pass status is missing on one or more completed runs."
    end
    local tokens_blocked = false
    for _, variant in ipairs(variant_summaries) do
        if variant.tokensPerCompleted.missing > 0 then
            tokens_blocked = true
            break
        end
    end
    if tokens_blocked then reasons[#reasons + 1] = "Token counts are missing on one or more completed runs." end
    if pairwise.ties > 0 or pairwise.orderFlipTies > 0 then
        reasons[#reasons + 1] = "Pairwise comparisons are tied or flipped when order was reversed."
    end
    if pairwise.unpaired > 0 then
        reasons[#reasons + 1] = "Pairwise comparisons have unpaired entries."
    end
    local first_pass_tie = false
    for i = 1, #variant_summaries do
        local a = variant_summaries[i].firstPass
        if a.rate ~= nil then
            for j = i + 1, #variant_summaries do
                local b = variant_summaries[j].firstPass
                if b.rate ~= nil and a.numerator * b.denominator == b.numerator * a.denominator then
                    first_pass_tie = true
                    break
                end
            end
        end
        if first_pass_tie then break end
    end
    if first_pass_tie then reasons[#reasons + 1] = "Variants are tied on first-pass success rate." end

    local status = if #reasons == 0 then "review_ready" else "inconclusive"
    local report = {
        version = 1,
        experimentId = root.experimentId,
        configId = root.configId,
        baselineCode = root.baselineCode,
        assigned = { tasks = tasks, variants = variants, replicates = assigned.replicates },
        followUpWindowDays = follow_up_window,
        recordCount = #root.records,
        variants = variant_summaries,
        pairwise = pairwise,
        conclusion = {
            status = status,
            sharpRanking = status == "review_ready",
            autoPromotion = false,
            reasons = reasons,
            note = "No automatic promotion — human decision required.",
        },
    }
    json.array(report.variants)
    json.array(report.assigned.tasks)
    json.array(report.assigned.variants)
    json.array(report.conclusion.reasons)
    return report, nil
end

local function stats_valid(value)
    return type(value) == "table" and is_integer(value.count) and value.count >= 0
        and (value.count == 0 or (is_number(value.median) and is_number(value.iqr)))
end

function results.report_valid(value)
    if type(value) ~= "table" or value.version ~= 1 then return false end
    if type(value.experimentId) ~= "string" or not config_id_ok(value.configId) then return false end
    if type(value.baselineCode) ~= "string" then return false end
    local assigned = value.assigned
    if type(assigned) ~= "table" or not is_array(assigned.tasks, 1, 256)
        or not is_array(assigned.variants, 2, 16) or not int_between(assigned.replicates, 1, 20) then
        return false
    end
    if not is_array(value.variants, 2, 16) then return false end
    for _, variant in ipairs(value.variants) do
        if type(variant) ~= "table" or type(variant.code) ~= "string" then return false end
        for _, name in ipairs({
            "assigned", "present", "missing", "completed", "failed", "abandoned", "excluded", "partial",
            "nonExcludedAssigned",
        }) do
            if not is_number(variant[name]) or variant[name] < 0 then return false end
        end
        local first_pass = variant.firstPass
        if type(first_pass) ~= "table" or not is_number(first_pass.numerator)
            or not is_number(first_pass.denominator) then
            return false
        end
        if not stats_valid(variant.correctionRounds) or not stats_valid(variant.reviewRounds)
            or not stats_valid(variant.tokensPerCompleted) or not stats_valid(variant.activeSeconds)
            or not stats_valid(variant.waitSeconds) then
            return false
        end
        local escalations = variant.escalations
        if type(escalations) ~= "table" or not is_number(escalations.numerator)
            or not is_number(escalations.denominator) then
            return false
        end
        local escaped = variant.escapedDefects
        if type(escaped) ~= "table" or not is_number(escaped.concluded)
            or type(escaped.estimateAvailable) ~= "boolean" then
            return false
        end
    end
    local pairwise = value.pairwise
    if type(pairwise) ~= "table" or type(pairwise.wins) ~= "table" then return false end
    for _, name in ipairs({ "paired", "ties", "orderFlipTies", "unpaired" }) do
        if not is_number(pairwise[name]) then return false end
    end
    local conclusion = value.conclusion
    if type(conclusion) ~= "table" then return false end
    if conclusion.status ~= "inconclusive" and conclusion.status ~= "review_ready" then return false end
    if type(conclusion.sharpRanking) ~= "boolean" or conclusion.autoPromotion ~= false then return false end
    if not is_array(conclusion.reasons, 0) then return false end
    for _, reason in ipairs(conclusion.reasons) do
        if type(reason) ~= "string" then return false end
    end
    return true
end

-- Keeps JSON array fields encoded as arrays when Tern saves or sends the report.
function results.tag_report(report)
    if type(report) ~= "table" then return report end
    if type(report.variants) == "table" then json.array(report.variants) end
    if type(report.assigned) == "table" then
        if type(report.assigned.tasks) == "table" then json.array(report.assigned.tasks) end
        if type(report.assigned.variants) == "table" then json.array(report.assigned.variants) end
    end
    if type(report.conclusion) == "table" and type(report.conclusion.reasons) == "table" then
        json.array(report.conclusion.reasons)
    end
    return report
end

return results
