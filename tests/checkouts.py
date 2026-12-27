"""Verify Git worktree and read-only local branch selection in Panoptes."""

import copy
import json
from pathlib import Path
import subprocess

from p1 import ROOT, copy_shots, sandbox, serve, shot_destination, until
from p2 import PREFIX, SLUG, SUFFIX, fixture


def valid_fixture():
    g = fixture()
    for e in g["edges"]:
        if e["id"] == "mixed":
            e["to"] = "astra"
    return g


def git(cwd, env, *args):
    return subprocess.check_output(["git", *args], cwd=cwd, env=env, text=True).strip()


def write_skill(root, slug, graph_dict, prefix=PREFIX, suffix=SUFFIX):
    skill_dir = root / ".agents" / "skills" / slug
    skill_dir.mkdir(parents=True, exist_ok=True)
    body = prefix + (json.dumps(graph_dict, indent=2, sort_keys=True) + "\n").encode("utf-8") + suffix
    path = skill_dir / "SKILL.md"
    path.write_bytes(body)
    return path


def storage_call(request):
    proc = subprocess.run(
        ["python3", "-I", str(ROOT / "storage.py")],
        input=json.dumps(request),
        text=True,
        capture_output=True,
        check=True,
    )
    return json.loads(proc.stdout)


def setup_repo(work, checkout, env):
    git(checkout, env, "config", "user.name", "Panoptes Test")
    git(checkout, env, "config", "user.email", "panoptes@example.invalid")

    # Initial commit on default branch
    main_graph = valid_fixture()
    main_skill = write_skill(checkout, SLUG, main_graph)
    legacy_dir = checkout / ".agents" / "skills" / "legacy-only"
    legacy_dir.mkdir(parents=True, exist_ok=True)
    (legacy_dir / "SKILL.md").write_text("---\nname: legacy-only\ndescription: Legacy\n---\n\nPlain prose.\n", encoding="utf-8")
    git(checkout, env, "add", ".")
    git(checkout, env, "commit", "-q", "-m", "Main policy")
    main_branch = git(checkout, env, "branch", "--show-current")
    main_head = git(checkout, env, "rev-parse", "HEAD")
    main_bytes = main_skill.read_bytes()

    # Empty branch with no .agents/skills
    git(checkout, env, "checkout", "-q", "-b", "no-skills")
    git(checkout, env, "rm", "-rq", ".agents")
    git(checkout, env, "commit", "-q", "-m", "No skills")

    # Oversized blob branch (> 128 KiB)
    git(checkout, env, "checkout", "-q", main_branch)
    git(checkout, env, "checkout", "-q", "-b", "oversized-branch")
    huge_dir = checkout / ".agents" / "skills" / "huge"
    huge_dir.mkdir(parents=True, exist_ok=True)
    (huge_dir / "SKILL.md").write_bytes(b"---\nname: huge\n---\n" + b"x" * (130 * 1024))
    git(checkout, env, "add", ".")
    git(checkout, env, "commit", "-q", "-m", "Huge skill")

    # Unattached local branch feature/audit with distinct title, exclusive skill, and symlink skill
    git(checkout, env, "checkout", "-q", main_branch)
    git(checkout, env, "checkout", "-q", "-b", "feature/audit")
    audit_graph = valid_fixture()
    audit_graph["title"] = "Audit branch review policy"
    write_skill(checkout, SLUG, audit_graph)
    exclusive_graph = valid_fixture()
    exclusive_graph["title"] = "Exclusive audit workflow"
    write_skill(checkout, "audit-only", exclusive_graph)
    sym_dir = checkout / ".agents" / "skills" / "symlink-skill"
    sym_dir.mkdir(parents=True, exist_ok=True)
    (sym_dir / "SKILL.md").symlink_to("../audit-only/SKILL.md")
    git(checkout, env, "add", ".")
    git(checkout, env, "commit", "-q", "-m", "Audit branch v1")
    audit_oid_v1 = git(checkout, env, "rev-parse", "HEAD")

    # Return to main checkout
    git(checkout, env, "checkout", "-q", main_branch)

    # Worktree panoptes-p4 in a path with spaces + uncommitted modification
    wt_root = work / "my worktrees"
    wt_root.mkdir(mode=0o700)
    wt_p4 = wt_root / "panoptes-p4"
    git(checkout, env, "worktree", "add", "-q", "-b", "panoptes-p4", str(wt_p4))
    wt_graph = valid_fixture()
    wt_graph["title"] = "Worktree uncommitted policy"
    wt_skill = write_skill(wt_p4, SLUG, wt_graph)

    # Detached worktree
    wt_detached = wt_root / "detached wt"
    git(checkout, env, "worktree", "add", "-q", "--detach", str(wt_detached), main_head)
    detached_oid = git(wt_detached, env, "rev-parse", "HEAD")

    return {
        "main_branch": main_branch,
        "main_head": main_head,
        "main_bytes": main_bytes,
        "main_skill": main_skill,
        "audit_oid_v1": audit_oid_v1,
        "wt_p4": wt_p4,
        "wt_skill": wt_skill,
        "wt_detached": wt_detached,
        "detached_oid": detached_oid,
    }


def open_source(t, key):
    t.click(".pa-source-picker")
    t.expect(".pa-source-popover", "Worktrees", "Local branches · Read only")
    t.click(f'[data-pa-source="{key}"]')


def assert_folder(t, path):
    """The folder field lives in the repository popover once a checkout is open."""
    assert t.ctl("tree #pa-path")["count"] == 0
    t.click(".pa-source-picker")
    t.expect(".pa-source-popover", "Repository folder")
    assert t.value("path") == str(path)
    t.click(".pa-source-picker")


def exercise_storage_guards(checkout, env, info):
    listed = storage_call({"op": "list", "path": str(checkout)})
    assert "error" not in listed, listed
    assert listed.get("branch") == info["main_branch"]
    identity = listed["identity"]

    # Only a real managed block makes a workflow: not an example in a longer fence, frontmatter or an oversized file.
    skills = checkout / ".agents" / "skills"
    fence = "```panoptes-workflow\n{}\n```\n"
    probes = {
        "probe-block": ("---\nname: x\n---\n" + fence, True),
        "probe-example": ("````md\n" + fence + "````\n", False),
        "probe-frontmatter": ("---\n" + fence, False),
        "probe-prose": ("Mentions panoptes-workflow only.\n", False),
        "probe-oversized": (fence + "x" * (130 * 1024), False),
    }
    for slug, (contents, _) in probes.items():
        (skills / slug).mkdir()
        (skills / slug / "SKILL.md").write_text(contents, encoding="utf-8")
    probed = storage_call({"op": "list", "path": str(checkout)})
    for slug, (_, expected) in probes.items():
        assert slug in probed["skills"] and (slug in probed["workflow_slugs"]) == expected, (slug, probed)
        (skills / slug / "SKILL.md").unlink()
        (skills / slug).rmdir()
    assert probed["workflow_slugs"] == ["probe-block", SLUG], probed

    srcs = storage_call({"op": "sources", "path": str(checkout), "identity": identity})
    items = srcs["items"]
    by_branch = {it["branch"]: it for it in items if it["kind"] == "branch"}
    assert "feature/audit" in by_branch and "no-skills" in by_branch and "oversized-branch" in by_branch
    assert info["main_branch"] not in by_branch and "panoptes-p4" not in by_branch

    # Branch snapshot read-only enforcement
    snap_res = storage_call({
        "op": "select-source", "path": str(checkout), "identity": identity, "item": by_branch["feature/audit"],
    })
    assert "error" not in snap_res, snap_res
    assert "audit-only" in snap_res["skills"] and SLUG in snap_res["skills"]
    assert snap_res["workflow_slugs"] == ["audit-only", SLUG], snap_res
    assert "symlink-skill" not in snap_res["skills"], "Symlink skills must be excluded from branch snapshots"
    snap = snap_res["snapshot"]

    for write_op in ("publish", "check", "check-update", "update"):
        refused = storage_call({
            "op": write_op, "path": str(checkout), "identity": identity, "snapshot": snap, "slug": "new-one",
        })
        assert refused.get("error") == "Branch snapshots are read-only.", (write_op, refused)

    sym_read = storage_call({
        "op": "read", "path": str(checkout), "identity": identity, "snapshot": snap, "slug": "symlink-skill",
    })
    assert "error" in sym_read, sym_read

    # Empty branch (no .agents/skills)
    empty_res = storage_call({
        "op": "select-source", "path": str(checkout), "identity": identity, "item": by_branch["no-skills"],
    })
    assert empty_res.get("skills") == [], empty_res

    # Oversized blob (> 128 KiB) refused
    huge_sel = storage_call({
        "op": "select-source", "path": str(checkout), "identity": identity, "item": by_branch["oversized-branch"],
    })
    huge_read = storage_call({
        "op": "read", "path": str(checkout), "identity": identity, "snapshot": huge_sel["snapshot"], "slug": "huge",
    })
    assert "too big" in huge_read.get("error", ""), huge_read

    # Removed worktree after discovery refused
    tmp_wt = checkout.parent / "my worktrees" / "ephemeral-wt"
    git(checkout, env, "worktree", "add", "-q", "--detach", str(tmp_wt), info["main_head"])
    stale_srcs = storage_call({"op": "sources", "path": str(checkout), "identity": identity})["items"]
    tmp_item = next(it for it in stale_srcs if it["kind"] == "worktree" and it["path"] == str(tmp_wt))
    git(checkout, env, "worktree", "remove", "--force", str(tmp_wt))
    stale_sel = storage_call({
        "op": "select-source", "path": str(checkout), "identity": identity, "item": tmp_item,
    })
    assert stale_sel.get("error") == "Git source changed. Reopen the picker.", stale_sel
    print("storage.py: snapshot write guards, symlink exclusion, empty branch, 128 KiB cap, and stale worktree rejection verified.")


def advance_audit_branch(checkout, env, info):
    """Advance refs/heads/feature/audit without touching the main checkout working tree."""
    tmp_wt = checkout.parent / "my worktrees" / "advance-audit"
    git(checkout, env, "worktree", "add", "-q", str(tmp_wt), "feature/audit")
    try:
        v2 = valid_fixture()
        v2["title"] = "Audit branch v2 policy"
        write_skill(tmp_wt, SLUG, v2)
        git(tmp_wt, env, "add", ".")
        git(tmp_wt, env, "commit", "-q", "-m", "Audit branch v2")
        new_oid = git(tmp_wt, env, "rev-parse", "HEAD")
    finally:
        git(checkout, env, "worktree", "remove", "--force", str(tmp_wt))
    assert new_oid != info["audit_oid_v1"]
    return new_oid


def run_ui(t, work, checkout, env, info):
    t.ctl("ready")
    t.ctl("size 1440 900 1")
    t.ctl("appearance dark")
    t.ctl("account signed-out")
    t.ctl("plugins load " + json.dumps(str(work / "package")))
    t.ctl("plugins run plugin.panoptes.open")
    t.expect(".pa-header", "Panoptes")

    # 1. Open main checkout and inspect source picker
    t.fill("path", str(checkout))
    t.click(".pa-action-choose")
    t.expect(".pa-source-picker", info["main_branch"])
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved", "Synthetic review policy")

    t.click(".pa-source-picker")
    t.expect(
        ".pa-source-popover",
        "Worktrees",
        "Local branches · Read only",
        str(info["wt_p4"]),
        f"detached wt · {info['detached_oid'][:7]}",
        "feature/audit",
    )
    wide_menu_png = Path(t.ctl("shot checkouts-menu-wide")["png"])

    # 2. Switch to panoptes-p4 worktree (path with spaces + uncommitted title) and save edit
    t.click(f'[data-pa-source="{info["wt_p4"]}"]')
    t.expect(".pa-editor", "Saved", "Worktree uncommitted policy")
    t.expect(".pa-source-picker", "panoptes-p4")
    assert_folder(t, info["wt_p4"])

    t.click(".pa-action-edit")
    t.expect(".pa-stage", "Editing")
    t.expect(".pa-skill-picker", SLUG)
    # Source switching is locked during edit
    assert t.ctl("tree .pa-source-picker[disabled]")["count"] == 1
    t.view("settings")
    t.fill("workflow-title", "Worktree saved policy")
    t.click(".pa-action-preview")
    t.expect(".pa-editor", "Check changes")
    t.click(".pa-action-save")
    t.expect(".pa-notice", "Saved " + SLUG)
    t.expect(".pa-editor", "Saved", "Worktree saved policy")
    assert "Worktree saved policy" in info["wt_skill"].read_text("utf-8")
    assert info["main_skill"].read_bytes() == info["main_bytes"], "Main checkout must stay untouched"

    # 3. Verify locking during a new workflow and unlocking on Cancel
    t.click(".pa-action-new")
    t.expect(".pa-stage", "New workflow")
    assert t.ctl("tree .pa-source-picker[disabled]")["count"] == 1
    assert t.ctl("tree .pa-action-choose")["count"] == 0 and t.ctl("tree #pa-path")["count"] == 0
    t.click(".pa-action-cancel-edit")
    until(lambda: t.ctl("tree .pa-source-picker:not([disabled])")["count"] == 1, "source picker unlocked after cancel")

    # 4. Select unattached local branch feature/audit (read-only snapshot)
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Saved", "Worktree saved policy")
    open_source(t, "feature/audit")
    sha1 = info["audit_oid_v1"][:7]
    t.expect(".pa-snapshot-banner", f"Read only · feature/audit · {sha1}")
    t.expect(".pa-editor", "Audit branch review policy")
    assert t.ctl("tree .pa-action-new")["count"] == 0, "New workflow must be hidden on branch snapshot"
    assert t.ctl("tree .pa-action-edit")["count"] == 0, "Edit must be hidden on branch snapshot"
    assert t.ctl("tree .pa-action-convert")["count"] == 0, "Convert must be hidden on branch snapshot"

    # Step inspection still works, without any Edit button
    t.click('[data-pa-step="build"]')
    t.expect(".pa-inspector", "DeepSeek builds", "Builder")
    assert t.ctl("tree .pa-inspector .pa-action-edit")["count"] == 0, "Inspector must not offer Edit on branch snapshot"
    wide_ro_png = Path(t.ctl("shot checkouts-readonly-wide")["png"])

    # Narrow 610px layout verification (read-only view + popover stays in viewport)
    t.ctl("size 610 980 1")
    t.ctl("wait 120")
    narrow_ro_png = Path(t.ctl("shot checkouts-readonly-narrow")["png"])
    t.click(".pa-source-picker")
    t.expect(".pa-source-popover", "Worktrees", "Local branches · Read only")
    pop_rect = t.rect(".pa-source-popover")
    assert pop_rect[0] >= 0 and pop_rect[0] + pop_rect[2] <= 610.5, f"Popover overflowed narrow viewport: {pop_rect}"
    narrow_menu_png = Path(t.ctl("shot checkouts-menu-narrow")["png"])
    t.click(".pa-source-picker")  # close without I/O
    t.ctl("size 1440 900 1")

    # 5. Verify pinned commit does NOT silently drift when ref moves, and refreshes upon re-selection
    audit_oid_v2 = advance_audit_branch(checkout, env, info)
    t.open_skill("audit-only")
    t.expect(".pa-editor", "Exclusive audit workflow")
    t.open_skill(SLUG)
    t.expect(".pa-editor", "Audit branch review policy")  # still pinned to v1!
    t.expect(".pa-snapshot-banner", f"Read only · feature/audit · {sha1}")

    open_source(t, "feature/audit")
    sha2 = audit_oid_v2[:7]
    t.expect(".pa-snapshot-banner", f"Read only · feature/audit · {sha2}")
    t.expect(".pa-editor", "Audit branch v2 policy")

    # 6. Switch to exclusive skill, then return to main checkout -> absent slug resets cleanly
    t.open_skill("audit-only")
    t.expect(".pa-editor", "Exclusive audit workflow")
    open_source(t, str(checkout))
    t.expect(".pa-source-picker", info["main_branch"])
    assert t.ctl("tree .pa-snapshot-banner")["count"] == 0
    assert t.ctl("tree .pa-action-new")["count"] == 1
    t.expect(".pa-editor", "Pick a workflow or start a new one")
    assert "Exclusive audit workflow" not in "\n".join(n.get("text", "") for n in t.ctl("tree .pa-editor, .pa-editor *")["nodes"])

    # 7. Switch to detached HEAD worktree
    open_source(t, str(info["wt_detached"]))
    t.expect(".pa-source-picker", f"detached wt · {info['detached_oid'][:7]}")
    assert_folder(t, info["wt_detached"])

    # Verify main checkout HEAD and file bytes were never modified
    assert git(checkout, env, "rev-parse", "HEAD") == info["main_head"]
    assert info["main_skill"].read_bytes() == info["main_bytes"]
    print("Tern checkouts: worktree switching/editing, read-only pinned branch snapshots, draft lock/cancel, detached HEAD, and narrow popover verified.")
    return (wide_menu_png, wide_ro_png, narrow_ro_png, narrow_menu_png)


def main():
    shots = shot_destination(__doc__)
    with sandbox() as (work, checkout, env):
        info = setup_repo(work, checkout, env)
        exercise_storage_guards(checkout, env, info)
        with serve(work, checkout, env) as t:
            captures = run_ui(t, work, checkout, env, info)
        copy_shots(shots, captures)


if __name__ == "__main__":
    main()
