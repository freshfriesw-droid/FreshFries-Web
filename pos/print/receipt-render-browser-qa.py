"""D3 receipt renderer in a real browser: Arabic RTL canvas text -> ESC/POS bytes -> decoded bitmap.

Synthetic receipt only. Files are served from this checkout through request interception; no
network, device, storage or account is used. Writes PNG evidence to receipt-render-evidence/.
"""
import base64, json, pathlib, sys
from playwright.sync_api import sync_playwright

root = pathlib.Path(__file__).resolve().parents[2]
origin = 'https://receipt-qa.invalid'
out = root / 'receipt-render-evidence'
out.mkdir(exist_ok=True)

page_html = """<!doctype html><meta charset="utf-8"><script type="module">
import { renderReceiptImage } from '/pos/print/receipt-render.mjs';
import { buildReceiptJob, decodeRasterJob } from '/pos/print/escpos-raster.mjs';
const receipt = {
  title: 'فريش فرايز',
  subtitle: 'فرع حدة — إيصال تجريبي غير مالي',
  meta: [{ label: 'رقم الطلب', value: 'QA-0001' }, { label: 'الوقت', value: '2026-12-16 21:30' }],
  lines: [
    { name: 'سماش برجر دبل مع جبن إضافي وصوص خاص وخبز محمص', quantity: '2', amount: '4,000', notes: ['بدون بصل', 'صوص جانبي'] },
    { name: 'بطاطس كبيرة', quantity: '1', amount: '900' },
  ],
  totals: [{ label: 'الإجمالي', value: '4,900', strong: true }, { label: 'المدفوع نقدًا', value: '5,000' }],
  footer: ['شكرًا لزيارتكم'],
};
const results = {};
for (const paper of [80, 58]) {
  const image = renderReceiptImage(receipt, { paper });
  const bytes = buildReceiptJob(image, { paper, dither: 'none' });
  const back = decodeRasterJob(bytes);
  const w = back.dots, h = back.height, bits = back.bits;
  let ink = 0, marginInk = 0, rightHalf = 0, leftHalf = 0;
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    if (!bits[y * w + x]) continue;
    ink++;
    if (x < 4 || x >= w - 4) marginInk++;
    if (x >= w / 2) rightHalf++; else leftHalf++;
  }
  const canvas = new OffscreenCanvas(w, h), ctx = canvas.getContext('2d'), img = ctx.createImageData(w, h);
  for (let i = 0; i < w * h; i++) { const v = bits[i] ? 0 : 255; img.data.set([v, v, v, 255], i * 4); }
  ctx.putImageData(img, 0, 0);
  const blob = await canvas.convertToBlob({ type: 'image/png' });
  const raw = new Uint8Array(await blob.arrayBuffer());
  let bin = '';
  for (let i = 0; i < raw.length; i += 8192) bin += String.fromCharCode(...raw.subarray(i, i + 8192));
  const png = btoa(bin);
  results[paper] = { width: image.width, height: image.height, decodedWidth: w, decodedHeight: h, bytes: bytes.length, ink, marginInk, rightHalf, leftHalf, png };
}
let rejected = false;
try { renderReceiptImage({ ...receipt, title: 'x\\u202Ey' }, { paper: 80 }); } catch (e) { rejected = e instanceof TypeError; }
window.__result = { results, rejected };
</script>"""

def serve(route):
    url = route.request.url
    if url == origin + '/':
        return route.fulfill(status=200, content_type='text/html; charset=utf-8', body=page_html)
    path = url[len(origin):].split('?')[0]
    if url.startswith(origin + '/pos/print/') and path.endswith('.mjs') and '..' not in path:
        return route.fulfill(status=200, content_type='text/javascript; charset=utf-8', body=(root / path.lstrip('/')).read_text(encoding='utf-8'))
    return route.abort()

with sync_playwright() as pw:
    browser = pw.chromium.launch(channel='chrome')
    page = browser.new_page()
    page.route('**/*', serve)
    page.goto(origin + '/')
    page.wait_for_function('window.__result !== undefined', timeout=30000)
    result = page.evaluate('window.__result')
    browser.close()

assert result['rejected'], 'direction override not rejected in the browser'
for paper, dots in (('80', 576), ('58', 384)):
    r = result['results'][paper]
    assert r['width'] == dots == r['decodedWidth'], r
    assert r['height'] == r['decodedHeight'] and 200 < r['height'] < 2000, r
    total = r['width'] * r['height']
    assert 0.005 < r['ink'] / total < 0.35, ('ink fraction', r['ink'] / total)
    assert r['marginInk'] == 0, 'ink in the 4-dot edge margin'
    assert r['rightHalf'] > 0 and r['leftHalf'] > 0, 'labels (right) and values (left) both printed'
    (out / f'receipt-{paper}mm.png').write_bytes(base64.b64decode(r['png']))
    print(f"PASS {paper} mm: {r['width']}x{r['height']} dots, {r['bytes']} ESC/POS bytes, ink {r['ink'] / total:.1%}, round trip exact")
print('PASS direction-override input rejected in the browser')
