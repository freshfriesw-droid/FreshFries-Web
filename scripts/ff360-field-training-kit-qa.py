"""F12: cross-file training kit consistency, offline only (not field acceptance)."""
from pathlib import Path
from collections import Counter
import copy
import csv
import hashlib
import io
import json
import re

ROOT = Path(__file__).resolve().parents[1]
DOC = ROOT / "docs" / "implementation"
PREFIX = "FF360-field-training-"
KEYS = {"key", "sort_order", "category", "title", "expected", "priority"}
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

def main():
    j = json.loads((DOC / (PREFIX + "catalog-20261206.json")).read_text(encoding="utf-8"))
    rows = list(csv.reader(io.StringIO((DOC / (PREFIX + "kit-20261206.csv")).read_text(encoding="utf-8-sig"), newline="")))
    md = (DOC / (PREFIX + "kit-20261206.md")).read_text(encoding="utf-8")
    verify(j, rows, md)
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
