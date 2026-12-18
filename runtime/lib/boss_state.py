#!/usr/bin/env python3
"""boss_state -- project queue and goal helpers for the boss runtime.

The durable operator inputs live in the project:
  openspec/queue.md  visible ordered change queue
  openspec/goal.md   optional short goal

This helper reads and edits those markdown files without touching any global
configuration or another project's files.
"""

from __future__ import annotations

import json
import os
import re
import sys


QUEUE_HEADER = "# Change queue\n\n"


def queue_path(project: str) -> str:
    return os.path.join(project, "openspec", "queue.md")


def goal_path(project: str) -> str:
    return os.path.join(project, "openspec", "goal.md")


def clean_name(raw: str) -> str:
    value = raw.strip()
    value = value.strip("`*_ ")
    value = value.strip()
    if not value:
        return ""
    # Stop at the first whitespace or common separator.
    value = re.split(r"[\s|—–:(\[]", value, maxsplit=1)[0]
    value = value.strip("`*_.,;")
    return value


def parse_line(line: str) -> dict | None:
    stripped = line.strip()
    if not stripped or stripped.startswith("#"):
        return None
    status = None
    name = ""
    if stripped.startswith("|"):
        cells = [c.strip() for c in stripped.strip("|").split("|")]
        if len(cells) < 1:
            return None
        if all(set(c) <= set("-: ") for c in cells if c):
            return None
        first = cells[0].lower()
        if first in ("change", "name", "item"):
            return None
        name = clean_name(cells[0])
        if len(cells) > 1:
            state = cells[1].lower()
            if "done" in state or "archiv" in state or state in ("x", "✓"):
                status = "done"
            elif "active" in state or "progress" in state or "running" in state:
                status = "active"
        if not name:
            return None
        return {"change": name, "status": status or "pending", "raw": line}
    m = re.match(r"^\s*(?:[-*+]|\d+\.)\s+(.*)$", stripped)
    if not m:
        return None
    body = m.group(1).strip()
    if body.startswith("[") and "]" in body:
        box = body[1:body.index("]")].strip().lower()
        body = body[body.index("]") + 1:].strip()
        if box in ("x", "✓"):
            status = "done"
    if not body:
        return None
    name = clean_name(body)
    if not name or name.startswith("<!--"):
        return None
    rest = body[len(name):].lower()
    if status != "done":
        if re.search(r"\b(done|archived|complete[d]?)\b", rest):
            status = "done"
        elif re.search(r"\b(active|in[- ]progress|running|started)\b", rest):
            status = "active"
        else:
            status = "pending"
    return {"change": name, "status": status, "raw": line}


def read_lines(path: str) -> list[str]:
    try:
        with open(path, encoding="utf-8") as handle:
            return handle.read().splitlines()
    except OSError:
        return []


def queue_items(project: str) -> list[dict]:
    items: list[dict] = []
    seen: set[str] = set()
    for line in read_lines(queue_path(project)):
        item = parse_line(line)
        if not item:
            continue
        if item["change"] in seen:
            continue
        seen.add(item["change"])
        items.append(item)
    return items


def write_lines(path: str, lines: list[str]) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        text = "\n".join(lines)
        if text:
            text += "\n"
        handle.write(text)
    os.replace(tmp, path)


def cmd_queue_list(project: str) -> int:
    json.dump(queue_items(project), sys.stdout, separators=(",", ":"))
    sys.stdout.write("\n")
    return 0


def cmd_queue_next(project: str) -> int:
    items = queue_items(project)
    for status in ("active", "pending"):
        for item in items:
            if item["status"] == status:
                print(item["change"])
                return 0
    return 0


def ensure_queue_header(lines: list[str]) -> list[str]:
    if not lines:
        return ["# Change queue", ""]
    return lines


def cmd_queue_add(project: str, change: str, status: str = "pending") -> int:
    path = queue_path(project)
    lines = ensure_queue_header(read_lines(path))
    items = {item["change"]: item for item in queue_items(project)}
    if change in items:
        print(json.dumps({"change": change, "status": items[change]["status"], "added": False}))
        return 0
    if status == "done":
        entry = f"- [x] {change} — done"
    elif status == "active":
        entry = f"- [ ] {change} — active"
    else:
        entry = f"- [ ] {change} — pending"
    while lines and lines[-1].strip() == "":
        lines.pop()
    lines.append(entry)
    write_lines(path, lines)
    print(json.dumps({"change": change, "status": status, "added": True}))
    return 0


def cmd_queue_set(project: str, change: str, status: str) -> int:
    path = queue_path(project)
    lines = ensure_queue_header(read_lines(path))
    changed = False
    for idx, line in enumerate(lines):
        item = parse_line(line)
        if item and item["change"] == change:
            if status == "done":
                lines[idx] = f"- [x] {change} — done"
            elif status == "active":
                lines[idx] = f"- [ ] {change} — active"
            else:
                lines[idx] = f"- [ ] {change} — pending"
            changed = True
            break
    if not changed:
        if status == "done":
            lines.append(f"- [x] {change} — done")
        elif status == "active":
            lines.append(f"- [ ] {change} — active")
        else:
            lines.append(f"- [ ] {change} — pending")
    write_lines(path, lines)
    print(json.dumps({"change": change, "status": status, "updated": True}))
    return 0


def cmd_queue_remove(project: str, change: str) -> int:
    path = queue_path(project)
    lines = ensure_queue_header(read_lines(path))
    kept = []
    removed = False
    for line in lines:
        item = parse_line(line)
        if item and item["change"] == change:
            removed = True
            continue
        kept.append(line)
    write_lines(path, kept)
    print(json.dumps({"change": change, "removed": removed}))
    return 0


def goal_text(project: str) -> str:
    lines = read_lines(goal_path(project))
    body: list[str] = []
    headings: list[str] = []
    for line in lines:
        stripped = line.strip()
        if not stripped or stripped.startswith("<!--"):
            continue
        if stripped.startswith("#"):
            heading = stripped.lstrip("#").strip()
            if heading:
                headings.append(heading)
            continue
        body.append(stripped)
    return "\n".join(body if body else headings).strip()


def slugify(text: str) -> str:
    value = text.lower()
    value = re.sub(r"[^a-z0-9]+", "-", value)
    value = re.sub(r"-+", "-", value).strip("-")
    if len(value) > 48:
        value = value[:48].rstrip("-")
    return value


def derived_change(project: str) -> str:
    goal = goal_text(project)
    if not goal:
        return ""
    first = goal.splitlines()[0]
    # Prefer the first sentence/phrase, bounded.
    first = re.split(r"[.!?]", first, maxsplit=1)[0]
    slug = slugify(first)
    if not slug:
        slug = slugify(goal)
    if not slug:
        return ""
    existing = {item["change"] for item in queue_items(project)}
    changes_dir = os.path.join(project, "openspec", "changes")
    archive_dir = os.path.join(changes_dir, "archive")
    try:
        existing.update(os.listdir(changes_dir))
    except OSError:
        pass
    try:
        for name in os.listdir(archive_dir):
            existing.add(name)
            # Strip a leading YYYY-MM-DD- archive prefix when comparing.
            existing.add(re.sub(r"^\d{4}-\d{2}-\d{2}-", "", name))
    except OSError:
        pass
    # A goal produces one concrete derived change per distinct spelling. Once
    # that change exists (queued, active or archived), the goal is exhausted
    # until the operator writes a new goal or an exploration adds a new queue
    # item; never synthesise endless numbered duplicate slugs.
    for name in existing:
        if name == slug or re.match(re.escape(slug) + r"-[0-9]+$", name):
            return ""
    return slug


def cmd_goal_get(project: str) -> int:
    print(goal_text(project))
    return 0


def cmd_goal_derive(project: str) -> int:
    print(derived_change(project))
    return 0


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        sys.stderr.write("usage: boss_state.py <queue-list|queue-next|queue-add|queue-set|queue-remove|goal-get|goal-derive> <project> ...\n")
        return 2
    command = argv[1]
    project = argv[2] if len(argv) > 2 else ""
    if not project:
        sys.stderr.write("boss_state.py: missing project\n")
        return 2
    if command == "queue-list":
        return cmd_queue_list(project)
    if command == "queue-next":
        return cmd_queue_next(project)
    if command == "queue-add":
        return cmd_queue_add(project, argv[3], argv[4] if len(argv) > 4 else "pending")
    if command == "queue-set":
        return cmd_queue_set(project, argv[3], argv[4])
    if command == "queue-remove":
        return cmd_queue_remove(project, argv[3])
    if command == "goal-get":
        return cmd_goal_get(project)
    if command == "goal-derive":
        return cmd_goal_derive(project)
    sys.stderr.write(f"boss_state.py: unknown command {command}\n")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
