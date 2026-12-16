#!/usr/bin/env bash
# Repeatable negative control for the secrets scan. Builds a throwaway repository with
# randomly generated, never-issued fake credentials placed inside and outside the
# allowlisted files, scans it with the repository's .gitleaks.toml, and requires that
# every fake secret is caught while the public-by-design values are not.
# Usage: negative-control.sh GITLEAKS_BIN CONFIG
set -euo pipefail
gl="${1:?gitleaks binary}"; cfg="$(cd "$(dirname "${2:?config}")" && pwd)/$(basename "$2")"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
# Deterministic fake values: base62 of SHA-256 over a fixed public label. Random values
# made the control flaky: the upstream generic-api-key rule filters out about 1% of
# random 40-character strings (stop words / entropy), so a run could miss an expected
# finding without any change to the detector. Fixed labels make every run identical;
# the values are never-issued, carry no meaning, and each one is asserted below.
# Change a label (never the detector or allowlists) if an upstream rule update ever
# filters a fixture out; the control then fails loudly instead of passing by chance.
rnd() { python3 -I -c "
import hashlib,sys
n,label=int(sys.argv[1]),sys.argv[2];a='0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';out='';i=0
while len(out)<n:
    x=int.from_bytes(hashlib.sha256(f'ff360-negative-control/{label}/{i}'.encode()).digest(),'big');i+=1
    while x and len(out)<n: x,r=divmod(x,62);out+=a[r]
print(out)" "$1" "$2"; }
cd "$work" && git init -q
mkdir -p scripts supabase/functions/demo docs/implementation supabase/tests account
# Must be caught (even in files that hold allowlisted values):
printf 'const token = "ghp_%s";\n' "$(rnd 36 github-token)" > index.html                         # GitHub token in index.html
printf 'const k = "sb_secret_%s";\n' "$(rnd 40 supabase-secret)" >> index.html                       # Supabase secret key in index.html
printf 'const apikey = "sb_publishable_%s";\n' "$(rnd 40 publishable-outside)" > other.js               # publishable key outside verified files
printf 'const api_key = "%s";\n' "$(rnd 40 studio-api-key)" > scripts/luxe-content-studio.js       # random key in an allowlisted file
printf "select 'x' as test_key, '%s' as api_key;\n" "$(rnd 40 sql-api-key)" > supabase/ff360-demo.sql
printf 'const k = "sb_secret_%s";\n' "$(rnd 40 mfa-secret)" > account/mfa.html                # Supabase secret key in the MFA page
# Must NOT be caught (public by design or identifiers, in verified files):
printf 'const apikey = "sb_publishable_%s";\n' "$(rnd 40 publishable-index)" >> index.html
printf 'const apikey = "sb_publishable_%s";\n' "$(rnd 40 publishable-function)" > supabase/functions/demo/index.ts
printf 'const apikey = "sb_publishable_%s";\n' "$(rnd 40 publishable-mfa)" >> account/mfa.html
printf '{"key":"menu.burgers.item7"}\n' >> scripts/luxe-content-studio.js
git add -A && git -c user.email=ci@example.invalid -c user.name=ci commit -qm control
set +e
"$gl" git . --config "$cfg" --redact --no-banner --report-format json --report-path "$work/r.json" >/dev/null 2>&1
code=$?
set -e
[ "$code" = 1 ] || { echo "Negative control: expected leaks (exit 1), got exit $code" >&2; exit 1; }
python3 - "$work/r.json" <<'PY'
import json, sys
found = sorted((f["File"], f["StartLine"]) for f in json.load(open(sys.argv[1])))
expected = [("account/mfa.html", 1), ("index.html", 1), ("index.html", 2), ("other.js", 1), ("scripts/luxe-content-studio.js", 1), ("supabase/ff360-demo.sql", 1)]
missing = [e for e in expected if e not in found]
extra = [f for f in found if f not in expected]
print("caught:", found)
if missing or extra:
    print("missing:", missing, "unexpected:", extra, file=sys.stderr)
    sys.exit(1)
print("Negative control passed: every fake secret caught, public values allowed")
PY
