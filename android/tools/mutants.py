"""Negative controls for the Android shell validators: each mutant must make the unit tests fail.

python3 android/tools/mutants.py   (works on a temporary copy; the source is never modified)
Extra Gradle arguments (for example a local mirror init script) may be given in FF360_GRADLE_ARGS.
"""
import os, pathlib, shlex, shutil, subprocess, sys, tempfile

root = pathlib.Path(__file__).resolve().parents[1]
pkg = 'app/src/main/java/com/freshfriesz/ff360/cashier/'
MUTANTS = {
    'init byte unchecked': ('RasterJob.java', 'u(job, o + 1) != 0x40', 'u(job, o + 1) == 0x00'),
    'band mode unchecked': ('RasterJob.java', 'u(job, o + 2) != 0x30 || u(job, o + 3) != 0', 'false'),
    'any band width': ('RasterJob.java', 'rb != 48 && rb != 72', 'rb == 0'),
    'width change allowed': ('RasterJob.java', 'rowBytes != 0 && rb != rowBytes', 'false'),
    'height limit off': ('RasterJob.java', 'height + rows > MAX_HEIGHT', 'height + rows > MAX_HEIGHT + 1'),
    'extra bytes after the cut allowed': ('RasterJob.java', 'job.length - o != 4 || ', ''),
    'any trailing command allowed': ('RasterJob.java', 'u(job, o) != GS || u(job, o + 1) != 0x56', 'u(job, o) == 0xff'),
    'job not validated': ('BridgeRequest.java', 'RasterJob.check(job);', ''),
    'unknown fields allowed': ('BridgeRequest.java', 'if (!ok) throw new IllegalArgumentException("bad_request");', ''),
    'lowercase address': ('BridgeRequest.java', '"[0-9A-F]{2}(:[0-9A-F]{2}){5}"', '"(?i)[0-9A-F]{2}(:[0-9A-F]{2}){5}"'),
    'string version accepted': ('BridgeRequest.java', ' || !(o.opt("v") instanceof Integer)', ''),
    'any op': ('BridgeRequest.java', 'throw new IllegalArgumentException("bad_op");', 'return new BridgeRequest(id, op, null, null);'),
    'discovery cancelled on Android 12+': ('BluetoothPrinter.java', 'if (cancelsDiscovery(Build.VERSION.SDK_INT)) adapter.cancelDiscovery();', 'adapter.cancelDiscovery();'),
    'guard includes Android 12': ('BluetoothPrinter.java', 'return sdk < Build.VERSION_CODES.S;', 'return sdk <= Build.VERSION_CODES.S;'),
    'discovery never cancelled on old Android': ('BluetoothPrinter.java', 'return sdk < Build.VERSION_CODES.S;', 'return false;'),
    'ink bands not split': ('RasterJob.java', 'n < Math.min(rows, left)', 'n < left'),
    'white bands not split': ('RasterJob.java', 'Math.min(rows, blank)', 'blank'),
    'ink sent as white': ('RasterJob.java', 'blank >= MIN_WHITE;', 'blank >= 0;'),
    'white rows sent in full': ('RasterJob.java', 'blank >= MIN_WHITE;', 'false;'),
    'same rows repeated': ('RasterJob.java', 'from += rb * n;', ''),
    'feed and cut dropped': ('RasterJob.java', 'out.write(job, o, job.length - o);', ''),
    'split without a check': ('RasterJob.java', '        check(job);\n', ''),
    'full speed': ('BluetoothPrinter.java', 'BYTES_PER_SECOND = 12000', 'BYTES_PER_SECOND = 60000'),
    'no pause between chunks': ('BluetoothPrinter.java', 'Thread.sleep(pauseMillis(n));', ''),
    'any file type saved': ('PageFile.java', 'if (type == null) throw new IllegalArgumentException("bad_name");', ''),
    'folder parts kept in the name': ('PageFile.java', '\\\\\\\\/:*', ':*'),
    'empty file saved': ('PageFile.java', 'data.length == 0 || ', ''),
    'file size limit off': ('PageFile.java', 'data.length > MAX_BYTES', 'data.length > MAX_BYTES + 1'),
    'extra file fields allowed': ('PageFile.java', ' && !"data".equals(k)) throw', ' && !"data".equals(k) && k.isEmpty()) throw'),
    'file version as text': ('PageFile.java', '!Integer.valueOf(1).equals(o.opt("v"))', 'o.optInt("v") != 1'),
}
extra = shlex.split(os.environ.get('FF360_GRADLE_ARGS', ''))
survived = 0
with tempfile.TemporaryDirectory(prefix='ff360-android-mutants-') as td:
    work = pathlib.Path(td) / 'android'
    shutil.copytree(root, work, ignore=shutil.ignore_patterns('.gradle', 'outputs', 'intermediates', 'reports', 'test-results', 'tmp'))
    def run():
        return subprocess.run(['gradle', '--no-daemon', '-q', *extra, 'testDebugUnitTest'], cwd=work, capture_output=True, text=True).returncode
    if run() != 0:
        sys.exit('unmutated copy must pass')
    for name, (f, a, b) in MUTANTS.items():
        path = work / pkg / f
        src = path.read_text()
        if src.count(a) != 1:
            sys.exit('mutant anchor not unique or missing: ' + name)
        path.write_text(src.replace(a, b))
        killed = run() != 0
        path.write_text(src)
        survived += not killed
        print(('KILLED   ' if killed else 'SURVIVED ') + name, flush=True)
print(f'{len(MUTANTS) - survived}/{len(MUTANTS)} mutants killed')
sys.exit(1 if survived else 0)
