"""Exercise the Panoptes interactive workflow simulator in isolated headless Tern."""

import json
from pathlib import Path
import subprocess

from p1 import copy_shots, sandbox, serve, shot_destination, until
from p2 import fixture as self_review_fixture

SLUG_INTERACTIVE = "sim-interactive"
SLUG_LOOP = "sim-loop"
SLUG_F1 = "sim-f1"
SLUG_SELF_REVIEW = "sim-self-review"
SLUG_MISSING_GRADE = "sim-missing-grade"
SLUG_JUMP = "sim-jump"
SLUG_LEGACY = "sim-legacy"
SLUG_BACKUP_REVIEW = "sim-backup-review"
BRANCH = "feature/sim-audit"


def step(id_, title, kind="task", model=None, backup=None, grade=None):
    row = {"id": id_, "title": title, "kind": kind}
    if model:
        row["model"] = {"selector": model, "effort": "medium"}
        if backup:
            row["model"]["backup"] = {"selector": backup, "effort": "high"}
    if grade:
        row["grade"] = grade
    return row


def edge(id_, source, target, outcome="always", **extra):
    return {"id": id_, "from": source, "to": target, "outcome": outcome, **extra}


def graph(title, steps, edges, entry=None):
    return {
        "version": 2, "title": title, "entry": entry or steps[0]["id"],
        "separateAuthors": True, "steps": steps, "edges": edges,
    }


def interactive_graph():
    return graph("Interactive review", [
        step("build", "Build change", "author", "fixture/author-a", "fixture/author-backup", grade="easy"),
        step("check", "Check result"),
        step("fix", "Fix result"),
        step("review", "Review change", "review", "fixture/reviewer-a", "fixture/reviewer-b"),
        step("publish", "Publish change"),
    ], [
        edge("build-check", "build", "check"),
        edge("check-pass", "check", "review", "pass"),
        edge("check-fail", "check", "fix", "fail", maxRounds=2),
        edge("check-exhausted", "check", "publish", "exhausted"),
        edge("fix-check", "fix", "check"),
        edge("review-publish", "review", "publish"),
    ])


def loop_graph():
    return graph("Unlimited loop", [
        step("build", "Build loop", "author", "fixture/loop-author"),
        step("check", "Loop check"),
        step("rework", "Loop rework"),
        step("done", "Loop done"),
    ], [
        edge("build-check", "build", "check"),
        edge("check-pass", "check", "done", "pass"),
        edge("check-fail", "check", "rework", "fail", maxRounds="unlimited"),
        edge("rework-check", "rework", "check"),
    ])


def f1_graph():
    return graph("Escalation flow", [
        step("easy-build", "Easy build", "author", "fixture/easy-author", grade="easy"),
        step("easy-review", "Easy review", "review", "fixture/easy-reviewer"),
        step("easy-fix", "Easy fix"),
        step("gate", "Gate"),
        step("medium-build", "Medium build", "author", "fixture/medium-author", grade="medium"),
        step("medium-review", "Medium review", "review", "fixture/medium-reviewer"),
        step("medium-fix", "Medium fix"),
        step("open-pr", "Open pull request"),
        step("done", "Done"),
    ], [
        edge("easy-build-review", "easy-build", "easy-review"),
        edge("easy-review-pass", "easy-review", "done", "pass"),
        edge("easy-review-fail", "easy-review", "easy-fix", "fail", maxRounds=2),
        edge("easy-review-exhausted", "easy-review", "open-pr", "exhausted"),
        edge("easy-fix-gate", "easy-fix", "gate"),
        edge("gate-pass", "gate", "easy-review", "pass"),
        edge("gate-fail", "gate", "easy-fix", "fail", maxRounds=1),
        edge("gate-exhausted", "gate", "medium-build", "exhausted"),
        edge("medium-build-review", "medium-build", "medium-review"),
        edge("medium-review-pass", "medium-review", "done", "pass"),
        edge("medium-review-fail", "medium-review", "medium-fix", "fail", maxRounds=1),
        edge("medium-review-exhausted", "medium-review", "open-pr", "exhausted"),
        edge("medium-fix-review", "medium-fix", "medium-review"),
    ])


def missing_grade_graph():
    return graph("Missing hard route", [
        step("plan", "Plan"),
        step("easy", "Easy done"),
        step("medium", "Medium done"),
    ], [
        edge("p-e", "plan", "easy", "always", grade="easy"),
        edge("p-m", "plan", "medium", "always", grade="medium"),
    ])


def jumped_graph():
    return graph("Jumped complexity", [
        step("plan", "Plan"),
        step("mid", "Medium path"),
        step("high", "Hard path"),
    ], [
        edge("p-m", "plan", "mid", grade="medium"),
        edge("p-h", "plan", "high", grade="hard"),
    ])


def legacy_graph():
    return graph("Legacy model route", [
        step("plan", "Choose route"),
        step("decision", "Legacy decision"),
    ], [
        edge("legacy-with", "plan", "decision", when="with", author="fixture/special-model"),
        edge("legacy-without", "plan", "decision", when="without", author="fixture/special-model"),
    ])


def backup_self_review_graph():
    return graph("Backup self review", [
        step("build", "Backup build", "author", "fixture/author-primary", backup="fixture/author-backup"),
        step("review", "Backup review", "review", "fixture/author-backup"),
    ], [
        edge("b-r", "build", "review"),
    ])


def write_skill(checkout, slug, graph_dict):
    path = checkout / ".agents" / "skills" / slug / "SKILL.md"
    path.parent.mkdir(parents=True, exist_ok=True)
    text = (
        f"---\nname: {slug}\ndescription: Synthetic workflow\n---\n\n"
        f"```panoptes-workflow\n{json.dumps(graph_dict, indent=2, sort_keys=True)}\n```\n"
    )
    path.write_text(text, encoding="utf-8")
    return path


def git(cwd, env, *args):
    return subprocess.check_output(["git", *args], cwd=cwd, env=env, text=True).strip()


def setup_repo(checkout, env):
    git(checkout, env, "config", "user.name", "Panoptes Test")
    git(checkout, env, "config", "user.email", "panoptes@example.invalid")
    paths = {
        SLUG_INTERACTIVE: write_skill(checkout, SLUG_INTERACTIVE, interactive_graph()),
        SLUG_LOOP: write_skill(checkout, SLUG_LOOP, loop_graph()),
        SLUG_F1: write_skill(checkout, SLUG_F1, f1_graph()),
        SLUG_SELF_REVIEW: write_skill(checkout, SLUG_SELF_REVIEW, self_review_fixture()),
        SLUG_MISSING_GRADE: write_skill(checkout, SLUG_MISSING_GRADE, missing_grade_graph()),
        SLUG_JUMP: write_skill(checkout, SLUG_JUMP, jumped_graph()),
        SLUG_LEGACY: write_skill(checkout, SLUG_LEGACY, legacy_graph()),
        SLUG_BACKUP_REVIEW: write_skill(checkout, SLUG_BACKUP_REVIEW, backup_self_review_graph()),
    }
    git(checkout, env, "add", ".")
    git(checkout, env, "commit", "-q", "-m", "Main simulation workflows")
    main_branch = git(checkout, env, "branch", "--show-current")
    main_head = git(checkout, env, "rev-parse", "HEAD")
    main_bytes = {slug: path.read_bytes() for slug, path in paths.items()}

    git(checkout, env, "checkout", "-q", "-b", BRANCH)
    branch_graph = interactive_graph()
    branch_graph["title"] = "Branch simulation policy"
    write_skill(checkout, SLUG_INTERACTIVE, branch_graph)
    git(checkout, env, "add", ".")
    git(checkout, env, "commit", "-q", "-m", "Branch simulation policy")
    branch_oid = git(checkout, env, "rev-parse", "HEAD")
    git(checkout, env, "checkout", "-q", main_branch)
    return {
        "main_branch": main_branch,
        "main_head": main_head,
        "main_bytes": main_bytes,
        "branch_oid": branch_oid,
    }


def open_source(t, key):
    t.click(".pa-source-picker")
    t.expect(".pa-source-popover", "Worktrees", "Local branches · Read only")
    t.click(f'[data-pa-source="{key}"]')


def open_saved(t, slug, *needles):
    t.settle()
    t.open_skill(slug)
    t.expect(".pa-editor", "Saved", *needles)


def start_simulate(t):
    t.view("simulate")
    t.expect(".pa-sim-panel", "Simulator")


def step_sim(t, index, *needles):
    t.click(f'[data-pa-sim-transition="{index}"]')
    if needles:
        t.expect(".pa-sim-current", *needles)


def sim_rule(t, *needles):
    return t.expect(".pa-sim-rule", *needles)


def menu_choice(t, button, label):
    t.click(f"#pa-{button}")
    selector = '[role="menuitem"]'
    t.expect(selector, label)
    rows = t.ctl("tree " + selector)["nodes"]
    start = next(i for i, row in enumerate(rows) if row.get("focused"))
    finish = next(i for i, row in enumerate(rows) if row["text"] == label)
    for _ in range(abs(finish - start)):
        t.ctl("key " + ("ArrowDown" if finish > start else "ArrowUp"))
    t.ctl("key Enter")


def menu_choice_keyboard(t, selector, label):
    t.ctl("a11y scroll-into-view " + json.dumps(selector))
    t.ctl("a11y focus " + json.dumps(selector))
    t.ctl("key Enter")
    menu = '[role="menuitem"]'
    t.expect(menu, label)
    rows = t.ctl("tree " + menu)["nodes"]
    start = next(i for i, row in enumerate(rows) if row.get("focused"))
    finish = next(i for i, row in enumerate(rows) if row["text"] == label)
    for _ in range(abs(finish - start)):
        t.ctl("key " + ("ArrowDown" if finish > start else "ArrowUp"))
    t.ctl("key Enter")


def trigger_sim_step(t, index, *needles):
    selector = f'[data-pa-sim-transition="{index}"]'
    t.ctl("a11y scroll-into-view " + json.dumps(selector))
    t.ctl("a11y focus " + json.dumps(selector))
    t.ctl("key Enter")
    t.expect(".pa-sim-current", *needles)


def add_unload_probe(work):
    with (work / "package" / "host.luau").open("a", encoding="utf-8") as host:
        host.write(f"""
tern.on("unload", function()
    tern.process.run({{ "sh", "-c", "echo x >> '{work / "unloads.log"}'" }}, {{}}, function() end)
end)
""")


def verify_interactive(t, info):
    open_saved(t, SLUG_INTERACTIVE, "Interactive review")
    t.click(".pa-action-edit")
    t.expect(".pa-stage", "Editing")
    start_simulate(t)
    t.expect(".pa-sim-panel", "Ready", "Build change", "Builder", "fixture/author-a", "Easy", "Start step")
    t.expect(".pa-sim-authors", "author-a")
    t.expect(".pa-sim-rounds", "check-fail", "2/2 left (0 used)")
    t.expect(".pa-sim-trace", "#1", "Build change", "Start step")
    t.expect('[data-pa-step="build"]', "Current")
    t.expect('[data-pa-step="build"].pa-node-sim-current', "Build change")
    t.expect('[data-pa-step="build"].pa-node-sim-path', "Build change")
    assert t.ctl("tree .pa-flow-focus")["count"] == 0

    # Entry backup toggle and hypothetical marker.
    t.expect("#pa-sim-start-backup", "Start on backup: Off")
    t.click("#pa-sim-start-backup")
    t.expect("#pa-sim-start-backup", "Start on backup: On")
    t.expect(".pa-sim-current", "fixture/author-backup", "Backup", "Hypothetical")
    t.expect(".pa-sim-authors", "author-backup")
    t.expect(".pa-sim-rule", "Start step", "Backup model", "Hypothetical")
    t.expect('[data-pa-step="build"] .pa-node-pill-sim-backup', "Backup")
    t.click("#pa-sim-start-backup")
    t.expect("#pa-sim-start-backup", "Start on backup: Off")
    t.expect(".pa-sim-current", "fixture/author-a")

    # Complexity menu.
    menu_choice(t, "sim-grade", "Medium")
    t.expect("#pa-sim-grade", "Medium")
    t.expect(".pa-sim-current", "Medium", "Complexity")

    step_sim(t, 1, "Check result", "Step", "Runner")
    t.expect(".pa-sim-rule", "Always", "build-check")
    t.expect(".pa-sim-authors", "author-a")
    t.expect(".pa-sim-trace", "#2", "Check result")
    t.expect('[data-pa-step="check"].pa-node-sim-current', "Check result")
    t.expect('[data-pa-step="build"].pa-node-sim-path', "Build change")
    assert t.ctl("tree .pa-flow-focus")["count"] == 1

    # Next transition labels: role, target model, backups, retry counts.
    t.expect('[data-pa-sim-transition="1"]', "Pass", "Review change", "Reviewer", "fixture/reviewer-a")
    t.expect('[data-pa-sim-transition="2"]', "Pass", "Review change", "Reviewer", "fixture/reviewer-b", "Hypothetical", "Backup")
    t.expect('[data-pa-sim-transition="3"]', "Fail", "Fix result", "Step", "1/2 left")

    step_sim(t, 3, "Fix result", "Step", "Runner")
    sim_rule(t, "Fail", "check-fail")
    t.expect(".pa-sim-rounds", "check-fail", "1/2 left (1 used)")
    t.expect(".pa-sim-trace", "#3", "Fix result")

    step_sim(t, 1, "Check result")
    t.expect(".pa-sim-rounds", "check-fail", "1/2 left (1 used)")

    # Backup branch reaches the reviewer step with backup/hypothetical markers.
    step_sim(t, 2, "Review change", "Reviewer", "fixture/reviewer-b", "Backup", "Hypothetical")
    sim_rule(t, "Pass", "check-pass", "Backup model", "Hypothetical")
    t.expect('[data-pa-step="review"].pa-node-sim-current', "Review change")
    t.expect('[data-pa-step="review"] .pa-node-pill-sim-current', "Current")
    t.expect('[data-pa-step="review"] .pa-node-pill-sim-backup', "Backup")
    t.expect(".pa-sim-trace", "#5", "Review change", "Backup")

    # Back and Restart preserve the chosen complexity.
    t.click(".pa-action-sim-back")
    t.expect(".pa-sim-current", "Check result")
    t.click(".pa-action-sim-restart")
    t.expect(".pa-sim-current", "Build change", "Medium")
    t.expect(".pa-sim-rule", "Start step")
    t.expect(".pa-sim-trace", "#1", "Start step")
    assert "#2" not in "\n".join(n.get("text", "") for n in t.ctl("tree .pa-sim-trace, .pa-sim-trace *")["nodes"])
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")

    # Unlimited loop pauses on a repeated state instead of looping forever.
    open_saved(t, SLUG_LOOP, "Unlimited loop")
    t.click(".pa-action-edit")
    start_simulate(t)
    t.expect(".pa-sim-current", "Build loop")
    t.expect(".pa-sim-rounds", "No retry limits")
    step_sim(t, 1, "Loop check")
    t.expect('[data-pa-sim-transition="2"]', "Fail", "Loop rework", "Until it passes")
    step_sim(t, 2, "Loop rework", "Step")
    sim_rule(t, "Fail", "check-fail")
    step_sim(t, 1, "Loop check")
    t.expect(".pa-sim-stop", "Paused: state repeated (no automatic loop)")
    sim_rule(t, "Repeats state")
    t.expect(".pa-sim-trace", "#1", "#2", "#3", "#4")
    t.expect('[data-pa-sim-transition="2"]', "Repeats state")
    t.ctl("wait 400")
    trace = "\n".join(n.get("text", "") for n in t.ctl("tree .pa-sim-trace, .pa-sim-trace *")["nodes"])
    assert "#5" not in trace, trace
    t.click(".pa-action-sim-back")
    t.expect(".pa-sim-current", "Loop rework")
    t.click(".pa-action-sim-back")
    t.expect(".pa-sim-current", "Loop check")
    t.click(".pa-action-sim-restart")
    t.expect(".pa-sim-current", "Build loop")
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    print("Tern P2 simulate: interactive stepping, complexity, entry backup, backup branch, retries, Back, Restart, and repetition pause verified.")


def verify_keyboard(t, info):
    open_saved(t, SLUG_INTERACTIVE, "Interactive review")
    start_simulate(t)
    t.expect(".pa-sim-current", "Build change", "Easy")

    menu_choice_keyboard(t, "#pa-sim-grade", "Medium")
    t.expect("#pa-sim-grade", "Medium")
    t.expect(".pa-sim-current", "Medium")

    trigger_sim_step(t, 1, "Check result")
    trigger_sim_step(t, 1, "Review change", "Reviewer")
    selector = ".pa-action-sim-back"
    t.ctl("a11y scroll-into-view " + json.dumps(selector))
    t.ctl("a11y focus " + json.dumps(selector))
    t.ctl("key Enter")
    t.expect(".pa-sim-current", "Check result")
    selector = ".pa-action-sim-restart"
    t.ctl("a11y scroll-into-view " + json.dumps(selector))
    t.ctl("a11y focus " + json.dumps(selector))
    t.ctl("key Enter")
    t.expect(".pa-sim-current", "Build change")
    t.expect(".pa-sim-trace", "#1", "Start step")
    selector = ".pa-action-sim-exit"
    t.ctl("a11y scroll-into-view " + json.dumps(selector))
    t.ctl("a11y focus " + json.dumps(selector))
    t.ctl("key Enter")
    t.expect('[data-pa-view="flow"][aria-selected="true"]', "Flow")
    assert t.ctl("tree .pa-sim-panel")["count"] == 0
    assert info["main_bytes"][SLUG_INTERACTIVE] == (Path(info["checkout"]) / ".agents/skills" / SLUG_INTERACTIVE / "SKILL.md").read_bytes()
    print("Tern P2 simulate: keyboard-only complexity menu, stepping, Back, Restart, and Exit verified.")


def verify_stale_and_exit(t, info):
    target = Path(info["checkout"]) / ".agents/skills" / SLUG_INTERACTIVE / "SKILL.md"
    original = info["main_bytes"][SLUG_INTERACTIVE]
    open_saved(t, SLUG_INTERACTIVE, "Interactive review")
    t.click(".pa-action-edit")
    start_simulate(t)
    step_sim(t, 1, "Check result")
    t.view("flow")
    t.click('[data-pa-step="check"]')
    t.expect(".pa-inspector", "Step", "Check result")
    t.fill("step-title", "Check updated")
    t.expect(".pa-map", "Check updated")
    start_simulate(t)
    t.expect(".pa-sim-stale", "Graph changed — previous simulation is out of date. Restart to simulate the updated draft.")
    t.expect(".pa-sim-mode", "Stale")
    assert t.ctl("tree .pa-sim-stale")["count"] == 1
    transitions = t.ctl("tree [data-pa-sim-transition]")["count"]
    assert transitions > 0, "Stale simulation should still show the previous transitions"
    assert t.ctl("tree [data-pa-sim-transition][disabled]")["count"] == transitions
    assert t.ctl("tree .pa-action-sim-back[disabled]")["count"] == 1
    t.click(".pa-action-sim-restart")
    until(lambda: t.ctl("tree .pa-sim-stale")["count"] == 0, "stale banner cleared on restart")
    t.expect(".pa-sim-current", "Build change")
    t.expect(".pa-sim-trace", "#1")
    step_sim(t, 1, "Check updated")
    t.click(".pa-action-sim-exit")
    t.expect('[data-pa-view="flow"][aria-selected="true"]', "Flow")
    t.expect(".pa-stage", "Editing")
    t.expect(".pa-map", "Check updated")
    assert target.read_bytes() == original, "Exiting simulation must leave the file untouched"
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    print("Tern P2 simulate: draft edit marks the simulation stale, Restart refreshes it, and Exit keeps the draft untouched on disk.")


def verify_invalid(t, info):
    target = Path(info["checkout"]) / ".agents/skills" / SLUG_SELF_REVIEW / "SKILL.md"
    original = target.read_bytes()
    open_saved(t, SLUG_SELF_REVIEW, "Synthetic review policy")
    t.click(".pa-action-edit")
    start_simulate(t)
    t.expect(".pa-sim-issue", "Self-review", "fixture/sol")
    t.expect(".pa-sim-mode", "Invalid")
    t.expect(".pa-sim-witness", "Sol takes over", "Sol reviews")
    assert t.ctl("tree .pa-node-sim-path")["count"] >= 2
    assert t.ctl("tree .pa-flow-focus")["count"] == 1
    t.click(".pa-action-sim-witness")
    t.expect(".pa-sim-stop", "Stopped: self-review by fixture/sol")
    t.expect('[data-pa-step="sol"].pa-node-sim-conflict', "Sol reviews")
    t.expect(".pa-sim-current", "Sol reviews", "Reviewer", "fixture/sol")
    t.click(".pa-action-sim-exit")
    t.expect('[data-pa-view="flow"][aria-selected="true"]', "Flow")
    assert target.read_bytes() == original
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")

    # Missing complexity witness replay.
    missing_target = Path(info["checkout"]) / ".agents/skills" / SLUG_MISSING_GRADE / "SKILL.md"
    missing_bytes = missing_target.read_bytes()
    open_saved(t, SLUG_MISSING_GRADE, "Missing hard route")
    t.click(".pa-action-edit")
    start_simulate(t)
    t.expect(".pa-sim-issue", "From Plan, add a link for hard complexity.")
    t.expect(".pa-sim-witness", "Plan", "Missing Hard complexity")
    t.click(".pa-action-sim-witness")
    t.expect(".pa-sim-stop", "Stopped: From Plan, add a link for hard complexity.")
    t.expect('[data-pa-step="plan"].pa-node-sim-conflict', "Plan")
    assert missing_target.read_bytes() == missing_bytes
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")

    # Structural draft error: a Builder without a model.
    interactive_path = Path(info["checkout"]) / ".agents/skills" / SLUG_INTERACTIVE / "SKILL.md"
    interactive_bytes = info["main_bytes"][SLUG_INTERACTIVE]
    open_saved(t, SLUG_INTERACTIVE, "Interactive review")
    t.click(".pa-action-edit")
    t.click('[data-pa-step="check"]')
    t.expect(".pa-inspector", "Step", "Check result")
    menu_choice(t, "role", "Builder")
    t.expect(".pa-inspector", "Builder")
    start_simulate(t)
    t.expect(".pa-sim-issue", "Add a model (provider/model) and effort for Check result.")
    t.expect(".pa-sim-mode", "Invalid")
    assert t.ctl("tree .pa-sim-current")["count"] == 0
    t.click(".pa-action-sim-exit")
    t.expect('[data-pa-view="flow"][aria-selected="true"]', "Flow")
    t.expect(".pa-stage", "Editing")
    t.expect(".pa-map", "Builder")
    assert interactive_path.read_bytes() == interactive_bytes
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    print("Tern P2 simulate: self-review and missing-grade witnesses replay to conflict states; structural errors stay clean and preserve the draft.")


def verify_saved_and_branch(t, info):
    target = Path(info["checkout"]) / ".agents/skills" / SLUG_INTERACTIVE / "SKILL.md"
    original = info["main_bytes"][SLUG_INTERACTIVE]
    open_saved(t, SLUG_INTERACTIVE, "Interactive review")
    start_simulate(t)
    t.expect(".pa-sim-mode", "Read only")
    assert t.ctl("tree .pa-sim-panel .pa-action-edit")["count"] == 0
    assert t.ctl("tree .pa-action-save")["count"] == 0
    step_sim(t, 1, "Check result")
    t.click(".pa-action-sim-back")
    t.expect(".pa-sim-current", "Build change")
    t.click(".pa-action-sim-restart")
    t.expect(".pa-sim-trace", "#1", "Start step")
    assert target.read_bytes() == original
    t.click(".pa-action-sim-exit")
    t.expect('[data-pa-view="flow"][aria-selected="true"]', "Flow")

    # Read-only local branch snapshot.
    open_source(t, BRANCH)
    sha = info["branch_oid"][:7]
    t.expect(".pa-snapshot-banner", f"Read only · {BRANCH} · {sha}")
    t.open_skill(SLUG_INTERACTIVE)
    t.expect(".pa-editor", "Read only", "Branch simulation policy")
    start_simulate(t)
    t.expect(".pa-sim-mode", "Read only")
    t.expect(".pa-sim-current", "Build change")
    assert t.ctl("tree .pa-action-edit")["count"] == 0
    assert t.ctl("tree .pa-action-new")["count"] == 0
    assert t.ctl("tree .pa-action-convert")["count"] == 0
    assert t.ctl("tree .pa-action-save")["count"] == 0
    step_sim(t, 1, "Check result")
    t.click(".pa-action-sim-back")
    t.expect(".pa-sim-current", "Build change")
    t.click(".pa-action-sim-restart")
    t.expect(".pa-sim-trace", "#1", "Start step")
    assert target.read_bytes() == original
    assert git(info["checkout"], info["env"], "rev-parse", "HEAD") == info["main_head"]
    t.click(".pa-action-sim-exit")
    open_source(t, str(info["checkout"]))
    t.expect(".pa-source-picker", info["main_branch"])
    assert target.read_bytes() == original
    print("Tern P2 simulate: saved workflows and read-only branch snapshots simulate forward, back and restart with no writes.")


def verify_narrow(t, info):
    open_saved(t, SLUG_INTERACTIVE, "Interactive review")
    start_simulate(t)
    step_sim(t, 1, "Check result")
    t.ctl("size 610 980 1")
    t.ctl("wait 200")
    map_rect = t.rect(".pa-map")
    panel_rect = t.rect(".pa-sim-panel")
    assert map_rect[1] + map_rect[3] <= panel_rect[1] + 0.5, f"Simulator did not stack below the flowchart: {map_rect} {panel_rect}"
    for name, rect in (("map", map_rect), ("panel", panel_rect)):
        assert rect[0] >= -0.5 and rect[0] + rect[2] <= 610.5, f"{name} overflowed the narrow viewport: {rect}"
    t.click(".pa-action-sim-restart")
    t.expect(".pa-sim-current", "Build change")
    step_sim(t, 1, "Check result")
    t.ctl("size 1440 900 1")
    t.ctl("wait 120")
    assert t.rect(".pa-sim-panel")[0] > t.rect(".pa-map")[0], "Wide layout should keep the simulator beside the flowchart"
    t.click(".pa-action-sim-exit")
    t.expect('[data-pa-view="flow"][aria-selected="true"]', "Flow")
    print("Tern P2 simulate: 610px layout stacks the simulator below the flowchart and controls remain clickable.")


def verify_tab_and_reload(t, info, work):
    open_saved(t, SLUG_INTERACTIVE, "Interactive review")
    t.click(".pa-action-edit")
    start_simulate(t)
    step_sim(t, 1, "Check result")
    step_sim(t, 1, "Review change", "Reviewer", "fixture/reviewer-a")
    t.expect(".pa-sim-authors", "author-a")
    t.expect(".pa-sim-trace", "#1", "#2", "#3")
    pane = t.ctl("state")["focused"]["id"]

    t.ctl("plugins run goto_tab:1")
    t.ctl("plugins run goto_tab:2")
    until(lambda: t.ctl("state")["focused"]["id"] == pane, "back on the Panoptes tab")
    t.expect(".pa-sim-panel", "Simulator")
    t.expect(".pa-sim-current", "Review change", "Reviewer", "fixture/reviewer-a")
    t.expect(".pa-sim-authors", "author-a")
    t.expect(".pa-sim-trace", "#1", "#2", "#3")

    unloads = work / "unloads.log"
    before = len(unloads.read_text("utf-8").splitlines()) if unloads.exists() else 0
    (work / "package" / "note.txt").write_text("reload\n", encoding="utf-8")
    until(lambda: unloads.exists() and len(unloads.read_text("utf-8").splitlines()) > before, "plugin reload", timeout=10)
    t.ctl("wait 600")
    t.settle()
    t.expect(".pa-sim-panel", "Simulator")
    t.expect(".pa-sim-current", "Review change", "Reviewer", "fixture/reviewer-a")
    t.expect(".pa-sim-authors", "author-a")
    t.expect(".pa-sim-trace", "#1", "#2", "#3")
    step_sim(t, 1, "Publish change")
    t.expect(".pa-sim-trace", "#4", "Publish change")
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    print("Tern P2 simulate: returning from the terminal tab and reloading the plugin preserve step, trace and authors.")


def verify_review_fixes(t, info):
    open_saved(t, SLUG_JUMP, "Jumped complexity")
    start_simulate(t)
    menu_choice(t, "sim-grade", "Easy")
    t.expect("#pa-sim-grade", "Easy")
    t.expect('[data-pa-sim-transition="1"]', "Easy → jumps to Medium")
    step_sim(t, 1, "Medium path")
    rule = t.expect(".pa-sim-rule", "Matched Medium (jumped from Easy)")
    assert "nil" not in rule, rule
    t.click(".pa-action-sim-exit")
    t.expect('[data-pa-view="flow"][aria-selected="true"]', "Flow")

    open_saved(t, SLUG_LEGACY, "Legacy model route")
    start_simulate(t)
    step_sim(t, 1, "Legacy decision")
    rule = t.expect(".pa-sim-rule", "Rule: without fixture/special-model")
    assert "Rule: with fixture/special-model" not in rule, rule
    t.click(".pa-action-sim-exit")
    t.expect('[data-pa-view="flow"][aria-selected="true"]', "Flow")

    open_saved(t, SLUG_BACKUP_REVIEW, "Backup self review")
    t.click(".pa-action-edit")
    start_simulate(t)
    t.expect(".pa-sim-issue", "Self-review", "fixture/author-backup")
    t.expect(".pa-sim-witness", "Backup build", "Backup review")
    t.expect("#pa-sim-start-backup", "Start on backup: Off")
    menu_choice(t, "sim-grade", "Hard")
    t.expect("#pa-sim-grade", "Hard")
    t.click(".pa-action-sim-witness")
    t.expect(".pa-sim-stop", "Stopped: self-review by fixture/author-backup")
    t.expect(".pa-sim-current", "Backup review", "Reviewer", "fixture/author-backup")
    t.expect("#pa-sim-start-backup", "Start on backup: On")
    t.expect("#pa-sim-grade", "Any")
    t.expect(".pa-sim-trace", "#1", "Backup build", "fixture/author-backup", "Backup")
    t.expect('[data-pa-step="review"].pa-node-sim-conflict', "Backup review")
    assert t.ctl("tree .pa-error")["count"] == 0, "Successful witness replay must not leave a page error"
    t.click(".pa-action-sim-exit")
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    print("Tern P2 simulate: jumped complexity, legacy without rule, and backup self-review witness replay verified.")


def verify_escalation(t, info):
    open_saved(t, SLUG_F1, "Escalation flow")
    t.click(".pa-action-edit")
    start_simulate(t)
    t.expect(".pa-sim-current", "Easy build", "Builder", "fixture/easy-author", "Easy")
    t.expect(".pa-sim-authors", "easy-author")
    t.expect(".pa-sim-rounds", "easy-review-fail", "2/2 left (0 used)", "gate-fail", "1/1 left (0 used)", "medium-review-fail", "1/1 left (0 used)")

    step_sim(t, 1, "Easy review", "Reviewer", "fixture/easy-reviewer")
    t.expect('[data-pa-sim-transition="2"]', "Fail", "Easy fix", "1/2 left")
    step_sim(t, 2, "Easy fix")
    t.expect(".pa-sim-rounds", "easy-review-fail (Fail → Easy fix): 1/2 left (1 used)")
    step_sim(t, 1, "Gate")
    t.expect(".pa-sim-rounds", "gate-fail (Fail → Easy fix): 1/1 left (0 used)")
    step_sim(t, 1, "Easy review", "Reviewer", "fixture/easy-reviewer")
    step_sim(t, 2, "Easy fix")
    t.expect(".pa-sim-rounds", "easy-review-fail (Fail → Easy fix): 0/2 left (2 used)")
    step_sim(t, 1, "Gate")
    step_sim(t, 2, "Easy fix")
    t.expect(".pa-sim-rounds", "gate-fail (Fail → Easy fix): 0/1 left (1 used)")
    step_sim(t, 1, "Gate")
    t.expect('[data-pa-sim-transition="2"]', "Out of tries", "Medium build", "Builder", "fixture/medium-author", "Exhausts → Out of tries")
    step_sim(t, 2, "Medium build", "Builder", "fixture/medium-author", "Medium")
    t.expect(".pa-sim-authors", "easy-author, medium-author")
    sim_rule(t, "Out of tries", "gate-exhausted", "Exhausted after 1 round", "gate-fail")
    t.expect(".pa-sim-trace", "#10", "Medium build")

    step_sim(t, 1, "Medium review", "Reviewer", "fixture/medium-reviewer", "Medium")
    t.expect(".pa-sim-authors", "easy-author, medium-author")
    t.expect(".pa-sim-rounds", "easy-review-fail (Fail → Easy fix): 0/2 left (2 used)",
             "gate-fail (Fail → Easy fix): 0/1 left (1 used)",
             "medium-review-fail (Fail → Medium fix): 1/1 left (0 used)")
    assert t.ctl("tree .pa-sim-trace .pa-sim-trace-item")["count"] == 11
    titles = [n.get("text", "") for n in t.ctl("tree .pa-sim-trace .pa-sim-trace-head strong")["nodes"]]
    assert titles.count("Easy review") == 2 and titles.count("Medium review") == 1, titles
    t.expect(".pa-sim-trace", "#11", "Medium review")
    step_sim(t, 2, "Medium fix")
    t.expect(".pa-sim-rounds", "medium-review-fail (Fail → Medium fix): 0/1 left (1 used)")
    t.click(".pa-action-sim-exit")
    t.expect('[data-pa-view="flow"][aria-selected="true"]', "Flow")
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    print("Tern P2 simulate: easy-to-medium escalation carries authors, complexity and separate retry counters.")


def run_ui(t, work, checkout, env):
    add_unload_probe(work)
    info = setup_repo(checkout, env)
    info.update({"checkout": checkout, "env": env})
    t.ctl("ready")
    t.ctl("size 1440 900 1")
    t.ctl("account signed-out")
    t.ctl("appearance dark")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    t.ctl("plugins run plugin.panoptes.open")
    t.expect(".pa-header", "Panoptes")
    t.fill("path", str(checkout))
    t.click(".pa-action-choose")
    t.expect(".pa-editor", SLUG_INTERACTIVE)

    verify_interactive(t, info)
    verify_keyboard(t, info)
    verify_stale_and_exit(t, info)
    verify_invalid(t, info)
    verify_saved_and_branch(t, info)
    verify_narrow(t, info)
    verify_tab_and_reload(t, info, work)
    verify_escalation(t, info)
    verify_review_fixes(t, info)

    assert git(checkout, env, "rev-parse", "HEAD") == info["main_head"]
    for slug, original in info["main_bytes"].items():
        assert (checkout / ".agents" / "skills" / slug / "SKILL.md").read_bytes() == original, slug
    print("Tern P2 simulate: interactive simulator end-to-end verified.")


def main():
    shots = shot_destination(__doc__)
    with sandbox() as (work, checkout, env):
        with serve(work, checkout, env) as t:
            run_ui(t, work, checkout, env)
        copy_shots(shots, [])


if __name__ == "__main__":
    main()
