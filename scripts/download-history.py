#!/usr/bin/env python3
"""Turns GitHub's running download totals into a history you can read.

GitHub only publishes a running total per file, so growth over time exists
only if somebody writes the totals down. This adds one snapshot per day to
downloads.csv and redraws README.md, which GitHub shows as a page.

Usage: gh api "repos/OWNER/REPO/releases?per_page=100" > releases.json
       download-history.py releases.json OUTPUT_DIR [YYYY-MM-DD]

Seal.dmg is what the website links to. Seal-update.dmg (from the first release
that has it) is what installed copies fetch when they update. Older releases
used one file for both, so their numbers mix new people and updates.
"""
import csv
import datetime
import json
import pathlib
import sys

UPDATE_ASSET = "Seal-update.dmg"
FIELDS = ["date", "version", "site", "updates"]


def snapshot(releases, day):
    rows = []
    for r in releases:
        if r.get("draft"):
            continue
        counts = {a["name"]: a["download_count"] for a in r["assets"] if a["name"].endswith(".dmg")}
        updates = counts.pop(UPDATE_ASSET, None)
        rows.append({"date": day, "version": r["tag_name"], "site": sum(counts.values()),
                     "updates": "" if updates is None else updates})
    return rows


def total(rows):
    return sum(int(r["site"]) + int(r["updates"] or 0) for r in rows)


def page(history, releases):
    days = sorted({r["date"] for r in history})
    by_day = {d: [r for r in history if r["date"] == d] for d in days}
    totals = {d: total(by_day[d]) for d in days}
    today, latest = days[-1], by_day[days[-1]]
    published = {r["tag_name"]: (r["published_at"] or "")[:10] for r in releases}

    def before(n):
        """Totals n days ago, by version, or None if the history is shorter."""
        cut = (datetime.date.fromisoformat(today) - datetime.timedelta(days=n)).isoformat()
        past = [d for d in days if d <= cut]
        return {r["version"]: total([r]) for r in by_day[past[-1]]} if past else None

    week, month = before(7), before(30)

    def grew(version, past):
        now = total([r for r in latest if r["version"] == version]) if version else totals[today]
        if past is None:
            return "–"
        return f"+{now - (past.get(version, 0) if version else sum(past.values()))}"

    out = ["# Seal downloads", "",
           f"Updated {today}. **{totals[today]}** in all, "
           f"{grew(None, week)} in 7 days, {grew(None, month)} in 30 days.", ""]
    if len(days) > 1:
        shown = days[-60:]
        step = max(1, len(shown) // 10)
        labels = ", ".join(f'"{d[5:]}"' if i % step == 0 else '" "' for i, d in enumerate(shown))
        out += ["```mermaid", "xychart-beta", '  title "All downloads, running total"',
                f"  x-axis [{labels}]", f"  line [{', '.join(str(totals[d]) for d in shown)}]", "```", ""]
    else:
        out += ["The growth chart appears after the second daily snapshot.", ""]
    out += ["| Version | Released | New downloads | Updates | 7 days | 30 days |",
            "|---|---|--:|--:|--:|--:|"]
    for r in latest:
        new, updates = (r["site"], r["updates"]) if r["updates"] != "" else (f"{r['site']} with updates", "")
        out.append(f"| {r['version']} | {published.get(r['version'], '')} | {new} | {updates} "
                   f"| {grew(r['version'], week)} | {grew(r['version'], month)} |")
    out += ["", "Downloads are files fetched, not people: bots and repeat downloads count too.", ""]
    return "\n".join(out)


def main():
    releases = json.loads(pathlib.Path(sys.argv[1]).read_text())
    folder = pathlib.Path(sys.argv[2])
    day = sys.argv[3] if len(sys.argv) > 3 else datetime.datetime.now(datetime.timezone.utc).date().isoformat()
    path = folder / "downloads.csv"
    history = list(csv.DictReader(path.open())) if path.exists() else []
    history = [r for r in history if r["date"] != day] + snapshot(releases, day)
    with path.open("w", newline="") as f:
        writer = csv.DictWriter(f, FIELDS, lineterminator="\n")
        writer.writeheader()
        writer.writerows(history)
    (folder / "README.md").write_text(page(history, releases))


if __name__ == "__main__":
    main()
