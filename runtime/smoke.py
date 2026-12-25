#!/usr/bin/env python3
"""Exercise relocated GnuPG in disposable homes without a GUI or network."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

def smoke(engine, house, keyboxd):
    house.mkdir(mode=0o700)
    home = house / 'keyring'
    home.mkdir(mode=0o700)
    launcher = engine/'agent-launcher'
    pinargs = ['--pinentry-mode', 'loopback', '--passphrase', '']
    if keyboxd:
        (home / 'common.conf').write_text('use-keyboxd\n')
        # Run an identical copy of our launcher beside a protocol fixture.
        # The actual GUI executable is never launched or modified.
        testdir = house / 'Agent Helper Fixture'
        testpin = testdir / 'pinentry-mac.app/Contents/MacOS/pinentry-mac'
        testpin.parent.mkdir(parents=True)
        launcher = testdir / 'agent-launcher'
        shutil.copy(engine / 'agent-launcher', launcher)
        (testdir / 'gpg-agent').symlink_to(engine / 'gpg-agent')
        (testdir / 'scdaemon').symlink_to(engine / 'scdaemon')
        testpin.write_text(f"""#!/bin/sh
echo OK
while IFS= read -r line; do
    case "$line" in
        GETPIN*) echo 'D test-only-fixture'; : > "{home}/fixture-invoked" ;;
        BYE*) echo OK; exit 0 ;;
    esac
    echo OK
done
""")
        testpin.chmod(0o700)
        pinargs = ['--pinentry-mode', 'ask']
    env = dict(PATH='/usr/bin:/bin', HOME=str(house), GNUPGHOME=str(home), LC_ALL='C')
    def run(*cmd, data=b'', check=True):
        proc = subprocess.run(cmd, input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              timeout=30, env=env, check=False)
        if check and proc.returncode:
            raise RuntimeError(str(cmd) + '\n' + proc.stderr.decode('utf-8', errors='replace'))
        return proc.stdout
    def gpg(*args, data=b''):
        return run(engine/'gpg', '--homedir', home, '--no-options', '--batch', '--no-tty',
                   '--disable-dirmngr', '--no-auto-key-locate', '--no-auto-key-retrieve', '--no-auto-key-upload',
                   '--agent-program', launcher, '--keyboxd-program', engine/'keyboxd',
                   *pinargs, *args, data=data)
    def connect(*args, check=True):
        return run(engine/'gpg-connect-agent', '--homedir', home, '--no-autostart', *args, '/bye', check=check)
    try:
        assert b'GnuPG) 2.5.24' in gpg('--version')
        assert Path(run(engine/'gpgconf', '--list-dirs', 'homedir').decode().strip()) == home
        gpg('--quick-generate-key', 'Disposable Test <test@example.invalid>', 'default', 'default', '1d')
        assert b'sec:' in gpg('--with-colons', '--list-secret-keys')
        assert (home/'S.gpg-agent').is_socket()
        assert (home/'S.keyboxd').is_socket() == keyboxd
        assert (home/'fixture-invoked').exists() == keyboxd
        assert b'D 2.5.24' in connect('GETINFO version')
        message = b'Keyfold test message\n'
        ciphertext = gpg('--armor', '--trust-model', 'always', '--recipient', 'test@example.invalid',
                         '--sign', '--encrypt', data=message)
        assert ciphertext.startswith(b'-----BEGIN PGP MESSAGE-----')
        status = gpg('--status-fd', '1', '--decrypt', data=ciphertext)
        assert b'[GNUPG:] DECRYPTION_OKAY' in status
        assert b'[GNUPG:] VALIDSIG ' in status
        assert message in status
        print('Opened, generated, signed, encrypted, decrypted and authenticated in', 'keyboxd' if keyboxd else 'keybox', 'mode.')
    finally:
        connect('KILLAGENT', check=False)
        connect('--keyboxd', 'KILLKEYBOXD', check=False)
        for _ in range(75):
            if not (home/'S.gpg-agent').exists() and not (home/'S.keyboxd').exists(): break
            time.sleep(0.1)
        else:
            raise RuntimeError('Temporary GnuPG sockets still present in ' + str(home))
        print('Verified temporary sockets closed.')

if __name__ == '__main__':
    source = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parent / 'Engine'
    with tempfile.TemporaryDirectory(prefix='Keyfold-test-', dir='/private/tmp') as temp:
        root = Path(temp)
        engine = root / 'Relocated Copy/Engine'
        subprocess.run(['/usr/bin/ditto', '--norsrc', '--noextattr', source, engine], check=True)
        subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '--deep', engine/'pinentry-mac.app'], check=True)
        smoke(engine, root/'one', False)
        smoke(engine, root/'two', True)
