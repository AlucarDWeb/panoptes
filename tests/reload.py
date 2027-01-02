"""Tern reloads Panoptes when its own folder changes. It must come back where it was, in headless Tern."""

import json
import subprocess
import sys

from harness import stand_ins
from p1 import LEGACY, SLUG, check_roles, expected_v2_bytes, sandbox, serve, until
from p2 import select

TITLE = "Inspect input after reload"


def reloads(work):
    log = work / "unloads.log"
    return len(log.read_text("utf-8").splitlines()) if log.exists() else 0


def reloaded(t, work, before):
    until(lambda: reloads(work) > before, "a plugin reload", timeout=10)
    t.ctl("wait 600")
    t.settle()


def count_reloads(work):
    """Note every real reload, outside the watched folder."""
    with (work / "package" / "host.luau").open("a", encoding="utf-8") as host:
        host.write(f"""
tern.on("unload", function()
    tern.process.run({{ "sh", "-c", "echo x >> '{work / "unloads.log"}'" }}, {{}}, function() end)
end)
""")


def touch(t, work):
    """Change a file in the plugin's folder, as an agent working on Panoptes would."""
    before = reloads(work)
    (work / "package" / "note.txt").write_text(f"{before}\n", "utf-8")
    reloaded(t, work, before)


def save(t, work, slug):
    t.click(".pa-action-preview")
    t.expect(".pa-editor", "Check")
    before = reloads(work)
    t.click(".pa-action-save")
    reloaded(t, work, before)
    t.expect(".pa-notice", "Saved " + slug)
    t.expect(".pa-skill-picker", slug)
    t.expect(".pa-stage", "Saved")
    t.expect(".pa-pull", "Create a pull request on GitHub")


def start(t, package):
    t.ctl("size 1440 1100 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance light")
    t.ctl("plugins load " + json.dumps(str(package)))
    t.ctl("plugins run plugin.panoptes.open")
    t.fill("path", package)
    t.click(".pa-action-choose")


def saves(t, work, package, target):
    t.open_skill(SLUG)
    t.click(".pa-action-edit")
    select(t, "step", "step-1")
    t.fill("step-title", TITLE)
    save(t, work, SLUG)
    t.expect(".pa-map", TITLE)
    assert TITLE in target.read_text("utf-8")
    until(lambda: t.ctl("tree .pa-notice")["count"] == 0, "the notice to leave by itself", timeout=10)

    t.click(".pa-action-new")
    t.click('[data-pa-template="research"]')
    save(t, work, "research-question")
    t.expect(".pa-map", "4 steps · 3 links")
    check_roles(package / ".agents/skills/research-question/SKILL.md")
    # The saved workflow can be edited and saved again: its revision is the new one.
    t.click(".pa-action-edit")
    select(t, "step", "report")
    t.fill("step-title", "Short report")
    save(t, work, "research-question")
    t.expect(".pa-map", "Short report")


def drafts(t, work, target):
    before = target.read_bytes()
    t.open_skill(SLUG)
    t.click(".pa-action-edit")
    select(t, "step", "step-2")
    t.fill("step-title", "Not saved yet")
    t.click(".pa-action-toggle-carly")
    t.fill("carly-brief", "Add a gate")
    t.click("#pa-model")
    t.expect(".pa-model-drawer", "Spare Model")
    touch(t, work)
    t.expect(".pa-stage", "Editing")
    t.expect(".pa-map", "Not saved yet")
    t.expect(".pa-model-drawer", "Spare Model")
    assert t.value("carly-brief") == "Add a gate" and target.read_bytes() == before
    # A waiting request cannot survive, and says so.
    t.click(".pa-action-ask-carly")
    t.expect(".pa-carly-review", "Sent")
    touch(t, work)
    t.expect(".pa-carly-review", "Expired. Ask Carly again.")
    t.click(".pa-action-cancel-edit")

    t.open_skill("legacy")
    t.click(".pa-action-convert")
    t.fill("conversion-json", '{"version": 2}')
    touch(t, work)
    assert t.value("conversion-json") == '{"version": 2}'
    t.click(".pa-action-cancel-conversion")


def lost(t, work, target):
    """The reload comes while the write is held up, and the write never happens."""
    before, held = target.read_bytes(), work / "held"
    t.open_skill(SLUG)
    t.click(".pa-action-edit")
    select(t, "step", "step-1")
    t.fill("step-title", TITLE)
    t.click(".pa-action-preview")
    t.expect(".pa-editor", "Check changes")
    held.touch()
    t.click(".pa-action-save")
    until(lambda: held.read_text("utf-8") == "write", "a write that waits")
    touch(t, work)
    t.expect(".pa-error", "Panoptes reloaded before the save finished")
    t.expect(".pa-editor", "Check changes", TITLE)
    assert target.read_bytes() == before
    held.unlink()
    save_again = reloads(work)
    t.click(".pa-action-save")
    reloaded(t, work, save_again)
    t.expect(".pa-notice", "Saved " + SLUG)
    assert TITLE in target.read_text("utf-8")


def scenario(delay, drive):
    with sandbox() as (work, _, env):
        # The loaded package is also the checkout, as when Panoptes edits its own skills.
        package = work / "package"
        subprocess.run(["git", "init", "-q"], cwd=package, env=env, check=True)
        subprocess.run(["git", "remote", "add", "origin", "https://github.com/acme/widgets"], cwd=package, env=env, check=True)
        for slug, contents in ((SLUG, expected_v2_bytes()), ("legacy", LEGACY)):
            path = package / ".agents" / "skills" / slug / "SKILL.md"
            path.parent.mkdir(parents=True)
            path.write_bytes(contents)
        stand_ins(work, package)
        # Hold the reply of a finished write, so that the reload comes before the confirmation.
        storage, reply = package / "storage.py", "    print(json.dumps(result))"
        source = storage.read_text("utf-8")
        assert source.count(reply) == 1
        source = source.replace(reply, f"    if result == {{}}: __import__('time').sleep({delay})\n" + reply)
        # While the file "held" exists, a write says so in it and then ends without writing.
        call, held = "        result = operate(json.load(sys.stdin))\n", str(work / "held")
        assert source.count(call) == 1
        storage.write_text(source.replace(call, f"""        request = json.load(sys.stdin)
        if request["op"] in ("update", "publish") and os.path.exists({held!r}):
            with open({held!r}, "w") as note:
                note.write("write")
            __import__("time").sleep(5)
            sys.exit(1)
        result = operate(request)
"""), "utf-8")
        count_reloads(work)
        with serve(work, package, env) as t:
            start(t, package)
            drive(t, work, package, package / ".agents" / "skills" / SLUG / "SKILL.md")


def main():
    parts = sys.argv[1:] or ["saves", "early", "lost", "drafts"]
    if "saves" in parts:
        scenario(0, saves)
        print("Tern reload: an edited and a new workflow stay open after a save, with a notice that leaves by itself.")
    if "early" in parts:
        scenario(1.5, saves)
        print("Tern reload: the same when the reload comes before the save is confirmed.")
    if "lost" in parts:
        scenario(0, lambda t, work, _, target: lost(t, work, target))
        print("Tern reload: a save that never reached the file says so, keeps the draft and works the second time.")
    if "drafts" in parts:
        scenario(0, lambda t, work, _, target: drafts(t, work, target))
        print("Tern reload: unsaved drafts, the model list and conversion text come back; a Carly request says it expired.")


if __name__ == "__main__":
    main()
