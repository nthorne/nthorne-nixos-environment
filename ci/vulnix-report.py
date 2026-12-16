#!/usr/bin/env python3
"""Render the vulnerabilities a build introduces, from two `vulnix --json` reports."""

import argparse
import json
from pathlib import Path

NVD_URL = "https://nvd.nist.gov/vuln/detail/"


def load(path):
    raw = Path(path).read_text(encoding="utf-8").strip()
    items = json.loads(raw) if raw else []
    findings = {}
    for item in items:
        pname = item.get("pname") or item.get("name") or "?"
        scores = item.get("cvssv3_basescore") or {}
        for cve in item.get("affected_by") or []:
            findings[(pname, cve)] = {
                "name": item.get("name") or pname,
                "version": item.get("version") or "",
                "score": scores.get(cve),
            }
    return findings


def sort_key(entry):
    (pname, cve), info = entry
    return (-(info["score"] or 0), pname, cve)


def render(host, pr, base):
    if base is None:
        new = sorted(pr.items(), key=sort_key)
    else:
        new = sorted(((k, v) for k, v in pr.items() if k not in base), key=sort_key)
    fixed = 0 if base is None else len([k for k in base if k not in pr])

    lines = [f"### `{host}`", ""]
    if base is None:
        lines.append(f"{len({k[0] for k in new})} packages with advisories, {len(new)} total (no baseline).")
    elif not new:
        lines.append(f"No new advisories ({len(pr)} known in the build, {fixed} fixed).")
    else:
        packages = len({k[0] for k in new})
        lines.append(f"**{packages} packages with {len(new)} new advisories**, {fixed} fixed.")
    if new:
        lines += [
            "",
            "| CVSSv3 | Package | CVE |",
            "|---:|---|---|",
        ]
        for (_, cve), info in new:
            score = f"{info['score']:.1f}" if info["score"] is not None else ""
            lines.append(f"| {score} | `{info['name']}` | [{cve}]({NVD_URL}{cve}) |")
    lines.append("")
    return "\n".join(lines), new


def annotation(host, new):
    if not new:
        return None
    packages = {}
    for (pname, cve), info in new:
        packages.setdefault(info["name"], []).append(cve)
    text = ", ".join(f"{name}: {', '.join(cves)}" for name, cves in packages.items())
    return f"::warning title=vulnix {host}::{text}"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("pr", help="vulnix --json report of the proposed build")
    parser.add_argument("--base", help="vulnix --json report of the baseline build")
    parser.add_argument("--label", default="build")
    parser.add_argument("--summary", help="append the markdown report to this file")
    args = parser.parse_args()

    pr = load(args.pr)
    base = load(args.base) if args.base else None
    markdown, new = render(args.label, pr, base)

    if args.summary:
        with open(args.summary, "a", encoding="utf-8") as summary:
            summary.write(markdown)
        note = annotation(args.label, new)
        if note:
            print(note)
    else:
        print(markdown, end="")


if __name__ == "__main__":
    main()
