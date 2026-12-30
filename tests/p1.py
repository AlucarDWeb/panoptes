"""Run the P1 scenario with real Tern input and production omp discovery."""

import argparse
import contextlib
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = (
    "plugin.toml", "host.luau", "window.luau", "ui.luau", "pane.css",
    "controls.luau", "roles.luau", "harnesses.luau", "templates.luau", "svg.luau", "workflow.luau", "commands.luau", "guide.luau", "storage.luau", "storage.py", "editor.luau",
    "labels.luau", "flow-order.luau", "flow-layout.luau", "flow-map.luau", "inspector.luau", "graph-ui.luau",
    "proposal.luau", "carly-host.luau", "carly-window.luau", "experiment.luau", "results.luau",
)
LEGACY = b"---\nname: legacy\ndescription: An existing legacy skill.\n---\n\nLegacy invocation guide.\n"
SLUG = "p1-synthetic"
TITLE = "Synthetic Review"
DESCRIPTION = 'Inspect a synthetic input: "review" only.'
GRAPH = {
    "version": 1,
    "title": TITLE,
    "entry": "step-1",
    "steps": [{"id": "step-1", "title": "Inspect input"}, {"id": "step-2", "title": "Review output"}],
    "edges": [{"id": "edge-1", "from": "step-1", "to": "step-2"}],
}


# What the studio saves for the same workflow.
GRAPH_V2 = {
    "version": 2,
    "title": TITLE,
    "entry": "step-1",
    "separateAuthors": True,
    "steps": [{**step, "kind": "task"} for step in GRAPH["steps"]],
    "edges": [{**GRAPH["edges"][0], "outcome": "always"}],
}


def expected_bytes():
    """A version 1 skill, as Panoptes used to write them."""
    return (
        f"---\nname: {json.dumps(SLUG)}\ndescription: {json.dumps(DESCRIPTION)}\n---\n\n"
        "## Invocation\n\n"
        f"Invoke this skill by name (`{SLUG}`) and provide the workflow input.\n"
        "The workflow definition below describes the steps and their transition.\n\n"
        f"```panoptes-workflow\n{json.dumps(GRAPH, indent=2, sort_keys=True)}\n```\n"
    ).encode()


def expected_v2_bytes():
    return expected_bytes().replace(
        b"describes the steps and their transition.", b"describes the steps, roles, skills and links.\n\n"
        b"**You are the runner.** You start the steps and pass on their results. A step with a `model` is\n"
        b"never yours: start a new agent on that model, even for the first step and even if you run on the\n"
        b"same model. Before that, do not investigate, edit or review anything yourself. You do only the\n"
        b"steps without a `model`. Read \xc2\xabHow to run it\xc2\xbb below the definition before you start.",
    ).replace(json.dumps(GRAPH, indent=2, sort_keys=True).encode(), json.dumps(GRAPH_V2, indent=2, sort_keys=True).encode()) + b"\n" + run_guide()


def check_roles(target):
    """The runner reads who does each step before the definition, and the full rules after it."""
    before, after = target.read_bytes().split(b"```panoptes-workflow\n", 1)
    assert b"**You are the runner.**" in before and b"never yours: start a new agent on that model" in before, before
    assert after.endswith(run_guide()) and b"**Roles.**" in run_guide(), after


def without_commands(data):
    """A file without the commands that Panoptes writes in it, and without the blank line above them."""
    return re.sub(rb"\r?\n<!-- panoptes:commands.*?<!-- /panoptes:commands -->\r?\n", b"", data, count=1, flags=re.S)


def run_guide():
    return (ROOT / "guide.luau").read_bytes().split(b"return [==[\n", 1)[1].split(b"]==]", 1)[0]


class Tern:
    def __init__(self, path):
        self.path = path

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.settimeout(20)
        self.sock.connect(str(self.path))
        self.replies = self.sock.makefile("r", encoding="utf-8")
        return self

    def close(self):
        self.replies.close()
        self.sock.close()

    def request(self, command):
        self.sock.sendall((command + "\n").encode())
        raw = self.replies.readline()
        assert raw, f"Tern closed during {command}"
        return json.loads(raw)

    def ctl(self, command):
        reply = self.request(command)
        assert reply["ok"], f"{command}: {reply}"
        return reply

    def expect(self, selector, *needles):
        query = "tree " + selector + ", " + selector + " *"

        def visible():
            nodes = self.ctl(query)["nodes"]
            text = "\n".join(node.get("text", "") for node in nodes)
            if all(needle in text for needle in needles):
                return text
            return None

        return until(visible, f"{selector}: {needles}", lambda: self.ctl(query + ", .plugin-mount, [role=alert]"))

    def click(self, selector):
        ready = f"{selector}:not([disabled])"
        until(lambda: self.ctl("tree " + ready)["count"] > 0, f"enabled control {selector}")
        # The accessibility tree can trail a render by a frame.
        until(lambda: self.request("a11y scroll-into-view " + json.dumps(ready))["ok"], f"reachable control {selector}")
        self.ctl("wait 60")
        self.ctl("click " + json.dumps(ready))

    def settle(self):
        """Wait out file and Git work: clicks are ignored while it runs."""
        until(lambda: self.ctl("tree .pa-busy")["count"] == 0, "idle Panoptes")

    def view(self, name):
        self.click(f'[data-pa-view="{name}"]')
        self.expect(f'[data-pa-view="{name}"][aria-selected="true"]', name.capitalize())

    def value(self, key):
        return self.ctl(f"tree #pa-{key}")["nodes"][0]["value"]

    def switch_folder(self, path):
        self.settle()
        if self.ctl("tree #pa-path")["count"] == 0:
            self.click(".pa-source-picker")
        self.fill("path", path)
        self.click(".pa-action-choose")

    def close_skills(self):
        self.click(".pa-skill-picker")
        until(lambda: self.ctl("tree .pa-skill-popover")["count"] == 0, "closed workflow picker")

    def open_skill(self, slug):
        self.settle()
        selector = f'[data-pa-skill="{slug}"]'
        if self.ctl("tree " + selector)["count"] == 0:
            self.click(".pa-skill-picker")
        self.click(selector)

    def rect(self, selector):
        nodes = self.ctl("tree " + selector)["nodes"]
        assert len(nodes) == 1, (selector, nodes)
        return nodes[0]["rect"]

    def fill(self, key, value):
        selector = f"#pa-{key}"
        ready = f"{selector}:not([disabled])"
        self.click(selector)
        self.ctl(f"a11y set-value {json.dumps(ready)} {json.dumps(str(value), ensure_ascii=False)}")
        shown = self.ctl("tree " + ready)["nodes"][0]["value"]
        assert shown == str(value), (key, shown, value)


def until(f, description, details=lambda: "", timeout=6):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = f()
        if result:
            return result
        time.sleep(0.1)  # at 0.03 the queries starve headless Tern's own document save for seconds
    raise AssertionError(f"Not observed: {description}: {details()}")


def verify_theme_switch(t, env):
    catalog = json.loads(subprocess.check_output(["tern", "themes"], env=env, text=True, timeout=5))
    palettes = {theme["name"]: theme["tokens"] for theme in catalog}

    def choose_and_compare(name):
        t.ctl("theme " + name)
        t.ctl("wait 180")
        state = t.ctl("state")
        assert state["theme"] == "dark" and state["theme_dark"] == name.removeprefix("dark-")
        assert state["focused"]["id"] == pane
        for selector, prop, token in (
            (".pa-page", "backgroundColor", "--tv-bg"),
            (".pa-editor", "backgroundColor", "--bg-4"),
            (".pa-markdown", "backgroundColor", "--bg-1"),
            (".pa-node-entry", "backgroundColor", "--bg-4"),
            (".pa-map .pa-edge-dot", "backgroundColor", "--accent"),
            (".pa-action-save", "color", "--accent-ink"),
            (".pa-markdown", "color", "--t1"),
        ):
            elements = t.ctl("dump " + selector)["elements"]
            assert len(elements) == 1, (selector, elements)
            color = bytes.fromhex(palettes[name][token].removeprefix("#"))
            expected = f"rgb({color[0]}, {color[1]}, {color[2]})"
            actual = elements[0][prop]
            assert actual == expected, (name, selector, prop, actual, expected)
        t.expect(".pa-editor", "Check & save", TITLE)

    pane = t.ctl("state")["focused"]["id"]
    t.ctl("appearance dark")
    choose_and_compare("dark-gruvbox")
    gruvbox_png = Path(t.ctl("shot gruvbox-preview")["png"])
    choose_and_compare("dark-nord")
    nord_png = Path(t.ctl("shot nord-preview")["png"])
    choose_and_compare("dark-gruvbox")
    t.ctl("appearance light")
    print("Tern: Gruvbox → Nord → Gruvbox on the same open preview; rendered colors match the native catalog.")
    return gruvbox_png, nord_png


def drive(t, work, checkout, legacy, env):
    t.ctl("size 1220 900 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance light")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    t.ctl('palette "Open Panoptes"')
    t.ctl("key Enter")
    t.expect(".pa-header", "Panoptes")
    assert "Panoptes" in json.dumps(t.ctl("state")["tabs"]), "Panoptes did not open a tab"
    t.fill("path", checkout)
    t.click(".pa-action-choose")
    t.expect(".pa-skills-workflows", "Workflows", "unknown", "broken")
    t.expect(".pa-skills-others", "Other skills", "legacy")
    t.click(".pa-skill-picker")
    t.fill("skill-query", "LEG")
    t.expect(".pa-skill-popover .pa-skills-others", "legacy")
    until(lambda: t.ctl("tree .pa-skill-popover .pa-skills-workflows")["count"] == 0, "filtered workflows")
    t.fill("skill-query", "nothing-like-this")
    t.expect(".pa-skill-popover", "No matches for")
    t.close_skills()
    t.open_skill("legacy")
    t.expect(".pa-editor", "Read only · legacy", "Legacy invocation guide.")
    t.expect(".pa-skill-picker", "legacy")
    t.click(".pa-skill-picker")
    t.expect('.pa-skill-popover [aria-current="true"]', "legacy", "✓")
    t.close_skills()
    assert t.ctl("tree .pa-action-save")["count"] == 0
    t.open_skill("unknown")
    t.expect(".pa-editor", "This workflow version is not supported.")
    t.open_skill("broken")
    t.expect(".pa-editor", "This file has more than one workflow block.")
    t.open_skill("duplicate-id")
    t.expect(".pa-editor", "Each step needs a unique ID.")
    t.open_skill("missing-endpoint")
    t.expect(".pa-editor", "The link must go from the first step")

    new = ".pa-action-new"
    preview = ".pa-action-preview"
    save = ".pa-action-save"
    back = ".pa-action-back"
    target = legacy.parent.parent / SLUG / "SKILL.md"

    # One creation flow: the full studio with a starter graph and Carly's prompt already open.
    t.click(new)
    t.expect(".pa-carly-drawer", "Ask Carly")
    t.expect(".pa-map", "Prepare", "Review", "2 steps · 1 link")
    t.fill("workflow-title", TITLE)
    t.click(preview)
    t.expect(".pa-create-strip .pa-error", "Use a short name")
    t.fill("edit-slug", SLUG)
    t.click(preview)
    t.expect(".pa-create-strip .pa-error", "Add a description")
    t.fill("edit-description", DESCRIPTION)
    t.fill("step-title", GRAPH["steps"][0]["title"])
    t.click('[data-pa-step="step-2"]')
    t.expect('[data-pa-step="step-2"][aria-pressed="true"]', "step-2")
    t.fill("step-title", GRAPH["steps"][1]["title"])
    t.expect(".pa-map", "Inspect input", "Review output")
    draft_png = Path(t.ctl("shot draft")["png"])
    t.fill("edit-slug", "../escaped")
    t.click(preview)
    t.expect(".pa-error", "Use a short name")
    assert not (legacy.parent.parent.parent / "escaped").exists()
    t.fill("edit-slug", "legacy")
    t.click(preview)
    t.expect(".pa-error", "A workflow named legacy already exists.")
    assert legacy.read_bytes() == LEGACY
    t.fill("edit-slug", "outside-link")
    t.click(preview)
    t.expect(".pa-error", "A workflow named outside-link already exists.")
    assert list((work / "outside").iterdir()) == []

    t.fill("edit-slug", SLUG)
    t.ctl("freeze-anims")
    t.click(preview)
    t.expect(".pa-stage", "Check & save")
    t.ctl("motion-at 340")
    pulse_png = Path(t.ctl("shot pulse")["png"])
    t.ctl("thaw")
    t.ctl("wait 850")
    t.expect(".pa-editor", "Check & save", TITLE, "Invoke this skill")
    assert not target.exists(), "Preview wrote the target"
    preview_png = Path(t.ctl("shot preview")["png"])
    theme_pngs = verify_theme_switch(t, env)

    # A name reserved after the preview must also be rejected at Save.
    target.parent.mkdir()
    target.write_bytes(b"second writer\n")
    t.click(save)
    t.expect(".pa-error", "A workflow named " + SLUG + " already exists.")
    assert target.read_bytes() == b"second writer\n"
    target.unlink()
    target.parent.rmdir()

    # A skills directory swapped for an external symlink after Preview is not followed at Save.
    t.click(back)
    t.click(preview)
    t.expect(".pa-editor", "Check & save")
    skills = legacy.parent.parent
    parked = skills.with_name("skills-original")
    skills.rename(parked)
    skills.symlink_to(work / "outside", target_is_directory=True)
    t.click(save)
    t.expect(".pa-error", "links are not followed")
    assert list((work / "outside").iterdir()) == []
    skills.unlink()
    parked.rename(skills)

    t.click(back)
    t.click(preview)
    t.expect(".pa-editor", "Check & save")
    t.click(save)
    t.expect(".pa-notice", "Saved " + SLUG)
    assert target.read_bytes() == expected_v2_bytes(), target.read_bytes()
    check_roles(target)
    print("Tern: saved bytes match the expected Markdown exactly; 1 JSON fence; invalid slug and duplicate names refused.")

    t.expect(".pa-editor", "Saved", TITLE)
    t.click(new)
    t.expect(".pa-stage", "New workflow")
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved", TITLE)
    t.expect(".pa-map", "Inspect input", "step-1", "Review output", "step-2")
    t.ctl("wait 850")
    first, second = '[data-pa-step="step-1"]', '[data-pa-step="step-2"]'
    assert t.rect(first)[1] + t.rect(first)[3] < t.rect(second)[1], "Expected a top-to-bottom flowchart"
    reopened_png = Path(t.ctl("shot reopened")["png"])

    t.ctl("reduce-motion on")
    t.ctl("appearance dark")
    t.ctl("size 610 980 1")
    t.open_skill("legacy")
    t.expect(".pa-editor", "Read only · legacy")
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved", TITLE)
    assert t.rect(first)[1] + t.rect(first)[3] < t.rect(second)[1], "Expected a top-to-bottom flowchart"
    assert t.ctl("tree .pa-flow-pulse")["count"] == 0, "Reduce Motion must hide the traveling pulse"
    reduced_png = Path(t.ctl("shot narrow-reduced")["png"])
    print("Tern: the saved flowchart runs top to bottom at both widths, without the traveling pulse under Reduce Motion.")
    t.ctl("size 1220 900 1")

    t.switch_folder(str(checkout) + "/../checkout")
    t.expect(".pa-error", "full folder path")
    t.switch_folder(work / "escape-checkout")
    t.expect(".pa-error", "links are not followed")
    assert list((work / "outside").iterdir()) == []
    assert target.read_bytes() == expected_v2_bytes() and legacy.read_bytes() == LEGACY
    print("Tern: dedicated tab; graph reopens; legacy/invalid/future skills read-only; traversal and symlink escapes refused at selection and Save.")

    prompt = subprocess.check_output(["omp", "render-system", "--print"], cwd=checkout, env=env, text=True, timeout=15)
    skills_section = prompt.split("<skills>", 1)[1].split("</skills>", 1)[0]
    assert f"- {SLUG}: {DESCRIPTION}" in skills_section.splitlines(), skills_section
    print("omp render-system --print: discovered", target.relative_to(checkout))
    return (draft_png, pulse_png, preview_png, *theme_pngs, reopened_png, reduced_png)


def running_in(work):
    """Processes whose environment points into this sandbox."""
    needle, found = os.fsencode(work), []
    for environ in Path("/proc").glob("[0-9]*/environ"):
        with contextlib.suppress(OSError):
            if needle in environ.read_bytes():
                found.append(environ.parent.name)
    return found


@contextlib.contextmanager
def sandbox():
    work = Path(tempfile.mkdtemp(prefix=".pt-", dir=ROOT))
    try:
        env = {k: os.environ[k] for k in ("PATH", "LANG", "LC_ALL", "STENCIL_GPU", "STENCIL_GPU_API") if k in os.environ}
        env.update(HOME=str(work / "home"), TERN_CONFIG_DIR=str(work / "profile"), TMPDIR=str(work),
                   XDG_RUNTIME_DIR=str(work / "runtime"), STENCIL_LOG_DIR=str(work / "logs"))
        for part in ("package", "home", "profile", "runtime", "checkout", "outside"):
            (work / part).mkdir(mode=0o700)
        for file in PACKAGE:
            shutil.copyfile(ROOT / file, work / "package" / file)
        # The user's Pi and Claude Code must not run from a test; a suite that needs one puts a stand-in here.
        storage = work / "package" / "storage.py"
        source, real = storage.read_text("utf-8"), 'shutil.which(name) or shutil.which(name, path=os.path.expanduser("~/.local/bin"))'
        assert source.count(real) == 1
        storage.write_text(source.replace(real, f'shutil.which(name, path={str(work / "bin")!r})'), "utf-8")
        checkout = work / "checkout"
        subprocess.run(["git", "init", "-q"], cwd=checkout, env=env, check=True)
        yield work, checkout, env
    finally:
        # An omp started by Tern outlives it for a moment and would recreate its home here.
        with contextlib.suppress(AssertionError):
            until(lambda: not running_in(work), "sandboxed processes to finish", timeout=15)
        shutil.rmtree(work)


@contextlib.contextmanager
def serve(work, checkout, env):
    endpoint = work / "tern.sock"
    with (work / "serve.log").open("w+") as log, subprocess.Popen(
        ["tern", "serve", "--control", str(endpoint), "--out", str(work / "shots")],
        cwd=checkout, env=env, stdout=log, stderr=subprocess.STDOUT,
    ) as process:
        try:
            until(lambda: endpoint.exists(), "Tern serve endpoint", timeout=30)  # suites may start side by side
            with contextlib.closing(Tern(endpoint).connect()) as t:
                try:
                    yield t
                finally:
                    t.ctl("quit")
            process.wait(timeout=5)
        except BaseException:
            process.terminate()
            log.seek(0)
            lines = log.readlines()
            print("".join([line for line in lines if " WARN " in line or " ERROR " in line] + lines[-16:]))
            raise


def shot_destination(description):
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument("--shots", type=Path, help="Copy verified PNGs into this directory inside the repository")
    return parser.parse_args().shots


def copy_shots(shots, captures):
    if shots:
        dest = shots.resolve()
        assert dest.is_relative_to(ROOT), "Shot output must stay inside Panoptes"
        dest.mkdir(parents=True, exist_ok=True)
        for png in captures:
            shutil.copyfile(png, dest / png.name)


def main():
    shots = shot_destination(__doc__)
    with sandbox() as (work, checkout, env):
        skills = checkout / ".agents" / "skills"

        def block(graph):
            return f"```panoptes-workflow\n{json.dumps(graph)}\n```\n".encode()

        for slug, contents in (
            ("legacy", LEGACY),
            ("unknown", block({"version": 99})),
            ("broken", block({}) * 2),
            ("duplicate-id", block({**GRAPH, "steps": [GRAPH["steps"][0]] * 2})),
            ("missing-endpoint", block({**GRAPH, "edges": [{**GRAPH["edges"][0], "to": "missing"}]})),
        ):
            (skills / slug).mkdir(parents=True)
            (skills / slug / "SKILL.md").write_bytes(contents)
        (skills / "outside-link").symlink_to(work / "outside", target_is_directory=True)
        (work / "escape-checkout").symlink_to(checkout, target_is_directory=True)
        with serve(work, checkout, env) as t:
            captures = drive(t, work, checkout, skills / "legacy" / "SKILL.md", env)
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
