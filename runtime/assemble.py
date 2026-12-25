#!/usr/bin/env python3
"""Rebuild the app-local GnuPG runtime from pinned, SHA-256-checked bottles."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

base = Path(__file__).resolve().parent
os.chdir(base)

def run(*args):
    subprocess.run(args, check=True)

def links(p):
    info = subprocess.check_output(['/usr/bin/otool', '-L', p], text=True)
    return [line.strip().split(' (compatibility version')[0] for line in info.splitlines()[1:]]

def system(path):
    return path.startswith(('/usr/lib/', '/System/Library/'))

def sign(p):
    run('/usr/bin/codesign', '--force', '--sign', '-', '--timestamp=none', p)
    run('/usr/bin/codesign', '--verify', '--strict', p)

def bottle(name):
    paths = [p for p in (Path('cache') / name).glob('*') if p.is_dir()]
    # Select the version in the verified bottle, including a Homebrew revision if present.
    top = subprocess.check_output(['/usr/bin/tar', '-tzf', 'cache/' + name + '.tar.gz'], text=True).splitlines()[0]
    root = Path('cache', *top.split('/')[:2])
    if root not in paths or root.parent.name != name:
        raise ValueError('Unexpected archive root ' + top)
    return root

def build(engine, notices):
    library = engine / 'lib'
    library.mkdir(parents=True)
    notices.mkdir()
    formulas = json.loads(Path('bottles.json').read_text())
    sources = {name: bottle(name) for name in formulas}
    shutil.copyfile('bottles.json', notices / 'bottles.json')
    notes = ['Keyfold app-local GnuPG runtime for Apple Silicon on macOS 26 or later.',
             'Personal build using Homebrew bottles. Source links and SHA-256 values are in bottles.json.',
             'Embedded copies have relocated Mach-O load commands and locally applied ad hoc signatures.',
             'License texts and attribution follow in the corresponding directories.', '']
    for name, directory in sources.items():
        formula = formulas[name]
        notes.extend([f"{name} {formula['version']}   {formula['license']}", formula['source'], ''])
        folder = notices / name
        folder.mkdir()
        for f in directory.iterdir():
            if f.is_file() and f.name.startswith(('COPYING', 'AUTHORS', 'LICENSE', 'NOTICE')):
                shutil.copyfile(f, folder / f.name)
        if not list(folder.glob('COPYING*')):
            raise ValueError('Missing license for ' + name)
    (notices / 'ReadMe.txt').write_text('\n'.join(notes))
    gpg = sources['gnupg']
    executables = []
    for folder, names in [('bin', ['gpg','gpg-agent','gpgconf','gpg-connect-agent']), ('libexec', ['scdaemon','keyboxd'])]:
        for name in names:
            target = engine / name
            shutil.copyfile(gpg / folder / name, target)
            executables.append(target)
    ui = engine / 'pinentry-mac.app'
    shutil.copytree(sources['pinentry-mac'] / ui.name, ui, copy_function=shutil.copyfile)
    pin = ui / 'Contents/MacOS/pinentry-mac'
    executables.append(pin)
    (engine / 'pinentry-mac').symlink_to(pin.relative_to(engine))

    # Copy exactly the non-system dependency closure of the selected programs.
    pending = executables.copy()
    done = []
    while pending:
        dst = pending.pop()
        dylib = dst.suffix == '.dylib'
        dst.chmod(0o755)
        dependencies = links(dst)
        flags = []
        if dylib:
            flags.extend(['-id', '@rpath/' + dst.name])
            dependencies = dependencies[1:]  # LC_ID_DYLIB
        for link in dependencies:
            if system(link): continue
            marker, opt, formula, sub, leaf = link.split('/')
            if (marker, opt, sub) != ('@@HOMEBREW_PREFIX@@', 'opt', 'lib') or not leaf.endswith('.dylib'):
                raise ValueError('Unexpected dependency ' + link)
            local = library / leaf
            if not local.exists():
                shutil.copyfile(sources[formula] / sub / leaf, local)
                pending.append(local)
            flags.extend(['-change', link, '@loader_path/' + os.path.relpath(local, dst.parent)])
        if flags:
            run('/usr/bin/install_name_tool', *flags, dst)
        done.append(dst)

    launcher = engine / 'agent-launcher'
    run('/usr/bin/cc', '-arch', 'arm64', '-mmacosx-version-min=26.0', '-Wall', '-Wextra', '-Werror', '-Os',
        'agent-launcher.c', '-o', launcher)
    done.append(launcher)
    for path in done:
        for link in links(path)[int(path.suffix == '.dylib'):]:
            if system(link): continue
            if not link.startswith('@loader_path/'):
                raise ValueError('Non-local dependency on ' + link)
            target = (path.parent / link.removeprefix('@loader_path/')).resolve()
            if target not in done:
                raise ValueError('Missing local dependency ' + str(target))
        if path != pin:
            sign(path)
    sign(ui)
    print(f'Validated {len(done)} Mach-O files and their dependencies.')

if __name__ == '__main__':
    run(sys.executable, 'fetch.py')
    with tempfile.TemporaryDirectory(prefix='Keyfold-build-', dir='/private/tmp') as scratch:
        engine = Path(scratch) / 'Engine'
        notices = Path(scratch) / 'Licenses'
        build(engine, notices)
        for folder in [engine, notices]:
            dest = base / folder.name
            if dest.exists():
                if not (dest / ('agent-launcher' if folder == engine else 'bottles.json')).is_file():
                    sys.exit('Refusing to replace unknown directory ' + str(dest))
                dest.rename(Path(scratch) / ('old-' + folder.name))
            folder.rename(dest)
            print('Staged', dest)
