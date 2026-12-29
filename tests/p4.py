"""Exercise explicit conversion of a legacy skill in isolated headless Tern."""

import json
from pathlib import Path

from p1 import LEGACY, copy_shots, sandbox, serve, shot_destination, without_commands
from p2 import fixture, menu_choice

SLUG = "legacy-policy"
FRONTMATTER = b"\xef\xbb\xbf---\r\nname: legacy-policy\r\ndescription: An existing policy.\r\n---\r\n"
PROSE = (
    "\r\n# Consent\r\n\r\nAsk before launching. Preserve the café workflow.  \r\n\r\n"
    "````example\r\n```panoptes-workflow\r\nExample only.\r\n```\r\n````\r\n\r\n"
    "Do not touch the existing gates."
).encode()
ORIGINAL = FRONTMATTER + PROSE


def start(t, work, checkout):
    t.ctl("size 1420 1240 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance light")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    t.ctl("plugins run plugin.panoptes.open")
    t.expect(".pa-header", "Panoptes")
    t.fill("path", checkout)
    t.click(".pa-action-choose")
    t.expect(".pa-editor", SLUG)


def open_draft(t):
    t.click(".pa-action-convert")
    t.fill("conversion-json", json.dumps(fixture(), indent=2))
    t.click(".pa-action-load-conversion")
    t.expect(".pa-editor", "Converting", "6 steps · 7 links")


def repair_and_preview(t, *, keyboard=False):
    mixed = '[data-pa-review-route="mixed"]'
    solo = '[data-pa-review-route="solo"]'
    t.view("settings")
    t.expect(mixed, "With fixture/sol", "Sol reviews")
    t.expect(solo, "Without fixture/sol", "Sol reviews")
    t.ctl("a11y scroll-into-view " + json.dumps(mixed))
    if keyboard:
        t.ctl("a11y focus " + json.dumps(mixed))
        t.ctl("key Enter")
    else:
        t.click(mixed)
    t.expect(".pa-graph-editor .pa-inspector", "Reviewer", "Complexity", "mixed")
    menu_choice(t, "destination", "Astra reviews")
    t.expect("#pa-destination", "Astra reviews")
    t.view("settings")
    t.expect(mixed, "Astra reviews", "fixture/old-review", "With fixture/sol")
    t.expect(solo, "Without fixture/sol", "Sol reviews", "fixture/sol · medium")
    t.click(".pa-action-preview")
    t.expect(".pa-editor", "Check conversion", "Changes")
    diff = t.expect(".pa-markdown", "@@ -4,0 +5,", "+```panoptes-workflow", '"to": "astra"')
    assert "Ask before launching" not in diff and "Example only" not in diff, diff
    assert t.ctl("tree .pa-markdown .pa-removed")["count"] == 1  # unified diff file header only


def drive(t, work, checkout, target, sibling):
    start(t, work, checkout)
    t.open_skill("broken-policy")
    t.expect(".pa-editor", "Read only · invalid")
    assert t.ctl("tree .pa-action-convert")["count"] == 0
    t.open_skill("unfinished-frontmatter")
    t.expect(".pa-editor", "Read only · legacy")
    assert t.ctl("tree .pa-action-convert")["count"] == 0
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Read only · legacy", "Ask before launching")
    t.expect(".pa-header-actions", "Convert")
    t.click(".pa-action-convert")
    t.expect(".pa-editor", "Workflow JSON", "You will check the change before saving.")
    t.fill("conversion-json", "{invalid")
    t.click(".pa-action-load-conversion")
    t.expect(".pa-error", "Paste a workflow as JSON")
    t.click(".pa-action-cancel-conversion")
    t.expect(".pa-editor", "Read only · legacy")
    assert target.read_bytes() == ORIGINAL

    open_draft(t)
    t.click(".pa-action-preview")
    t.expect(".pa-error", "Self-review", "DeepSeek builds", "Sol takes over", "fixture/sol")
    assert t.ctl("tree .pa-action-save")["count"] == 0 and target.read_bytes() == ORIGINAL
    witness = Path(t.ctl("shot p4-counterexample")["png"])
    repair_and_preview(t)
    diff = Path(t.ctl("shot p4-conversion")["png"])
    assert target.read_bytes() == ORIGINAL
    changed = FRONTMATTER + PROSE.replace(b"Ask before launching", b"Concurrent change: ask before launching", 1)
    target.write_bytes(changed)
    t.click(".pa-action-save")
    t.expect(".pa-error", "changed outside Panoptes")
    assert target.read_bytes() == changed

    t.open_skill(SLUG)
    t.expect(".pa-editor", "Read only · legacy", "Concurrent change")
    open_draft(t)
    repair_and_preview(t, keyboard=True)
    t.click(".pa-action-save")
    t.expect(".pa-notice", f"Saved {SLUG}")
    saved = target.read_bytes()
    assert b"\n" not in saved.replace(b"\r\n", b""), "One kind of line ending, also in the commands"
    assert b"\r\n```\r\n\r\n<!-- panoptes:commands" in saved
    saved = without_commands(saved)
    assert saved.startswith(FRONTMATTER) and saved.endswith(changed[len(FRONTMATTER):])
    block = saved[len(FRONTMATTER):-(len(changed) - len(FRONTMATTER))]
    opening, closing = b"\r\n```panoptes-workflow\r\n", b"\r\n```\r\n\r\n"
    assert block.startswith(opening) and block.endswith(closing) and block.count(b"```panoptes-workflow") == 1
    expected = fixture()
    next(edge for edge in expected["edges"] if edge["id"] == "mixed")["to"] = "astra"
    assert json.loads(block[len(opening):-len(closing)]) == expected
    assert sibling.read_bytes() == LEGACY

    t.open_skill("untouched")
    t.expect(".pa-editor", "Read only · legacy", "Legacy invocation guide")
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved")
    assert t.ctl("tree [data-pa-edge]")["count"] == 0
    assert t.ctl("tree .pa-action-convert")["count"] == 0
    t.view("settings")
    t.expect('[data-pa-review-route="mixed"]', "With fixture/sol", "Astra reviews", "fixture/old-review")
    t.expect('[data-pa-review-route="solo"]', "Without fixture/sol", "Sol reviews")
    assert t.ctl("tree .pa-switch")["count"] == 0, "Saved settings are read-only"
    t.click('[data-pa-review-route="mixed"]')
    t.expect(".pa-inspector", "Reviewer", "Astra reviews", "Edit this link")
    t.click(".pa-inspector .pa-action-edit")
    t.expect(".pa-inspector #pa-destination", "Astra reviews")
    t.view("settings")
    wide = Path(t.ctl("shot review-routing")["png"])
    t.ctl("size 500 1160 1")
    t.ctl("appearance dark")
    t.ctl("reduce-motion on")
    t.click('[data-pa-review-route="mixed"]')
    t.expect(".pa-inspector", "Link", "mixed")
    assert t.rect(".pa-inspector")[1] >= t.rect(".pa-map")[1] + t.rect(".pa-map")[3], "Narrow layout stacks the inspector"
    t.view("settings")
    narrow = Path(t.ctl("shot review-routing-narrow")["png"])
    assert without_commands(target.read_bytes()) == saved
    print("Tern: review routing shows each author condition and reviewer in Settings; pointer and keyboard open the link in Flow; narrow layout stacks it.")
    print("Tern P4: explicit conversion refused invalid JSON and self-review; preview showed only the new managed block; stale save was refused.")
    print("Tern P4: both review routes reopened; the original frontmatter, prose and other legacy skill were byte-identical.")
    return witness, diff, wide, narrow


def main():
    shots = shot_destination(__doc__)
    with sandbox() as (work, checkout, env):
        skills = checkout / ".agents" / "skills"
        targets = {}
        for slug, contents in (
            (SLUG, ORIGINAL), ("untouched", LEGACY),
            ("broken-policy", LEGACY + b"\n```panoptes-workflow\nnot JSON\n```\n"),
            ("unfinished-frontmatter", b"---\nname: unfinished-frontmatter\n"),
        ):
            path = skills / slug / "SKILL.md"
            path.parent.mkdir(parents=True)
            path.write_bytes(contents)
            targets[slug] = path
        with serve(work, checkout, env) as t:
            captures = drive(t, work, checkout, targets[SLUG], targets["untouched"])
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
