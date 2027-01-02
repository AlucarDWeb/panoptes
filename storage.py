"""Filesystem operations Tern's path-based document API cannot do exclusively."""

import concurrent.futures
import contextlib
import difflib
import errno
import fcntl
import hashlib
import json
import os
import re
import secrets
import shutil
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
import urllib.parse

DIRECTORY = os.O_DIRECTORY | os.O_NOFOLLOW
# Nonblocking until fstat excludes FIFOs; never follow a final symlink.
READ_FILE = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
MAX_SKILL = 128 * 1024
MAX_SVG = 2 * 1024 * 1024
MAX_EXPERIMENT_FILE = 512 * 1024
MAX_EXPERIMENT_TOTAL = 2 * 1024 * 1024
MAX_RESULTS = 2 * 1024 * 1024
EXPERIMENT_FILES = frozenset({
    "manifest.json", "candidate-package.json", "reserved-checks.json", "evaluator-key.json", "judge-package.json",
})
WRITE_EXPERIMENT = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
GIT_BUDGET = 8.0
PULL_BUDGET = 60.0  # it talks to GitHub; storage.luau waits a little longer
OID_RE = re.compile(r"[0-9a-f]{40}|[0-9a-f]{64}")
ZERO_OID_RE = re.compile(r"0{40}|0{64}")
SLUG_RE = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")
SKILL = "SKILL.md"
MARKER = "Panoptes new skill\n"
FENCE_RE = re.compile(rb" {0,3}(`{3,}|~{3,})(.*)")
# shortcut: only github.com by name; SSH aliases and GitHub Enterprise need gh to resolve the host.
GITHUB_RE = re.compile(r"(?:(?:https|ssh)://)?(?:[^@/\s]+@)?github\.com[:/]([^/\s]+/[^/\s]+?)(?:\.git)?/?", re.I)


class Refused(Exception):
    pass


@contextlib.contextmanager
def opened(path, flags, parent=None, mode=0o644):
    fd = os.open(path, flags, mode, dir_fd=parent)
    try:
        yield fd
    finally:
        os.close(fd)


def absolute_parts(path):
    if isinstance(path, str) and path.startswith("/") and "\0" not in path:
        parts = [part for part in path.split("/") if part]
        if not any(p in (".", "..") for p in parts):
            return parts
    raise Refused("Choose a full folder path with no '.' or '..'.")


@contextlib.contextmanager
def directory(parts, parent=None, *, create=False):
    fd = os.open("/", DIRECTORY) if parent is None else os.dup(parent)
    def open_child(part):
        try:
            return os.open(part, DIRECTORY, dir_fd=fd)
        except OSError as err:
            if err.errno in (errno.ENOTDIR, errno.ELOOP):
                raise Refused(f"Cannot use '{part}': it is not a plain folder (links are not followed).") from None
            raise
    try:
        for part in parts:
            try:
                child = open_child(part)
            except FileNotFoundError:
                if not create:
                    raise
                with contextlib.suppress(FileExistsError):
                    os.mkdir(part, dir_fd=fd)
                child = open_child(part)
            os.close(fd)
            fd = child
        yield fd
    finally:
        os.close(fd)


@contextlib.contextmanager
def checkout(request):
    parts = absolute_parts(request["path"])
    with directory(parts) as fd:
        info = os.fstat(fd)
        identity = f"{info.st_dev}:{info.st_ino}"
        if "identity" in request and request["identity"] != identity:
            raise Refused("That folder changed. Choose it again.")
        try:
            marker = os.stat(".git", dir_fd=fd, follow_symlinks=False)
        except FileNotFoundError:
            raise Refused("Choose a Git repository folder.") from None
        if not (stat.S_ISDIR(marker.st_mode) or stat.S_ISREG(marker.st_mode)):
            raise Refused("This folder isn't a valid Git repository.")
        yield fd, {"path": "/" + "/".join(parts), "identity": identity}


def leaf(name):
    return isinstance(name, str) and bool(name) and name not in (".", "..") and "/" not in name and all(
        ch.isprintable() for ch in name
    )


def valid_slug(slug):
    return isinstance(slug, str) and len(slug) <= 64 and bool(SLUG_RE.fullmatch(slug))


def size_limit():
    return Refused("SKILL.md is too big to preview (max 128 KiB).")


def file_bytes(fd, info):
    if not stat.S_ISREG(info.st_mode):
        raise Refused("SKILL.md must be a normal file.")
    with os.fdopen(fd, "rb", closefd=False) as file:
        data = file.read(MAX_SKILL + 1)
    if len(data) > MAX_SKILL:
        raise size_limit()
    return data


def stale():
    return Refused("The file changed outside Panoptes. Reopen it before saving.")


def file_stamp(info):
    return f"{info.st_dev}:{info.st_ino}:{info.st_size}:{info.st_mtime_ns}:{info.st_ctime_ns}:"


def snapshot(skill, expected=None):
    try:
        with opened(SKILL, READ_FILE, skill) as fd:
            info = os.fstat(fd)
            stamp = file_stamp(info)
            if expected is not None and not expected.startswith(stamp):
                raise stale()
            data = file_bytes(fd, info)
            revision = stamp + hashlib.sha256(data).hexdigest()
            if expected is not None and revision != expected:
                raise stale()
            try:
                current = os.stat(SKILL, dir_fd=skill, follow_symlinks=False)
            except FileNotFoundError:
                raise stale() from None
            if file_stamp(current) != stamp:
                raise stale()
            return data, revision, stat.S_IMODE(info.st_mode)
    except OSError as err:
        if expected is not None and err.errno in (errno.ENOENT, errno.ENOTDIR, errno.ELOOP):
            raise stale() from None
        raise


def exists(parent, name):
    try:
        os.stat(name, dir_fd=parent, follow_symlinks=False)
    except FileNotFoundError:
        return False
    return True


def has_workflow(data):
    """Whether a panoptes-workflow fence opens outside frontmatter and other fences (see workflow.luau)."""
    fence, frontmatter = None, False
    for n, line in enumerate(data.removeprefix(b"\xef\xbb\xbf").split(b"\n")):
        line = line.rstrip(b"\r")
        if n == 0 and line.rstrip(b" \t") == b"---":
            frontmatter = True
        elif frontmatter:
            frontmatter = line.rstrip(b" \t") not in (b"---", b"...")
        elif match := FENCE_RE.fullmatch(line):
            run, info = match[1], match[2].strip(b" \t")
            if fence:
                if run[:1] == fence[:1] and len(run) >= len(fence) and not info:
                    fence = None
            elif run[:1] == b"~" or b"`" not in info:
                if info.split()[:1] == [b"panoptes-workflow"]:
                    return True
                fence = run
    return False


def list_skills(parent):
    skills, workflows = [], []
    for name in sorted(os.listdir(parent)):
        if not leaf(name):
            continue
        try:
            with opened(name, DIRECTORY, parent) as skill:
                if stat.S_ISREG(os.stat(SKILL, dir_fd=skill, follow_symlinks=False).st_mode):
                    skills.append(name)
                    # Grouping is a hint: an unreadable or oversized skill is still listed.
                    with contextlib.suppress(OSError, Refused), opened(SKILL, READ_FILE, skill) as fd:
                        if has_workflow(file_bytes(fd, os.fstat(fd))):
                            workflows.append(name)
        except (FileNotFoundError, NotADirectoryError):
            continue
    return skills, workflows


def is_oid(value):
    return isinstance(value, str) and bool(OID_RE.fullmatch(value))


def git_env():
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env["GIT_NO_LAZY_FETCH"] = "1"
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["LC_ALL"] = "C"
    return env


def fd_cwd(root):
    for prefix in ("/proc/self/fd", "/dev/fd"):
        candidate = f"{prefix}/{root}"
        if os.path.exists(prefix):
            return candidate
    raise Refused("Cannot anchor Git to the selected folder on this platform.")


def git(root, *args, deadline=None, stdin=b"", env=None):
    remaining = GIT_BUDGET if deadline is None else (deadline - time.monotonic())
    if remaining <= 0:
        raise Refused("Git timed out.")
    cmd = ["git", "--no-replace-objects", "--no-optional-locks", "-c", "core.fsmonitor=false", *args]
    try:
        proc = subprocess.run(
            cmd,
            cwd=fd_cwd(root),
            pass_fds=(root,),
            env={**git_env(), **(env or {})},
            input=stdin,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=remaining,
            check=False,
        )
    except FileNotFoundError:
        raise Refused("Git is not available.") from None
    except subprocess.TimeoutExpired:
        raise Refused("Git timed out.") from None
    if proc.returncode != 0:
        detail = proc.stderr.decode("utf-8", errors="replace").strip().splitlines()
        msg = detail[0] if detail else f"exit {proc.returncode}"
        raise Refused(f"Git error: {msg}")
    return proc.stdout


def parse_worktrees(raw):
    records = []
    current = None
    for token in raw.split(b"\x00"):
        if not token:
            if current is not None:
                records.append(current)
                current = None
            continue
        text = token.decode("utf-8", errors="surrogateescape")
        if text.startswith("worktree "):
            if current is not None:
                records.append(current)
            current = {"path": text[len("worktree "):]}
        elif current is not None:
            if text.startswith("HEAD "):
                current["head"] = text[len("HEAD "):]
            elif text.startswith("branch "):
                current["branch_ref"] = text[len("branch "):]
            elif text == "detached":
                current["detached"] = True
            elif text == "bare":
                current["bare"] = True
            elif text == "prunable" or text.startswith("prunable "):
                current["prunable"] = True
    if current is not None:
        records.append(current)
    return records


def sources(root, current_path, deadline):
    wt_raw = git(root, "worktree", "list", "--porcelain", "-z", deadline=deadline)
    worktrees = []
    current_item = None
    attached = set()
    for rec in parse_worktrees(wt_raw):
        if rec.get("bare") or rec.get("prunable"):
            continue
        path = rec.get("path", "")
        if not path.startswith("/"):
            continue
        try:
            path.encode("utf-8")
        except UnicodeEncodeError:
            continue
        item = {"kind": "worktree", "path": path}
        ref = rec.get("branch_ref", "")
        if ref.startswith("refs/heads/"):
            branch = ref[len("refs/heads/"):]
            item["branch"] = branch
            attached.add(branch)
        head = rec.get("head", "")
        if is_oid(head) and not ZERO_OID_RE.fullmatch(head):
            item["oid"] = head
        if path == current_path and current_item is None:
            current_item = item
        else:
            worktrees.append(item)
    worktrees.sort(key=lambda it: it["path"])

    ref_raw = git(root, "for-each-ref", "--format=%(refname)%00%(objectname)", "refs/heads/", deadline=deadline)
    branches = []
    for line in ref_raw.splitlines():
        if not line or b"\x00" not in line:
            continue
        ref_b, oid_b = line.split(b"\x00", 1)
        ref = ref_b.decode("utf-8", errors="replace")
        oid = oid_b.decode("ascii", errors="replace")
        if not ref.startswith("refs/heads/") or not is_oid(oid):
            continue
        branch = ref[len("refs/heads/"):]
        if branch in attached:
            continue
        branches.append({"kind": "branch", "branch": branch, "oid": oid})
    branches.sort(key=lambda it: it["branch"])

    items = ([current_item] if current_item is not None else []) + worktrees + branches
    return {"items": items}


def common_git_dir(root, deadline):
    raw = git(root, "rev-parse", "--path-format=absolute", "--git-common-dir", deadline=deadline)
    path = raw.decode("utf-8").strip()
    with directory(absolute_parts(path)) as fd:
        info = os.fstat(fd)
        return f"{info.st_dev}:{info.st_ino}"


def claude_skills(root):
    """Skills Claude Code finds: it looks in .claude/skills, here and in the home folder, and never in .agents/skills."""
    found = set()
    for base, parent in ((".claude/skills", root), (os.path.expanduser("~/.claude/skills"), None)):
        # Only names are reported, so links are followed as Claude Code does.
        with contextlib.suppress(OSError):
            fd = os.open(base, os.O_RDONLY | os.O_DIRECTORY, dir_fd=parent)
            try:
                for name in os.listdir(fd):
                    with contextlib.suppress(OSError):
                        if leaf(name) and stat.S_ISREG(os.stat(f"{name}/{SKILL}", dir_fd=fd).st_mode):
                            found.add(name)
            finally:
                os.close(fd)
    return sorted(found)


def list_checkout(root, selected, deadline):
    try:
        with directory((".agents", "skills"), root) as skills:
            names, workflows = list_skills(skills)
    except FileNotFoundError:
        names, workflows = [], []
    result = {**selected, "skills": names, "workflow_slugs": workflows, "claude_skills": claude_skills(root)}
    try:
        for item in sources(root, selected["path"], deadline)["items"]:
            if item["kind"] == "worktree" and item["path"] == selected["path"]:
                if "branch" in item:
                    result["branch"] = item["branch"]
                if "oid" in item:
                    result["oid"] = item["oid"]
                break
    except (Refused, OSError, UnicodeError):
        pass
    return result


def snapshot_skills(root, oid, deadline):
    if not is_oid(oid):
        raise Refused("Invalid Git commit for branch snapshot.")
    raw = git(root, "ls-tree", "-r", "-z", oid, "--", ".agents/skills/", deadline=deadline)
    mapping = {}
    for entry in raw.split(b"\x00"):
        if not entry or b"\t" not in entry:
            continue
        header, path_b = entry.split(b"\t", 1)
        parts = header.decode("ascii", errors="replace").split(" ")
        if len(parts) != 3:
            continue
        mode, obj_type, blob_oid = parts
        if obj_type != "blob" or mode not in ("100644", "100755") or not is_oid(blob_oid):
            continue
        try:
            rel = path_b.decode("utf-8")
        except UnicodeDecodeError:
            continue
        segments = rel.split("/")
        if len(segments) == 4 and segments[0] == ".agents" and segments[1] == "skills" and segments[3] == SKILL and leaf(segments[2]):
            mapping[segments[2]] = blob_oid
    return mapping


def snapshot_workflows(root, mapping, deadline):
    """Slugs of a snapshot_skills mapping whose blob holds a workflow block."""
    oids = "".join(oid + "\n" for oid in sorted(set(mapping.values()))).encode("ascii")
    if not oids:
        return []
    small = b""
    for line in git(root, "cat-file", "--batch-check", deadline=deadline, stdin=oids).splitlines():
        oid, kind, size = line.split(b" ")
        if kind == b"blob" and int(size) <= MAX_SKILL:
            small += oid + b"\n"
    if not small:
        return []
    raw, at, found = git(root, "cat-file", "--batch", deadline=deadline, stdin=small), 0, set()
    while at < len(raw):
        end = raw.index(b"\n", at)
        oid, _, size = raw[at:end].split(b" ")
        at = end + 1 + int(size) + 1
        if has_workflow(raw[end + 1:at - 1]):
            found.add(oid.decode("ascii"))
    return sorted(slug for slug, oid in mapping.items() if oid in found)


def match_source(items, requested):
    if not isinstance(requested, dict):
        return None
    kind = requested.get("kind")
    if kind == "worktree":
        req_path = requested.get("path")
        req_branch = requested.get("branch")
        req_oid = requested.get("oid")
        for item in items:
            if item["kind"] != "worktree" or item["path"] != req_path:
                continue
            if item.get("branch") != req_branch:
                continue
            if req_branch is None and item.get("oid") != req_oid:
                continue
            return item
    elif kind == "branch":
        req_branch = requested.get("branch")
        req_oid = requested.get("oid")
        for item in items:
            if item["kind"] == "branch" and item["branch"] == req_branch and item["oid"] == req_oid:
                return item
    return None


def duplicate(slug):
    return Refused(f"A workflow named {slug} already exists.")


def publish(parent, slug, data):
    # mkdir is the name reservation. Link the completed file with no replacement.
    try:
        os.mkdir(slug, dir_fd=parent)
    except FileExistsError:
        raise duplicate(slug) from None
    try:
        with opened(slug, DIRECTORY, parent) as skill:
            temp = ".panoptes-" + secrets.token_hex(8)
            with opened(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, skill) as fd:
                try:
                    with os.fdopen(fd, "wb", closefd=False) as file:
                        file.write(data)
                    os.link(temp, SKILL, src_dir_fd=skill, dst_dir_fd=skill, follow_symlinks=False)
                finally:
                    os.unlink(temp, dir_fd=skill)
    except OSError:
        with contextlib.suppress(OSError):
            os.rmdir(slug, dir_fd=parent)  # Only an empty reservation can be removed.
        raise


def edit_plan(request, current, staged):
    offset, old, eol = request.get("offset"), request.get("old"), request.get("eol")
    markdown = request.get("markdown")
    if type(offset) is not int or not 0 <= offset <= len(current) or not isinstance(old, str):
        raise Refused("This edit is not valid.")
    if not old and (offset == 0 or current[offset - 1] != ord("\n")):
        raise Refused("This edit is not valid.")
    if (
        eol not in ("\n", "\r\n") or not isinstance(markdown, str)
        or not markdown.endswith("\n") or "\r" in markdown
    ):
        raise Refused("This edit is not valid.")

    old = old.encode("utf-8")
    new = markdown.encode("utf-8") if staged is None else staged
    if not current.startswith(old, offset):
        raise stale()

    end = offset + len(old)
    # A diff normalizes line endings for display; do not save an invisible EOL-only change.
    old_lf = old.replace(b"\r\n", b"\n")
    if old and not old.endswith(b"\n"):
        # An edit takes whole lines. Only the last one of the file can lack its ending.
        if end != len(current):
            raise Refused("This edit is not valid.")
        old_lf += b"\n"
    if old_lf == new:
        raise Refused("Nothing changed yet.")
    new_size = len(new) + (new.count(b"\n") if eol == "\r\n" else 0)
    if len(current) - len(old) + new_size > MAX_SKILL:
        raise size_limit()
    return offset, end, old_lf, new


def preview_update(slug, old, new, lines_before):
    label = f".agents/skills/{slug}/{SKILL}".encode("utf-8")
    diff = difflib.diff_bytes(
        difflib.unified_diff,
        old.splitlines(keepends=True),
        new.splitlines(keepends=True),
        b"a/" + label,
        b"b/" + label,
    )

    def rebase_hunk(line):
        if not line.startswith(b"@@ "):
            return line
        return re.sub(rb"([-+])(\d+)", lambda m: m[1] + str(int(m[2]) + lines_before).encode(), line)

    return {"diff": b"".join(map(rebase_hunk, diff)).decode("utf-8")}


def replace_payload(root, slug, skill, revision, mode, current, start, end, new):
    temp = ".panoptes-" + secrets.token_hex(8)
    with opened(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, skill, 0o600) as fd:
        try:
            view = memoryview(current)
            with os.fdopen(fd, "wb", closefd=False) as file:
                file.write(view[:start])
                file.write(new)
                file.write(view[end:])
            with directory((".agents", "skills", slug), root) as named_skill:
                if not os.path.samestat(os.fstat(named_skill), os.fstat(skill)):
                    raise stale()
                os.fchmod(fd, mode)
                # The lock covers cooperating saves. External writers can still
                # change the target between the final check and atomic rename.
                snapshot(named_skill, revision)
                os.replace(temp, SKILL, src_dir_fd=skill, dst_dir_fd=skill)
        except BaseException:
            with contextlib.suppress(FileNotFoundError):
                os.unlink(temp, dir_fd=skill)
            raise


def model_ratings(providers):
    """omp's intelligence score by selector. Its JSON output leaves them out, so read its cache; never write to it."""
    agent = os.environ.get("PI_CODING_AGENT_DIR") or os.path.expanduser("~/.omp/agent")
    uri = "file:" + urllib.parse.quote(os.path.join(agent, "models.db")) + "?mode=ro"
    ratings = {}
    # The cache is private to omp: if it is missing, locked or changed, the picker just shows no scores.
    with contextlib.suppress(sqlite3.Error, ValueError, TypeError, AttributeError, RecursionError), \
            contextlib.closing(sqlite3.connect(uri, uri=True, timeout=0.5)) as db:
        for key, payload in db.execute("SELECT provider_id, models FROM model_cache ORDER BY updated_at"):
            provider = key.split(":", 1)[0]
            if provider not in providers:
                continue
            for model in json.loads(payload):
                score = model.get("int")
                if type(score) in (int, float) and 0 <= score <= 1000:
                    ratings[f"{provider}/{model.get('id')}"] = round(score)
    return ratings


def program(name):
    return shutil.which(name) or shutil.which(name, path=os.path.expanduser("~/.local/bin"))


def pi_efforts(model):
    """The efforts Pi offers for a model. It hides the two highest unless the model lists them."""
    if not model.get("reasoning"):
        return ["off"]
    listed = model.get("thinkingLevelMap") or {}
    levels = [level for level in ("off", "minimal", "low", "medium", "high") if listed.get(level, level) is not None]
    return levels + [level for level in ("xhigh", "max") if listed.get(level) is not None]


def pi_models():
    """Pi's own model list. It answers before any prompt, so it costs no tokens."""
    binary = program("pi")
    if not binary:
        return []
    try:
        proc = subprocess.run(
            [binary, "--mode", "rpc", "--no-session"],
            input=b'{"type":"get_available_models"}\n',
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=GIT_BUDGET,
            cwd="/",
            check=False,
        )
        # Its extensions write other lines first.
        reply = next(line for line in proc.stdout.splitlines() if b'"get_available_models"' in line)
        items = {}
        for model in json.loads(reply)["data"]["models"]:
            selector = f"{model['provider']}/{model['id']}"
            items[selector] = {
                "provider": model["provider"],
                "harness": "pi",
                "selector": selector,
                "name": str(model.get("name") or model["id"]),
                "thinking": pi_efforts(model),
            }
    except (OSError, subprocess.TimeoutExpired, StopIteration, ValueError, KeyError, TypeError, AttributeError):
        raise Refused("Pi did not list its models.") from None
    return sorted(items.values(), key=lambda m: (m["provider"], m["name"], m["selector"]))


def claude_models():
    """Claude Code's own model list. The handshake answers before any prompt, so it costs no tokens."""
    binary = program("claude")
    if not binary:
        return []
    request = {"type": "control_request", "request_id": "models", "request": {"subtype": "initialize"}}
    try:
        proc = subprocess.run(
            [binary, "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
             "--no-session-persistence", "--strict-mcp-config", "--setting-sources", ""],
            input=json.dumps(request).encode() + b"\n",
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=GIT_BUDGET,
            cwd="/",
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        raise Refused("Claude Code did not list its models.") from None
    items = {}
    try:
        for line in proc.stdout.decode("utf-8").splitlines():
            reply = json.loads(line)
            if reply.get("type") != "control_response":
                continue
            for entry in reply["response"]["response"]["models"]:
                # Short names such as "opus" move to newer models, so keep the full one they stand for.
                model = entry.get("resolvedModel") or entry["value"]
                if entry["value"] == "default" or not re.fullmatch(r"claude-[a-z0-9-]+", model):
                    continue
                items.setdefault(model, {
                    "provider": "anthropic",
                    "harness": "claude-code",
                    "id": model,
                    "selector": f"anthropic/{model}",
                    "name": str(entry.get("displayName") or model),
                    "thinking": [level for level in entry.get("supportedEffortLevels") or [] if isinstance(level, str)],
                })
    except (ValueError, KeyError, TypeError, AttributeError):
        items = {}
    if not items:
        raise Refused("Claude Code did not list its models.")
    return list(items.values())


def list_models():
    """The models of every harness. One that fails leaves a note and does not hide the others."""
    loaders = {"omp": omp_models, "pi": pi_models, "claude-code": claude_models}
    items, notes = [], {}
    with concurrent.futures.ThreadPoolExecutor(len(loaders)) as pool:
        for harness, loading in {harness: pool.submit(load) for harness, load in loaders.items()}.items():
            try:
                items.extend(loading.result())
            except Refused as err:
                notes[harness] = str(err)
    if notes and not items:
        raise Refused(" ".join(notes.values()))
    return {"models": items, **({"notes": notes} if notes else {})}


def omp_models():
    try:
        proc = subprocess.run(
            ["omp", "models", "--json"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=GIT_BUDGET,
            cwd="/",
            check=False,
        )
    except FileNotFoundError:
        raise Refused("omp CLI is not available.") from None
    except subprocess.TimeoutExpired:
        raise Refused("Timed out loading models from omp.") from None
    if proc.returncode != 0:
        detail = proc.stderr.decode("utf-8", errors="replace").strip().splitlines()
        msg = detail[0] if detail else f"exit {proc.returncode}"
        raise Refused(f"Could not load models from omp: {msg}")
    try:
        decoded = json.loads(proc.stdout.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise Refused("Invalid model catalog from omp.") from None
    raw = decoded.get("models") if isinstance(decoded, dict) else None
    if not isinstance(raw, list):
        return []
    seen = set()
    items = []
    for entry in raw:
        if not isinstance(entry, dict):
            continue
        provider = entry.get("provider")
        selector = entry.get("selector")
        if not isinstance(provider, str) or not provider or not isinstance(selector, str) or not selector or selector in seen:
            continue
        seen.add(selector)
        name = entry.get("name")
        thinking_raw = entry.get("thinking")
        thinking = [lvl for lvl in thinking_raw if isinstance(lvl, str) and lvl] if isinstance(thinking_raw, list) else []
        items.append({
            "provider": provider,
            "id": entry.get("id") if isinstance(entry.get("id"), str) else "",
            "selector": selector,
            "name": name if isinstance(name, str) and name else selector,
            "thinking": thinking,
        })
    ratings = model_ratings({item["provider"] for item in items})
    for item in items:
        if item["selector"] in ratings:
            item["intelligence"] = ratings[item["selector"]]
    items.sort(key=lambda m: (m["provider"], m["name"], m["selector"]))
    return items


def downloads_folder():
    """The desktop's Downloads folder (XDG user directories), or ~/Downloads."""
    home = os.path.expanduser("~")
    config = os.environ.get("XDG_CONFIG_HOME") or os.path.join(home, ".config")
    with contextlib.suppress(OSError, UnicodeError), open(os.path.join(config, "user-dirs.dirs"), encoding="utf-8") as file:
        if match := re.search(r'^\s*XDG_DOWNLOAD_DIR="(\$HOME)?(/[^"\n]*)"', file.read(), re.M):
            return (home if match[1] else "") + match[2]
    return os.path.join(home, "Downloads")


def export_svg(request):
    """Write a new picture outside the repository; never replace a file."""
    slug, svg = request.get("slug"), request.get("svg")
    if not valid_slug(slug):
        raise Refused("Invalid workflow name.")
    if not isinstance(svg, str) or not svg.startswith("<svg "):
        raise Refused("Could not draw the flowchart.")
    data = svg.encode("utf-8")
    if len(data) > MAX_SVG:
        raise Refused("The flowchart is too big to export (max 2 MiB).")
    folder = downloads_folder()
    os.makedirs(folder, exist_ok=True)
    for n in range(1, 1000):
        path = os.path.join(folder, slug + ("" if n == 1 else f"-{n}") + ".svg")
        try:
            file = open(path, "xb")
        except FileExistsError:
            continue
        try:
            with file:
                file.write(data)
        except BaseException:
            os.unlink(path)
            raise
        return {"path": path}
    raise Refused(f"Too many exports of {slug} in {folder}.")


def write_all(fd, data):
    view = memoryview(data)
    while view:
        view = view[os.write(fd, view):]


def export_experiment(request):
    """Write a new experiment bundle outside the repository; never replace a folder or follow links."""
    slug, files = request.get("slug"), request.get("files")
    if not valid_slug(slug):
        raise Refused("Invalid experiment name.")
    if not isinstance(files, dict) or not files:
        raise Refused("The experiment bundle has no files.")
    encoded, total = {}, 0
    for name, text in files.items():
        if name not in EXPERIMENT_FILES:
            raise Refused(f"Unexpected experiment file '{name}'.")
        if not isinstance(text, str):
            raise Refused(f"Experiment file '{name}' must be text.")
        try:
            data = text.encode("utf-8")
        except UnicodeEncodeError:
            raise Refused(f"Experiment file '{name}' is not valid UTF-8.") from None
        if len(data) > MAX_EXPERIMENT_FILE:
            raise Refused(f"Experiment file '{name}' is too big (max 512 KiB).")
        total += len(data)
        if total > MAX_EXPERIMENT_TOTAL:
            raise Refused("The experiment bundle is too big (max 2 MiB).")
        encoded[name] = data
    folder = downloads_folder()
    with directory(absolute_parts(folder), create=True) as parent:
        for n in range(1, 1000):
            base = "panoptes-experiment-" + slug + ("" if n == 1 else f"-{n}")
            try:
                os.mkdir(base, 0o700, dir_fd=parent)
            except FileExistsError:
                continue
            try:
                with opened(base, DIRECTORY, parent) as bundle:
                    for filename in sorted(encoded):
                        with opened(filename, WRITE_EXPERIMENT, bundle, 0o600) as fd:
                            write_all(fd, encoded[filename])
            except BaseException:
                with contextlib.suppress(OSError):
                    with opened(base, DIRECTORY, parent) as bundle:
                        for filename in encoded:
                            with contextlib.suppress(OSError):
                                os.unlink(filename, dir_fd=bundle)
                with contextlib.suppress(OSError):
                    os.rmdir(base, dir_fd=parent)
                raise
            return {"path": os.path.join(folder, base), "files": sorted(encoded)}
    raise Refused(f"Too many experiment exports of {slug} in {folder}.")


def read_results(request):
    """Read one bounded results file without following links, writing, or opening references inside it."""
    path = request.get("path")
    if not isinstance(path, str) or any(ord(ch) < 32 or ord(ch) == 127 for ch in path):
        raise Refused("Choose a full results file path with no control characters.")
    parts = absolute_parts(path)
    if not parts:
        raise Refused("Choose a full results file path.")
    with directory(parts[:-1]) as parent:
        with opened(parts[-1], READ_FILE, parent) as fd:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode):
                raise Refused("Results must be a normal file.")
            if info.st_size > MAX_RESULTS:
                raise Refused("The results file is too big (max 2 MiB).")
            with os.fdopen(fd, "rb", closefd=False) as file:
                data = file.read(MAX_RESULTS + 1)
    if len(data) > MAX_RESULTS:
        raise Refused("The results file is too big (max 2 MiB).")
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        raise Refused("The results file is not valid UTF-8.") from None
    return {"path": "/" + "/".join(parts), "raw": text}


def operate(request):
    op = request["op"]
    if op == "models":
        return list_models()
    if op == "read-results":
        return read_results(request)
    if op == "export":
        return export_svg(request)
    if op == "export-experiment":
        return export_experiment(request)
    if request.get("snapshot") is not None and op not in ("sources", "select-source", "read"):
        raise Refused("Branch snapshots are read-only.")
    if op == "stage":
        path = tempfile.mkdtemp(prefix="new-", dir=os.environ["TERN_PLUGIN_DATA"])
        with open(os.path.join(path, SKILL), "x", encoding="utf-8") as file:
            file.write(MARKER)
        return {"directory": os.path.basename(path), "path": os.path.join(path, SKILL), "marker": MARKER}
    if op in ("publish", "update", "discard"):
        stage = request["stage"]
        if not isinstance(stage, str) or not re.fullmatch(r"new-[a-z0-9_]{8}", stage):
            raise Refused("Could not prepare the new file.")
        with directory(absolute_parts(os.environ["TERN_PLUGIN_DATA"])) as scratch:
            try:
                with opened(stage, DIRECTORY, scratch) as staged:
                    try:
                        if op == "discard":
                            return {}
                        with opened(SKILL, READ_FILE, staged) as fd:
                            data = file_bytes(fd, os.fstat(fd))
                        markdown = request.get("markdown")
                        if not isinstance(markdown, str) or data != markdown.encode("utf-8"):
                            raise Refused("The preview changed before saving; nothing was written.")
                        return checkout_operation(request, data)
                    finally:
                        os.unlink(SKILL, dir_fd=staged)
            finally:
                os.rmdir(stage, dir_fd=scratch)
    return checkout_operation(request)


def gh(*args, deadline):
    binary = program("gh")
    if not binary:
        raise Refused("Pull requests need the GitHub CLI. Install gh, then run: gh auth login")
    try:
        proc = subprocess.run(
            [binary, *args],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=max(deadline - time.monotonic(), 0),
            env={**os.environ, "GH_PROMPT_DISABLED": "1"},
            cwd="/",
            check=False,
        )
    except subprocess.TimeoutExpired:
        raise Refused("GitHub did not answer in time.") from None
    if proc.returncode != 0:
        detail = proc.stderr.decode("utf-8", errors="replace").strip().splitlines()
        raise Refused(f"GitHub: {detail[0] if detail else f'exit {proc.returncode}'}")
    return proc.stdout.decode("utf-8")


def pull_target(root, slug, deadline):
    """The GitHub repository that can take this workflow. None for other hosts, odd folder names and files Git ignores."""
    if not valid_slug(slug):
        return None
    with contextlib.suppress(Refused, UnicodeError):
        origin = git(root, "config", "--get", "remote.origin.url", deadline=deadline).decode("utf-8").strip()
        ignored = git(root, "ls-files", "--others", "--ignored", "--exclude-standard", "--",
                      f".agents/skills/{slug}/{SKILL}", deadline=deadline)
        if (match := GITHUB_RE.fullmatch(origin)) and not ignored:
            return "github.com/" + match[1]
    return None


def pull_request(root, slug, data, before):
    """Propose the saved file on GitHub, in one pull request per workflow. The checkout's branch, index and files stay as they are."""
    deadline = time.monotonic() + PULL_BUDGET

    def run(*args, **more):
        return git(root, *args, deadline=deadline, **more).decode("utf-8").strip()

    repo = pull_target(root, slug, deadline)
    if repo is None:
        raise Refused("This workflow cannot go in a GitHub pull request.")
    path, branch = f".agents/skills/{slug}/{SKILL}", f"panoptes/{slug}"
    sent = f"refs/worktree/{branch}"  # the last commit this folder sent
    base = json.loads(gh("repo", "view", repo, "--json", "defaultBranchRef", deadline=deadline))["defaultBranchRef"]["name"]
    pulls = json.loads(gh("pr", "list", "--repo", repo, "--head", branch,
                          "--json", "number,url,headRefOid,isCrossRepository", deadline=deadline))
    pull = next((item for item in pulls if not item["isCrossRepository"]), None)
    if pull:
        parent = pull["headRefOid"]
        if run("for-each-ref", "--format=%(objectname)", sent) != parent:
            raise Refused(f"Pull request #{pull['number']} has changes that this folder does not have. Merge or close it first.")
    else:
        tip = f"refs/remotes/origin/{base}"
        run("fetch", "--quiet", "--no-tags", "origin", f"+refs/heads/{base}:{tip}")
        # Start from the newest base only if this edit did. Otherwise start where this branch left it:
        # GitHub then merges what changed there since, or reports a conflict, and nothing is undone.
        known = run("ls-tree", tip, "--", path) and hashlib.sha256(
            git(root, "cat-file", "blob", f"{tip}:{path}", deadline=deadline)).hexdigest()
        parent = run("rev-parse", tip) if known == before else run("merge-base", "HEAD", tip)

    old = run("ls-tree", parent, "--", path)
    blob = run("hash-object", "-w", "--stdin", "--path", path, stdin=data)
    with tempfile.TemporaryDirectory(prefix="panoptes-") as scratch:
        index = {"GIT_INDEX_FILE": os.path.join(scratch, "index")}
        run("read-tree", parent, env=index)
        mode = "100755" if old.startswith("100755") else "100644"
        run("update-index", "--add", "--cacheinfo", f"{mode},{blob},{path}", env=index)
        tree = run("write-tree", env=index)
    if tree == run("rev-parse", parent + "^{tree}"):
        if not pull:
            raise Refused(f"Nothing to propose: this workflow has no changes compared with {base}.")
        return {"url": pull["url"], "created": False}
    title = f"chore(skills): {'update' if old else 'add'} {slug} workflow"
    commit = run("commit-tree", tree, "-p", parent, "-m", title)
    # Without an open pull request, whatever is left on this branch is from one that is closed.
    run("push", "--quiet", *([] if pull else ["--force"]), "origin", f"{commit}:refs/heads/{branch}")
    run("update-ref", sent, commit)
    if pull:
        return {"url": pull["url"], "created": False}
    body = f"{'Updates' if old else 'Adds'} the `{slug}` workflow in `{path}`."
    url = gh("pr", "create", "--repo", repo, "--head", branch, "--base", base, "--title", title, "--body", body, deadline=deadline)
    return {"url": url.strip().splitlines()[-1], "created": True}


def checkout_operation(request, data=None):
    op = request["op"]
    deadline = time.monotonic() + GIT_BUDGET
    snap = request.get("snapshot")
    slug = request.get("slug", "")
    if op in ("check", "publish") and not valid_slug(slug):
        raise Refused("Invalid workflow name.")
    editing = op in ("check-update", "update", "pull-request")  # each works on the version the person saw
    if (op == "read" or editing) and not leaf(slug):
        raise Refused("Invalid workflow folder.")
    revision = request.get("revision")
    if editing and (not isinstance(revision, str) or not revision or "identity" not in request):
        raise Refused("This edit is out of date.")
    with checkout(request) as (root, selected):
        if op == "list":
            return list_checkout(root, selected, deadline)
        if op == "sources":
            return sources(root, selected["path"], deadline)
        if op == "select-source":
            discovered = sources(root, selected["path"], deadline)["items"]
            matched = match_source(discovered, request.get("item"))
            if matched is None:
                raise Refused("Git source changed. Reopen the picker.")
            if matched["kind"] == "worktree":
                base_common = common_git_dir(root, deadline)
                with checkout({"path": matched["path"]}) as (target_root, target_selected):
                    if common_git_dir(target_root, deadline) != base_common:
                        raise Refused("Git source changed. Reopen the picker.")
                    return list_checkout(target_root, target_selected, deadline)
            mapping = snapshot_skills(root, matched["oid"], deadline)
            workflows = []
            with contextlib.suppress(Refused, ValueError):
                workflows = snapshot_workflows(root, mapping, deadline)
            return {
                **selected,
                "snapshot": {"branch": matched["branch"], "oid": matched["oid"]},
                "skills": sorted(mapping),
                "workflow_slugs": workflows,
            }
        if op == "read" and snap is not None:
            if not isinstance(snap, dict) or not is_oid(snap.get("oid")) or not isinstance(snap.get("branch"), str) or not snap["branch"]:
                raise Refused("Invalid branch snapshot.")
            mapping = snapshot_skills(root, snap["oid"], deadline)
            blob = mapping.get(slug)
            if not blob:
                raise Refused("Workflow not found in this branch snapshot.")
            size_raw = git(root, "cat-file", "-s", blob, deadline=deadline)
            try:
                size = int(size_raw.decode("ascii").strip())
            except ValueError:
                raise Refused("Could not read workflow size from Git.") from None
            if size > MAX_SKILL:
                raise size_limit()
            raw = git(root, "cat-file", "blob", blob, deadline=deadline)
            if len(raw) > MAX_SKILL:
                raise size_limit()
            return {"markdown": raw.decode("utf-8")}
        try:
            with directory((".agents", "skills"), root, create=(op == "publish")) as skills:
                if op == "read" or editing:
                    with opened(slug, DIRECTORY, skills) as skill:
                        if op == "update":
                            fcntl.flock(skill, fcntl.LOCK_EX)
                        current, checked_revision, mode = snapshot(skill, revision if editing else None)
                        if op == "read":
                            return {"markdown": current.decode("utf-8"), "revision": checked_revision,
                                    "proposable": pull_target(root, slug, deadline) is not None}
                        if op == "pull-request":
                            # A revision ends with the digest of the file; a new workflow had none before.
                            return pull_request(root, slug, current, (request.get("before") or "").rpartition(":")[2])
                        start, end, old, new = edit_plan(request, current, data)
                        if op == "check-update":
                            return preview_update(slug, old, new, current.count(b"\n", 0, start))
                        if request["eol"] == "\r\n":
                            new = new.replace(b"\n", b"\r\n")
                        replace_payload(root, slug, skill, revision, mode, current, start, end, new)
                        return {}
                if op == "check":
                    if exists(skills, slug):
                        raise duplicate(slug)
                    return {}
                if op == "publish":
                    publish(skills, slug, data)
                    return {}
        except FileNotFoundError:
            if op == "check":
                return {}
            if editing:
                raise stale() from None
            raise
        except NotADirectoryError:
            if editing:
                raise stale() from None
            raise
    raise Refused("Unknown file operation.")


if __name__ == "__main__":
    try:
        result = operate(json.load(sys.stdin))
    except (Refused, OSError, UnicodeError) as err:
        result = {"error": str(err)}
    print(json.dumps(result))
