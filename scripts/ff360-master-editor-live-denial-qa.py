"""Read-only live Edge boundary denial checks; no user tokens, no writes."""
import json
from urllib.request import Request, build_opener, HTTPRedirectHandler
from urllib.error import HTTPError

URL = "https://dmduuidfvqpvmcwgoffi.supabase.co/functions/v1/ff360-master-editor"
ORIGIN = "https://freshfriesz.com"

class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

opener = build_opener(NoRedirect)
def call(method, origin=ORIGIN, body=None, bearer=None):
    headers = {"Origin": origin, "Cache-Control":"no-cache",
               "User-Agent":"FreshFries-development-edge-QA"}
    if method == "OPTIONS":
        headers["Access-Control-Request-Method"]="POST"
        headers["Access-Control-Request-Headers"]="authorization,apikey,content-type"
    if bearer is not None:
        headers["Authorization"]="Bearer "+bearer
    data = None if body is None else json.dumps(body).encode()
    if data is not None:
        headers["Content-Type"]="application/json"
    req = Request(URL, data=data, headers=headers, method=method)
    try:
        response = opener.open(req, timeout=20)
    except HTTPError as exc:
        response = exc
    with response:
        status = response.code
        payload = response.read(4097)
        assert len(payload) <= 4096, "Unexpected response size"
        assert response.geturl() == URL, "Unexpected response destination"
        return status, response.headers, payload

def expect(label, method, status, error=None, **kw):
    code, headers, payload = call(method, **kw)
    assert code == status, f"{label}: expected {status}, got {code}"
    assert headers.get("Access-Control-Allow-Origin")==ORIGIN, f"{label}: CORS mismatch"
    assert "no-store" in headers.get("Cache-Control","").lower(), f"{label}: cache policy"
    if error is not None:
        assert json.loads(payload)=={"ok":False,"error":error}, f"{label}: unexpected denial payload"
    else:
        assert not payload, f"{label}: unexpected preflight body"
        assert "POST" in headers.get("Access-Control-Allow-Methods",""), f"{label}: method policy"
    print("PASS live Edge boundary:",label,code,flush=True)

expect("approved preflight","OPTIONS",204)
expect("foreign origin preflight","OPTIONS",403,"origin",origin="https://invalid.example")
expect("GET rejected","GET",405,"method")
expect("foreign origin rejected before auth","POST",403,"origin",origin="https://invalid.example",body={"action":"cashier_pos_preview"})
for action in ("cashier_pos_preview","pos_preview","pos_linked_preview","opening_preview","material_intake_preview","structural_master_preview","driver_settlement_reconcile","driver_custody_draft_save","f8_cost_evidence"):
    expect(action+" missing session","POST",401,"unauthorized",body={"action":action})
expect("malformed bearer","POST",401,"unauthorized",body={"action":"cashier_pos_preview"},bearer="not-a-valid-jwt")
print("PASS 14 live HTTP denial/preflight checks; no positive authenticated acceptance claimed")
