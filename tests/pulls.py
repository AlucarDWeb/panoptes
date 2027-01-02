"""After a save Panoptes asks about a pull request. GitHub is a bare repository here, with a stand-in for gh."""

import json
from pathlib import Path
import subprocess

from checkouts import git
from harness import script
from p1 import copy_shots, sandbox, serve, shot_destination, until
from p2 import fill_title, preview, save
from reload import count_reloads, touch

SLUG = "review-flow"
FILE = f".agents/skills/{SLUG}/SKILL.md"
BRANCH = f"panoptes/{SLUG}"
URL = "https://github.com/acme/widgets"


def document(title, gate="Gate"):
    graph = {
        "version": 2, "title": title, "entry": "build", "separateAuthors": True,
        "steps": [{"id": "build", "title": "Build", "kind": "task"}, {"id": "gate", "title": gate, "kind": "task"}],
        "edges": [{"id": "a", "from": "build", "to": "gate", "outcome": "always"}],
    }
    return f"---\nname: {SLUG}\n---\n\n```panoptes-workflow\n{json.dumps(graph, indent=2, sort_keys=True)}\n```\n"


class GitHub:
    """The remote side: what people do there, and what gh was asked."""

    def __init__(self, work, checkout, env):
        self.work, self.checkout, self.env = work, checkout, env
        self.bare, self.other = work / "github" / "acme" / "widgets.git", work / "other"
        self.bare.parent.mkdir(parents=True)
        git(work, env, "init", "-q", "--bare", "-b", "main", str(self.bare))
        git(checkout, env, "symbolic-ref", "HEAD", "refs/heads/main")
        self.identify(checkout)
        git(checkout, env, "remote", "add", "origin", URL + ".git")
        (checkout / FILE).parent.mkdir(parents=True)
        (checkout / FILE).write_text(document("Zero"), "utf-8")
        (checkout / "README.md").write_text("Base.\n", "utf-8")
        git(checkout, env, "add", ".")
        git(checkout, env, "commit", "-q", "-m", "Base")
        git(checkout, env, "push", "-q", "origin", "main")
        git(work, env, "clone", "-q", str(self.bare), str(self.other))
        self.identify(self.other)
        (work / "pulls").write_text("[]")
        (work / "last").write_text("0")
        script(work / "bin" / "gh", f"""exec python3 -I - "$@" <<'EOF'
import json, pathlib, subprocess, sys
work, args = pathlib.Path({str(work)!r}), sys.argv[1:]
with open(work / "asked-gh", "a") as asked:
    asked.write(json.dumps(args) + "\\n")
if (work / "gh-fails").exists():
    sys.exit((work / "gh-fails").read_text())
pulls = json.loads((work / "pulls").read_text())
if args[:2] == ["repo", "view"]:
    print(json.dumps({{"defaultBranchRef": {{"name": "main"}}}}))
elif args[:2] == ["pr", "list"]:
    assert "--base" not in args, "a pull request moved to another base still counts"
    head = args[args.index("--head") + 1]
    oid = lambda: subprocess.check_output(["git", "-C", {str(self.bare)!r}, "rev-parse", head], text=True).strip()
    print(json.dumps([{{**pull, "headRefOid": "0" * 40 if pull["isCrossRepository"] else oid()}}
                      for pull in pulls if pull["headRefName"] == head]))
elif args[:2] == ["pr", "create"]:
    number = int((work / "last").read_text()) + 1
    url = "{URL}/pull/" + str(number)
    (work / "last").write_text(str(number))
    (work / "pulls").write_text(json.dumps(pulls + [
        {{"number": number, "url": url, "headRefName": args[args.index("--head") + 1], "isCrossRepository": False}}]))
    print(url)
EOF
""")

    def identify(self, repo):
        for key, value in (("user.name", "Panoptes Test"), ("user.email", "panoptes@example.invalid"),
                           (f"url.{self.work}/github/.insteadOf", "https://github.com/")):
            git(repo, self.env, "config", key, value)

    def asked(self, *verb):
        log = self.work / "asked-gh"
        calls = [json.loads(line) for line in log.read_text("utf-8").splitlines()] if log.exists() else []
        return [call for call in calls if call[:len(verb)] == list(verb)]

    def at(self, *args):
        return git(self.bare, self.env, *args)

    def file(self, ref):
        return subprocess.check_output(["git", "show", f"{ref}:{FILE}"], cwd=self.bare, env=self.env, text=True)

    def commit(self, branch, text):
        """Someone else changes the workflow on GitHub."""
        git(self.other, self.env, "fetch", "-q", "origin")
        git(self.other, self.env, "checkout", "-q", "-B", branch, f"origin/{branch}")
        (self.other / FILE).write_text(text, "utf-8")
        git(self.other, self.env, "commit", "-q", "-am", "From GitHub")
        git(self.other, self.env, "push", "-q", "origin", branch)

    def close(self, *, merge=False):
        """Close the pull request. A squash merge, as GitHub does it, also deletes the branch."""
        if merge:
            self.commit("main", self.file(BRANCH))
            self.at("branch", "-D", BRANCH)
        (self.work / "pulls").write_text("[]")


class Folder:
    """Saves and pull requests through storage.py, as the plugin asks for them."""

    def __init__(self, work, checkout, env):
        self.work, self.checkout, self.env = work, checkout, env

    def call(self, op, slug=SLUG, **more):
        request = {"op": op, "path": str(self.checkout), "slug": slug, **more}
        if op not in ("list", "read"):
            request["identity"] = self.call("list")["identity"]
        # The copy in the sandbox: it can only start the stand-ins.
        done = subprocess.run(["python3", "-I", str(self.work / "package" / "storage.py")], input=json.dumps(request),
                              env=self.env, text=True, capture_output=True, check=True)
        return json.loads(done.stdout)

    def save(self, text, slug=SLUG):
        """What a save leaves behind: the new file, and the revision it replaced."""
        target = self.checkout / ".agents" / "skills" / slug / "SKILL.md"
        before = self.call("read", slug)["revision"] if target.exists() else None
        target.parent.mkdir(exist_ok=True)
        target.write_text(text, "utf-8")
        return before

    def propose(self, before, slug=SLUG):
        return self.call("pull-request", slug, revision=self.call("read", slug)["revision"], before=before)

    def untouched(self):
        """All that a pull request may not change here. Only the last commit it sent is kept, outside branches and tags."""
        refs = git(self.checkout, self.env, "for-each-ref", "--format=%(refname) %(objectname)", "refs/heads", "refs/tags")
        return (git(self.checkout, self.env, "symbolic-ref", "HEAD"), refs, git(self.checkout, self.env, "ls-files", "-s"),
                git(self.checkout, self.env, "status", "--porcelain"), git(self.checkout, self.env, "stash", "list"))


def who_is_asked(folder):
    """Only workflows that can go in a pull request lead to the question."""
    def origin(url):
        git(folder.checkout, folder.env, "config", "remote.origin.url", url)
        return folder.call("read")["proposable"]

    for url in ("https://github.com/acme/widgets", "https://token@github.com/acme/widgets.git", "git@github.com:acme/widgets.git",
                "ssh://git@github.com/acme/widgets.git", "https://GitHub.com/acme/my.site.git/"):
        assert origin(url) is True, url
    for url in ("https://gitlab.com/acme/widgets.git", "https://github.com.example.org/acme/widgets", "https://notgithub.com/acme/widgets",
                "/srv/github.com/acme/widgets", "https://example.org/github.com/acme/widgets", "https://github.com/acme"):
        assert origin(url) is False, url
    git(folder.checkout, folder.env, "remote", "remove", "origin")
    assert folder.call("read")["proposable"] is False
    git(folder.checkout, folder.env, "remote", "add", "origin", URL + ".git")

    folder.save(document("Odd"), "Odd Name")
    assert folder.call("read", "Odd Name")["proposable"] is False
    folder.save(document("Private"), "private")
    exclude = folder.checkout / ".git" / "info" / "exclude"
    kept = exclude.read_text("utf-8")
    exclude.write_text(kept + ".agents/skills/private/\n", "utf-8")
    assert folder.call("read", "private")["proposable"] is False
    assert folder.propose(None, "private") == {"error": "This workflow cannot go in a GitHub pull request."}
    exclude.write_text(kept, "utf-8")
    for slug in ("Odd Name", "private"):
        (folder.checkout / ".agents" / "skills" / slug / "SKILL.md").unlink()
        (folder.checkout / ".agents" / "skills" / slug).rmdir()
    print("Pull requests: asked only for origins on github.com, never for a file that Git ignores.")


def only_the_file(hub, folder):
    """One pull request per workflow, with the saved file and nothing else from this folder."""
    checkout, env = folder.checkout, folder.env
    (checkout / "local.txt").write_text("Committed, never pushed.\n", "utf-8")
    git(checkout, env, "add", ".")
    git(checkout, env, "commit", "-q", "-m", "Local only")
    (checkout / "README.md").write_text("Staged.\n", "utf-8")
    git(checkout, env, "add", ".")
    (checkout / "new.txt").write_text("Untracked.\n", "utf-8")
    main = hub.at("rev-parse", "main")

    before = folder.save(document("One"))
    kept = folder.untouched()
    assert folder.propose(before) == {"url": URL + "/pull/1", "created": True}
    assert folder.untouched() == kept, folder.untouched()
    first = hub.at("rev-parse", BRANCH)
    assert hub.at("rev-parse", BRANCH + "^") == main and hub.at("diff", "--name-only", "main", BRANCH) == FILE
    assert hub.file(BRANCH) == document("One")
    assert hub.at("log", "-1", "--format=%an|%B", BRANCH) == f"Panoptes Test|chore(skills): update {SLUG} workflow"
    assert hub.asked("pr", "create") == [[
        "pr", "create", "--repo", "github.com/acme/widgets", "--head", BRANCH, "--base", "main",
        "--title", f"chore(skills): update {SLUG} workflow", "--body", f"Updates the `{SLUG}` workflow in `{FILE}`.",
    ]]

    # While it is open, the next save goes in the same one. Asking twice changes nothing.
    before = folder.save(document("Two"))
    for _ in range(2):
        assert folder.propose(before) == {"url": URL + "/pull/1", "created": False}
        assert hub.at("rev-parse", BRANCH + "^") == first and hub.file(BRANCH) == document("Two")
    assert len(hub.asked("pr", "create")) == 1

    # A change made on GitHub is never undone.
    hub.commit(BRANCH, document("Fixed on GitHub"))
    before = folder.save(document("Three"))
    assert folder.propose(before) == {"error": "Pull request #1 has changes that this folder does not have. Merge or close it first."}
    assert hub.file(BRANCH) == document("Fixed on GitHub")
    hub.close()
    assert folder.propose(before) == {"url": URL + "/pull/2", "created": True}
    assert hub.at("rev-parse", BRANCH + "^") == main and hub.file(BRANCH) == document("Three")
    print("Pull requests: only the saved file is sent, the folder stays as it was, and a second save updates the open one.")


def after_a_merge(hub, folder):
    """The folder was not pulled since the merge: its next change must not conflict with the merged one."""
    folder.propose(folder.save(document("One")))
    hub.close(merge=True)
    assert folder.propose(folder.save(document("Two"))) == {"url": URL + "/pull/2", "created": True}
    assert hub.at("rev-parse", BRANCH + "^") == hub.at("rev-parse", "main")
    assert hub.at("diff", "--numstat", "main", BRANCH) == f"1\t1\t{FILE}"
    print("Pull requests: after a merge, the next one starts from the merged version.")


def changed_by_others(hub, folder):
    """Someone changed the same file on main: GitHub gets both changes to merge, or sees the conflict."""
    hub.commit("main", document("Zero", gate="Gate by others"))
    assert folder.propose(folder.save(document("Mine")))["created"]
    assert hub.at("diff", "--numstat", f"main...{BRANCH}", "--", FILE) == f"1\t1\t{FILE}"
    merged = hub.at("merge-tree", "--write-tree", "main", BRANCH)
    assert hub.file(merged) == document("Mine", gate="Gate by others")

    # The same new name on both sides is a conflict, not a replacement.
    hub.close()
    new = {"slug": "new-flow"}
    target = hub.other / ".agents" / "skills" / "new-flow" / "SKILL.md"
    target.parent.mkdir()
    target.write_text(document("Theirs"), "utf-8")
    git(hub.other, hub.env, "add", ".")
    git(hub.other, hub.env, "commit", "-q", "-m", "Theirs")
    git(hub.other, hub.env, "push", "-q", "origin", "main")
    assert folder.propose(folder.save(document("Ours"), **new), **new)["created"]
    conflict = subprocess.run(["git", "merge-tree", "--write-tree", "main", "panoptes/new-flow"], cwd=hub.bare, env=hub.env,
                              text=True, capture_output=True)
    assert conflict.returncode == 1 and "CONFLICT (add/add)" in conflict.stdout, conflict
    print("Pull requests: a change made by others on main is merged or reported by GitHub, never undone.")


def new_workflow(hub, folder):
    # Someone's fork may use the same branch name; its pull request is not ours.
    (hub.work / "pulls").write_text(json.dumps([
        {"number": 7, "url": URL + "/pull/7", "headRefName": "panoptes/new-flow", "isCrossRepository": True}]))
    new = {"slug": "new-flow"}
    assert folder.propose(folder.save(document("New"), **new), **new) == {"url": URL + "/pull/1", "created": True}
    created, = hub.asked("pr", "create")
    assert created[created.index("--title") + 1] == "chore(skills): add new-flow workflow", created
    assert hub.at("diff", "--name-status", "main", "panoptes/new-flow") == "A\t.agents/skills/new-flow/SKILL.md"
    print("Pull requests: a new workflow is added, and a fork's pull request with the same branch name is ignored.")


def refusals(hub, folder):
    """When it cannot be done, the reason is clear, the file stays saved and nothing reaches GitHub."""
    refs, fails, gh = hub.at("for-each-ref"), hub.work / "gh-fails", hub.work / "bin" / "gh"
    assert folder.propose(folder.save(document("Zero"))) == {"error": "Nothing to propose: this workflow has no changes compared with main."}
    before = folder.save(document("One"))
    seen = folder.call("read")["revision"]
    folder.save(document("Changed by an agent"))
    assert folder.call("pull-request", revision=seen, before=before) == {
        "error": "The file changed outside Panoptes. Reopen it before saving."}
    fails.write_text("To get started with GitHub CLI, please run:  gh auth login\nAlternatively, set a token.")
    assert folder.propose(before) == {"error": "GitHub: To get started with GitHub CLI, please run:  gh auth login"}
    fails.unlink()
    gh.rename(gh.with_name("gone"))
    assert folder.propose(before) == {"error": "Pull requests need the GitHub CLI. Install gh, then run: gh auth login"}
    gh.with_name("gone").rename(gh)
    hub.bare.rename(hub.bare.with_name("gone"))
    assert folder.propose(before)["error"].startswith("Git error: fatal:")
    hub.bare.with_name("gone").rename(hub.bare)
    assert hub.at("for-each-ref") == refs and not hub.asked("pr", "create")
    assert folder.propose(before)["created"]
    print("Pull requests: a missing gh, a login, a lost connection or a file changed since say so, and it works the next time.")


QUESTION = "Create a pull request on GitHub for this workflow?"


def gone(t, selector):
    t.settle()
    until(lambda: t.ctl("tree " + selector)["count"] == 0, f"no {selector}")


def edited(t, title):
    t.click(".pa-header .pa-action-edit")
    fill_title(t, title)
    preview(t)
    save(t, SLUG)


def drive(t, hub, folder):
    work, target = hub.work, hub.checkout / FILE
    t.ctl("size 1220 900 1")
    t.ctl("ready")
    t.ctl("account signed-out")
    t.ctl("appearance light")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    t.ctl("plugins run plugin.panoptes.open")
    t.fill("path", hub.checkout)
    t.click(".pa-action-choose")
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved")
    gone(t, ".pa-pull")

    # The question comes after the save, and No sends nothing.
    edited(t, "One")
    t.expect(".pa-pull", QUESTION, "Not now", "Create pull request")
    assert target.read_text("utf-8").count('"One"') == 1
    shots = [Path(t.ctl("shot pull-question")["png"])]
    t.click(".pa-action-dismiss-pull")
    gone(t, ".pa-pull")
    assert not hub.asked() and hub.at("for-each-ref", "--format=%(refname)") == "refs/heads/main"

    # It waits: behind a new edit that is cancelled, and through a reload of the plugin.
    edited(t, "Two")
    t.expect(".pa-pull", QUESTION)
    t.click(".pa-header .pa-action-edit")
    gone(t, ".pa-pull")
    t.click(".pa-action-cancel-edit")
    t.expect(".pa-pull", QUESTION)
    touch(t, work)
    t.expect(".pa-pull", QUESTION)

    # A failure keeps the question, so the same click tries again.
    (work / "gh-fails").write_text("To get started with GitHub CLI, please run:  gh auth login")
    t.click(".pa-action-create-pull")
    t.expect(".pa-error", "GitHub: To get started")
    t.expect(".pa-pull", QUESTION)
    (work / "gh-fails").unlink()
    t.click(".pa-action-create-pull")
    t.expect(".pa-pull", "Pull request #1 created", "Close", "Open on GitHub")
    gone(t, ".pa-error")
    assert hub.file(BRANCH) == target.read_text("utf-8") and '"Two"' in hub.file(BRANCH)
    shots.append(Path(t.ctl("shot pull-created")["png"]))
    print("Tern pull requests: asked after a save; Not now sends nothing; a reload or an error keeps the question.")

    edited(t, "Three")
    t.click(".pa-action-create-pull")
    t.expect(".pa-pull", "Pull request #1 updated")
    assert hub.file(BRANCH) == target.read_text("utf-8") and '"Three"' in hub.file(BRANCH)
    t.ctl("appearance dark")
    t.ctl("size 610 980 1")
    shots.append(Path(t.ctl("shot pull-narrow")["png"]))
    t.ctl("size 1220 900 1")

    # Merged on GitHub and not pulled here: the next edit starts from the merged version.
    hub.close(merge=True)
    edited(t, "Four")
    t.click(".pa-action-create-pull")
    t.expect(".pa-pull", "Pull request #2 created")
    assert hub.at("rev-parse", BRANCH + "^") == hub.at("rev-parse", "main") and '"Four"' in hub.file(BRANCH)
    t.open_skill(SLUG)
    gone(t, ".pa-pull")

    # A repository that is not on GitHub is never asked about.
    git(hub.checkout, hub.env, "remote", "set-url", "origin", "https://gitlab.com/acme/widgets.git")
    edited(t, "Five")
    gone(t, ".pa-pull")
    git(hub.checkout, hub.env, "remote", "set-url", "origin", URL + ".git")

    t.click(".pa-action-new")
    t.click('[data-pa-template="research"]')
    t.click(".pa-action-preview")
    t.expect(".pa-editor", "Check & save")
    save(t, "research-question")
    t.click(".pa-action-create-pull")
    t.expect(".pa-pull", "Pull request #3 created")
    assert hub.at("diff", "--name-status", "main", "panoptes/research-question") == "A\t.agents/skills/research-question/SKILL.md"
    t.click(".pa-action-open-pull")
    until(lambda: t.ctl("state")["focused"]["label"] == "github.com", "the pull request beside Panoptes")
    print("Tern pull requests: the open one is updated, a new workflow gets its own and opens; other hosts are never asked about.")
    return shots


def main():
    shots = shot_destination(__doc__)
    for scenario in (only_the_file, after_a_merge, changed_by_others, new_workflow, refusals):
        with sandbox() as (work, checkout, env):
            scenario(GitHub(work, checkout, env), Folder(work, checkout, env))
    with sandbox() as (work, checkout, env):
        hub, folder = GitHub(work, checkout, env), Folder(work, checkout, env)
        who_is_asked(folder)
        count_reloads(work)
        with serve(work, checkout, env) as t:
            captures = drive(t, hub, folder)
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
