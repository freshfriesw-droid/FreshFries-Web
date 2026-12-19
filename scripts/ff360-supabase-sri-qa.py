#!/usr/bin/env python3
"""C2: the app shell may run supabase-js 2.48.1 only as the exact npm bytes (SRI), from the CDN or its fallback.

  python3 scripts/ff360-supabase-sri-qa.py TARBALL     # TARBALL = npm pack @supabase/supabase-js@2.48.1

Static: one external script in index.html, this exact tag, the same integrity on the fallback. The tarball is
pinned by the registry's sha512, and the file inside it must match the pinned sha384.
Browser (Chromium, all other network refused): exact bytes load; tampered bytes never run, from either source;
a tampered CDN falls back to the exact fallback; with both tampered the app shows its existing load error.
Realtime takes the native WebSocket path, so the bundle's lazy chunk (591, loaded without SRI) is never requested.
"""
import base64, hashlib, html.parser, http.server, re, sys, tarfile, threading
from pathlib import Path
from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
TARBALL_SHA512 = 'sha512-VMD+CYk/KxfwGbI4fqwSUVA7CLr1izXpqfFerhnYPSi6LEKD8GoR4kuO5Cc8a+N43LnfSQwLJu4kVm2e4etEmA=='
SRI = 'sha384-Tgoms7a53eyQOCcKXlBrA1X967mm3BHK43f3979dACl74tZlLW+O85pmfCuhfUtx'
CDN = 'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.48.1/dist/umd/supabase.js'
FALLBACK = 'https://unpkg.com/@supabase/supabase-js@2.48.1/dist/umd/supabase.js'
LOAD_ERROR = 'تعذر تحميل مكتبة الاتصال بقاعدة البيانات'


class Scripts(html.parser.HTMLParser):
    def __init__(self):
        super().__init__()
        self.tags = []

    def handle_starttag(self, tag, attrs):
        if tag == 'script':
            self.tags.append(dict(attrs))


def static_checks(index, library):
    parser = Scripts()
    parser.feed(index)
    external = [t for t in parser.tags if re.match(r'(?i)\s*(https?:)?//', t.get('src') or '')]
    assert len(external) == 1, 'exactly one external script in the app shell: %r' % [t.get('src') for t in external]
    tag = external[0]
    assert tag['src'] == CDN and tag.get('integrity') == SRI and tag.get('crossorigin') == 'anonymous', tag
    onerror = tag.get('onerror') or ''
    assert re.fullmatch(r"var s=document\.createElement\('script'\);s\.src='%s';s\.integrity='%s';"
                        r"s\.crossOrigin='anonymous';s\.referrerPolicy='no-referrer';document\.head\.appendChild\(s\)"
                        % (re.escape(FALLBACK), re.escape(SRI)), onerror), onerror
    assert 'supabase.min.js' not in index, 'jsDelivr generates .min.js on the fly; it cannot be pinned'
    got = 'sha384-' + base64.b64encode(hashlib.sha384(library).digest()).decode()
    assert got == SRI, 'npm supabase.js digest %s' % got
    print('PASS C2 static: one external script, exact CDN tag, same SRI and CORS mode on the fallback; npm bytes match', flush=True)


def serve():
    class Quiet(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *a, **k):
            super().__init__(*a, directory=str(ROOT), **k)

        def log_message(self, *a):
            pass
    httpd = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Quiet)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd


def browser_checks(library):
    tampered = library + b'\n;window.__ff360Tampered=1;'
    cases = [  # name, CDN body (None = refused), fallback body, expect library, expect fallback request
        ('exact CDN', library, library, True, False),
        ('tampered CDN, exact fallback', tampered, library, True, True),
        ('CDN unreachable, exact fallback', None, library, True, True),
        ('both tampered', tampered, tampered, False, True),
    ]
    httpd = serve()
    origin = 'http://127.0.0.1:%d' % httpd.server_address[1]
    try:
        with sync_playwright() as pw:
            browser = pw.chromium.launch(channel='chrome')
            for name, cdn_body, fallback_body, loads, uses_fallback in cases:
                ctx = browser.new_context()
                seen, others = [], []

                def make_route(cdn_body, fallback_body, seen):
                    # One-argument handler: Playwright passes the request as a second argument when it can.
                    return lambda r: answer(r, cdn_body, fallback_body, seen)

                def answer(r, cdn_body, fallback_body, seen):
                    url = r.request.url
                    if url.startswith(origin):
                        return r.continue_()
                    for target, body in ((CDN, cdn_body), (FALLBACK, fallback_body)):
                        if url == target:
                            seen.append(url)
                            if body is None:
                                return r.abort()
                            return r.fulfill(status=200, body=body, content_type='application/javascript',
                                             headers={'Access-Control-Allow-Origin': '*'})
                    others.append(url)
                    return r.abort()
                ctx.route('**/*', make_route(cdn_body, fallback_body, seen))
                page = ctx.new_page()
                page.goto(origin + '/index.html', wait_until='domcontentloaded')
                if loads:
                    page.wait_for_function('typeof window.supabase?.createClient === "function"', timeout=15000)
                else:
                    page.wait_for_function('document.getElementById("loginStatus")?.textContent.includes(%r)' % LOAD_ERROR,
                                           timeout=20000)
                    assert page.evaluate('typeof window.supabase?.createClient') != 'function', name
                assert page.evaluate('window.__ff360Tampered') is None, name + ': tampered bytes ran'
                assert (FALLBACK in seen) == uses_fallback, (name, seen)
                if loads:
                    # The bundle's only lazy chunk (591, a Node 'ws' stub) is fetched without SRI, but only when the
                    # browser has no native WebSocket. Realtime must take the native path and never request it.
                    native = page.evaluate('''() => {
                        const c = window.supabase.createClient('http://127.0.0.1:9', 'qa-anon');
                        c.realtime.connect();
                        const ok = typeof WebSocket === 'function' && c.realtime.conn instanceof WebSocket;
                        c.realtime.disconnect();
                        return ok;
                    }''')
                    page.wait_for_timeout(300)
                    assert not [u for u in seen + others if '591.' in u], (name + ': lazy chunk requested', others)
                    assert native, name + ': realtime did not use the native WebSocket'
                print('PASS C2 browser: %s' % name, flush=True)
                ctx.close()
            browser.close()
    finally:
        httpd.shutdown()


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    tarball = Path(sys.argv[1]).read_bytes()
    got = 'sha512-' + base64.b64encode(hashlib.sha512(tarball).digest()).decode()
    assert got == TARBALL_SHA512, 'tarball is not the registry\'s supabase-js 2.48.1: %s' % got
    with tarfile.open(sys.argv[1]) as tar:
        library = tar.extractfile('package/dist/umd/supabase.js').read()
    static_checks((ROOT / 'index.html').read_text(), library)
    browser_checks(library)
    print('PASS C2 supabase-js SRI: exact bytes only, CDN and fallback', flush=True)


if __name__ == '__main__':
    main()
