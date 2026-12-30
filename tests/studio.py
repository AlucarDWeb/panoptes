"""Exercise the studio with a model catalog and the longest IDs the format allows, in headless Tern."""

import contextlib
import json
import re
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


# Card text: model and effort are readable in full, in the pane and in the export.
OPUS = "anthropic/claude-opus-5-6"
ENDLESS = "anthropic/claude-" + "x" * 110
WIDE = "custom/" + "模型" * 24


def card(id_, title, selector=None, harness=None):
    row = {"id": id_, "title": title, "kind": "task"}
    if selector:
        row["model"] = {"selector": selector, "effort": "high", **({"harness": harness} if harness else {})}
    return row


def shown_line(row):
    """What a card must say about a step's model."""
    model = row.get("model")
    if not model:
        return ""
    name = model["selector"].rsplit("/", 1)[1]
    if model.get("harness") == "claude-code":
        name = "Claude Code · " + name.removeprefix("claude-")
    return f"{name} · {model['effort']}"


def flow(title, steps, edges):
    return {"version": 2, "title": title, "entry": steps[0]["id"], "separateAuthors": False, "steps": steps, "edges": edges}


def link(source, target, outcome="always", **extra):
    return edge(f"{source[:20]}-{target[:20]}", source, target, outcome, **extra)


SIX = [f"worker-{n}" for n in range(1, 7)]
CARDS = {
    "cards-short": flow("Short model", [card("build", "Build", OPUS, "claude-code")], []),
    # The last link runs past the tall middle row, beside its cards.
    "cards-long": flow("Long model", [
        card("start", "Start here", OPUS, "claude-code"),
        card(BUILD, "A title long enough to need both of the lines that a card keeps for it", LONG),
        card("endless", "No place to break", ENDLESS, "claude-code"),
        card("wide", "Wide characters", WIDE),
        card("end", "End"),
    ], [link("start", BUILD), link("start", "endless"), link("start", "wide"), link(BUILD, "end"), link("start", "end")]),
    "cards-wide": flow("Six side by side", [
        card("plan", "Plan", OPUS, "claude-code"),
        *[card(name, "Work", LONG if name == "worker-3" else OPUS, None if name == "worker-3" else "claude-code") for name in SIX],
        card("done", "Join", OPUS, "claude-code"),
    ], [*[link("plan", name) for name in SIX], *[link(name, "done") for name in SIX],
        link("plan", "done"), link("done", "plan", "fail", maxRounds=2)]),
    "cards-plain": flow("Ordinary", [
        card("plan", "Plan", "example-provider/plain"), card("build", "Build", OPUS, "claude-code"),
        card("check", "Check"), card("ship", "Ship"),
    ], [link("plan", "build"), link("build", "check"), link("check", "ship")]),
    # Only links with a retry limit lead to Repair, and one of them is its own.
    "cards-loop": flow("Repeats itself", [card("check", "Check"), card("repair", "Repair"), card("retest", "Retest"), card("done", "Done")], [
        link("retest", "repair", "fail", maxRounds=2), link("repair", "repair", "fail", maxRounds=2),
        link("check", "repair", "fail", maxRounds=2), link("check", "done", "pass"), edge("check-out", "check", "done", "exhausted"),
        link("repair", "retest", "pass"), link("repair", "done", "exhausted"),
        link("retest", "done", "pass"), edge("retest-out", "retest", "done", "exhausted"),
    ]),
    # A rule on a model from an older file. Cut to fit, this label used to end inside a "·".
    "cards-label": flow("Long label", [card("check", "Check"), card("sol", "Sol"), card("other", "Other"), card("done", "Done")], [
        link("check", "done", "pass"), edge("check-out", "check", "done", "exhausted"),
        link("check", "sol", "fail", when="with", author="fixture/opus-5-6", maxRounds=2),
        link("check", "other", "fail", when="without", author="fixture/opus-5-6", maxRounds=2),
        link("sol", "done"), link("other", "done"),
    ]),
}


def write_cards(checkout):
    for slug, workflow in CARDS.items():
        path = checkout / ".agents" / "skills" / slug / "SKILL.md"
        path.parent.mkdir(parents=True)
        path.write_text(f"---\nname: {slug}\n---\n\n```panoptes-workflow\n{json.dumps(workflow)}\n```\n", "utf-8")


def inside(inner, outer, slack=0.5):
    x, y, w, h = inner
    left, top, width, height = outer
    return x >= left - slack and y >= top - slack and x + w <= left + width + slack and y + h <= top + height + slack


def overlap(a, b):
    return a[0] < b[0] + b[2] and b[0] < a[0] + a[2] and a[1] < b[1] + b[3] and b[1] < a[1] + a[3]


def bare(texts):
    """Lines joined without spaces: Tern's tree trims the one a line ends on."""
    return "".join(texts).replace(" ", "")


def open_cards(t, slug):
    """The pane's canvas, and each card's box and model lines in canvas coordinates."""
    t.open_skill(slug)
    t.expect(".pa-editor", "Saved", CARDS[slug]["title"])
    t.ctl("wait 400")
    canvas = t.rect(".pa-flow-canvas")

    def local(rect):
        return (rect[0] - canvas[0], rect[1] - canvas[1], rect[2], rect[3])

    cards = {}
    for row in CARDS[slug]["steps"]:
        selector = f'[data-pa-step="{row["id"]}"]'
        cards[row["id"]] = {
            "box": local(t.rect(selector)),
            "id": local(t.rect(f"{selector} .pa-node-id")),
            "lines": [(node["text"], local(node["rect"])) for node in t.ctl(f"tree {selector} .pa-node-model")["nodes"]],
        }
    return canvas, cards


def check_shown(cards, workflow):
    """Every character of model and effort sits inside its card, and no two cards touch."""
    for row in workflow["steps"]:
        shown = cards[row["id"]]
        texts = [text for text, _ in shown["lines"]]
        assert bare(texts) == bare([shown_line(row)]) and "…" not in bare(texts), (row["id"], texts)
        below = shown["id"][1] + shown["id"][3]
        x, y, w, h = shown["box"]
        for text, rect in shown["lines"]:
            # A line is as wide as its text, so this also catches text cut at the card's padding.
            assert inside(rect, (x + 11, y, w - 22, h - 8)) and rect[1] >= below - 0.5, (row["id"], text, rect, shown["box"])
            below = rect[1] + rect[3]
    boxes = [shown["box"] for shown in cards.values()]
    assert not any(overlap(a, b) for i, a in enumerate(boxes) for b in boxes[i + 1:]), boxes


def export_cards(t, downloads, slug):
    """Export the open workflow and read back its card boxes, card texts, wires and label pills."""
    t.click(".pa-action-export-svg")
    t.expect(".pa-notice", f"{slug}.svg")
    root = ET.parse(downloads / f"{slug}.svg").getroot()
    drawing = root.find(SVG + "g")
    rows = CARDS[slug]["steps"]
    rects = [node for node in drawing.findall(SVG + "rect") if node.get("class") == "f-card s-line"]
    values = [tuple(float(node.get(key)) for key in ("x", "y", "width", "height")) for node in rects]
    boxes = [value for node, value in zip(rects, values) if node.get("rx") == "10"]
    pills = [value for node, value in zip(rects, values) if node.get("rx") == "11"]
    groups = [node for node in drawing.findall(SVG + "g") if node.get("clip-path")]
    cards = {
        row["id"]: {"box": box, "texts": [(node.text, float(node.get("x")), float(node.get("y")))
                                          for node in group.findall(SVG + "text") if "mono" in node.get("class")]}
        for row, box, group in zip(rows, boxes, groups, strict=True)
    }
    wires = [node.get("d") for node in drawing.findall(SVG + "path")]
    tips = [tuple(float(v) for v in node.get("points").split()[0].split(",")) for node in drawing.findall(SVG + "polygon")]
    height = float(root.get("height")) - 64 - 16
    return cards, wires, tips, pills, height


def points(path):
    """Points along an SVG path of M, L, Q and C commands."""
    at, along = None, []
    for command, numbers in re.findall(r"([MLQC])([^MLQC]*)", path):
        values = [float(v) for v in numbers.split()]
        ends = [at, *zip(values[::2], values[1::2])] if at else list(zip(values[::2], values[1::2]))
        for step_ in range(41 if at else 0):
            row = ends
            while len(row) > 1:
                row = [tuple(a + (b - a) * step_ / 40 for a, b in zip(p, q)) for p, q in zip(row, row[1:])]
            along.append(row[0])
        at = ends[-1]
    return along


def on_edge(point, box, slack=1.5):
    (px, py), (x, y, w, h) = point, box
    near = min(abs(px - x), abs(px - x - w), abs(py - y), abs(py - y - h)) <= slack
    return near and x - slack <= px <= x + w + slack and y - slack <= py <= y + h + slack


def check_wires(cards, wires, tips, count):
    """Against the boxes the pane draws: wires leave and reach card edges, and never run across a card."""
    boxes = [shown["box"] for shown in cards.values()]
    assert len(wires) == len(tips) == count, (len(wires), len(tips), count)
    for path, tip in zip(wires, tips):
        along = points(path)
        assert any(on_edge(along[0], box) for box in boxes) and any(on_edge(tip, box) for box in boxes), (path, tip, boxes)
        for px, py in along:
            assert not any(x + 1.5 < px < x + w - 1.5 and y + 1.5 < py < y + h - 1.5 for x, y, w, h in boxes), (path, px, py)


def s1_short_model_is_whole(t):
    _, cards = open_cards(t, "cards-short")
    check_shown(cards, CARDS["cards-short"])
    assert [text for text, _ in cards["build"]["lines"]] == ["Claude Code · opus-5-6 · high"]


def s2_long_model_wraps_in_full(t):
    workflow = CARDS["cards-long"]
    _, cards = open_cards(t, "cards-long")
    assert len(BUILD) == 64 and len(LONG.split("/")[1]) > 100
    check_shown(cards, workflow)
    lines = [text for text, _ in cards[BUILD]["lines"]]
    # Breaks fall after a separator: the effort leaves at " · ", the name at "-".
    assert len(lines) > 3 and all(text.endswith(("-", " ·")) for text in lines[:-1]), lines
    assert cards["end"]["box"][1] > max(cards[name]["box"][1] + cards[name]["box"][3] for name in (BUILD, "endless", "wide"))


def s3_narrow_columns_and_wires(t, downloads):
    workflow = CARDS["cards-wide"]
    canvas, cards = open_cards(t, "cards-wide")
    assert len({cards[name]["box"][1] for name in SIX}) == 1 and cards["worker-1"]["box"][2] == 160, cards
    check_shown(cards, workflow)
    assert [text for text, _ in cards["worker-1"]["lines"]] == ["Claude Code ·", "opus-5-6 · high"]
    drawn, wires, tips, _, height = export_cards(t, downloads, "cards-wide")
    assert abs(canvas[3] - height) <= 0.5, (canvas, height)
    check_wires(cards, wires, tips, len(workflow["edges"]))
    for name, shown in cards.items():
        assert all(abs(a - b) <= 0.5 for a, b in zip(shown["box"], drawn[name]["box"])), (name, shown["box"], drawn[name]["box"])


def s4_export_has_every_line(t, downloads):
    for slug in ("cards-short", "cards-long", "cards-wide"):
        workflow = CARDS[slug]
        canvas, shown = open_cards(t, slug)
        drawn, wires, tips, pills, height = export_cards(t, downloads, slug)
        assert abs(canvas[3] - height) <= 0.5, (slug, canvas, height)
        check_wires(shown, wires, tips, len(workflow["edges"]))
        assert not any(overlap(pill, box["box"]) for pill in pills for box in drawn.values()), (slug, pills)
        for row in workflow["steps"]:
            card_, (x, y, w, h) = drawn[row["id"]], drawn[row["id"]]["box"]
            (_, _, id_at), lines = card_["texts"][0], card_["texts"][1:]
            assert "".join(text for text, _, _ in lines) == shown_line(row), (row["id"], lines)
            assert [text.rstrip() for text, _, _ in lines] == [text for text, _ in shown[row["id"]]["lines"]], (row["id"], lines)
            assert not any("…" in text for text, _, _ in lines), lines
            for text, left, baseline in lines:
                # 9.5px mono: 0.6 of the size per character, a full em for the Chinese ones.
                width = sum(9.5 if ord(c) > 0x2E80 else 5.7 for c in text.rstrip())
                assert x + 4 < left and left + width <= x + w and id_at < baseline <= y + h - 3, (row["id"], text, left, baseline)


def s5_ordinary_rows_stay_compact(t):
    _, cards = open_cards(t, "cards-plain")
    check_shown(cards, CARDS["cards-plain"])
    boxes = [cards[name]["box"] for name in ("plan", "build", "check", "ship")]
    # One model line per card: 12px over a card without a model, which is 3px shorter than the old fixed 84.
    assert [box[3] for box in boxes] == [93, 93, 81, 81], boxes
    assert [b[1] - a[1] for a, b in zip(boxes, boxes[1:])] == [145, 145, 133], boxes


def s6_retry_loops_and_long_labels_are_drawn(t, downloads):
    for slug in ("cards-loop", "cards-label"):
        _, cards = open_cards(t, slug)
        check_shown(cards, CARDS[slug])
        _, wires, tips, _, _ = export_cards(t, downloads, slug)
        assert len(wires) == len(tips) == len(CARDS[slug]["edges"]), (slug, len(wires), len(tips))
        if slug == "cards-loop":
            tops = [cards[name]["box"][1] for name in ("check", "repair", "retest", "done")]
            assert tops == sorted(set(tops)), tops


def verify_cards(t, work):
    downloads = work / "home" / "Downloads"
    t.ctl("size 1600 1800 1")
    captures = []
    s1_short_model_is_whole(t)
    s2_long_model_wraps_in_full(t)
    captures.append(Path(t.ctl("shot cards-long")["png"]))
    s3_narrow_columns_and_wires(t, downloads)
    captures.append(Path(t.ctl("shot cards-wide")["png"]))
    for path in downloads.glob("cards-*.svg"):
        path.unlink()
    s4_export_has_every_line(t, downloads)
    s5_ordinary_rows_stay_compact(t)
    s6_retry_loops_and_long_labels_are_drawn(t, downloads)
    print("Tern studio: links that repeat a step and long labels are drawn.")
    print("Tern studio: model and effort are whole on every card and in the SVG; rows grow only as far as their text.")
    return captures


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
        write_cards(checkout)
        with serve(work, checkout, env) as t:
            captures = drive(t, work, checkout, target)
            captures += tuple(verify_cards(t, work))
        assert ratings.read_bytes() == cached
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
