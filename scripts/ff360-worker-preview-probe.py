"""Read-only exact-commit Worker preview and production verification; no provider credentials."""
import base64
import json
import os
import re
import subprocess
import sys
import time
import unittest
from unittest.mock import patch
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
REPO = 'freshfriesw-droid/FreshFries-Web'
BOT = 'cloudflare-workers-and-pages[bot]'
# Existing GM-approved development endpoint; never selected from PR comments.
PRODUCTION = 'https://freshfries-web.reydan1133.workers.dev'
HOST = re.compile(r'[a-z0-9][a-z0-9-]{0,62}-freshfries-web\.reydan1133\.workers\.dev')
MARKER = re.compile(r'^\[cloudflare-bot-data\]: #([A-Za-z0-9+/=]+)$', re.M)
BEACON = re.compile(rb'<script type="module" src="https://static\.cloudflareinsights\.com/beacon\.min\.js/v[0-9a-f]+" integrity="sha512-[A-Za-z0-9+/=]+" data-cf-beacon=\'\{[^<>\r\n]*\}\' crossorigin="anonymous"></script>\n(?=</body>\s*</html>\s*\Z)')
SENTINELS = ('.assetsignore', 'wrangler.jsonc', 'README.md', 'scripts/ff360-worker-assets-qa.mjs', 'docs/governance/FF360-EXECUTION-PROTOCOL.md')


def need(ok, message):
    if not ok:
        raise ValueError(message)


def origin(url):
    need(isinstance(url, str), 'invalid preview URL type')
    p = urlsplit(url)
    need(p.scheme == 'https' and HOST.fullmatch(p.netloc) and p.path in ('', '/') and not p.query and not p.fragment, 'unexpected preview origin')
    return 'https://' + p.netloc


def select_preview(comments, sha):
    candidates = set()
    for c in comments:
        if c.get('user', {}).get('login') != BOT:
            continue
        for encoded in MARKER.findall(c.get('body', '')):
            data = json.loads(base64.b64decode(encoded, validate=True))
            if data.get('version') != 2 or data.get('worker_name') != 'freshfries-web':
                continue
            for row in data.get('rows', []):
                if row.get('commit_hash') != sha or row.get('status') != 'Deployed':
                    continue
                for url in row.get('deployment_urls', []):
                    candidates.add(origin(url))
    need(len(candidates) <= 1, 'ambiguous exact-commit preview')
    return next(iter(candidates), None)


def branch_preview(comments, branch):
    """Fixed branch alias, used only while the Cloudflare bot has not commented on this PR at all.

    The bot stopped commenting on 2026-12-23 although its builds succeeded. This only finds the address:
    verify() still requires every allowlisted asset to equal the checked-out head byte for byte, so a
    stale, failed or foreign deployment is refused. Any bot comment, whatever it says, disables it.
    """
    if any(c.get('user', {}).get('login') == BOT for c in comments):
        return None
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._/-]{0,99}', branch) or branch == 'main':
        return None
    label = re.sub(r'[^a-z0-9]+', '-', branch.lower()).strip('-') + '-freshfries-web'
    return origin('https://' + label + '.reydan1133.workers.dev') if len(label) <= 63 else None


class SameOrigin(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        a, b = urlsplit(req.full_url), urlsplit(newurl)
        need(b.scheme == 'https' and a.netloc == b.netloc and not b.fragment, 'cross-origin or non-HTTPS redirect refused')
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def read(url, limit):
    req = Request(url, headers={'User-Agent': 'FF360-read-only-preview-qa', 'Cache-Control': 'no-cache', 'Accept-Encoding': 'identity'})
    try:
        with build_opener(SameOrigin()).open(req, timeout=12) as res:
            body = res.read(limit + 1)
            need(len(body) <= limit, 'response exceeds bounded size')
            return res.status, body
    except HTTPError as exc:
        code = exc.code
        exc.close()
        return code, b''


class NoCommentRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise ValueError('credentialed comment redirect refused')


def comments_api(pr):
    need(re.fullmatch(r'[1-9][0-9]{0,8}', pr), 'invalid PR')
    return 'https://api.github.com/repos/' + REPO + '/issues/' + pr + '/comments?per_page=100'


def read_with_job_token(api, token):
    # The existing Actions job token may reach only the fixed public GitHub GET.
    # No redirect, provider credential, arbitrary URL, body logging or subprocess.
    need(re.fullmatch(r'https://api\.github\.com/repos/' + re.escape(REPO) + r'/issues/[1-9][0-9]{0,8}/comments\?per_page=100', api), 'unexpected comments API')
    need(isinstance(token, str) and re.fullmatch(r'[A-Za-z0-9._-]{20,512}', token), 'invalid job token format')
    req = Request(api, method='GET', headers={'User-Agent': 'FF360-read-only-preview-qa', 'Accept': 'application/vnd.github+json', 'Authorization': 'Bearer ' + token, 'Cache-Control': 'no-cache', 'Accept-Encoding': 'identity'})
    try:
        with build_opener(NoCommentRedirect()).open(req, timeout=12) as res:
            body = res.read(4 * 1024 * 1024 + 1)
            need(len(body) <= 4 * 1024 * 1024, 'response exceeds bounded size')
            return res.status, body
    except HTTPError as exc:
        code = exc.code
        exc.close()
        return code, b''


def read_comments(api, token, use_auth=False):
    if use_auth:
        status, body = read_with_job_token(api, token)
        return status, body, True
    status, body = read(api, 4 * 1024 * 1024)
    if status in (403, 429) and token:
        print('Anonymous comments refused; trying existing read-only job token', flush=True)
        status, body = read_with_job_token(api, token)
        return status, body, True
    return status, body, False


def matches(path, expected, actual):
    if actual == expected:
        return True
    if path not in ('index.html', 'offline.html'):
        return False
    clean, count = BEACON.subn(b'', actual)
    return count == 1 and clean == expected


def verify(base, paths, local, fetch, label="preview"):
    for name in paths + ['']:
        path = name or 'index.html'
        status, body = fetch(base + '/' + name + '?qa=' + uuid4().hex, 8 * 1024 * 1024)
        need(status == 200 and matches(path, local(path), body), label + ' asset mismatch: ' + (name or '/') + ' HTTP ' + str(status))
    for name in SENTINELS:
        status, _ = fetch(base + '/' + name + '?qa=' + uuid4().hex, 8 * 1024 * 1024)
        need(status in (404, 410), 'excluded file not denied: ' + name + ' HTTP ' + str(status))
    print('PASS exact ' + label + ':', len(paths), 'allowlisted assets, root,', len(SENTINELS), 'excluded tracked files', flush=True)


def checkout_paths(sha):
    need(re.fullmatch(r'[0-9a-f]{40}', sha), 'invalid revision')
    need(subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip() == sha, 'checkout differs from expected revision')
    paths = sorted(line[2:] for line in (ROOT / '.assetsignore').read_text().splitlines() if line.startswith('!/') and not line.endswith('/'))
    need(len(paths) == len(set(paths)) and all(all(re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*', p) for p in path.split('/')) for path in paths), 'unsafe allowlist')
    need(all((ROOT / path).is_file() and path not in paths for path in SENTINELS), 'missing excluded-file witness')
    return paths


def failure_kind(exc):
    # Fixed categories only; no provider bodies, arbitrary URLs or exception text.
    if isinstance(exc, json.JSONDecodeError):
        return 'invalid-json'
    if isinstance(exc, ValueError):
        message = str(exc)
        match = re.fullmatch(r'GitHub comments unavailable: HTTP ([0-9]{3})', message)
        if match:
            return 'comments-http-' + match.group(1)
        if message.startswith(('preview asset mismatch:', 'production asset mismatch:')):
            return 'asset-mismatch'
        if message.startswith('excluded file not denied:'):
            return 'excluded-file-not-denied'
        return {
            'ambiguous exact-commit preview': 'ambiguous-preview',
            'unexpected preview origin': 'unexpected-origin',
            'invalid preview URL type': 'unexpected-origin',
            'cross-origin or non-HTTPS redirect refused': 'redirect-refused',
            'response exceeds bounded size': 'response-too-large',
            'unexpected comments response': 'unexpected-comments',
            'credentialed comment redirect refused': 'comment-redirect-refused',
            'unexpected comments API': 'unexpected-comments-api',
            'invalid job token format': 'invalid-job-token',
        }.get(message, 'invalid-value')
    return type(exc).__name__


def main(pr, sha):
    api = comments_api(pr)
    # This token is supplied only by the existing same-repository preview job.
    # Remove it from the process environment before git subprocesses or HTTP checks.
    token = os.environ.pop('FF360_GITHUB_READ_TOKEN', '')
    branch = os.environ.get('FF360_PREVIEW_BRANCH', '')
    paths = checkout_paths(sha)
    use_auth = False
    for attempt in range(10):
        try:
            status, body, use_auth = read_comments(api, token, use_auth)
            if status in (403, 429):
                raise SystemExit('BLOCKED: public comments API refused; no permission expansion')
            need(status == 200, 'GitHub comments unavailable: HTTP ' + str(status))
            comments = json.loads(body)
            need(isinstance(comments, list), 'unexpected comments response')
            base = select_preview(comments, sha)
            if not base and attempt >= 4:
                base = branch_preview(comments, branch)
                if base:
                    print('No Cloudflare bot comment; checking the fixed branch preview byte for byte', flush=True)
            if base:
                verify(base, paths, lambda p: (ROOT / p).read_bytes(), read)
                return
            print('Waiting for exact-commit deployed preview', attempt + 1, flush=True)
        except (URLError, TimeoutError, ValueError) as exc:
            # Never log response bodies or arbitrary provider/redirect URLs.
            print('Preview verification not established on attempt', attempt + 1, failure_kind(exc), flush=True)
            if isinstance(exc, ValueError) and str(exc).startswith(('preview asset mismatch:', 'excluded file not denied:')):
                print(str(exc), flush=True)
        if attempt < 9:
            time.sleep(12)
    raise SystemExit('BLOCKED: exact-commit preview HTTP verification not established')


def production_main(sha):
    # Only the main-push job invokes this; no caller-supplied URL.
    paths = checkout_paths(sha)
    for attempt in range(10):
        try:
            verify(PRODUCTION, paths, lambda p: (ROOT / p).read_bytes(), read, label='production')
            return
        except (URLError, TimeoutError, ValueError) as exc:
            print('Production verification not established on attempt', attempt + 1, failure_kind(exc), flush=True)
            if isinstance(exc, ValueError) and str(exc).startswith(('production asset mismatch:', 'excluded file not denied:')):
                print(str(exc), flush=True)
        if attempt < 9:
            time.sleep(12)
    raise SystemExit('BLOCKED: exact-commit production HTTP verification not established')


class Tests(unittest.TestCase):
    sha = 'a' * 40
    base = 'https://1234abcd-freshfries-web.reydan1133.workers.dev'

    def comment(self, **kw):
        row = dict(commit_hash=self.sha, status='Deployed', deployment_urls=[self.base])
        row.update(kw)
        data = dict(version=2, worker_name='freshfries-web', rows=[row])
        return dict(user=dict(login=BOT), body='[cloudflare-bot-data]: #' + base64.b64encode(json.dumps(data).encode()).decode())

    def test_exact_commit(self):
        self.assertEqual(select_preview([self.comment()], self.sha), self.base)
        self.assertIsNone(select_preview([self.comment(commit_hash='b' * 40)], self.sha))
        self.assertIsNone(select_preview([self.comment(status='Building')], self.sha))
        c = self.comment(); c['user']['login'] = 'ordinary-user'
        self.assertIsNone(select_preview([c], self.sha))

    def test_branch_preview_only_without_bot(self):
        expected = 'https://claude-some-fix-freshfries-web.reydan1133.workers.dev'
        human = dict(user=dict(login='ordinary-user'), body='x')
        self.assertEqual(branch_preview([], 'claude/Some_fix'), expected)
        self.assertEqual(branch_preview([human], 'claude/some-fix'), expected)
        for c in (self.comment(), self.comment(status='Failed'), self.comment(commit_hash='b' * 40), dict(user=dict(login=BOT), body='')):
            self.assertIsNone(branch_preview([c], 'claude/some-fix'))
        for bad in ('', 'main', '/x', 'a b', 'x@evil.example', 'x?y', 'x#y', 'x:1', 'a' * 60, 'x\n', 'é'):
            self.assertIsNone(branch_preview([], bad), bad)

    def test_branch_preview_is_late_and_strict(self):
        calls = []
        def fake(base, *a, **k):
            calls.append(base)
            raise ValueError('preview asset mismatch: index.html HTTP 200')
        with patch.dict(os.environ, {'FF360_PREVIEW_BRANCH': 'claude/some-fix'}), \
             patch(__name__ + '.checkout_paths', return_value=['index.html']), \
             patch(__name__ + '.read_comments', return_value=(200, b'[]', False)), \
             patch(__name__ + '.verify', side_effect=fake), patch(__name__ + '.time.sleep'):
            with self.assertRaises(SystemExit):
                main('123', self.sha)
        self.assertEqual(calls, ['https://claude-some-fix-freshfries-web.reydan1133.workers.dev'] * 6)

    def test_origin(self):
        for bad in (self.base.replace('https:', 'http:'), self.base + '.evil.example', self.base + '/other', self.base + '?x=1', self.base.replace('https://', 'https://user@'), 'https://freshfries-web.reydan1133.workers.dev'):
            with self.assertRaises(ValueError):
                origin(bad)
        with self.assertRaises(ValueError):
            select_preview([self.comment(), self.comment(deployment_urls=[self.base.replace('1234abcd', '5678abcd')])], self.sha)

    def test_bytes(self):
        expected = b'<html><body></body></html>'
        beacon = b'<script type="module" src="https://static.cloudflareinsights.com/beacon.min.js/vabc" integrity="sha512-abc=" data-cf-beacon=\'{}\' crossorigin="anonymous"></script>\n'
        actual = expected.replace(b'</body>', beacon + b'</body>')
        self.assertTrue(matches('index.html', expected, actual))
        self.assertFalse(matches('sw.js', expected, actual))
        self.assertFalse(matches('index.html', expected, actual.replace(b'<body>', b'<body>changed')))
        self.assertFalse(matches('index.html', expected, actual.replace(beacon, beacon + beacon)))

    def test_denial(self):
        paths = ['index.html']
        def fetch(url, _):
            path = urlsplit(url).path.lstrip('/')
            return (404, b'') if path in SENTINELS else (200, b'expected')
        verify(self.base, paths, lambda _: b'expected', fetch)
        for status in (200, 403, 500):
            with self.assertRaises(ValueError):
                verify(self.base, paths, lambda _: b'expected', lambda u, n: (status, b'') if urlsplit(u).path.lstrip('/') in SENTINELS else fetch(u, n))
        with self.assertRaises(ValueError):
            verify(self.base, paths, lambda _: b'changed', fetch)


    def test_production_fixed_origin_and_retry(self):
        with patch(__name__ + '.checkout_paths', return_value=['index.html']) as paths, \
             patch(__name__ + '.verify', side_effect=[ValueError('production asset mismatch: index.html HTTP 200'), None]) as run, \
             patch(__name__ + '.time.sleep') as delay:
            production_main(self.sha)
            paths.assert_called_once_with(self.sha)
            self.assertEqual(run.call_count, 2)
            for call in run.call_args_list:
                self.assertEqual(call.args[0], PRODUCTION)
                self.assertEqual(call.args[1], ['index.html'])
                self.assertIs(call.args[3], read)
                self.assertEqual(call.kwargs, {'label': 'production'})
            delay.assert_called_once_with(12)

    def test_production_fails_closed(self):
        with patch(__name__ + '.verify') as run:
            with self.assertRaises(ValueError):
                production_main('not-a-sha')
            run.assert_not_called()
        with patch(__name__ + '.checkout_paths', return_value=['index.html']), \
             patch(__name__ + '.verify', side_effect=ValueError('excluded file not denied: README.md HTTP 200')) as run, \
             patch(__name__ + '.time.sleep') as delay:
            with self.assertRaises(SystemExit):
                production_main(self.sha)
            self.assertEqual(run.call_count, 10)
            self.assertEqual(delay.call_count, 9)

    def test_comment_fallback_only_on_public_refusal(self):
        api = comments_api('123')
        token = 'synthetic_test_token_not_a_secret'
        for status in (200, 404, 500):
            with patch(__name__ + '.read', return_value=(status, b'public')) as anon, \
                 patch(__name__ + '.read_with_job_token') as auth:
                self.assertEqual(read_comments(api, token), (status, b'public', False))
                anon.assert_called_once_with(api, 4 * 1024 * 1024)
                auth.assert_not_called()
        for status in (403, 429):
            with patch(__name__ + '.read', return_value=(status, b'')) as anon, \
                 patch(__name__ + '.read_with_job_token', return_value=(200, b'public')) as auth:
                self.assertEqual(read_comments(api, token), (200, b'public', True))
                anon.assert_called_once_with(api, 4 * 1024 * 1024)
                auth.assert_called_once_with(api, token)
        with patch(__name__ + '.read', return_value=(403, b'')), \
             patch(__name__ + '.read_with_job_token') as auth:
            self.assertEqual(read_comments(api, ''), (403, b'', False))
            auth.assert_not_called()

    def test_job_token_exact_get_no_redirect(self):
        api = comments_api('123')
        token = 'synthetic_test_token_not_a_secret'
        with patch(__name__ + '.build_opener') as opener:
            for bad in (api.replace('api.github.com', 'other.invalid'), api.replace('https:', 'http:'), api + '&extra=1', api.replace('/issues/', '/pulls/'), self.base):
                with self.assertRaises(ValueError):
                    read_with_job_token(bad, token)
            with self.assertRaises(ValueError):
                read_with_job_token(api, token + '\n')
            opener.assert_not_called()
            res = opener.return_value.open.return_value.__enter__.return_value
            res.status = 200
            res.read.return_value = b'[]'
            self.assertEqual(read_with_job_token(api, token), (200, b'[]'))
            self.assertIsInstance(opener.call_args.args[0], NoCommentRedirect)
            req = opener.return_value.open.call_args.args[0]
            self.assertEqual(req.full_url, api)
            self.assertEqual(req.get_method(), 'GET')
            self.assertEqual(req.get_header('Authorization'), 'Bearer ' + token)
        for dest in (api, self.base, 'https://other.invalid'):
            with self.assertRaises(ValueError):
                NoCommentRedirect().redirect_request(None, None, 302, '', {}, dest)

    def test_preview_fallback_never_forwards_token(self):
        api = comments_api('123')
        token = 'synthetic_test_token_not_a_secret'
        body = json.dumps([self.comment()]).encode()
        with patch.dict(os.environ, {'FF360_GITHUB_READ_TOKEN': token}), \
             patch(__name__ + '.checkout_paths', return_value=['index.html']) as paths, \
             patch(__name__ + '.read_comments', return_value=(200, body, True)) as comments, \
             patch(__name__ + '.verify') as run:
            main('123', self.sha)
            self.assertNotIn('FF360_GITHUB_READ_TOKEN', os.environ)
            paths.assert_called_once_with(self.sha)
            comments.assert_called_once_with(api, token, False)
            self.assertEqual(run.call_args.args[0], self.base)
            self.assertIs(run.call_args.args[3], read)
            self.assertNotIn(token, repr(run.call_args))
        with patch(__name__ + '.read', side_effect=AssertionError('anonymous repeated')), \
             patch(__name__ + '.read_with_job_token', return_value=(403, b'')) as auth:
            self.assertEqual(read_comments(api, token, True), (403, b'', True))
            auth.assert_called_once_with(api, token)
        with patch.dict(os.environ, {'FF360_GITHUB_READ_TOKEN': token}), \
             patch(__name__ + '.checkout_paths', return_value=['index.html']), \
             patch(__name__ + '.read_comments', return_value=(403, b'', True)), \
             patch(__name__ + '.verify') as run, patch(__name__ + '.time.sleep') as delay:
            with self.assertRaises(SystemExit):
                main('123', self.sha)
            run.assert_not_called()
            delay.assert_not_called()

    def test_safe_diagnostics(self):
        self.assertEqual(failure_kind(ValueError('GitHub comments unavailable: HTTP 403')), 'comments-http-403')
        self.assertEqual(failure_kind(ValueError('ambiguous exact-commit preview')), 'ambiguous-preview')
        self.assertEqual(failure_kind(ValueError('unexpected preview origin')), 'unexpected-origin')
        self.assertEqual(failure_kind(ValueError('cross-origin or non-HTTPS redirect refused')), 'redirect-refused')
        self.assertEqual(failure_kind(ValueError('provider detail https://example.invalid/synthetic')), 'invalid-value')


if __name__ == '__main__':
    if sys.argv[1:] == ['--self-test']:
        unittest.main(argv=[sys.argv[0]])
    elif len(sys.argv) == 3 and sys.argv[1] == '--production':
        production_main(sys.argv[2])
    else:
        need(len(sys.argv) == 3, 'usage: probe PR HEAD_SHA | --production MAIN_SHA')
        main(*sys.argv[1:])
