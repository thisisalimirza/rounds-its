#!/usr/bin/env python3
"""
Re-export the bundled library seed (Rounds/Content/*.json) from Supabase.

Supabase is the source of truth for cases (CLAUDE.md, nuance 1). The bundled
JSON is only what a fresh install shows before its first refresh, or offline.
This pulls exactly what the app itself pulls, through the same public API with
the same publishable key the app ships, so RLS decides what is included:
published cases only. Retired and draft cases never reach the seed.

It refuses to write anything that the app could not decode, or that would leave
the app pointing at nothing:
  * every field CaseRecord / DiagnosisRecord declares non-optional is present
    (nulls become the same defaults the server-side columns imply);
  * every case's diagnosis_slug exists in the diagnoses export;
  * every scheduled day points at a case in the cases export;
  * case ids still match MedicalCase.deterministicID(diagnosis), so history
    stays attached.

Usage:  python3 tools/export_seed_from_supabase.py [--out Rounds/Content] [--check]
"""

import argparse
import hashlib
import json
import pathlib
import sys
import urllib.request

URL = "https://gvbycponexvxsbrlaejw.supabase.co/rest/v1"
# The publishable key the app ships (Rounds/AccountManager.swift). Public by design.
KEY = "sb_publishable_uzzk3B8lDJfrx51_Ab9iLA_7qjkJZr-"
PAGE = 1000


def fetch(path: str) -> list[dict]:
    rows: list[dict] = []
    while True:
        req = urllib.request.Request(
            f"{URL}/{path}",
            headers={"apikey": KEY, "Authorization": f"Bearer {KEY}",
                     "Range-Unit": "items", "Range": f"{len(rows)}-{len(rows) + PAGE - 1}"},
        )
        with urllib.request.urlopen(req, timeout=60) as res:
            page = json.load(res)
        rows.extend(page)
        if len(page) < PAGE:
            return rows


def deterministic_id(diagnosis: str) -> str:
    """Mirror of MedicalCase.deterministicID (and tools/export_case_library.py)."""
    digest = hashlib.sha256(f"rounds.case.{diagnosis.lower().strip()}".encode("utf-8")).digest()
    h = digest[:16].hex()
    return f"{h[0:8]}-{h[8:12]}-{h[12:16]}-{h[16:20]}-{h[20:32]}"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="Rounds/Content", type=pathlib.Path)
    ap.add_argument("--check", action="store_true", help="validate and report, write nothing")
    args = ap.parse_args()

    raw_cases = fetch("cases?select=id,diagnosis,diagnosis_slug,alternative_names,hints,category,difficulty,sort_order,updated_at")
    raw_dx = fetch("diagnoses?select=slug,canonical_name,alternative_names,category,updated_at")
    raw_days = fetch("daily_cases?select=day,case_id&order=day")

    cases = [{
        "id": c["id"],
        "diagnosis": c["diagnosis"],
        "diagnosis_slug": c.get("diagnosis_slug"),
        "alternative_names": c.get("alternative_names") or [],
        "hints": c.get("hints") or [],
        "category": c.get("category") or "",
        "difficulty": c.get("difficulty") if c.get("difficulty") is not None else 3,
        "sort_order": c.get("sort_order"),
        "updated_at": c.get("updated_at"),
    } for c in raw_cases]
    # Library order is content too: Browse Cases lists in this order (CaseStore sorts the same way).
    cases.sort(key=lambda c: (c["sort_order"] if c["sort_order"] is not None else sys.maxsize, c["diagnosis"]))

    diagnoses = sorted(({
        "slug": d["slug"],
        "canonical_name": d.get("canonical_name") or d["slug"],
        "alternative_names": d.get("alternative_names") or [],
        "category": d.get("category") or "",
        "updated_at": d.get("updated_at"),
    } for d in raw_dx), key=lambda d: d["canonical_name"].lower())

    by_id = {c["id"]: c for c in cases}
    schedule = [{"day": r["day"], "case_id": r["case_id"], "diagnosis": by_id.get(r["case_id"], {}).get("diagnosis", "")}
                for r in raw_days]

    problems: list[str] = []
    slugs = {d["slug"] for d in diagnoses}
    for c in cases:
        if c["diagnosis_slug"] and c["diagnosis_slug"] not in slugs:
            problems.append(f"case {c['diagnosis']!r} points at missing diagnosis {c['diagnosis_slug']!r}")
        if deterministic_id(c["diagnosis"]) != c["id"].lower():
            problems.append(f"case {c['diagnosis']!r} id is not its deterministic id; history would detach")
        if len(c["hints"]) == 0:
            problems.append(f"case {c['diagnosis']!r} has no clues")
    for r in schedule:
        if r["case_id"] not in by_id:
            problems.append(f"daily case on {r['day']} points at a case that is not published ({r['case_id']})")

    print(f"cases: {len(cases)}  diagnoses: {len(diagnoses)}  scheduled days: {len(schedule)} "
          f"({schedule[0]['day'] if schedule else '-'} to {schedule[-1]['day'] if schedule else '-'})")
    if problems:
        print("NOT WRITTEN:\n- " + "\n- ".join(problems[:30]))
        return 1
    if args.check:
        print("check passed (nothing written)")
        return 0

    args.out.mkdir(parents=True, exist_ok=True)
    for name, rows in (("cases", cases), ("diagnoses", diagnoses), ("daily_schedule", schedule)):
        (args.out / f"{name}.json").write_text(json.dumps(rows, indent=2, ensure_ascii=False) + "\n")
    print(f"written to {args.out}/")
    return 0


if __name__ == "__main__":
    sys.exit(main())
