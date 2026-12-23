"""F12: cross-file training kit consistency, offline only (not field acceptance)."""
from pathlib import Path
from collections import Counter
import argparse
import copy
import csv
from datetime import datetime, timedelta, timezone
import hashlib
import io
import json
import re

ROOT = Path(__file__).resolve().parents[1]
DOC = ROOT / "docs" / "implementation"
PREFIX = "FF360-field-training-"
KEYS = {"key", "sort_order", "category", "title", "expected", "priority"}
# D163/D166: the replacement scope is active in the live catalog since 2026-12-23.
# Historical worksheets stay with their original release and are not migrated.
PENDING_SCOPE_RECONCILIATION = set()
RETIRED_SCOPE_KEY = "ff360_progress_manager_scope"
CURRENT_SCOPE_KEY = "ff360_governance_evidence_scope"
CURRENT_CATALOG_DIGEST = "f1a5ff7baa9f8a57134698fd442e3189"
HEADER = ["رمز السيناريو", "ترتيب المصدر", "القسم", "السيناريو", "الأولوية",
          "النتيجة المطلوبة (من الكتالوج)", "حالة محلية", "الإصدار المختبر",
          "الفرع", "الدور", "نوع الجهاز", "النظام والمتصفح",
          "وقت الاختبار بتوقيت صنعاء", "النتيجة المشاهدة", "مرجع الدليل المنزوع",
          "سبب الفشل أو التعطيل"]

def canonical(cases):
    # PostgreSQL jsonb orders object keys by UTF-8 byte length, then byte value.
    ordered = [{k: row[k] for k in sorted(row, key=lambda x: (len(x.encode()), x.encode()))}
               for row in cases]
    return json.dumps(ordered, ensure_ascii=False, separators=(", ", ": ")).encode()

def md_cell(value):
    return value.replace("|", r"\|").replace("\n", " ")

def verify(j, rows, md):
    assert set(j) == {"schema_version", "source", "catalog_digest", "active",
                      "critical", "high", "medium", "field_acceptance", "commercial_launch", "cases"}
    assert j["schema_version"] == 1 and j["source"] == "public.ff47_test_catalog"
    assert j["field_acceptance"] is False and j["commercial_launch"] is False
    cases = j["cases"]
    assert isinstance(cases, list) and cases
    assert all(type(j[k]) is int and j[k] >= 0 for k in ("active", "critical", "high", "medium"))
    for row in cases:
        assert set(row) == KEYS
        assert type(row["sort_order"]) is int and row["sort_order"] >= 0
        assert all(isinstance(row[k], str) and row[k].strip() for k in KEYS - {"sort_order"})
        assert re.fullmatch(r"[a-z0-9_]+", row["key"])
        assert row["priority"] in ("critical", "high", "medium")
    assert len({r["key"] for r in cases}) == len(cases)
    assert cases == sorted(cases, key=lambda r: (r["sort_order"], r["key"]))
    assert j["active"] == len(cases)
    assert Counter(r["priority"] for r in cases) == Counter({k:j[k] for k in ("critical","high","medium")})
    assert j["catalog_digest"] == CURRENT_CATALOG_DIGEST, "catalog revision mismatch"
    assert not any(r["key"] == RETIRED_SCOPE_KEY for r in cases)
    assert sum(r["key"] == CURRENT_SCOPE_KEY and r["sort_order"] == 376 and r["priority"] == "critical" for r in cases) == 1
    assert hashlib.md5(canonical(cases)).hexdigest() == j["catalog_digest"], "catalog fingerprint changed"
    assert rows[0] == HEADER and len(rows) == len(cases) + 1
    for row, item in zip(rows[1:], cases):
        assert row == [item["key"], str(item["sort_order"]), item["category"], item["title"],
                       item["priority"], item["expected"], "not_tested", *[""] * 9], "CSV mismatch or prefilled result"
    assert md.count("## كتالوج السيناريوهات المطابق للمصدر") == 1
    table = md.split("## كتالوج السيناريوهات المطابق للمصدر", 1)[1]
    actual = [line for line in table.splitlines() if line.startswith("| `")]
    expected = [f"| `{c['key']}` | {md_cell(c['category'])} | {md_cell(c['title'])} | {c['priority']} |"
                for c in cases]
    assert actual == expected, "Markdown scenario projection differs"
    assert j["catalog_digest"] in md and f'{j["active"]} تعريفًا نشطًا' in md
    assert "القرار 171" in md


def verify_original_matrix(j, matrix):
    """Offline traceability guard; never a criterion-level acceptance result."""
    expected = {f"{prefix}-{n:02d}" for prefix, start, stop in (
        ("FIX", 1, 20), ("DEC", 1, 10), ("MSG", 1, 5), ("QA", 1, 45),
        ("T", 1, 20), ("TR", 21, 45), ("UI", 1, 16))
        for n in range(start, stop + 1)} | {f"P{n}" for n in range(8)}
    rows = re.findall(r"(?m)^\| ((?:FIX|DEC|MSG|QA|T|TR|UI)-\d+|P\d+) \|", matrix)
    assert len(expected) == 149 and Counter(rows) == Counter(expected), "original criterion IDs missing, duplicated or changed"
    # Preserve the complete historical rows (not just IDs). Any intentional future
    # change needs a reviewed, explicit update of this fingerprint.
    historical = [line for line in matrix.splitlines()
                  if re.match(r"^\| ((?:FIX|DEC|MSG|QA|T|TR|UI)-\d+|P\d+) \|", line)]
    assert hashlib.sha256(("\n".join(historical) + "\n").encode("utf-8")).hexdigest() == "3ce435a774b26b9c067b64baedaa6637742e48262d308f0b0eefd6f256e2653a", "historical criterion row content or order changed"
    marker = "## حدود تطبيق معايير الوثيقة الأصلية على Fresh Fries 360 — V2.5"
    assert matrix.count(marker) == 1, "original-scope reconciliation missing or duplicated"
    section = matrix.split(marker, 1)[1].split("\n## ", 1)[0]
    references = set(re.findall(r"`([a-z0-9_]+)`", section))
    keys = {case["key"] for case in j["cases"]}
    expected_refs = set(["backup_restore","ff360_cashbox_shift_reconcile","ff360_d131_independent_operation","ff360_f7_driver_custody_reconcile","ff360_f7_f8_independent_gate_session","ff360_opening_gl_reconcile","ff360_pos_manager_linked_preview","ff360_pos_single_invoice","ff360_stock_count_transfer","reset_lock","rls_audit","settlement_draft","settlement_lock"])
    assert references == expected_refs and references <= keys, "scope reconciliation catalog references missing, substituted or unknown"
    return rows, references


def test_original_matrix(j, matrix):
    rows, refs = verify_original_matrix(j, matrix)
    marker = "## حدود تطبيق معايير الوثيقة الأصلية على Fresh Fries 360 — V2.5"
    first = next(line for line in matrix.splitlines() if line.startswith(f"| {rows[0]} |"))
    one_ref = sorted(refs)[0]
    known_other = next(case["key"] for case in j["cases"] if case["key"] not in refs)
    variants = [
        ("changed historical content", matrix.replace(first, first + " synthetic alteration", 1)),
        ("substituted known catalog key", matrix.replace(f"`{one_ref}`", f"`{known_other}`")),
        ("missing criterion", matrix.replace(first + "\n", "", 1)),
        ("duplicate criterion", matrix.replace(first, first + "\n" + first, 1)),
        ("unknown criterion", matrix.replace(f"| {rows[0]} |", "| FIX-99 |", 1)),
        ("missing scope note", matrix.replace(marker, "## Historical note", 1)),
        ("unknown catalog key", matrix.replace(f"`{one_ref}`", "`unknown_original_scope_test`", 1)),
    ]
    for label, altered in variants:
        try:
            verify_original_matrix(j, altered)
        except AssertionError:
            continue
        raise AssertionError("original-matrix negative control accepted: " + label)
    print(f"PASS original LUXE traceability: {len(rows)} IDs, {len(refs)} current catalog keys, seven negative controls; no acceptance claim", flush=True)


def verify_evidence(j, rows, *, now=None, expected_revision=None):
    """Local worksheet shape only. Never certifies observations or writes results."""
    now = datetime.now(timezone.utc) if now is None else now
    if not rows or rows[0] != HEADER:
        raise ValueError("invalid worksheet header")
    catalog = {r["key"]: r for r in j["cases"]}
    if expected_revision is not None and not re.fullmatch(r"[a-f0-9]{40}", expected_revision):
        raise ValueError("invalid expected commit SHA")
    counts = Counter()
    covered = set()
    executed = set()
    revisions = set()
    seen = set()
    for index, row in enumerate(rows[1:], 2):
        def reject(reason):
            # Deliberately report row number and fixed reason only, not cell values.
            raise ValueError(f"row {index}: {reason}")
        if len(row) != len(HEADER):
            reject("invalid column count")
        item = catalog.get(row[0])
        if item is None or row[:6] != [item["key"], str(item["sort_order"]), item["category"],
                                      item["title"], item["priority"], item["expected"]]:
            reject("source definition mismatch")
        state, revision, branch, role, device, platform, when, observed, evidence, reason = row[6:]
        if state not in ("not_tested", "passed", "failed", "blocked"):
            reject("invalid local status")
        if row[0] in PENDING_SCOPE_RECONCILIATION and state in ("passed", "failed"):
            reject("catalog case awaits approved scope reconciliation; use blocked or not_tested")
        if state == "not_tested":
            if observed.strip() or evidence.strip() or reason.strip():
                reject("untested row contains outcome evidence")
        else:
            if not re.fullmatch(r"[a-f0-9]{40}", revision):
                reject("missing or invalid tested commit SHA")
            if expected_revision is None:
                reject("recorded observations require an independently supplied expected commit SHA")
            if revision != expected_revision:
                reject("observation does not match expected commit SHA")
            revisions.add(revision)
            if len(revisions) > 1:
                reject("mixed commit SHAs; keep separate release worksheets")
            if state in ("passed", "failed"):
                executed.add(row[0])
            if not all(x.strip() for x in (branch, role, device, platform, when)):
                reject("missing execution scope or time")
            try:
                stamp = datetime.fromisoformat(when)
                if stamp.utcoffset() != timedelta(hours=3) or "T" not in when:
                    reject("time must be ISO 8601 with Sana'a offset +03:00")
            except ValueError:
                reject("time must be ISO 8601 with Sana'a offset +03:00")
            if stamp > now:
                reject("observation time is in the future")
            if state == "passed" and reason.strip():
                reject("passed observation contains a failure or blocker reason")
            # Failed observations also need a redacted evidence reference.
            # A blocked row may have no observed output when the prerequisite is absent.
            if state in ("passed", "failed") and not (observed.strip() and evidence.strip()):
                reject("missing observation or redacted evidence reference")
            if state in ("failed", "blocked") and not reason.strip():
                reject("missing failure or blocker reason")
            identity = (row[0], revision, branch.strip(), role.strip(), device.strip(),
                        platform.strip(), stamp.isoformat())
            if identity in seen:
                reject("duplicate recorded observation")
            seen.add(identity)
        counts[state] += 1
        covered.add(row[0])
    missing = len(catalog.keys() - covered)
    return {state: counts[state] for state in ("not_tested", "passed", "failed", "blocked")} | {
        "missing_catalog_keys": missing, "rows": len(rows)-1,
        "executed_catalog_keys": len(executed),
        "unexecuted_catalog_keys": len(catalog.keys() - executed),
        "pending_scope_reconciliation_keys": sorted(PENDING_SCOPE_RECONCILIATION & catalog.keys()),
        "distinct_observation_revisions": len(revisions),
        "expected_revision_checked": expected_revision is not None and bool(revisions),
        "field_acceptance": False, "commercial_launch": False}

def test_evidence_validator(j, rows):
    # Deterministic clock: fixtures must remain valid on any CI runner/date.
    clock = datetime.fromisoformat("2026-12-11T12:00:00+03:00")
    def check(data):
        return verify_evidence(j, data, now=clock, expected_revision="a"*40)
    initial = check(rows)
    assert initial["not_tested"] == j["active"] and initial["missing_catalog_keys"] == 0
    assert initial["executed_catalog_keys"] == 0 and initial["unexecuted_catalog_keys"] == j["active"]
    assert initial["distinct_observation_revisions"] == 0
    assert verify_evidence(j, rows, now=clock)["not_tested"] == j["active"]
    assert not verify_evidence(j, rows, now=clock, expected_revision="a"*40)["expected_revision_checked"]
    base = copy.deepcopy(rows)
    base[1][6:] = ["passed", "a"*40, "synthetic-branch", "synthetic-role", "synthetic-device",
                   "synthetic-platform", "2026-12-11T10:00:00+03:00", "synthetic observation",
                   "synthetic redacted reference", ""]
    valid = check(base)
    assert valid["passed"] == 1 and valid["not_tested"] == j["active"]-1
    assert valid["field_acceptance"] is False and valid["commercial_launch"] is False
    assert valid["executed_catalog_keys"] == 1 and valid["unexecuted_catalog_keys"] == j["active"]-1
    assert valid["distinct_observation_revisions"] == 1 and valid["expected_revision_checked"]
    assert verify_evidence(j, base, now=clock, expected_revision="a"*40)["expected_revision_checked"]
    for expected in (None, "b"*40, "invalid"):
        try:
            verify_evidence(j, base, now=clock, expected_revision=expected)
        except ValueError:
            continue
        raise AssertionError("wrong or malformed expected revision accepted")
    blocked = copy.deepcopy(base)
    blocked[1][6] = "blocked"
    blocked[1][13:16] = ["", "", "synthetic missing prerequisite"]
    assert check(blocked)["blocked"] == 1 and check(blocked)["executed_catalog_keys"] == 0
    try:
        verify_evidence(j, blocked, now=clock)
    except ValueError:
        pass
    else:
        raise AssertionError("blocked observation without expected release accepted")
    failed = copy.deepcopy(base)
    failed[1][6] = "failed"
    failed[1][15] = "synthetic failure"
    assert check(failed)["failed"] == 1
    repeated = copy.deepcopy(base)
    second = base[1].copy()
    second[10] = "synthetic-other-device"
    repeated.append(second)
    assert check(repeated)["passed"] == 2 and check(repeated)["executed_catalog_keys"] == 1
    assert check(base[:-1])["missing_catalog_keys"] == 1
    def deny(label, data):
        try:
            check(data)
        except ValueError:
            return
        raise AssertionError("evidence negative control accepted: " + label)
    for column, value in [(0,"unknown"), (5,"altered"), (6,"approved"), (7,"short"),
                          (8,""), (12,"2026-12-11T07:00:00Z"), (13,""), (14,"")]:
        x = copy.deepcopy(base); x[1][column] = value
        deny("invalid column "+str(column), x)
    # The new active scope follows ordinary evidence rules; the retired key cannot
    # be accepted as an observation in this current-release worksheet.
    current_index = next(i for i, row in enumerate(rows) if row[0] == CURRENT_SCOPE_KEY)
    assert initial["pending_scope_reconciliation_keys"] == []
    for state in ("passed", "failed", "blocked"):
        x = copy.deepcopy(rows)
        x[current_index][6:] = base[1][6:]
        x[current_index][6] = state
        if state == "failed":
            x[current_index][15] = "synthetic failure"
        if state == "blocked":
            x[current_index][13:16] = ["", "", "synthetic missing prerequisite"]
        result = check(x)
        assert result[state] == 1
        assert result["executed_catalog_keys"] == (0 if state == "blocked" else 1)
        assert result["missing_catalog_keys"] == 0 and result["field_acceptance"] is False
        x[current_index][0] = RETIRED_SCOPE_KEY
        deny("retired scope recorded as " + state, x)
    x = copy.deepcopy(rows)
    x[current_index][0] = RETIRED_SCOPE_KEY
    deny("retired untested row", x)
    x = copy.deepcopy(failed); x[1][15] = ""; deny("missing failure reason", x)
    x = copy.deepcopy(blocked); x[1][15] = ""; deny("missing blocker reason", x)
    x = copy.deepcopy(rows); x[1][14] = "synthetic reference"; deny("untested evidence", x)
    x = copy.deepcopy(base); x[1][12] = "2026-12-11T12:00:01+03:00"; deny("future observation", x)
    x = copy.deepcopy(base); x[1][15] = "synthetic unresolved blocker"; deny("contradictory passed status", x)
    mixed = copy.deepcopy(repeated); mixed[-1][7] = "b"*40
    deny("mixed release observations", mixed)
    mixed_blocked = copy.deepcopy(blocked); extra = base[1].copy(); extra[7] = "b"*40; mixed_blocked.append(extra)
    deny("mixed blocked and tested revisions", mixed_blocked)
    deny("duplicate exact observation", base + [base[1].copy()])
    deny("header mismatch", [HEADER[:-1]] + base[1:])
    print("PASS F12 local worksheet validator: source, scope, evidence, duplicates, and no acceptance claim",flush=True)

def main():
    if not __debug__:
        raise SystemExit("Refusing optimized Python: source integrity assertions must be enabled.")
    j = json.loads((DOC / (PREFIX + "catalog-20261206.json")).read_text(encoding="utf-8"))
    rows = list(csv.reader(io.StringIO((DOC / (PREFIX + "kit-20261206.csv")).read_text(encoding="utf-8-sig"), newline="")))
    md = (DOC / (PREFIX + "kit-20261206.md")).read_text(encoding="utf-8")
    verify(j, rows, md)
    matrix = (DOC / "A12-readiness-review-20261125.md").read_text(encoding="utf-8")
    test_original_matrix(j, matrix)
    parser = argparse.ArgumentParser(description="Validate the unfilled training kit or inspect a local evidence CSV without storing results.")
    parser.add_argument("--evidence", type=Path, help="Local worksheet file; never commit or upload actual evidence.")
    parser.add_argument("--expected-revision", help="Independently verified 40-character deployed commit SHA; required whenever a worksheet contains recorded observations.")
    args = parser.parse_args()
    if args.expected_revision is not None and args.evidence is None:
        parser.error("--expected-revision requires --evidence")
    if args.evidence is not None:
        try:
            with args.evidence.open(encoding="utf-8-sig", newline="") as stream:
                local = list(csv.reader(stream, strict=True))
            report = verify_evidence(j, local, expected_revision=args.expected_revision)
        except (OSError, UnicodeError, csv.Error):
            parser.exit(1, "Invalid or unreadable local worksheet.\n")
        except ValueError as error:
            parser.exit(1, str(error)+"\n")
        print(json.dumps(report, ensure_ascii=False))
        if report["missing_catalog_keys"]:
            parser.exit(1, "Worksheet does not cover every catalog key.\n")
        return
    test_evidence_validator(j, rows)
    def reject(label, mutate):
        a,b,c = copy.deepcopy(j), copy.deepcopy(rows), md
        a,b,c = mutate(a,b,c)
        try:
            verify(a,b,c)
        except AssertionError:
            return
        raise AssertionError("negative control accepted: " + label)
    def edit_expected(a,b,c):
        a["cases"][0]["expected"] += " changed"
        b[1][5] = a["cases"][0]["expected"]
        return a,b,c
    def mark_pass(a,b,c):
        b[1][6] = "passed"
        return a,b,c
    def duplicate(a,b,c):
        a["cases"][1]["key"] = a["cases"][0]["key"]
        return a,b,c
    def evidence(a,b,c):
        b[1][14] = "unexpected evidence"
        return a,b,c
    def launch(a,b,c):
        a["commercial_launch"] = True
        return a,b,c
    reject("changed source definition even if CSV matches", edit_expected)
    reject("prefilled acceptance result", mark_pass)
    reject("duplicate source key", duplicate)
    reject("prefilled evidence", evidence)
    reject("commercial activation", launch)
    reject("missing CSV row", lambda a,b,c:(a,b[:-1],c))
    reject("missing Markdown case", lambda a,b,c:(a,b,c.replace("| `"+a["cases"][0]["key"]+"` |", "| removed |",1)))
    print(f"PASS F12 kit: {j['active']} exact definitions, fingerprint, CSV/Markdown parity and seven negative controls; no field acceptance",flush=True)

if __name__ == "__main__":
    main()
