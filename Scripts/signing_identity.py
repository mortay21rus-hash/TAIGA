#!/usr/bin/env python3
"""Create a per-installation local signing identity; never touch login credentials."""
import fcntl, hashlib, json, os, pathlib, secrets, shlex, subprocess, sys, tempfile

def run(args):
    result = subprocess.run(args, capture_output=True, text=True)
    if result.returncode:
        # Do not print command arguments: some carry generated keychain passwords.
        raise RuntimeError(pathlib.Path(args[0]).name + ': ' + result.stderr.strip()[:300])
    return result.stdout

def save(path, value):
    path.write_text(json.dumps(value)); path.chmod(0o600)

def setup(root):
    root.mkdir(parents=True, exist_ok=True); root.chmod(0o700)
    keychain = root / 'taiga-signing.keychain-db'
    secret_file = root / 'private.json'
    metadata = root / 'identity.json'
    with (root / '.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not secret_file.exists():
            if keychain.exists(): raise RuntimeError('Existing signing identity has no local unlock data; refusing replacement.')
            save(secret_file, {'keychain': secrets.token_urlsafe(32), 'archive': secrets.token_urlsafe(32)})
        secret = json.loads(secret_file.read_text())
        p12 = root / 'identity.p12'
        certificate = root / 'identity.pem'
        if not p12.exists():
            if metadata.exists(): raise RuntimeError('Signing archive is missing; refusing identity replacement.')
            with tempfile.TemporaryDirectory(prefix='taiga-cert-', dir=root) as scratch:
                key = pathlib.Path(scratch) / 'private.pem'
                run(['/usr/bin/openssl','req','-new','-newkey','rsa:2048','-x509','-days','3650','-nodes','-subj','/CN=TAIGA Local Development/O=TAIGA/C=US','-addext','extendedKeyUsage=codeSigning','-addext','keyUsage=digitalSignature','-keyout',str(key),'-out',str(certificate)])
                key.chmod(0o600)
                run(['/usr/bin/openssl','pkcs12','-export','-inkey',str(key),'-in',str(certificate),'-out',str(p12),'-passout','pass:'+secret['archive']])
                p12.chmod(0o600)
        if not keychain.exists():
            run(['/usr/bin/security','create-keychain','-p',secret['keychain'],str(keychain)])
            # Some macOS versions add new keychains to the user's search list.
            # Remove only this build-owned file, preserving all other entries.
            search = shlex.split(run(['/usr/bin/security','list-keychains','-d','user']))
            filtered = [p for p in search if pathlib.Path(p).resolve() != keychain.resolve()]
            if filtered != search: run(['/usr/bin/security','list-keychains','-d','user','-s',*filtered])
            run(['/usr/bin/security','set-keychain-settings','-lut','21600',str(keychain)])
            run(['/usr/bin/security','unlock-keychain','-p',secret['keychain'],str(keychain)])
            run(['/usr/bin/security','import',str(p12),'-k',str(keychain),'-P',secret['archive'],'-T','/usr/bin/codesign'])
            run(['/usr/bin/security','set-key-partition-list','-S','apple-tool:,apple:,codesign:','-s','-k',secret['keychain'],str(keychain)])
        else: run(['/usr/bin/security','unlock-keychain','-p',secret['keychain'],str(keychain)])
        public_der = subprocess.run(['/usr/bin/openssl','x509','-in',str(certificate),'-outform','DER'],capture_output=True,check=True).stdout
        identity = {'identity':hashlib.sha1(public_der).hexdigest().upper(),'keychain':str(keychain)}
        save(metadata, identity)
        return identity

if __name__ == '__main__':
    try: print(json.dumps(setup(pathlib.Path(sys.argv[1]).resolve())))
    except Exception as error: print(str(error),file=sys.stderr);sys.exit(1)
