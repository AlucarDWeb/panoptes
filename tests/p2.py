"""Exercise P2 through the real Tern UI in an isolated profile."""

import copy
import json
from pathlib import Path

from p1 import SLUG as V1_SLUG
from p1 import copy_shots, expected_bytes, sandbox, serve, shot_destination, until, without_commands

SLUG = "synthetic-review-policy"
LOOP_SLUG = "synthetic-until-pass"
PREFIX = (
    '\ufeff---\r\nname: synthetic-review-policy\r\ndescription: "Synthetic workflow"\r\n---\r\n\r\n'
    '## Invocation\r\n\r\nRead the café guide.\r\n\r\n'
    '````example\r\n```panoptes-workflow\r\nThis is not the managed block.\r\n```\r\n````\r\n\r\n'
    '```panoptes-workflow\r\n'
).encode()
SUFFIX = b"```\r\n\r\nKeep this explanation and its trailing spaces.  \r\n"
INSTRUCTIONS = "Run the unit gate: touch .gate-ran\nChange only the example module.\nCheck the output for missing rows."
STALE = "The file changed outside Panoptes. Reopen it before saving."


def step(id_, title, kind="task", model=None):
    row = {"id": id_, "title": title, "kind": kind}
    if model:
        row["model"] = {"selector": f"fixture/{model}", "effort": "medium"}
    return row


def edge(id_, source, target, outcome="always", **extra):
    return {"id": id_, "from": source, "to": target, "outcome": outcome, **extra}


def fixture():
    return {
        "version": 2, "title": "Synthetic review policy", "entry": "build", "separateAuthors": True,
        "steps": [
            step("build", "DeepSeek builds", "author", "deepseek"), step("gate", "Gate checks"),
            step("takeover", "Sol takes over", "author", "sol"), step("route", "Review routing"),
            step("sol", "Sol reviews", "review", "sol"), step("astra", "Astra reviews", "review", "old-review"),
        ],
        "edges": [
            edge("build-gate", "build", "gate"), edge("pass", "gate", "route", "pass"),
            edge("retry", "gate", "build", "fail", maxRounds=2), edge("escalate", "gate", "takeover", "exhausted"),
            edge("takeover-route", "takeover", "route"),
            edge("mixed", "route", "sol", when="with", author="fixture/sol"),
            edge("solo", "route", "sol", when="without", author="fixture/sol"),
        ],
    }


def document(graph):
    return PREFIX + json.dumps(graph, indent=2, sort_keys=True).replace("\n", "\r\n").encode() + b"\r\n" + SUFFIX


def on_disk(target):
    """The saved workflow. Apart from its commands, the rest of the file must be as it was."""
    data = without_commands(target.read_bytes())
    assert data.startswith(PREFIX) and data.endswith(SUFFIX), data
    payload = data[len(PREFIX):-len(SUFFIX)]
    assert b"\n" not in payload.replace(b"\r\n", b""), "Unexpected newline normalization"
    return json.loads(payload)


def open_workflow(t, checkout):
    t.ctl("plugins run plugin.panoptes.open")
    t.expect(".pa-header", "Panoptes")
    t.fill("path", checkout)
    t.click(".pa-action-choose")
    t.expect(".pa-editor", SLUG)
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved")
    return t.ctl("state")["focused"]["id"]


def select(t, what, id_):
    t.expect(".pa-inspector")
    selector = f'[data-pa-{what}="{id_}"]'
    t.ctl("a11y scroll-into-view " + json.dumps(selector))
    t.ctl("wait 300")
    t.click(selector)
    t.expect(f'{selector}[aria-pressed="true"]', id_)
    t.expect(".pa-inspector", "Step" if what == "step" else "Link", id_)


def set_model(t, selector, picker="inspector"):
    """Type a selector the catalog does not list (the sandbox has no logged-in models)."""
    combo = f'[data-pa-model-picker="{picker}"]'
    t.click(combo)
    t.fill("selector", selector)
    t.expect(combo, selector)
    t.click(combo)
    until(lambda: t.ctl("tree .pa-model-drawer")["count"] == 0, "closed model picker")


def fill_title(t, title):
    t.view("settings")
    t.fill("workflow-title", title)
    t.view("flow")


def select_edge(t, source, id_):
    select(t, "step", source)
    t.expect(".pa-links", "Links from this step")
    selector = f'[data-pa-edge="{id_}"]'
    t.ctl("a11y scroll-into-view " + json.dumps(selector))
    t.ctl("wait 200")
    t.click(selector)
    t.expect(".pa-inspector", "From", id_)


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


def preview(t):
    t.click(".pa-action-preview")
    t.expect(".pa-editor", "Check changes", "Changes")


def save(t, slug=SLUG):
    t.click(".pa-action-save")
    t.expect(".pa-notice", f"Saved {slug}")
    t.expect(".pa-editor", "Saved")


def tab(t, number, pane):
    t.ctl(f"plugins run goto_tab:{number}")
    assert t.ctl("state")["focused"]["id"] == pane


def verify_roles_and_skills(t, target):
    t.ctl("appearance light")
    t.ctl("reduce-motion off")
    t.ctl("size 1420 1240 1")
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved")

    # Branching layered flowchart geometry: forward path flows strictly downward, reviewers sit side by side.
    y_build = t.rect('[data-pa-step="build"]')[1]
    y_gate = t.rect('[data-pa-step="gate"]')[1]
    y_step2 = t.rect('[data-pa-step="step-2"]')[1]
    y_takeover = t.rect('[data-pa-step="takeover"]')[1]
    y_route = t.rect('[data-pa-step="route"]')[1]
    r_sol = t.rect('[data-pa-step="sol"]')
    r_astra = t.rect('[data-pa-step="astra"]')
    assert y_build < y_gate < y_step2 < y_takeover < y_route < r_sol[1], (
        y_build, y_gate, y_step2, y_takeover, y_route, r_sol[1]
    )
    assert abs(r_sol[1] - r_astra[1]) < 4 and r_sol[0] != r_astra[0], (r_sol, r_astra)

    # The Models view lists every model-bearing step with its full selector.
    t.view("models")
    t.expect(".pa-models", "DeepSeek builds", "Sol takes over", "Sol reviews", "Astra reviews", "fixture/deepseek", "fixture/astra")
    t.view("flow")

    # Non-edit (Saved) mode: clicking any step card or link opens the read-only details panel.
    t.click('[data-pa-step="build"]')
    t.expect(".pa-inspector", "DeepSeek builds", "fixture/deepseek", "Edit this step")
    t.click('[data-pa-edge="build-gate"]')
    t.expect(".pa-inspector", "Link", "build-gate", "Edit this link")
    t.click(".pa-inspector-close")
    until(lambda: t.ctl("tree .pa-inspector")["count"] == 0, "closed read-only inspector")

    # Entering Edit from a read-only inspected step keeps that step selected; the Models view swaps models immediately.
    t.view("models")
    t.click('[data-pa-role-step="build"] .pa-models-step')
    t.expect(".pa-inspector", "DeepSeek builds", "Edit this step")
    t.click(".pa-action-edit")
    t.expect(".pa-inspector", "Step", "build")
    t.view("models")
    set_model(t, "fixture/deepseek-v2", "role:build")
    t.view("flow")
    t.expect('[data-pa-step="build"]', "deepseek-v2")
    t.expect("#pa-model", "fixture/deepseek-v2")
    set_model(t, "fixture/deepseek")
    t.expect('[data-pa-step="build"]', "deepseek")
    t.expect(".pa-inspector", "Step", "build")
    # Clicking directly on a wire between build and gate on the flow canvas selects that link.
    t.ctl('a11y scroll-into-view "[data-pa-step=\\"build\\"]"')
    t.ctl("wait 100")
    r_build = t.rect('[data-pa-step="build"]')
    r_gate = t.rect('[data-pa-step="gate"]')
    wire_x = r_build[0] + r_build[2] * 0.5
    wire_y = (r_build[1] + r_build[3] + r_gate[1]) * 0.5
    t.ctl(f"click {wire_x:.1f} {wire_y:.1f}")
    t.expect(".pa-inspector", "Link", "build-gate")

    select(t, "step", "step-2")
    menu_choice(t, "role", "Scout")
    t.expect('[data-pa-step="step-2"].pa-role-scout', "Scout")
    scout_text = t.ctl("tree #pa-instructions")["nodes"][0]["value"]
    assert "Map relevant files" in scout_text, scout_text

    # Custom instructions stay intact on role switch until the user applies the new template.
    t.fill("instructions", "Custom audit note.")
    menu_choice(t, "role", "Auditor")
    t.expect('[data-pa-step="step-2"].pa-role-auditor', "Auditor")
    assert t.ctl("tree #pa-instructions")["nodes"][0]["value"] == "Custom audit note."
    t.click(".pa-action-apply-role-template")
    until(lambda: t.ctl("tree .pa-action-apply-role-template")["count"] == 0, "template applied")
    auditor_text = t.ctl("tree #pa-instructions")["nodes"][0]["value"]
    assert "Audit against explicit criteria" in auditor_text, auditor_text

    # Skill attachment: invalid slug refused; folder skill + external skill + removal round-trip cleanly.
    t.fill("skill-input", "Bad Slug!")
    t.click(".pa-action-add-skill")
    t.expect(".pa-error", "valid skill name")
    menu_choice(t, "pick-skill", V1_SLUG)
    t.expect(".pa-skill-chips", V1_SLUG)
    t.fill("skill-input", "external-audit-skill")
    t.click(".pa-action-add-skill")
    t.expect(".pa-skill-chips", "external-audit-skill", "ext")
    t.expect('[data-pa-step="step-2"]', "2 skills")
    t.click(f'[data-pa-remove-skill="{V1_SLUG}"]')
    t.expect('[data-pa-step="step-2"]', "1 skill")

    # Also switch takeover/build neighbors? Keep build/sol/astra roles intact; capture shot before save.
    shot = Path(t.ctl("shot p2-roles-flow")["png"])
    preview(t)
    t.expect(".pa-markdown", '"role": "auditor"', '"external-audit-skill"')
    save(t)
    saved = on_disk(target)
    s2 = next(s for s in saved["steps"] if s["id"] == "step-2")
    assert s2["kind"] == "task" and s2["role"] == "auditor"
    assert s2["skills"] == ["external-audit-skill"]
    assert s2["instructions"] == auditor_text
    t.expect('[data-pa-step="step-2"].pa-role-auditor', "Auditor", "1 skill")
    print("Tern P2: layered branching flowchart geometry verified; role presets, default instructions, and skills round-tripped.")
    return shot


def verify_upgrade(t, target):
    base = target.read_bytes()
    t.open_skill(V1_SLUG)
    t.expect(".pa-editor", "Saved", "Synthetic Review")
    t.click(".pa-action-edit")
    select(t, "step", "step-2")
    t.click(".pa-action-remove-node")
    t.expect(".pa-map", "1 step · 0 links")
    t.click(".pa-action-add-edge")
    t.expect(".pa-inspector", "Link")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "has no exit")
    assert target.read_bytes() == base
    t.click(".pa-action-remove-node")
    t.expect(".pa-inspector", "Step")
    preview(t)
    save(t, V1_SLUG)
    before, remainder = base.split(b"```panoptes-workflow\n", 1)
    assert target.read_bytes().startswith(before + b"```panoptes-workflow\n")
    closing = remainder.index(b"\n```")
    changed = target.read_bytes().split(b"```panoptes-workflow\n", 1)[1]
    assert changed.endswith(remainder[closing:])
    graph = json.loads(changed[:changed.index(b"\n```")])
    assert graph["version"] == 2 and graph["edges"] == []
    assert graph["entry"] == "step-1" and [node["id"] for node in graph["steps"]] == ["step-1"]
    print("Tern P2: explicit v1 upgrade preserves the entry and prose; unbounded loop rejected; empty transitions reload as an array.")


def verify_studio(t, target):
    """Next step, the self-review switch and review routes, on a draft that is then discarded."""
    base = target.read_bytes()
    t.click(".pa-action-edit")

    # An Always step gains a step in the middle, so the graph stays valid.
    select(t, "step", "takeover")
    t.click(".pa-action-add-next-step")
    t.expect(".pa-inspector", "Step", "step-1")
    t.expect(".pa-links", "Review routing")
    select(t, "step", "takeover")
    t.expect(".pa-links", "New step")
    # An end step gets a plain Always link to a new one.
    select(t, "step", "astra")
    t.click(".pa-action-add-next-step")
    t.expect(".pa-inspector", "Step", "step-3", "No links yet.")
    select(t, "step", "astra")
    t.expect(".pa-links", "New step", "Always")
    preview(t)
    t.click(".pa-action-back")

    # Settings: rerouting the mixed case to Sol is refused with protection on and accepted with it off.
    t.view("settings")
    t.expect(".pa-settings", "Self-review protection", "Block saving if any path lets a model review code it authored")
    t.click('[data-pa-review-route="mixed"]')
    t.expect('[data-pa-view="flow"][aria-selected="true"]', "Flow")
    t.expect(".pa-inspector", "Link", "mixed", "Reviewer")
    menu_choice(t, "destination", "Sol reviews")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Self-review")
    t.view("settings")
    t.expect('.pa-action-separation[aria-checked="true"]')
    t.click(".pa-action-separation")
    until(lambda: t.ctl('tree .pa-action-separation[aria-checked="false"]')["count"] == 1, "protection off")
    # The mixed case now shares a reviewer with the other one, so only Astra's reachability can block it.
    t.click(".pa-action-preview")
    t.expect(".pa-error", "can't be reached")
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    t.view("flow")
    assert target.read_bytes() == base
    print("Tern P2: + Next step keeps links consistent; Settings toggles self-review protection and opens review routes in Flow.")


def drive(t, work, checkout, target, original):
    t.ctl("size 1420 1240 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance light")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    first_tab = open_workflow(t, checkout)
    t.click(".pa-action-edit")
    t.expect(".pa-inspector", "Step", "build")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Self-review", "DeepSeek builds", "Sol takes over", "fixture/sol")
    assert t.ctl("tree .pa-action-save")["count"] == 0
    assert target.read_bytes() == original
    captures = [Path(t.ctl("shot p2-counterexample")["png"])]

    select_edge(t, "route", "mixed")
    menu_choice(t, "destination", "Astra reviews")
    t.expect(".pa-inspector", "With fixture/sol", "depends on a specific model")
    select(t, "step", "astra")
    set_model(t, "fixture/astra")
    t.fill("effort", "high")
    select_edge(t, "gate", "retry")
    t.fill("rounds", "")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Out of tries")
    assert t.ctl("tree .pa-action-save")["count"] == 0
    t.fill("rounds", "2")
    assert t.ctl("tree #pa-rounds")["nodes"][0]["value"] == "2"
    t.click(".pa-action-add-step")
    t.expect(".pa-inspector", "Step", "step-1")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "can't be reached")
    t.click(".pa-action-remove-node")
    select_edge(t, "gate", "escalate")
    t.click(".pa-action-insert-step")
    t.expect(".pa-inspector", "Step", "step-2")
    t.fill("step-title", "Capture gate result")
    assert t.ctl("tree .pa-action-move-step")["count"] == 0
    t.expect('[data-pa-step="step-2"][aria-pressed="true"]', "Capture gate result")
    assert t.ctl("tree .pa-error")["count"] == 0
    captures.append(Path(t.ctl("shot p2-editor")["png"]))
    preview(t)
    t.expect(".pa-markdown", "fixture/astra")
    captures.append(Path(t.ctl("shot p2-diff")["png"]))
    save(t)
    corrected = on_disk(target)
    routes = {route["id"]: route for route in corrected["edges"]}
    assert routes["mixed"]["to"] == "astra" and routes["solo"]["to"] == "sol"
    assert routes["retry"]["maxRounds"] == 2 and routes["escalate"]["to"] == "step-2"
    assert {node["id"]: node for node in corrected["steps"]}["astra"]["model"] == {"selector": "fixture/astra", "effort": "high"}
    assert [s["id"] for s in corrected["steps"]][:3] == ["build", "gate", "step-2"]
    print("Tern P2: self-review witness blocked Save; mixed authors routed to Astra, DeepSeek-only stayed with Sol; insertion, order and limit round-tripped.")

    verify_studio(t, target)
    t.click(".pa-action-edit")
    t.expect(".pa-inspector", "Step", "build")
    t.ctl("a11y focus " + json.dumps('[data-pa-step="gate"]'))
    t.ctl("key Enter")
    t.expect(".pa-inspector", "Step", "gate")
    t.fill("instructions", INSTRUCTIONS)
    preview(t)
    t.expect(".pa-markdown", "touch .gate-ran")
    second_tab = open_workflow(t, checkout)
    t.click(".pa-action-edit")
    fill_title(t, "Stale editor should lose")
    preview(t)
    tab(t, 2, first_tab)
    save(t)
    expected = copy.deepcopy(corrected)
    next(node for node in expected["steps"] if node["id"] == "gate")["instructions"] = INSTRUCTIONS
    assert on_disk(target) == expected, "Other workflow data changed along with instructions"
    assert not (checkout / ".gate-ran").exists(), "Step instructions must not execute"
    saved = target.read_bytes()
    tab(t, 3, second_tab)
    t.click(".pa-action-save")
    t.expect(".pa-error", STALE)
    assert target.read_bytes() == saved
    print("Tern P2: multiline instructions persisted on only the selected step; second draft could not overwrite the first.")

    tab(t, 2, first_tab)
    t.click(".pa-action-edit")
    select(t, "step", "gate")
    assert t.ctl("tree #pa-instructions")["nodes"][0]["value"] == INSTRUCTIONS
    fill_title(t, "Disk guard")
    preview(t)
    elsewhere = work / "outside" / "SKILL.md"
    elsewhere.write_bytes(b"Outside content.")
    target.unlink()
    target.symlink_to(elsewhere)
    t.click(".pa-action-save")
    t.expect(".pa-error", STALE)
    assert elsewhere.read_bytes() == b"Outside content."
    assert target.is_symlink()
    target.unlink()
    target.write_bytes(saved)
    target.chmod(0o640)
    captures.append(verify_roles_and_skills(t, target))
    saved = target.read_bytes()
    t.click(".pa-action-edit")
    fill_title(t, "Buffer guard")
    preview(t)
    t.ctl("file open " + json.dumps(str(target)) + " tab")
    t.ctl("file mode source")
    t.ctl("file autosave off")
    t.ctl("file goto 1:1")
    t.ctl('type "unsaved editor text"')
    assert any(block["dirty"] for block in t.ctl("state")["file_blocks"])
    tab(t, 2, first_tab)
    t.click(".pa-action-save")
    t.expect(".pa-error", "open in an editor")
    assert target.read_bytes() == saved and any(block["dirty"] for block in t.ctl("state")["file_blocks"])
    print("Tern P2: Save refused while a native editor held an unsaved buffer.")

    t.click(".pa-action-back")
    t.expect(".pa-inspector", "Step")
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    t.click(".pa-action-edit")
    select(t, "step", "gate")
    t.ctl("appearance dark")
    t.ctl("reduce-motion on")
    t.ctl("size 640 1160 1")
    assert t.rect(".pa-inspector")[1] > t.rect(".pa-map")[1]
    t.ctl('a11y scroll-into-view "#pa-instructions"')
    captures.append(Path(t.ctl("shot p2-narrow-reduced")["png"]))
    t.ctl("reduce-motion off")
    t.ctl("wait 300")
    assert t.rect(".pa-inspector")[1] > t.rect(".pa-map")[1]
    t.ctl("reduce-motion on")
    t.ctl("size 1420 1240 1")
    assert t.rect(".pa-inspector")[0] > t.rect(".pa-map")[0]
    return captures


def until_pass_document():
    graph = fixture()
    graph["title"] = "Until it passes"
    graph["steps"] = [row for row in graph["steps"] if row["id"] in {"build", "gate", "astra"}]
    graph["edges"] = [
        edge("build-gate", "build", "gate"), edge("pass", "gate", "astra", "pass"),
        edge("retry", "gate", "build", "fail", maxRounds=2), edge("escalate", "gate", "astra", "exhausted"),
    ]
    graph["steps"][0]["grade"] = "normal"  # the old name of Medium
    return document(graph)


def verify_backup_model(t, target):
    """A backup is stored with its step, and self-review protection covers it."""
    t.open_skill(LOOP_SLUG)
    t.expect(".pa-editor", "Saved", "Until it passes")
    t.click(".pa-action-edit")
    select(t, "step", "gate")
    assert t.ctl('tree [data-pa-model-picker="backup"]')["count"] == 0, "A step without a model has no backup"
    select(t, "step", "astra")
    set_model(t, "fixture/deepseek", "backup")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "effort for the backup of Astra reviews")
    t.fill("backup-effort", "high")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Self-review", "fixture/deepseek", "backup fixture/deepseek")
    set_model(t, "fixture/old-review", "backup")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "needs a different model")
    set_model(t, "fixture/spare", "backup")
    select(t, "step", "build")
    set_model(t, "fixture/spare", "backup")
    t.fill("backup-effort", "low")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Self-review", "fixture/spare")
    set_model(t, "fixture/second", "backup")
    set_model(t, "fixture/builder-two")
    t.expect('[data-pa-model-picker="backup"]', "fixture/second")
    shot = Path(t.ctl("shot p2-backup")["png"])
    t.view("models")
    t.expect('[data-pa-role-step="build"]', "fixture/builder-two", "Backup", "fixture/second")
    set_model(t, "fixture/spare", "role:build/backup")
    set_model(t, "fixture/second", "role:build/backup")
    t.expect('[data-pa-model-picker="role:build"]', "fixture/builder-two")
    t.view("flow")
    preview(t)
    save(t, LOOP_SLUG)
    models = {row["id"]: row.get("model") for row in on_disk(target)["steps"]}
    assert models["build"] == {"selector": "fixture/builder-two", "effort": "medium",
                               "backup": {"selector": "fixture/second", "effort": "low"}}, models
    assert models["astra"]["backup"] == {"selector": "fixture/spare", "effort": "high"}, models
    print("Tern P2: backup models round-trip; a backup that could review its own work blocks Save.")
    return shot


def verify_until_pass(t, target):
    t.open_skill(LOOP_SLUG)
    t.expect(".pa-editor", "Saved", "Until it passes")
    t.click(".pa-action-edit")
    t.expect("#pa-step-grade", "Medium")
    select_edge(t, "gate", "pass")
    assert t.ctl("tree #pa-repeat")["count"] == 0, "Only a Fail link can repeat until it passes"
    select_edge(t, "gate", "retry")
    menu_choice(t, "repeat", "Until it passes")
    until(lambda: t.ctl("tree #pa-rounds")["count"] == 0, "no limit field while repeating until it passes")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "repeats until it passes", "Out of tries")
    menu_choice(t, "repeat", "Up to a limit")
    until(lambda: t.ctl("tree #pa-rounds")["count"] == 1, "limit field")
    assert t.value("rounds") == ""
    menu_choice(t, "repeat", "Until it passes")
    select_edge(t, "gate", "escalate")
    t.click(".pa-action-remove-node")
    select_edge(t, "gate", "retry")
    t.expect("#pa-repeat", "Until it passes")
    menu_choice(t, "outcome", "Always")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Only a Fail link can repeat until it passes")
    menu_choice(t, "outcome", "Fail")
    shots = [Path(t.ctl("shot p2-until-pass")["png"])]
    assert "autoMerge" not in on_disk(target)
    t.view("settings")
    t.expect('.pa-action-auto-merge[aria-checked="false"]')
    t.click(".pa-action-auto-merge")
    t.expect('.pa-action-auto-merge[aria-checked="true"]')
    t.click(".pa-action-separation")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Auto-merge needs Self-review protection")
    t.click(".pa-action-separation")
    shots.append(Path(t.ctl("shot p2-auto-merge")["png"]))
    preview(t)
    t.expect(".pa-markdown", "autoMerge")
    save(t, LOOP_SLUG)
    assert on_disk(target)["autoMerge"] is True
    t.view("settings")
    t.expect(".pa-settings", "Auto-merge pull requests", "On")
    t.click(".pa-action-edit")
    t.view("settings")
    t.click(".pa-action-auto-merge")
    preview(t)
    save(t, LOOP_SLUG)
    assert "autoMerge" not in on_disk(target), "Off is the default and leaves no field"
    t.view("flow")
    t.click('[data-pa-step="gate"]')
    t.expect(".pa-inspector", "Until pass")
    edges = {row["id"]: row for row in on_disk(target)["edges"]}
    assert on_disk(target)["steps"][0]["grade"] == "medium", "Saving writes the new name"
    assert set(edges) == {"build-gate", "pass", "retry"} and edges["retry"]["maxRounds"] == "unlimited", edges
    print("Tern P2: a Fail link can repeat until it passes, without an Out of tries exit; other links cannot.")
    print("Tern P2: auto-merge is off by default, needs self-review protection, and round-trips.")
    return shots


def main():
    shots = shot_destination(__doc__)
    with sandbox() as (work, checkout, env):
        target = checkout / ".agents" / "skills" / SLUG / "SKILL.md"
        target.parent.mkdir(parents=True)
        original = document(fixture())
        target.write_bytes(original)
        target.chmod(0o640)
        v1 = target.parent.parent / V1_SLUG / "SKILL.md"
        v1.parent.mkdir()
        v1.write_bytes(expected_bytes())
        loop = target.parent.parent / LOOP_SLUG / "SKILL.md"
        loop.parent.mkdir()
        loop.write_bytes(until_pass_document())
        with serve(work, checkout, env) as t:
            captures = drive(t, work, checkout, target, original)
            verify_upgrade(t, v1)
            captures.extend(verify_until_pass(t, loop))
            captures.append(verify_backup_model(t, loop))
        assert target.stat().st_mode & 0o777 == 0o640, "Save altered file permissions"
        assert set(target.parent.iterdir()) == {target}, "Save left auxiliary files beside the skill"
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
