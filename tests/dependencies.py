"""Audit the local runtime only. Does not fetch packages or run GnuPG."""
from pathlib import Path
import subprocess, json, sys
base = Path(sys.argv[1] if len(sys.argv)>1 else "runtime/Engine")
count = 0
for f in sorted(base.rglob("*")):
    if not f.is_file() or f.is_symlink() or 'Mach-O' not in subprocess.check_output(['/usr/bin/file', '-b', f], text=True):
        continue
    count += 1
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', f], check=True)
    # otool reports a dylib's own install name before its imports.
    commands = subprocess.check_output(['/usr/bin/otool', '-L', f], text=True).splitlines()[1 + int(f.suffix == ".dylib"):]
    for line in commands:
        link = line.strip().split(" (compatibility")[0]
        if link.startswith(('/System/Library/', '/usr/lib/')):
            continue
        assert link.startswith('@loader_path/'), (f, link)
        dest = (f.parent/link[len('@loader_path/'):]).resolve()
        assert dest.is_relative_to(base.resolve()) and dest.is_file()
assert count == 16, count
print('PASS ', count, 'verified Mach-O signatures and library paths')
print(', '.join([k+' '+v['version'] for k,v in json.loads(Path("runtime/bottles.json").read_text()).items()]))
