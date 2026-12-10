"""Ordinary installed Desktop app, no Web host, CLI launch patch, credentials or remote traffic."""
import hashlib
import json
import os
from pathlib import Path
import signal
import re
import subprocess
import sys
import time

check, stage = map(lambda s: Path(s).resolve(), sys.argv[1:3])
app = Path('/Applications/DeepSeek Harness.app/Contents/MacOS/DeepSeek Harness')
assert app.is_file() and str(stage).startswith('/private/tmp/')
home = stage / 'official-desktop'
home.mkdir(mode=0o700)
for folder in ('tmp', 'electron', 'project', 'config', 'cache'):
    (home / folder).mkdir(mode=0o700)
env = dict(HOME=str(home), CFFIXED_USER_HOME=str(home), DSH_HOME=str(home/'.dsh'),
           TMPDIR=str(home/'tmp'), XDG_CONFIG_HOME=str(home/'config'), XDG_CACHE_HOME=str(home/'cache'),
           PATH='/usr/bin:/bin:/usr/sbin:/sbin', SHELL='/bin/sh', CI='1')
darwin_temp = Path(subprocess.check_output(['/usr/bin/getconf','DARWIN_USER_TEMP_DIR'], text=True).strip()).resolve()
temp_pattern = '^' + re.escape(str(darwin_temp)) + '/(\\.?(org\\.chromium|com\\.deepseek|com\\.google|org\\.electron)|scoped_dir)[^/]*(/|$)'
profile = (f'(version 1)(allow default)(deny file-read* (subpath "{Path.home()}"))'
           f'(deny file-write*)(allow file-write* (subpath "{home}") (literal "/dev/null") (literal "/dev/zero"))'
           f'(allow file-write* (regex #"{temp_pattern}"))'
           '(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))')
# Chromium cannot enter a second Seatbelt profile from inside the explicit test
# sandbox. Only this disposable offline process uses the outer profile in its place.
args = ['/usr/bin/sandbox-exec', '-p', profile, str(app), '--no-sandbox', '--use-mock-keychain', '--password-store=basic', '--user-data-dir='+str(home/'electron')]
current = home/'.dsh/storages/luma-usage/v1/current-desktop.json'
web = current.with_name('current.json')
grant = home/'Library/Application Support/Luma/HarnessLaunch/desktop-account-observer-v1'
patch = home/'.dsh/profiles/desktop/cordis.patch.yml'
def command(what):
    return subprocess.check_output([check,home,'--desktop-'+what],env=env,text=True).strip()
def proof(proc, expected, timeout=65):
    until=time.monotonic()+timeout
    while time.monotonic()<until:
        if proc.poll() is not None: raise AssertionError('isolated Desktop exited '+str(proc.returncode))
        if current.exists():
            r=json.loads(current.read_text())
            if r.get('grantHash') == expected:
                assert set(r) == {'v','account','observedMS','grantHash'} and r['v'] == 1 and r['account'] is None
                assert current.stat().st_mode & 0o777 == 0o600 and not web.exists()
                return
        time.sleep(.25)
    raise AssertionError('No fresh desktop-host heartbeat in isolated profile')
def stop(proc):
    try: os.killpg(proc.pid,signal.SIGTERM)
    except ProcessLookupError: pass
    try: proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid,signal.SIGKILL); proc.wait(timeout=4)
assert command('connect') == 'configured'
with open(os.devnull,'wb') as log:  # the upstream Host may print its temporary private loopback URL
    proc = subprocess.Popen(args, env=env, cwd=home/'project', stdout=log,stderr=log,start_new_session=True)
    try:
        proof(proc,hashlib.sha256(grant.read_bytes()).hexdigest())
        assert command('disconnect') == 'disconnected' and not grant.exists()
        # Separate writes so the profile watcher can dispose the first generation.
        time.sleep(2)
        assert command('connect') == 'configured'
        proof(proc,hashlib.sha256(grant.read_bytes()).hexdigest(),35)
        print('PASS real Harness Desktop loaded the persistent profile at normal startup and hot-reloaded a fresh authorization.')
    finally: stop(proc)
    current.unlink(missing_ok=True)
    proc = subprocess.Popen(args, env=env,cwd=home/'project',stdout=log,stderr=log,start_new_session=True)
    try:
        proof(proc,hashlib.sha256(grant.read_bytes()).hexdigest())
        assert command('disconnect') == 'disconnected' and not grant.exists()
        assert b'luma-harness-desktop-account' not in patch.read_bytes()
        assert not web.exists() and not current.with_name('events-desktop.jsonl').exists()
        print('PASS normal desktop relaunch retained consent, signed-out presence stayed separate from Web and disconnect removed the profile entry.')
    finally: stop(proc)
