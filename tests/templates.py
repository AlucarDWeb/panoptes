"""Starting points for a new workflow, in headless Tern."""

import json
from pathlib import Path

from harness import gone, stored
from p1 import ROOT, check_roles, copy_shots, sandbox, serve, shot_destination, until
from p2 import select, set_model

# Each template: steps, links, and the steps that need a model before saving.
TEMPLATES = {
    "feature": ("build-feature", 6, 8, ["build", "review"]),
    "bug-fix": ("fix-bug", 6, 8, ["fix", "review"]),
    "by-complexity": ("build-by-complexity", 9, 17, ["easy-build", "medium-build", "hard-build", "review", "hard-review"]),
    "research": ("research-question", 4, 3, []),
}


def choose(t, id_):
    t.click(f'[data-pa-template="{id_}"]')
    until(lambda: t.ctl(f'tree [data-pa-template="{id_}"][aria-pressed="true"]')["count"] == 1, f"template {id_}")


def drive(t, work, checkout):
    t.ctl("size 1440 1100 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance dark")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    t.ctl("plugins run plugin.panoptes.open")
    t.fill("path", checkout)
    t.click(".pa-action-choose")
    t.click(".pa-action-new")
    t.expect(".pa-template-strip", "Start from", "Blank", "Feature", "Bug fix", "By complexity", "Research", "Two empty steps.")

    # Switching replaces the steps and the suggested details, never what was typed.
    choose(t, "feature")
    t.expect(".pa-map", "Plan", "Build", "Check", "Review", "Pull request", "Hand-off", "6 steps · 8 links")
    t.expect(".pa-template-strip", "then a pull request", "Choose 2 models")
    assert (t.value("edit-slug"), t.value("workflow-title")) == ("build-feature", "Build a feature")
    captures = [Path(t.ctl("shot template-feature")["png"])]
    choose(t, "research")
    assert (t.value("edit-slug"), t.value("workflow-title")) == ("research-question", "Research a question")
    t.fill("edit-slug", "mine")
    t.fill("workflow-title", "My title")
    choose(t, "bug-fix")
    assert (t.value("edit-slug"), t.value("workflow-title")) == ("mine", "My title")
    assert t.value("edit-description").startswith("Reproduces a bug")
    choose(t, "blank")
    t.expect(".pa-map", "Prepare", "2 steps · 1 link")
    assert (t.value("edit-slug"), t.value("edit-description")) == ("mine", "")

    # Looking at a step keeps the choice open; the first edit closes it, so a switch cannot discard work.
    choose(t, "feature")
    select(t, "step", "review")
    t.expect(".pa-template-strip", "Feature")
    t.fill("step-title", "My review")
    gone(t, ".pa-template-strip")
    t.expect(".pa-map", "My review", "6 steps · 8 links")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Add a model (provider/model) and effort for Build.")
    t.click(".pa-action-cancel-edit")
    print("Tern templates: switching keeps typed details; the first edit locks the choice; missing models are named.")

    # Every template saves once its builders and reviewers have models.
    for id_, (slug, steps, links, needs) in TEMPLATES.items():
        t.click(".pa-action-new")
        choose(t, id_)
        t.expect(".pa-map", f"{steps} steps · {links} links")
        if id_ == "by-complexity":
            captures.append(Path(t.ctl("shot template-by-complexity")["png"]))
        for step in needs:
            select(t, "step", step)
            set_model(t, "fixture/" + step)
            t.fill("effort", "high")
        t.click(".pa-action-preview")
        t.expect(".pa-editor", "Check & save")
        t.click(".pa-action-save")
        t.expect(".pa-notice", "Saved " + slug)
        target = checkout / ".agents" / "skills" / slug / "SKILL.md"
        graph = stored(target)
        assert (len(graph["steps"]), len(graph["edges"])) == (steps, links), graph
        assert graph["separateAuthors"] and "autoMerge" not in graph
        assert {s["id"]: s["model"] for s in graph["steps"] if "model" in s} == {
            step: {"selector": "fixture/" + step, "effort": "high"} for step in needs}
        assert all(s["instructions"] for s in graph["steps"])
        check_roles(target)
    print("Tern templates: all four save as valid workflows with only the chosen models.")

    t.ctl("size 610 980 1")
    t.ctl("appearance light")
    t.click(".pa-action-new")
    choose(t, "feature")
    captures.append(Path(t.ctl("shot template-narrow")["png"]))
    return captures


COMMERCIAL_NAMES = (
    "claude", "gpt", "gemini", "deepseek", "opus", "sonnet", "codex", "openai", "anthropic",
    "llama", "mistral", "grok", "qwen",
)

V3_TEMPLATES = [
    {
        "id": "arena",
        "label": "Arena",
        "slug": "arena-synthesis",
        "title": "Arena synthesis",
        "description": "Runs two isolated candidates against one shared contract, judges them anonymously, synthesizes the chosen work with provenance, and verifies the result independently.",
        "summary": "Two isolated builders implement one contract, a blind judge chooses, synthesis integrates and a fresh reviewer verifies.",
        "steps": [
            ("contract", "Contract", "task", "orchestrator", None),
            ("candidate-a", "Candidate A", "author", "builder", None),
            ("candidate-b", "Candidate B", "author", "builder", None),
            ("judge", "Judge", "review", "reviewer", None),
            ("synthesize", "Synthesize", "author", "builder", None),
            ("verify", "Verify", "review", "reviewer", None),
            ("approved", "Approved", "task", "step", "approved"),
            ("open-pr", "Open PR", "task", "step", "open"),
            ("incomplete", "Incomplete", "task", "step", "blocked"),
        ],
        "edges": [
            ("judge-pass", "judge", "synthesize", "pass", None),
            ("judge-fail", "judge", "open-pr", "fail", None),
            ("synthesize-verify", "synthesize", "verify", "always", None),
            ("verify-pass", "verify", "approved", "pass", None),
            ("verify-fail", "verify", "synthesize", "fail", 1),
            ("verify-exhausted", "verify", "open-pr", "exhausted", None),
        ],
        "group": {
            "id": "candidates", "entry": "contract", "join": "judge", "onIncompleteTo": "incomplete",
            "branches": [
                {"id": "candidate-a", "steps": ["candidate-a"], "output": "arena/candidate-a", "writeScope": "worktrees/candidate-a", "required": True},
                {"id": "candidate-b", "steps": ["candidate-b"], "output": "arena/candidate-b", "writeScope": "worktrees/candidate-b", "required": True},
            ],
        },
        "policy": {"maxReviewRounds": 3, "reviewExhaustedTo": "open-pr"},
        "models": ["candidate-a", "candidate-b", "judge", "synthesize", "verify"],
        "missing": 5,
        "phrases": [
            "evaluation criteria", "in isolation", "blind and anonymously", "explicit provenance",
            "Independently verify", "without approval", "Stop blocked",
        ],
    },
    {
        "id": "adversarial-review",
        "label": "Adversarial Review",
        "slug": "adversarial-review",
        "title": "Adversarial review",
        "description": "Runs two independent read-only audits on the same commit, consolidates findings by root cause, verifies contested claims and returns a final verdict.",
        "summary": "Two independent auditors analyze the same HEAD, consolidate findings, verify contested ones and render a verdict.",
        "steps": [
            ("scope", "Scope", "task", "orchestrator", None),
            ("auditor-a", "Auditor A", "task", "auditor", None),
            ("auditor-b", "Auditor B", "task", "auditor", None),
            ("consolidate", "Consolidate", "task", "coordinator", None),
            ("verify-contested", "Verify contested", "task", "auditor", None),
            ("verdict", "Verdict", "review", "reviewer", None),
            ("approved", "Approved", "task", "step", "approved"),
            ("open-review", "Open review", "task", "step", "open"),
            ("incomplete", "Incomplete", "task", "step", "blocked"),
        ],
        "edges": [
            ("consolidate-verify", "consolidate", "verify-contested", "always", None),
            ("verify-verdict", "verify-contested", "verdict", "always", None),
            ("verdict-pass", "verdict", "approved", "pass", None),
            ("verdict-fail", "verdict", "open-review", "fail", None),
        ],
        "group": {
            "id": "auditors", "entry": "scope", "join": "consolidate", "onIncompleteTo": "incomplete",
            "branches": [
                {"id": "auditor-a", "steps": ["auditor-a"], "output": "review/auditor-a", "required": True},
                {"id": "auditor-b", "steps": ["auditor-b"], "output": "review/auditor-b", "required": True},
            ],
        },
        "policy": {"maxReviewRounds": 3, "reviewExhaustedTo": "open-review"},
        "models": ["auditor-a", "auditor-b", "verdict"],
        "missing": 1,
        "phrases": [
            "exact HEAD commit", "Classify each finding", "reproducible proof", "root cause",
            "contested finding", "Never approve", "without approval", "Stop blocked",
        ],
    },
    {
        "id": "research-council",
        "label": "Research Council",
        "slug": "research-council",
        "title": "Research council",
        "description": "Frames a question, develops two competing hypotheses independently, and synthesizes the evidence with dissents and open questions. Changes no code.",
        "summary": "Two competing research hypotheses with discriminatory evidence, synthesized with dissents. Changes no code.",
        "steps": [
            ("frame", "Frame", "task", "orchestrator", None),
            ("hypothesis-a", "Hypothesis A", "task", "researcher", None),
            ("hypothesis-b", "Hypothesis B", "task", "researcher", None),
            ("synthesize", "Synthesize", "task", "researcher", None),
            ("incomplete", "Incomplete", "task", "step", "blocked"),
        ],
        "edges": [],
        "group": {
            "id": "hypotheses", "entry": "frame", "join": "synthesize", "onIncompleteTo": "incomplete",
            "branches": [
                {"id": "hypothesis-a", "steps": ["hypothesis-a"], "output": "council/hypothesis-a", "required": True},
                {"id": "hypothesis-b", "steps": ["hypothesis-b"], "output": "council/hypothesis-b", "required": True},
            ],
        },
        "policy": None,
        "models": ["hypothesis-a", "hypothesis-b"],
        "missing": 0,
        "phrases": [
            "discriminatory evidence", "falsification checks", "preserving dissents",
            "Read-only: do not edit code", "Stop blocked",
        ],
    },
    {
        "id": "continuous-improvement",
        "label": "Continuous Improvement",
        "slug": "continuous-improvement",
        "title": "Continuous improvement",
        "description": "Collects recurring fixes by root cause, designs a prevention mechanism, tests it against historical cases and packages an unapplied proposal for human approval.",
        "summary": "Collect recurring fixes, design prevention, counterproof it, and propose for human approval. Changes no code.",
        "steps": [
            ("collect", "Collect", "task", "scout", None),
            ("design-prevention", "Design prevention", "task", "researcher", None),
            ("counterproof", "Counterproof", "task", "auditor", None),
            ("proposal", "Proposal", "task", "coordinator", "open"),
            ("deferred", "Deferred", "task", "step", "blocked"),
        ],
        "edges": [
            ("collect-design", "collect", "design-prevention", "always", None),
            ("design-counterproof", "design-prevention", "counterproof", "always", None),
            ("counterproof-pass", "counterproof", "proposal", "pass", None),
            ("counterproof-fail", "counterproof", "design-prevention", "fail", 1),
            ("counterproof-exhausted", "counterproof", "deferred", "exhausted", None),
        ],
        "group": None,
        "policy": None,
        "models": ["design-prevention", "counterproof"],
        "missing": 0,
        "phrases": [
            "recurring fixes", "architectural elimination", "type constraint", "automated check with remedy",
            "behavioral test", "human approval", "Never edit the workflow automatically", "Read-only",
        ],
    },
    {
        "id": "audit",
        "label": "Audit",
        "slug": "disjoint-audit",
        "title": "Disjoint audit",
        "description": "Partitions the codebase into disjoint audit areas, audits them independently and read-only, and consolidates findings with coverage and gaps.",
        "summary": "Split the codebase into disjoint audit areas, audit independently and consolidate findings and gaps. Changes no code.",
        "steps": [
            ("partition", "Partition", "task", "coordinator", None),
            ("area-a", "Area A", "task", "auditor", None),
            ("area-b", "Area B", "task", "auditor", None),
            ("consolidate", "Consolidate", "task", "coordinator", None),
            ("incomplete", "Incomplete", "task", "step", "blocked"),
        ],
        "edges": [],
        "group": {
            "id": "areas", "entry": "partition", "join": "consolidate", "onIncompleteTo": "incomplete",
            "branches": [
                {"id": "area-a", "steps": ["area-a"], "output": "audit/area-a", "required": True},
                {"id": "area-b", "steps": ["area-b"], "output": "audit/area-b", "required": True},
            ],
        },
        "policy": None,
        "models": ["area-a", "area-b"],
        "missing": 0,
        "phrases": [
            "disjoint audit areas", "checked coverage", "explicit gaps",
            "Do not fix code or add tasks", "Never edit code or add tasks", "Read-only",
        ],
    },
]


def step_title(meta, step_id):
    return next(row[1] for row in meta["steps"] if row[0] == step_id)


def check_strip_fits(t, width):
    nodes = t.ctl("tree .pa-template")["nodes"]
    assert len(nodes) == 10, nodes
    for node in nodes:
        x, _, w, h = node["rect"]
        assert w > 0 and h > 0, node
        assert x >= -0.5 and x + w <= width, (node.get("text"), node["rect"])
    strip = t.ctl("tree .pa-template-strip")["nodes"][0]["rect"]
    assert strip[0] >= -0.5 and strip[0] + strip[2] <= width, strip
    return nodes


def a11y_text(t):
    parts = []

    def walk(node):
        for key in ("name", "description", "value"):
            value = node.get(key)
            if isinstance(value, str) and value:
                parts.append(value)
        for child in node.get("children", []):
            walk(child)

    walk(t.ctl("a11y"))
    return "\n".join(parts)


def sim_open(t):
    t.view("simulate")
    t.expect(".pa-sim-panel", "Simulator", "Ready")


def sim_restart(t):
    t.click(".pa-action-sim-restart")
    t.expect(".pa-sim-rule", "Start step")


def sim_group_start(t):
    t.click('[data-pa-sim-action="group_start"]')


def sim_group_join(t):
    t.click('[data-pa-sim-action="group_join"]')


def sim_branch(t, branch_id, status="ok"):
    selector = (
        f'[data-pa-sim-action="branch_complete"][data-pa-branch="{branch_id}"]'
        f'[data-pa-branch-status="{status}"]'
    )
    t.click(selector)
    t.expect(".pa-sim-group", f"{branch_id} · {status}")


def sim_transition(t, index, *needles):
    selector = f'[data-pa-sim-transition="{index}"]'
    t.expect(selector, *needles)
    t.click(selector)


def sim_current(t, title, approved=False):
    text = t.expect(".pa-sim-current", title)
    if approved:
        assert "Not approved" not in text and "Approved" in text, text
    else:
        assert "Not approved" in text, text
    return text


def sim_finished(t, title, approved=False):
    sim_current(t, title, approved=approved)
    t.expect(".pa-sim-stop", "Workflow finished")


def sim_marker(t, step_id):
    until(lambda: t.ctl(f'tree [data-pa-step="{step_id}"].pa-node-sim-current')["count"] == 1,
          f"current simulated step {step_id}")


def simulate_arena(t):
    sim_open(t)
    sim_group_start(t)
    t.expect(".pa-sim-group", "Parallel group candidates", "candidate-a · pending", "candidate-b · pending")
    sim_branch(t, "candidate-a")
    t.expect(".pa-sim-group", "candidate-a · ok", "candidate-b · pending")
    sim_branch(t, "candidate-b")
    sim_group_join(t)
    t.expect(".pa-sim-rule", "Join group candidates", "delivered candidate-a, candidate-b")
    sim_current(t, "Judge")
    sim_transition(t, 1, "Pass", "Synthesize")
    t.expect(".pa-sim-rule", "Pass", "Link judge-pass")
    sim_current(t, "Synthesize")
    sim_transition(t, 1, "Always", "Verify")
    t.expect(".pa-sim-rule", "Always", "Link synthesize-verify")
    sim_current(t, "Verify")
    sim_transition(t, 1, "Pass", "Approved")
    t.expect(".pa-sim-rule", "Pass", "Link verify-pass")
    sim_finished(t, "Approved", approved=True)
    sim_marker(t, "approved")

    sim_restart(t)
    sim_group_start(t)
    sim_branch(t, "candidate-a")
    sim_branch(t, "candidate-b", "missing")
    sim_group_join(t)
    t.expect(".pa-sim-rule", "Join group candidates", "delivered candidate-a", "missing candidate-b")
    sim_finished(t, "Incomplete", approved=False)
    sim_marker(t, "incomplete")
    print("Tern templates: arena positive path and missing-candidate blocked exit verified.")

    t.view("flow")
    select(t, "step", "judge")
    set_model(t, "fixture/candidate-a")
    t.view("simulate")
    t.click(".pa-action-sim-restart")
    t.expect(".pa-sim-current", "Contract")
    sim_group_start(t)
    sim_branch(t, "candidate-a")
    sim_branch(t, "candidate-b")
    sim_group_join(t)
    t.expect(".pa-sim-stop", "Stopped: self-review by fixture/candidate-a")
    sim_current(t, "Judge", approved=False)
    assert t.ctl('tree [data-pa-step="judge"].pa-node-sim-conflict')["count"] == 1
    t.view("flow")
    select(t, "step", "judge")
    set_model(t, "fixture/judge")
    t.expect("#pa-model", "fixture/judge")
    print("Tern templates: arena blocks self-review when the judge shares a candidate model, then restores distinct models.")


def simulate_adversarial_review(t):
    sim_open(t)
    sim_group_start(t)
    t.expect(".pa-sim-group", "Parallel group auditors", "auditor-a · pending", "auditor-b · pending")
    sim_branch(t, "auditor-a")
    sim_branch(t, "auditor-b")
    sim_group_join(t)
    t.expect(".pa-sim-rule", "Join group auditors", "delivered auditor-a, auditor-b")
    sim_current(t, "Consolidate")
    sim_transition(t, 1, "Always", "Verify contested")
    t.expect(".pa-sim-rule", "Always", "Link consolidate-verify")
    sim_current(t, "Verify contested")
    sim_transition(t, 1, "Always", "Verdict")
    t.expect(".pa-sim-rule", "Always", "Link verify-verdict")
    sim_current(t, "Verdict")
    sim_transition(t, 1, "Pass", "Approved")
    t.expect(".pa-sim-rule", "Pass", "Link verdict-pass")
    sim_finished(t, "Approved", approved=True)
    sim_marker(t, "approved")

    sim_restart(t)
    sim_group_start(t)
    sim_branch(t, "auditor-a")
    sim_branch(t, "auditor-b", "failed")
    sim_group_join(t)
    t.expect(".pa-sim-rule", "Join group auditors", "delivered auditor-a", "missing auditor-b")
    sim_finished(t, "Incomplete", approved=False)
    sim_marker(t, "incomplete")

    sim_restart(t)
    sim_group_start(t)
    sim_branch(t, "auditor-a")
    sim_branch(t, "auditor-b")
    sim_group_join(t)
    sim_transition(t, 1, "Always", "Verify contested")
    sim_transition(t, 1, "Always", "Verdict")
    sim_transition(t, 2, "Fail", "Open review")
    t.expect(".pa-sim-rule", "Fail", "Link verdict-fail")
    sim_finished(t, "Open review", approved=False)
    sim_marker(t, "open-review")
    print("Tern templates: adversarial review verdict, failed auditor and failed verdict routes verified.")


def simulate_research_council(t):
    sim_open(t)
    sim_group_start(t)
    t.expect(".pa-sim-group", "Parallel group hypotheses", "hypothesis-a · pending", "hypothesis-b · pending")
    sim_branch(t, "hypothesis-b")
    t.expect(".pa-sim-group", "hypothesis-b · ok", "hypothesis-a · pending", "Arrival order: hypothesis-b")
    sim_branch(t, "hypothesis-a")
    t.expect(".pa-sim-group", "Arrival order: hypothesis-b → hypothesis-a")
    sim_group_join(t)
    t.expect(".pa-sim-rule", "Join group hypotheses", "delivered hypothesis-a, hypothesis-b")
    sim_finished(t, "Synthesize", approved=False)
    sim_marker(t, "synthesize")

    sim_restart(t)
    sim_group_start(t)
    sim_branch(t, "hypothesis-a")
    sim_branch(t, "hypothesis-b", "missing")
    sim_group_join(t)
    t.expect(".pa-sim-rule", "Join group hypotheses", "delivered hypothesis-a", "missing hypothesis-b")
    sim_finished(t, "Incomplete", approved=False)
    sim_marker(t, "incomplete")
    print("Tern templates: research council reversed delivery and missing branch route verified.")


def simulate_continuous_improvement(t):
    sim_open(t)
    sim_transition(t, 1, "Always", "Design prevention")
    t.expect(".pa-sim-rule", "Always", "Link collect-design")
    sim_current(t, "Design prevention")
    sim_transition(t, 1, "Always", "Counterproof")
    t.expect(".pa-sim-rule", "Always", "Link design-counterproof")
    sim_current(t, "Counterproof")
    sim_transition(t, 1, "Pass", "Proposal")
    t.expect(".pa-sim-rule", "Pass", "Link counterproof-pass")
    sim_finished(t, "Proposal", approved=False)
    sim_marker(t, "proposal")

    sim_restart(t)
    sim_transition(t, 1, "Always", "Design prevention")
    sim_transition(t, 1, "Always", "Counterproof")
    sim_transition(t, 2, "Fail", "Design prevention", "0/1 left")
    t.expect(".pa-sim-rule", "Fail", "Link counterproof-fail")
    sim_current(t, "Design prevention")
    sim_transition(t, 1, "Always", "Counterproof")
    sim_transition(t, 2, "Out of tries", "Deferred", "Exhausts → Out of tries")
    t.expect(".pa-sim-rule", "Out of tries", "Link counterproof-exhausted", "Exhausted after 1 round",
             "limit counterproof-fail")
    sim_finished(t, "Deferred", approved=False)
    sim_marker(t, "deferred")
    print("Tern templates: continuous improvement proposal and exhausted counterproof deferred verified.")


def simulate_audit(t):
    sim_open(t)
    sim_group_start(t)
    t.expect(".pa-sim-group", "Parallel group areas", "area-a · pending", "area-b · pending")
    sim_branch(t, "area-a")
    sim_branch(t, "area-b")
    sim_group_join(t)
    t.expect(".pa-sim-rule", "Join group areas", "delivered area-a, area-b")
    sim_finished(t, "Consolidate", approved=False)
    sim_marker(t, "consolidate")

    sim_restart(t)
    sim_group_start(t)
    sim_branch(t, "area-a")
    sim_branch(t, "area-b", "cancelled")
    sim_group_join(t)
    t.expect(".pa-sim-rule", "Join group areas", "delivered area-a", "missing area-b")
    sim_finished(t, "Incomplete", approved=False)
    sim_marker(t, "incomplete")
    print("Tern templates: audit positive consolidation and cancelled area blocked exit verified.")


SIMULATE = {
    "arena": simulate_arena,
    "adversarial-review": simulate_adversarial_review,
    "research-council": simulate_research_council,
    "continuous-improvement": simulate_continuous_improvement,
    "audit": simulate_audit,
}


def verify_saved_graph(graph, meta, target):
    assert graph["version"] == 3, graph
    assert graph["title"] == meta["title"]
    assert graph["entry"] == meta["steps"][0][0]
    assert graph["separateAuthors"] is True
    assert "autoMerge" not in graph
    assert "separateFamilies" not in graph
    if meta["policy"]:
        assert graph["maxReviewRounds"] == meta["policy"]["maxReviewRounds"]
        assert graph["reviewExhaustedTo"] == meta["policy"]["reviewExhaustedTo"]
    else:
        assert "maxReviewRounds" not in graph and "reviewExhaustedTo" not in graph
    assigned = set(meta["models"])
    assert len(graph["steps"]) == len(meta["steps"])
    for row, (sid, title, kind, role, exit_kind) in zip(graph["steps"], meta["steps"]):
        assert (row["id"], row["title"], row["kind"], row["role"]) == (sid, title, kind, role), row
        assert isinstance(row["instructions"], str) and row["instructions"].strip(), row
        assert row.get("exit") == exit_kind, row
        if exit_kind is None:
            assert "exit" not in row, row
        if sid in assigned:
            assert row["model"] == {"selector": "fixture/" + sid, "effort": "high"}, row
        else:
            assert "model" not in row, row
        assert set(row) <= {"id", "title", "kind", "role", "instructions", "exit", "model"}, row
    edges = []
    for edge_id, source, dest, outcome, rounds in meta["edges"]:
        row = {"id": edge_id, "from": source, "to": dest, "outcome": outcome}
        if rounds is not None:
            row["maxRounds"] = rounds
        edges.append(row)
    assert graph["edges"] == edges, graph["edges"]
    if meta["group"]:
        assert graph["groups"] == [meta["group"]], graph.get("groups")
    else:
        assert "groups" not in graph
    if meta["id"] in ("research-council", "continuous-improvement", "audit"):
        assert all(row["kind"] != "author" for row in graph["steps"])
        assert all(row.get("exit") != "approved" for row in graph["steps"])

    text = target.read_text("utf-8")
    assert "<!-- panoptes:commands" in text and "<!-- /panoptes:commands -->" in text
    commands = text.split("<!-- panoptes:commands", 1)[1].split("<!-- /panoptes:commands -->", 1)[0]
    assert "**Policy.**" in commands
    if meta["group"]:
        group = meta["group"]
        assert "**Parallel groups.**" in commands
        assert f"Group `{group['id']}`" in commands
        assert f"entry `{group['entry']}`" in commands and f"join `{group['join']}`" in commands
        assert f"`{group['onIncompleteTo']}`" in commands
        for branch in group["branches"]:
            assert f"output `{branch['output']}`" in commands, branch
    else:
        assert "**Parallel groups.**" not in commands
    if meta["policy"]:
        assert "Shared review limit (`maxReviewRounds`): 3" in commands
        assert f"goes directly to `{meta['policy']['reviewExhaustedTo']}`" in commands
    else:
        assert "Shared review limit (`maxReviewRounds`): none." in commands
    for row in meta["steps"]:
        if row[4]:
            assert f"`{row[0]}` ({row[4]})" in commands, row
    instructions = "\n".join(row["instructions"] for row in graph["steps"]).lower()
    for phrase in meta["phrases"]:
        assert phrase.lower() in instructions, (meta["id"], phrase)
    check_roles(target)

    template_source = (ROOT / "templates.luau").read_text("utf-8").lower()
    block = text.split("```panoptes-workflow\n", 1)[1].split("\n```", 1)[0].lower()
    for name in COMMERCIAL_NAMES:
        assert name not in template_source, (name, template_source)
        assert name not in block, (name, block)
    for sid in meta["models"]:
        assert f"| `{sid}` |" in commands, (meta["id"], sid)
    for line in commands.splitlines():
        if line.startswith("| `"):
            assert "fixture/" in line, line
            for name in COMMERCIAL_NAMES:
                assert name not in line.lower(), (name, line)
    print(f"Tern templates: {meta['id']} saved as v3 and generated policy, commands and instructions verified.")


def verify_reopened(t, meta):
    t.expect(".pa-editor", "Saved", meta["title"])
    t.expect(".pa-map", *[row[1] for row in meta["steps"]])
    t.view("settings")
    t.expect(".pa-settings", "Version 3", "Self-review protection", "Auto-merge pull requests")
    if meta["policy"]:
        target = meta["policy"]["reviewExhaustedTo"]
        t.expect(".pa-review-limit", "Shared review limit", "3 review rounds shared across the run",
                 f"When review limit is reached: {step_title(meta, target)}")
    else:
        t.expect(".pa-review-limit", "Shared review limit", "No limit")
    if meta["group"]:
        group = meta["group"]
        t.expect(".pa-parallel-groups", "Parallel groups", f"Group {group['id']}",
                 f"Entry: {step_title(meta, group['entry'])} ({group['entry']})",
                 f"Join: {step_title(meta, group['join'])} ({group['join']})",
                 f"On incomplete: {step_title(meta, group['onIncompleteTo'])} ({group['onIncompleteTo']})")
        for branch in group["branches"]:
            t.expect(".pa-parallel-groups", f"Branch {branch['id']}", "steps " + ", ".join(branch["steps"]),
                     "output " + branch["output"])
            if "writeScope" in branch:
                t.expect(".pa-parallel-groups", "writeScope " + branch["writeScope"])
    else:
        assert t.ctl("tree .pa-parallel-groups")["count"] == 0
    t.view("flow")


def drive_v3(t, work, checkout):
    captures = []
    labels = ["Blank", "Feature", "Bug fix", "By complexity", "Research", "Arena",
              "Adversarial Review", "Research Council", "Continuous Improvement", "Audit"]
    t.ctl("size 1440 1100 1")
    t.ctl("appearance dark")
    if t.ctl("tree .pa-action-cancel-edit")["count"]:
        t.click(".pa-action-cancel-edit")
    t.click(".pa-action-new")
    t.expect(".pa-template-strip", "Start from", *labels)
    assert t.ctl("tree .pa-template-choices .pa-template")["count"] == 10
    check_strip_fits(t, 1440.5)

    for index, meta in enumerate(V3_TEMPLATES):
        if index > 0:
            t.click(".pa-action-new")
        choose(t, meta["id"])
        t.expect(".pa-template-strip", meta["summary"])
        if meta["missing"]:
            count = "1 model" if meta["missing"] == 1 else f"{meta['missing']} models"
            t.expect(".pa-template-strip", f"Choose {count} in Models before saving.")
        else:
            strip = t.expect(".pa-template-strip", meta["summary"])
            assert "Choose" not in strip, strip
        assert (t.value("edit-slug"), t.value("workflow-title"), t.value("edit-description")) == (
            meta["slug"], meta["title"], meta["description"])
        links_word = "link" if len(meta["edges"]) == 1 else "links"
        t.expect(".pa-map", f"{len(meta['steps'])} steps · {len(meta['edges'])} {links_word}")

        t.view("models")
        models_text = t.expect(".pa-models", "No model — click to choose")
        expected_unset = sum(1 for row in meta["steps"] if row[3] != "step")
        unset = t.ctl("tree .pa-model-unset")["count"]
        assert unset == expected_unset, (meta["id"], unset, expected_unset)
        assert t.ctl("tree .pa-models .pa-model-selector")["count"] == 0, meta["id"]
        for name in COMMERCIAL_NAMES:
            assert name not in models_text.lower(), (meta["id"], name)
        t.view("flow")

        for sid in meta["models"]:
            select(t, "step", sid)
            set_model(t, "fixture/" + sid)
            t.fill("effort", "high")

        SIMULATE[meta["id"]](t)

        t.view("flow")
        t.click(".pa-action-preview")
        t.expect(".pa-editor", "Check & save")
        needles = ['"version": 3']
        if meta["policy"]:
            needles += [f'"maxReviewRounds": {meta["policy"]["maxReviewRounds"]}',
                        f'"reviewExhaustedTo": "{meta["policy"]["reviewExhaustedTo"]}"']
        if meta["group"]:
            group = meta["group"]
            needles += [f'"id": "{group["id"]}"', f'"entry": "{group["entry"]}"',
                        f'"join": "{group["join"]}"', f'"onIncompleteTo": "{group["onIncompleteTo"]}"']
        needles += [f'"exit": "{row[4]}"' for row in meta["steps"] if row[4]]
        preview_text = a11y_text(t)
        missing = [needle for needle in needles if needle not in preview_text]
        assert not missing, (meta["id"], missing)

        t.click(".pa-action-save")
        t.expect(".pa-notice", "Saved " + meta["slug"])
        t.expect(".pa-editor", "Saved")
        target = checkout / ".agents" / "skills" / meta["slug"] / "SKILL.md"
        saved = stored(target)
        verify_saved_graph(saved, meta, target)
        t.open_skill(meta["slug"])
        verify_reopened(t, meta)
        assert stored(target) == saved
        captures.append(Path(t.ctl("shot template-" + meta["id"])["png"]))

    t.ctl("size 610 980 1")
    t.ctl("appearance light")
    t.click(".pa-action-new")
    choose(t, "arena")
    t.expect(".pa-template-strip", "Start from", *labels, "Choose 5 models in Models before saving.")
    nodes = check_strip_fits(t, 610.5)
    assert len({round(node["rect"][1]) for node in nodes}) >= 2, "template buttons must wrap on a narrow screen"
    captures.append(Path(t.ctl("shot template-v3-narrow")["png"]))
    print("Tern templates: all five v3 templates verified end to end; ten-template strip wraps at 1440px and 610px.")
    return captures


def main():
    shots = shot_destination(__doc__)
    with sandbox() as (work, checkout, env):
        with serve(work, checkout, env) as t:
            captures = drive(t, work, checkout)
            captures.extend(drive_v3(t, work, checkout))
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
