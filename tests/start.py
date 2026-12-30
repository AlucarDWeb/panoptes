"""Open the pane and a workflow in a Tern that gets half of the CPU: every call must stay within Tern's 50 ms."""

import json
import os
import signal
import subprocess
import sys
import time

from p1 import ROOT, sandbox, serve, until

SLUG = "panoptes-dev"
HALF_SPEED = """
import os, signal, sys, time
while True:
    os.kill(int(sys.argv[1]), signal.SIGSTOP); time.sleep(0.01)
    os.kill(int(sys.argv[1]), signal.SIGCONT); time.sleep(0.01)
"""


def shown(t, name):
    def look():
        nodes = t.ctl(f"tree .{name}, .plugin-mount")["nodes"]
        text = " ".join(node.get("text", "") for node in nodes)
        assert "exceeded" not in text and "runtime error" not in text, text
        return any(name in node.get("class", "").split() for node in nodes)

    until(look, name, timeout=15)


def main():
    with sandbox() as (work, checkout, env):
        skill = checkout / ".agents" / "skills" / SLUG / "SKILL.md"
        skill.parent.mkdir(parents=True)
        skill.write_bytes((ROOT / ".agents" / "skills" / SLUG / "SKILL.md").read_bytes())
        with serve(work, checkout, env) as t:
            t.ctl("size 1220 900 1")
            t.ctl("ready")
            t.ctl("account signed-out")
            load = "plugins load " + json.dumps(str(work / "package"))
            t.ctl(load)
            t.ctl('palette "Open Panoptes"')
            t.ctl("key Enter")
            t.fill("path", checkout)
            t.click(".pa-action-choose")
            t.open_skill(SLUG)
            shown(t, "pa-studio")
            tern = int(subprocess.check_output(["pgrep", "-f", str(work / "tern.sock")], text=True).split()[0])
            brake = subprocess.Popen([sys.executable, "-c", HALF_SPEED, str(tern)])
            try:
                for _ in range(6):  # a reload starts the page again and comes back to the workflow
                    t.ctl(load)
                    time.sleep(0.3)
                    shown(t, "pa-header")
                    shown(t, "pa-flow-canvas")
            finally:
                brake.kill()
                brake.wait()
                os.kill(tern, signal.SIGCONT)
    print("Tern at half speed: the pane and its workflow open every time.")


if __name__ == "__main__":
    main()
