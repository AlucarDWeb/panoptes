-- The programs that can run a step. omp is the default, so a file never names it.
local harnesses = {
    order = { "omp", "pi", "claude-code" },
    labels = { omp = "omp", pi = "Pi", ["claude-code"] = "Claude Code" },
}

function harnesses.of(model)
    return if model and model.harness then model.harness else "omp"
end

-- What a file keeps for a choice; nil for omp.
function harnesses.stored(id)
    return if id ~= "omp" and harnesses.labels[id] then id else nil
end

return harnesses
