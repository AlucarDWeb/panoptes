"""Saving a workflow inside the loaded plugin package must keep Panoptes open across the reload."""

import json
import subprocess
import time

from p1 import SLUG, expected_v2_bytes, sandbox, serve
from p2 import select

TITLE = "Inspect input after reload"


def drive(t, package, target):
    t.ctl("size 1440 1100 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance light")
    t.ctl("plugins load " + json.dumps(str(package)))
    t.ctl("plugins run plugin.panoptes.open")
    t.expect(".pa-header", "Panoptes")
    t.fill("path", package)
    t.click(".pa-action-choose")
    t.expect(".pa-editor", SLUG)
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved")

    t.click(".pa-action-edit")
    select(t, "step", "step-1")
    t.fill("step-title", TITLE)
    t.click(".pa-action-preview")
    t.expect(".pa-editor", "Check changes")
    t.click(".pa-action-save")
    t.expect(".pa-notice", "Saved " + SLUG)
    t.expect(".pa-editor", "Saved", TITLE)

    # Writing under .agents/skills inside the loaded package reloads the plugin.
    time.sleep(2)
    t.expect(".pa-header", "Panoptes")
    t.expect(".pa-editor", "Saved", TITLE)
    t.expect(".pa-notice", "Saved " + SLUG)
    assert TITLE in target.read_text("utf-8")


def main():
    with sandbox() as (work, _, env):
        package = work / "package"
        subprocess.run(["git", "init", "-q"], cwd=package, env=env, check=True)
        target = package / ".agents" / "skills" / SLUG / "SKILL.md"
        target.parent.mkdir(parents=True)
        target.write_bytes(expected_v2_bytes())
        with serve(work, package, env) as t:
            drive(t, package, target)


if __name__ == "__main__":
    main()
