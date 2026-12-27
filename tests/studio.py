"""Exercise the studio with a model catalog and the longest IDs the format allows, in headless Tern."""

import contextlib
import json
import sqlite3
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path

from p1 import copy_shots, sandbox, serve, shot_destination, until
from p2 import edge, step

SLUG = "w" * 64
BUILD, GATE, REVIEW = "b" * 64, "g" * 64, "r" * 64
LONG = "example-provider/" + "long-model-name-" * 8 + "v1"
CATALOG = {"models": [
    {"provider": "example-provider", "selector": LONG, "name": "Long Model", "thinking": ["low", "high"]},
    {"provider": "example-provider", "selector": "example-provider/plain", "name": "Plain Model"},
    {"provider": "other", "selector": "other/reviewer", "name": "Reviewer Model", "thinking": ["medium", "max"]},
    {"provider": "other", "selector": "other/spare", "name": "Spare Model", "thinking": ["low", "high"]},
]}


def graph():
    return {
        "version": 2, "title": "Long identifiers", "entry": BUILD, "separateAuthors": True,
        "steps": [step(BUILD, "Build", "author", "builder"), step(GATE, "Gate"), step(REVIEW, "Review", "review", "sol")],
        "edges": [edge("e" * 64, BUILD, GATE), edge("f" * 64, GATE, REVIEW)],
    }


def fake_catalog(work):
    """Tern does not take PATH from the test, so point the packaged copy at a fixed catalog."""
    omp = work / "omp"
    omp.write_text(f"#!/bin/sh\ncat <<'EOF'\n{json.dumps(CATALOG)}\nEOF\n")
    omp.chmod(0o755)
    storage = work / "package" / "storage.py"
    source = storage.read_text("utf-8")
    assert source.count('["omp", "models", "--json"]') == 1
    storage.write_text(source.replace('"omp", "models"', f'{json.dumps(str(omp))}, "models"'), "utf-8")


def fake_ratings(work):
    """omp's private cache: the newest row wins, and models without a usable score show none."""
    agent = work / "home" / ".omp" / "agent"
    agent.mkdir(parents=True)
    with contextlib.closing(sqlite3.connect(agent / "models.db")) as db, db:
        db.execute("CREATE TABLE model_cache (provider_id TEXT, updated_at INTEGER, models TEXT)")
        db.executemany("INSERT INTO model_cache VALUES (?, ?, ?)", [
            ("example-provider:new", 2, json.dumps([{"id": LONG.split("/", 1)[1], "int": 61.4}, {"id": "plain", "int": "high"}])),
            ("example-provider", 1, json.dumps([{"id": LONG.split("/", 1)[1], "int": 12}])),
            ("unrelated", 3, "not JSON"),
        ])
    return agent / "models.db"


SVG = "{http://www.w3.org/2000/svg}"
HOSTILE = "Ship <b>\"it\"</b> & 'go' ünïcode 数据 " + "x" * 60


def verify_export(t, work, checkout):
    """The picture is a new, self-contained file in Downloads, for saved workflows and unsaved drafts."""
    before = subprocess.check_output(["git", "status", "--porcelain", "-uall"], cwd=checkout)
    downloads = work / "home" / "Downloads"
    downloads.mkdir()
    kept = downloads / f"{SLUG}.svg"
    kept.write_text("mine", "utf-8")
    t.click(".pa-action-export-svg")
    t.expect(".pa-notice", f"Exported to {downloads / SLUG}-2.svg")
    root = ET.parse(downloads / f"{SLUG}-2.svg").getroot()
    texts = ["".join(node.itertext()) for node in root.iter(SVG + "text")]
    assert {"Long identifiers", "3 steps · 2 links", "Build", "Gate", "Review", "Builder", "Start", "End"} <= set(texts), texts
    assert len(root.findall(f".//{SVG}path")) == 2 and len(root.findall(f".//{SVG}polygon")) == 2

    t.click(".pa-action-edit")
    t.click(f'[data-pa-step="{GATE}"]')
    t.fill("step-title", HOSTILE)
    t.expect(".pa-map", HOSTILE[:12])
    t.click(".pa-action-add-step")
    t.settle()
    t.click(".pa-action-export-svg")
    t.expect(".pa-notice", f"{SLUG}-3.svg")
    draft = downloads / f"{SLUG}-3.svg"
    raw, root = draft.read_text("utf-8"), ET.parse(draft).getroot()
    texts = ["".join(node.itertext()) for node in root.iter(SVG + "text")]
    assert any(line.startswith("Ship <b>\"it\"") for line in texts) and "Not reachable" in texts, texts
    assert "var(" not in raw and "href" not in raw and "<script" not in raw and "<b>" not in raw
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-editor", "Saved")
    assert kept.read_text("utf-8") == "mine" and len(list(downloads.iterdir())) == 3
    assert subprocess.check_output(["git", "status", "--porcelain", "-uall"], cwd=checkout) == before
    print("Tern studio: saved and draft flowcharts exported as standalone SVGs in Downloads; nothing replaced, checkout untouched.")


def drive(t, work, checkout, target):
    t.ctl("size 1440 900 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance dark")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    t.ctl("plugins run plugin.panoptes.open")
    t.expect(".pa-editor", "Open a repository")
    t.fill("path", checkout)
    t.click(".pa-action-choose")
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved", "Long identifiers")
    canvas = t.rect(".pa-flow-scroll")
    assert canvas[3] >= 0.6 * 900 and canvas[1] + canvas[3] <= 900, f"Flowchart is not above the fold: {canvas}"
    verify_export(t, work, checkout)
    t.click(f'[data-pa-step="{BUILD}"]')
    t.expect(".pa-inspector", "Build", "fixture/builder")
    t.click(".pa-inspector .pa-action-edit")

    # Inspector: friendly name with the full selector, effort pills, then a selector outside the catalog.
    t.expect("#pa-model", "builder", "fixture/builder")
    t.click("#pa-model")
    t.expect(".pa-model-drawer", "Long Model", "Plain Model", "Reviewer Model", "Use custom selector")
    t.expect(f'[data-pa-model-option="{LONG}"]', "IQ 61")
    assert t.ctl("tree .pa-model-option .pa-iq")["count"] == 1
    t.fill("model-search", "LONG")
    until(lambda: t.ctl("tree .pa-model-option")["count"] == 1, "filtered models")
    t.click(f'[data-pa-model-option="{LONG}"]')
    t.expect("#pa-model", "Long Model", "IQ 61", LONG)
    assert t.ctl("tree .pa-model-drawer")["count"] == 0
    # The saved level is not one this model declares, so it stays editable next to the pills.
    assert t.value("effort") == "medium"
    t.click('.pa-inspector [data-pa-effort-level="high"]')
    t.expect('.pa-inspector [data-pa-effort-level="high"][aria-pressed="true"]', "high")
    until(lambda: t.ctl("tree #pa-effort")["count"] == 0, "pills only for a declared level")

    # Models view: same control, per row.
    t.view("models")
    row = f'[data-pa-role-step="{REVIEW}"]'
    picker = f'[data-pa-model-picker="role:{REVIEW}"]'
    t.expect(f'[data-pa-role-step="{BUILD}"]', "Long Model", LONG)
    t.click(picker)
    t.click(".pa-action-custom-model")
    t.fill("selector", "fixture/custom")
    t.expect(picker, "fixture/custom")
    t.click('[data-pa-model-option="other/reviewer"]')
    t.expect(picker, "Reviewer Model", "other/reviewer")
    t.click(f'{row} [data-pa-effort-level="max"]')
    t.expect(f'{row} [data-pa-effort-level="max"][aria-pressed="true"]', "max")
    # Its backup, chosen in the same row without touching the main model.
    backup = f'[data-pa-model-picker="role:{REVIEW}/backup"]'
    t.expect(backup, "No backup")
    t.click(backup)
    t.click('[data-pa-model-option="example-provider/plain"]')
    t.expect(backup, "Plain Model")
    t.click(backup)
    t.click(".pa-model-clear")
    t.expect(backup, "No backup")
    t.expect(picker, "other/reviewer")
    t.click(backup)
    t.click('[data-pa-model-option="other/spare"]')
    t.click(f'{row} .pa-models-backup [data-pa-effort-level="low"]')
    t.expect(f'{row} .pa-models-backup [data-pa-effort-level="low"][aria-pressed="true"]', "low")
    t.expect(f'{row} [data-pa-effort-level="max"][aria-pressed="true"]', "max")
    shot = Path(t.ctl("shot studio-models")["png"])

    t.click(".pa-action-preview")
    t.expect(".pa-stage", "Check changes")
    t.click(".pa-action-save")
    t.expect(".pa-notice", "Saved")
    until(lambda: t.ctl("tree .pa-notice")["count"] == 0, "the save confirmation leaves by itself", timeout=9)
    t.expect(".pa-editor", "Saved", "Long identifiers")
    block = target.read_text("utf-8").split("```panoptes-workflow\n", 1)[1].split("\n```", 1)[0]
    expected = graph()
    expected["steps"][0]["model"] = {"selector": LONG, "effort": "high"}
    expected["steps"][2]["model"] = {"selector": "other/reviewer", "effort": "max",
                                      "backup": {"selector": "other/spare", "effort": "low"}}
    assert json.loads(block) == expected
    print("Tern studio: flowchart above the fold; catalog, custom selector and effort edits saved from both views with 64-character IDs.")
    return (shot,)


def main():
    shots = shot_destination(__doc__)
    with sandbox() as (work, checkout, env):
        fake_catalog(work)
        ratings = fake_ratings(work)
        cached = ratings.read_bytes()
        target = checkout / ".agents" / "skills" / SLUG / "SKILL.md"
        target.parent.mkdir(parents=True)
        target.write_text(f"---\nname: {SLUG}\n---\n\n```panoptes-workflow\n{json.dumps(graph())}\n```\n", "utf-8")
        with serve(work, checkout, env) as t:
            captures = drive(t, work, checkout, target)
        assert ratings.read_bytes() == cached
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
