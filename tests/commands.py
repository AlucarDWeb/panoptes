"""The commands that Panoptes writes in a skill: what they say, where they go and that they run."""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess

from harness import script, stored
from p1 import copy_shots, sandbox, serve, shot_destination, until, without_commands
from p2 import edge, fill_title, preview, save, select

FIRST, LAST = b"<!-- panoptes:commands", b"<!-- /panoptes:commands -->"
PART = re.compile(rb"<!-- panoptes:commands.*?<!-- /panoptes:commands -->\r?\n", re.S)
HEAD = b"---\nname: %s\n---\n\nText above.\n\n"
ODD = "fixture/it's|odd`name$(id)"
# What each step's command must hand to the shell: the program and its arguments.
ARGV = {
    "`build`": ("Pi", ["pi", "--model", "openrouter/~vendor/build-latest:free:high"]),
    "`build` (backup)": ("omp", ["omp", "--model", ODD + ":max"]),
    "`review`": ("Claude Code", ["env", "ANTHROPIC_MODEL=claude-opus-5-6", "claude", "--permission-mode", "dontAsk",
                                 "--allowedTools", "Read,Grep,Glob,Write", "--effort", "max"]),
    "`review` (backup)": ("Pi", ["pi", "--tools", "read,grep,find,ls,write", "--model", "fixture/judge:medium"]),
    "`check`": ("Claude Code", ["env", "ANTHROPIC_MODEL=claude-sonnet-5-6", "claude", "--permission-mode", "auto", "--effort", "low"]),
    "`second-review`": ("omp", ["omp", "--no-tools", "--tools", "read,grep,glob,write", "--model", "fixture/other-judge:low"]),
}


def model(selector, effort, harness=None, backup=None):
    return {"selector": selector, "effort": effort, **({"harness": harness} if harness else {}), **({"backup": backup} if backup else {})}


def graph():
    return {
        "version": 2, "title": "Commands", "entry": "plan", "separateAuthors": True,
        "steps": [
            {"id": "plan", "title": "Plan", "kind": "task"},
            {"id": "build", "title": "Build", "kind": "author",
             "model": model("openrouter/~vendor/build-latest:free", "high", "pi", model(ODD, "max"))},
            {"id": "review", "title": "Review", "kind": "review",
             "model": model("anthropic/claude-opus-5-6", "max", "claude-code", model("fixture/judge", "medium", "pi"))},
            {"id": "check", "title": "Check", "kind": "task", "model": model("anthropic/claude-sonnet-5-6", "low", "claude-code")},
            {"id": "second-review", "title": "Second review", "kind": "review", "model": model("fixture/other-judge", "low")},
        ],
        "edges": [edge("a", "plan", "build"), edge("b", "build", "review"), edge("c", "review", "check"), edge("d", "check", "second-review")],
    }


def omp_only():
    return {"version": 2, "title": "One model", "entry": "gate", "separateAuthors": True, "edges": [],
            "steps": [{"id": "gate", "title": "Gate", "kind": "task", "model": model("fixture/gate", "low")}]}


def fenced(graph_):
    return b"```panoptes-workflow\n" + json.dumps(graph_, indent=2, sort_keys=True).encode() + b"\n```"


def title(t, target, slug, text):
    """Change the title, save, and return the new bytes."""
    t.open_skill(slug)
    t.expect(".pa-editor", "Saved")
    t.click(".pa-action-edit")
    fill_title(t, text)
    preview(t)
    save(t, slug)
    assert stored(target)["title"] == text
    return target.read_bytes()


def commands_run(work, text):
    """Run the written commands as an agent would, with a stand-in for tern that records its arguments."""
    tools = work / "tools"
    script(tools / "tern", f"""exec python3 -I - "$@" <<'EOF'
import json, pathlib, sys
work, args = pathlib.Path({str(work)!r}), sys.argv[1:]
with open(work / "calls", "a") as calls:
    calls.write(json.dumps(args) + "\\n")
if args == ["inspect", "--json"]:
    blocks = lambda *ids: [{{"blocks": [{{"id": n}} for n in ids]}}]
    print(json.dumps({{"sessions": [{{"id": 4, "tabs": blocks(11, 12)}}, {{"id": 7, "tabs": blocks(21) + blocks(22)}}]}}))
elif args[:2] == ["agents", "wait"]:
    codes = json.loads((work / "codes").read_text())
    (work / "codes").write_text(json.dumps(codes[1:]))
    if codes[0] == 1:
        print("tern: the agent exited before the wait ended", file=sys.stderr)
    sys.exit(codes[0])
EOF
""")
    # The report arrives during a pause.
    script(tools / "sleep", f'mv "{work}/late" "{work}/report" 2>/dev/null; exit 0\n')
    words = {"SESSION": "7", "BLOCK": "31", "STEP": "build", "BRIEF": f"{work}/build-1.md", "REPORT": f"{work}/report"}
    once, open_, wait, again = re.search(r"```bash\n(.*?)\n```", text, re.S)[1].split("\n\n")
    rows = re.findall(r"^\| (`[a-z-]+`(?: \(backup\))?) \| ([^|]+) \| (`+)(.*)\3 \|$", text, re.M)
    assert [name for name, *_ in rows] == ["`build`", "`build` (backup)", "`review`", "`review` (backup)", "`check`", "`second-review`"], rows

    def run(shell, source, **more):
        for word, value in {**words, **more}.items():
            source = re.sub(rf"\b{word}\b", lambda _: value, source)
        (work / "calls").unlink(missing_ok=True)
        env = {**os.environ, "PATH": f"{tools}:{os.environ['PATH']}", "TERN_PANE": "22"}
        done = subprocess.run([shell, "-c", source], cwd=work / "outside", env=env, capture_output=True, text=True, timeout=20)
        calls = (work / "calls").read_text().splitlines() if (work / "calls").exists() else []
        return done.stdout.splitlines(), done.stderr, [json.loads(call) for call in calls]

    shells = [shell for shell in ("bash", "zsh") if shutil.which(shell)]
    assert shells, "need bash or zsh installed to verify generated commands"
    for shell in shells:
        out, _, _ = run(shell, once)
        assert out[0] == "7" and Path(out[1]).is_dir() and len(out) == 2, out
        Path(out[1]).rmdir()
        for name, harness, _, command in rows:
            command = command.replace("\\|", "|")
            assert (harness, ) == ARGV[name][:1], (name, harness)
            _, err, calls = run(shell, open_, COMMAND=command)
            assert calls == [["new", "tab", "7", "--json", "--cwd", str(work / "outside"), "--keep-open", "--", *ARGV[name][1],
                              f"Read {work}/build-1.md and follow it."], ["rename", "31", "build"]], (err, calls)
        assert run(shell, again)[2] == [["send", "31", "paste", f"Read {work}/build-1.md and follow it."], ["send", "31", "keys", "enter"]]

        def waits(codes, *, late=False):
            (work / "report").unlink(missing_ok=True)
            (work / "codes").write_text(json.dumps(codes))
            if late:
                (work / "late").write_text("Passed.\n")
            out, err, calls = run(shell, wait)
            assert all(call == ["agents", "wait", "31", "--timeout", "240"] for call in calls), calls
            return out, err, len(calls)

        # Idle at first because it has only just started, then done; still busy; never a report; closed.
        assert waits([0, 0], late=True) == (["no report yet", "done"], "", 2)
        assert waits([124]) == (["still working"], "", 1)
        assert waits([0] * 6) == (["no report yet"] * 6, "", 6)
        assert waits([1]) == ([], "tern: the agent exited before the wait ended\n", 1)
        print(f"Commands in {shell}: every harness gets its exact arguments; waiting tells done, busy, silent and closed apart.")


def drive(t, work, targets):
    t.ctl("size 1440 1300 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance dark")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    t.ctl("plugins run plugin.panoptes.open")
    t.fill("path", targets["all"].parents[3])
    t.click(".pa-action-choose")

    # The first save adds the commands below the block; the next one only touches what changed.
    target = targets["all"]
    before = target.read_bytes()
    first = title(t, target, "all", "First")
    part = PART.findall(first)
    assert len(part) == 1 and without_commands(first) == before.replace(b'"Commands"', b'"First"'), first
    assert b"\n```\n\n" + part[0] + b"\nText below.\n" in first
    text = part[0].decode()
    assert all(name in text for name in ("Subagent in omp", "Subagent in Pi", "Claude Code: always a Tern tab", "Tern tab.**")), text
    # omp draws on a surface of Tern, which a plain capture leaves out.
    assert text.count("tern capture BLOCK --surfaces`") == text.count("tern capture") == 2, text
    commands_run(work, text)
    assert title(t, target, "all", "Second") == first.replace(b'"First"', b'"Second"')

    # They follow the steps, and say nothing about harnesses that no step uses.
    t.open_skill("all")
    t.click(".pa-action-edit")
    select(t, "step", "second-review")
    t.fill("effort", "high")
    t.click(".pa-action-preview")
    t.expect(".pa-markdown .pa-removed", "fixture/other-judge:low")
    t.expect(".pa-markdown .pa-added", "fixture/other-judge:high")
    shots = [Path(t.ctl("shot commands-diff")["png"])]
    save(t, "all")
    text = title(t, targets["at-end"], "at-end", "One")
    assert text.startswith(HEAD % b"at-end" + b"```panoptes-workflow\n") and b"\n```\n\n" + FIRST in text and text.endswith(LAST + b"\n"), text
    assert b"| `gate` | omp | `omp --model fixture/gate:low` |" in text
    assert b"Subagent in omp" in text and b"Subagent in Pi" not in text and b"Claude Code" not in text
    print("Tern commands: added once below the block, updated with the steps, also at the end of a file without a last newline.")

    # Moved by hand, they are updated where they are, with the text between kept as it is.
    part = PART.search(text)[0]
    block = text[len(HEAD % b"at-end"):text.index(b"\n```\n\n" + FIRST) + 5]
    for layout in (b"%(block)s\n## Mine\n\nKeep `this`.  \n\n%(part)sAfter.\n", b"%(part)s\nBetween.\n\n%(block)s\nAfter.\n"):
        moved = HEAD % b"at-end" + layout % {b"block": block, b"part": part}
        targets["at-end"].write_bytes(moved)
        assert title(t, targets["at-end"], "at-end", "Moved") == moved.replace(b'"One"', b'"Moved"')
    windows = moved.replace(b"\n", b"\r\n")
    targets["at-end"].write_bytes(windows)
    assert title(t, targets["at-end"], "at-end", "Windows") == windows.replace(b'"One"', b'"Windows"')
    targets["at-end"].write_bytes(windows.replace(b"Between.\r\n", b"Between.\n"))
    t.open_skill("at-end")
    t.click(".pa-action-edit")
    fill_title(t, "Mixed")
    t.click(".pa-action-preview")
    t.expect(".pa-error", "mixes two kinds of line endings")
    t.click(".pa-action-cancel-edit")
    print("Tern commands: moved above or further below the block, they stay there and the text between is kept.")

    # Without models there is nothing to start, so the file goes back to how it was without commands.
    for layout, left in ((b"%(block)s\n%(part)s\nAfter.\n", b"%(block)s\nAfter.\n"), (b"%(part)s\n%(block)s\nAfter.\n", b"%(block)s\nAfter.\n")):
        targets["at-end"].write_bytes(HEAD % b"at-end" + layout % {b"block": block, b"part": part})
        t.open_skill("at-end")
        t.expect(".pa-editor", "Saved")
        t.click(".pa-action-edit")
        t.click("#pa-model")
        t.click(".pa-model-clear")
        preview(t)
        save(t, "at-end")
        bare = omp_only()
        del bare["steps"][0]["model"]
        bare["title"] = "One"
        assert targets["at-end"].read_bytes() == HEAD % b"at-end" + left % {b"block": fenced(bare) + b"\n"}
    print("Tern commands: without models they are removed, together with their blank line.")

    # Marks inside a code block are text. Broken ones are reported, never guessed.
    quoted = b"```html\n" + FIRST + b" -->\n```\n"
    targets["at-end"].write_bytes(HEAD % b"at-end" + quoted + b"\n" + fenced(omp_only()) + b"\n")
    assert title(t, targets["at-end"], "at-end", "Quoted").count(FIRST) == 2
    block = fenced(omp_only()) + b"\n"
    for broken in (block + FIRST + b" -->\n", block + LAST + b"\n", block + part + part, FIRST + b" -->\n" + block + LAST + b"\n", part):
        targets["at-end"].write_bytes(HEAD % b"at-end" + broken)
        t.open_skill("at-end")
        t.expect(".pa-editor", "Read only · invalid", "commands that Panoptes writes in this file are damaged")
        assert t.ctl("tree .pa-action-edit, .pa-action-convert")["count"] == 0
        t.open_skill("all")
        t.expect(".pa-editor", "Saved")
    print("Tern commands: damaged marks make the file read-only and the message says how to repair it.")
    return shots


def main():
    shots = shot_destination(__doc__)
    with sandbox() as (work, checkout, env):
        targets = {}
        for slug, contents in (("all", fenced(graph()) + b"\n\nText below.\n"), ("at-end", fenced(omp_only()))):
            targets[slug] = checkout / ".agents" / "skills" / slug / "SKILL.md"
            targets[slug].parent.mkdir(parents=True)
            targets[slug].write_bytes(HEAD % slug.encode() + contents)
        with serve(work, checkout, env) as t:
            captures = drive(t, work, targets)
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
