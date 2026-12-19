#!/usr/bin/env python3
"""R2: read-only liveness of the published app and its two Supabase projects. No credentials, no writes.

  python3 scripts/ff360-live-monitor.py --tree DIR    # DIR = checkout of main, as deployed
  python3 scripts/ff360-live-monitor.py --self-test

Fixed origins only. Each check runs even if another fails; the exit code is non-zero if any fails.
  1. official domain: https://freshfriesz.com/ serves main's index.html exactly (the Cloudflare beacon is
     tolerated exactly as in ff360-worker-preview-probe.py), and sw.js and manifest.webmanifest exactly;
  2. Ops and KH: auth health answers 200 from GoTrue, so neither project is paused or down;
  3. KH database: the public menu read that every menu page already makes answers 200 with a JSON object.
The public keys are read from DIR/index.html, where the app already publishes them. Output: fixed categories,
HTTP status codes and latencies only, never response bodies or keys.
(The development Worker is checked by the existing probe: ff360-worker-preview-probe.py --production SHA.)
"""
import importlib.util, json, re, sys, time, unittest
from io import StringIO
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError, URLError
from urllib.request import HTTPRedirectHandler, Request, build_opener
from uuid import uuid4

HERE = Path(__file__).resolve().parent
APEX = 'https://freshfriesz.com'
OPS = 'https://api.freshfriesz.com'
KH = 'https://bnlwciukxfpsmdbjhclr.supabase.co'
MENU = KH + '/rest/v1/rpc/ff_public_menu_live'
KEY = r'sb_publishable_[A-Za-z0-9_-]{20,}'
OPS_CONFIG = re.compile(r"CONFIG=\{url:'" + re.escape(OPS) + r"',key:'(" + KEY + r")'\}")
KH_CONFIG = re.compile(r"const SOURCE='" + re.escape(MENU) + r"';\nconst PUBLIC_KEY='(" + KEY + r")';")
EXACT = ('sw.js', 'manifest.webmanifest')
ATTEMPTS, PAUSE = 6, 20


def load_probe():
    spec = importlib.util.spec_from_file_location('ff360_worker_probe', HERE / 'ff360-worker-preview-probe.py')
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


probe = load_probe()
need = probe.need


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise ValueError('redirect refused')


def call(url, key, body=None, limit=1024 * 1024):
    """Supabase endpoint: no redirects, bounded body, returns (status, seconds, body)."""
    headers = {'apikey': key, 'User-Agent': 'FF360-read-only-monitor', 'Accept-Encoding': 'identity'}
    if body is not None:
        headers['Content-Type'] = 'application/json'
    started = time.monotonic()
    try:
        with build_opener(NoRedirect()).open(Request(url, data=body, headers=headers), timeout=20) as res:
            data = res.read(limit + 1)
            need(len(data) <= limit, 'response exceeds bounded size')
            return res.status, time.monotonic() - started, data
    except HTTPError as exc:
        exc.close()
        return exc.code, time.monotonic() - started, b''


def public_keys(index):
    ops, kh = OPS_CONFIG.findall(index), KH_CONFIG.findall(index)
    need(len(ops) == 1, 'Ops client configuration not found exactly once at the fixed origin')
    need(len(kh) == 1, 'KH menu source not found exactly once at the fixed origin')
    return ops[0], kh[0]


def check_apex(tree, fetch):
    expected = (tree / 'index.html').read_bytes()
    status, body = fetch(APEX + '/?qa=' + uuid4().hex, 8 * 1024 * 1024)
    need(status == 200, 'official domain / HTTP %d' % status)
    need(probe.matches('index.html', expected, body), 'official domain / differs from main')
    for path in EXACT:
        status, body = fetch(APEX + '/' + path + '?qa=' + uuid4().hex, 1024 * 1024)
        need(status == 200 and body == (tree / path).read_bytes(), 'official domain %s differs from main (HTTP %d)' % (path, status))
    return 'official domain serves main exactly: /, ' + ', '.join(EXACT)


def check_health(name, base, key, call):
    status, took, body = call(base + '/auth/v1/health', key)
    need(status == 200, '%s auth health HTTP %d' % (name, status))
    need(json.loads(body).get('name') == 'GoTrue', '%s auth health answered by an unexpected service' % name)
    return '%s auth health 200 in %.2fs' % (name, took)


def check_menu(key, call):
    status, took, body = call(MENU, key, b'{}')
    need(status == 200, 'KH menu read HTTP %d' % status)
    data = json.loads(body)
    need(isinstance(data, dict) and data, 'KH menu read returned no object')
    return 'KH database answers the public menu read: 200 in %.2fs' % took


def kind(exc):
    if isinstance(exc, json.JSONDecodeError):
        return 'invalid JSON'
    if isinstance(exc, (ValueError, AttributeError)):
        return str(exc) if isinstance(exc, ValueError) else 'unexpected response shape'
    return type(exc).__name__


def attempt(label, check, attempts=ATTEMPTS, pause=PAUSE, sleep=time.sleep):
    for n in range(1, attempts + 1):
        try:
            print('PASS', check(), flush=True)
            return True
        except (URLError, TimeoutError, OSError, ValueError, AttributeError) as exc:
            print('not yet:', label, 'attempt', n, '-', kind(exc), flush=True)
        if n < attempts:
            sleep(pause)
    print('FAIL', label, flush=True)
    return False


def run(tree, fetch=probe.read, call=call, sleep=time.sleep):
    ops_key, kh_key = public_keys((tree / 'index.html').read_text())
    results = [
        attempt('official domain', lambda: check_apex(tree, fetch), sleep=sleep),
        attempt('Ops project', lambda: check_health('Ops', OPS, ops_key, call), sleep=sleep),
        attempt('KH project', lambda: check_health('KH', KH, kh_key, call), sleep=sleep),
        attempt('KH database', lambda: check_menu(kh_key, call), sleep=sleep),
    ]
    failed = results.count(False)
    if failed:
        raise SystemExit('FAIL R2 live monitor: %d of %d checks failed' % (failed, len(results)))
    print('PASS R2 live monitor: %d checks' % len(results), flush=True)


class SelfTest(unittest.TestCase):
    OPS_KEY = 'sb_publishable_' + 'A' * 24
    KH_KEY = 'sb_publishable_' + 'B' * 24
    INDEX = ("<html>x<script>CONFIG={url:'%s',key:'%s'}</script>\n<script>const SOURCE='%s';\nconst PUBLIC_KEY='%s';\n</script>"
             "</body>\n</html>\n" % (OPS, OPS_KEY, MENU, KH_KEY))
    BEACON = (b'<script type="module" src="https://static.cloudflareinsights.com/beacon.min.js/vabc" '
              b'integrity="sha512-abc=" data-cf-beacon=\'{}\' crossorigin="anonymous"></script>\n')

    def setUp(self):
        import tempfile
        self.tmp = tempfile.TemporaryDirectory()
        self.tree = Path(self.tmp.name)
        (self.tree / 'index.html').write_text(self.INDEX)
        (self.tree / 'sw.js').write_bytes(b'sw')
        (self.tree / 'manifest.webmanifest').write_bytes(b'{}')
        self.served = {'/': self.INDEX.encode().replace(b'</body>', self.BEACON + b'</body>'), '/sw.js': b'sw',
                       '/manifest.webmanifest': b'{}'}
        self.api = {(OPS, '/auth/v1/health'): (200, b'{"name":"GoTrue","secret":"OPS-BODY"}'),
                    (KH, '/auth/v1/health'): (200, b'{"name":"GoTrue"}'),
                    (KH, '/rest/v1/rpc/ff_public_menu_live'): (200, b'{"version":1,"rules":"MENU-BODY"}')}
        self.keys = []

    def tearDown(self):
        self.tmp.cleanup()

    def fetch(self, url, limit):
        self.assertTrue(url.startswith(APEX + '/') and '?qa=' in url, url)
        path = url[len(APEX):].split('?')[0]
        return (200, self.served[path]) if path in self.served else (404, b'')

    def call(self, url, key, body=None):
        base = OPS if url.startswith(OPS + '/') else KH
        self.assertTrue(url.startswith(base + '/'), url)
        self.keys.append((base, key, body))
        status, data = self.api[(base, url[len(base):])]
        return status, 0.25, data

    def run_monitor(self):
        out = StringIO()
        with patch('sys.stdout', out):
            try:
                run(self.tree, self.fetch, self.call, sleep=lambda s: None)
                code = 0
            except SystemExit as exc:
                code = exc.code
        return code, out.getvalue()

    def test_all_pass_and_right_keys(self):
        code, out = self.run_monitor()
        self.assertEqual(code, 0, out)
        self.assertIn('PASS R2 live monitor: 4 checks', out)
        self.assertEqual(set(self.keys), {(OPS, self.OPS_KEY, None), (KH, self.KH_KEY, None), (KH, self.KH_KEY, b'{}')})

    def test_never_prints_bodies_or_keys(self):
        self.api[(OPS, '/auth/v1/health')] = (503, b'OPS-BODY')
        code, out = self.run_monitor()
        for secret in ('OPS-BODY', 'MENU-BODY', self.OPS_KEY, self.KH_KEY):
            self.assertNotIn(secret, out)

    def test_keys_fail_closed(self):
        for bad in (self.INDEX.replace(OPS, 'https://evil.example'), self.INDEX.replace(MENU, KH + '/rest/v1/rpc/other'),
                    self.INDEX.replace(self.OPS_KEY, 'sb_secret_' + 'A' * 24), self.INDEX + self.INDEX, ''):
            with self.assertRaises(ValueError):
                public_keys(bad)

    def test_apex_differences_fail(self):
        for path, body in (('/', b'other'), ('/', self.served['/'].replace(b'beacon', b'other')), ('/sw.js', b'sw2'),
                           ('/manifest.webmanifest', b'{"x":1}')):
            saved = self.served[path]
            self.served[path] = body
            code, out = self.run_monitor()
            self.assertNotEqual(code, 0, path)
            self.assertIn('FAIL official domain', out)
            self.assertIn('PASS KH database', out)
            self.served[path] = saved
        del self.served['/sw.js']
        code, out = self.run_monitor()
        self.assertIn('official domain sw.js differs from main (HTTP 404)', out)

    def test_paused_or_wrong_service_fails(self):
        for target, answer, label in (((OPS, '/auth/v1/health'), (540, b''), 'Ops project'),
                                      ((KH, '/auth/v1/health'), (200, b'{"name":"other"}'), 'KH project'),
                                      ((KH, '/auth/v1/health'), (200, b'not json'), 'KH project'),
                                      ((KH, '/rest/v1/rpc/ff_public_menu_live'), (401, b''), 'KH database'),
                                      ((KH, '/rest/v1/rpc/ff_public_menu_live'), (200, b'[]'), 'KH database'),
                                      ((KH, '/rest/v1/rpc/ff_public_menu_live'), (200, b'{}'), 'KH database')):
            saved = self.api[target]
            self.api[target] = answer
            code, out = self.run_monitor()
            self.assertEqual(code, 'FAIL R2 live monitor: 1 of 4 checks failed', (target, answer, out))
            self.assertIn('FAIL ' + label, out)
            self.api[target] = saved

    def test_retry_then_pass(self):
        answers = [(503, b''), (200, b'{"name":"GoTrue"}')]
        real = self.call
        self.call = lambda url, key, body=None: (answers.pop(0)[0], 0.1, b'{"name":"GoTrue"}') if url == OPS + '/auth/v1/health' and answers else real(url, key, body)
        code, out = self.run_monitor()
        self.assertEqual(code, 0, out)
        self.assertIn('not yet: Ops project attempt 1 - Ops auth health HTTP 503', out)

    def test_network_errors_counted(self):
        def broken(url, key, body=None):
            raise URLError('down')
        self.call = broken
        code, out = self.run_monitor()
        self.assertEqual(code, 'FAIL R2 live monitor: 3 of 4 checks failed')
        self.assertEqual(out.count('not yet:'), 3 * ATTEMPTS)

    def test_redirects_refused(self):
        with self.assertRaises(ValueError):
            NoRedirect().redirect_request(None, None, 302, '', {}, 'https://evil.example/')


if __name__ == '__main__':
    if sys.argv[1:] == ['--self-test']:
        unittest.main(argv=[sys.argv[0]])
    elif len(sys.argv) == 3 and sys.argv[1] == '--tree':
        run(Path(sys.argv[2]).resolve())
    else:
        sys.exit(__doc__)
