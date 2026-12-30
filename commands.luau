local harnesses = require("./harnesses")

-- The part of a skill that says how to start each step. Panoptes rewrites it at every save.
local commands = { first = "<!-- panoptes:commands", last = "<!-- /panoptes:commands -->" }

local intro = commands.first .. [==[: Panoptes rewrites this part at every save. Change the steps, not this text. -->
## Commands

How to start each step that has a `model`. If other text in this file says otherwise, follow this part.

| Step | Harness | Command |
|---|---|---|
]==]

local choice = [==[

**Subagent or tab.** Compare the step's harness with the one you are running in yourself, which your
system prompt names.

- The same one: start the step as a subagent, with your own tool, on the model in its command.
- Another one: open the step in a Tern tab with its command, where the user can follow it.
]==]

local claude_choice = [==[
- Claude Code: always a Tern tab, even from Claude Code, whose subagents can't take an exact model.
]==]

local always_tab = [==[
- A step that starts other steps itself: always a Tern tab, because a subagent may not be able to.

Say which of the two you use before each step. Never start a step as a hidden process, with `-p` or `&`:
the user can't see it there.
]==]

local subagents = {
    omp = [==[

**Subagent in omp.** Use your `task` tool.

- `model`: all that follows `--model` in the command, effort included, such as %s.
  The result names the model that ran: check it. omp accepts only the models that it is set up for, so
  if it refuses this one, use a Tern tab.
- `name`: the step's ID. `agent`: `reviewer` for a `kind: review` step, otherwise leave it out.
- When a link returns to the step, do not start another subagent: write to `agent://<name>`.
]==],
    pi = [==[

**Subagent in Pi.** Use your `subagent` tool. If you do not have it, use a Tern tab.

- `model`: all that follows `--model` in the command, effort included, such as %s.
- `agent`: `reviewer` for a `kind: review` step, otherwise `delegate`. A reviewer can't run commands
  here, so put the diff in its `task`.
- Leave `async` out: with `async: false` Pi stops the step after 30 minutes. The call answers at once
  with an ID. Then call `subagent_wait` with that `id` and `stopOnAttention: false`, and again until it
  brings the report. Do not end your turn before.
- When a link returns to the step, do not start another subagent. Continue the one you have: give
  your message and its last ID to `subagent_resume`. It answers with a new ID: wait for that one in
  the same way. If `subagent_resume` is not in your list of tools, call it from a `codemode` script:
  `return await tools.subagent_resume({ id: "ID", message: "MESSAGE" })`.
]==],
}

-- One wait ends within five minutes: that is as long as omp lets a command run.
local tab = [==[

**Tern tab.** Write the step's brief to a file outside the repository. End it with: "Write your whole
report to REPORT, then stop." Reviewers can't run commands in a tab, so put the diff in their brief.
Then replace the words in capitals and run these from the folder where the step has to work:

```bash
# Once for each run: your Tern session, then a folder for the briefs and reports
tern inspect --json | python3 -c 'import json, os, sys; print(*[s["id"] for s in json.load(sys.stdin)["sessions"] for t in s["tabs"] for b in t["blocks"] if str(b["id"]) == os.environ.get("TERN_PANE")])'
mktemp -d

# Open the step. It prints the number of its block. Without a session number, leave SESSION out
tern new tab SESSION --json --cwd "$PWD" --keep-open -- COMMAND "Read BRIEF and follow it."
tern rename BLOCK STEP

# Wait for the step. This can take five minutes: give the command that long, and repeat it if it is cut off
for i in 1 2 3 4 5 6; do
  tern agents wait BLOCK --timeout 240 >/dev/null || { [ $? = 124 ] && echo "still working"; break; }
  [ -s REPORT ] && { echo "done"; break; }
  echo "no report yet"; sleep 5
done

# When a link returns to the step, use its tab again, with a new brief and a new report file. Then wait
tern send BLOCK paste "Read BRIEF and follow it." && tern send BLOCK keys enter
```

- `done`: read the report.
- `still working`: wait again. After half an hour, see with `tern capture BLOCK --surfaces` if it still
  moves.
- Only `no report yet`, or an error: read the tab with `tern capture BLOCK --surfaces`. It shows what
  went wrong, such as a refused login or a spent quota.
- A question in the tab, such as whether to trust the folder, is for the user, and Tern shows it to
  them. Never answer it yourself: wait again.
- Once no link can lead back to the step, close its tab with `tern close BLOCK`.
]==]

local function quoted(word)
    if not word:find("[^%w_./:@+%-]") then return word end
    return "'" .. word:gsub("'", "'\\''") .. "'"
end

-- A reviewer can only read, and write its report.
local function command(model, reviews)
    local harness = harnesses.of(model)
    if harness == "claude-code" then
        -- Its list of tools runs up to the next flag, so the effort comes last.
        return "env ANTHROPIC_MODEL=" .. quoted(model.selector:match("/(.+)$")) .. " claude --permission-mode "
            .. (if reviews then "dontAsk --allowedTools Read,Grep,Glob,Write" else "auto")
            .. " --effort " .. quoted(model.effort)
    end
    local tools = if not reviews then "" elseif harness == "pi" then "--tools read,grep,find,ls,write "
        else "--no-tools --tools read,grep,glob,write "
    return harness .. " " .. tools .. "--model " .. quoted(model.selector .. ":" .. model.effort)
end

-- Inline code, whatever a model is called.
local function code(text)
    local fence = if text:find("`", 1, true) then "``" else "`"
    return fence .. text .. fence
end

local function parallel_groups_section(graph)
    local lines = { "", "**Parallel groups.**", "" }
    for _, group in ipairs(graph.groups) do
        lines[#lines + 1] = "- Group `" .. group.id .. "`"
            .. (if group.title ~= nil then " (" .. group.title .. ")" else "")
            .. ": entry `" .. group.entry .. "`, join `" .. group.join .. "`."
            .. (if group.onIncompleteTo ~= nil
                then " Incomplete branches go to `" .. group.onIncompleteTo .. "`." else "")
        if type(group.exclusive) == "table" and #group.exclusive > 0 then
            local names = {}
            for _, resource in ipairs(group.exclusive) do names[#names + 1] = "`" .. resource .. "`" end
            lines[#lines + 1] = "  Exclusive resources (serialized): " .. table.concat(names, ", ") .. "."
        end
        lines[#lines + 1] = "  Branches in declared delivery order:"
        for i, branch in ipairs(group.branches) do
            local steps = {}
            for _, sid in ipairs(branch.steps) do steps[#steps + 1] = "`" .. sid .. "`" end
            local parts = {
                tostring(i) .. ". `" .. branch.id .. "` (steps: " .. table.concat(steps, ", ") .. ")",
                "output `" .. branch.output .. "`",
            }
            if branch.writeScope ~= nil then parts[#parts + 1] = "writeScope `" .. branch.writeScope .. "`" end
            if branch.required == false then parts[#parts + 1] = "optional" end
            lines[#lines + 1] = "  " .. table.concat(parts, "; ") .. "."
        end
    end
    lines[#lines + 1] = "- Runner contract: activation happens only through the group entry (never implicit). Start all"
    lines[#lines + 1] = "  branches, wait for every branch, deduplicate repeated branch output, and deliver each branch once"
    lines[#lines + 1] = "  in the declared order above. Never approve synthesis if a required branch fails, is cancelled or"
    lines[#lines + 1] = "  is missing: take onIncompleteTo when set, otherwise stop with an incomplete join. All branches and"
    lines[#lines + 1] = "  the join share one review-round budget (never multiplied per branch). All three harnesses (`omp`,"
    lines[#lines + 1] = "  `pi`, `claude-code`) are supported for every step."
    return table.concat(lines, "\n")
end

local function policy_section(graph)
    local lines = { "", "**Policy.**", "" }
    if graph.maxReviewRounds ~= nil then
        lines[#lines + 1] = "- Shared review limit (`maxReviewRounds`): " .. tostring(graph.maxReviewRounds)
            .. " review rounds across the whole run. A failed review after the limit goes directly to `"
            .. tostring(graph.reviewExhaustedTo) .. "` (`reviewExhaustedTo`)."
    else
        lines[#lines + 1] = "- Shared review limit (`maxReviewRounds`): none."
    end
    if graph.separateFamilies then
        lines[#lines + 1] = "- Family separation (`separateFamilies`): a reviewer from the same model family as any builder on the path is blocked."
    else
        lines[#lines + 1] = "- Family separation (`separateFamilies`): off."
    end
    lines[#lines + 1] = "- Structural exits (`exit`): `approved` allows merging only after a review pass following the last code change; `open` and `blocked` stay unapproved."
    local exits = {}
    for _, step in ipairs(graph.steps) do
        if step.exit ~= nil then exits[#exits + 1] = "`" .. step.id .. "` (" .. step.exit .. ")" end
    end
    if #exits > 0 then lines[#lines + 1] = "  Exits: " .. table.concat(exits, ", ") .. "." end
    if type(graph.groups) == "table" and #graph.groups > 0 then
        lines[#lines + 1] = parallel_groups_section(graph)
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Static checks do not replace verifying the actual HEAD commit before merging."
    lines[#lines + 1] = ""
    return table.concat(lines, "\n")
end

-- The whole part with its marks, or nil when no step has a model.
function commands.section(graph)
    -- One model of each harness in use, as an example.
    local rows, used = {}, {}
    local function add(name, model, reviews)
        local harness = harnesses.of(model)
        used[harness] = used[harness] or code(model.selector .. ":" .. model.effort)
        rows[#rows + 1] = "| " .. name .. " | " .. harnesses.labels[harness] .. " | "
            .. code(command(model, reviews)):gsub("|", "\\|") .. " |\n"
    end
    for _, step in ipairs(graph.steps) do
        if step.model then
            local name, reviews = "`" .. step.id .. "`", step.kind == "review"
            add(name, step.model, reviews)
            if step.model.backup then add(name .. " (backup)", step.model.backup, reviews) end
        end
    end
    if #rows == 0 then return nil end
    return table.concat({
        intro, table.concat(rows), choice, if used["claude-code"] then claude_choice else "", always_tab,
        if used.omp then subagents.omp:format(used.omp) else "",
        if used.pi then subagents.pi:format(used.pi) else "", tab,
        if graph.version == 3 then policy_section(graph) else "", commands.last, "\n",
    })
end

return commands
