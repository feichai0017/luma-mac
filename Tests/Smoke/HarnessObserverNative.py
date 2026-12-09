"""Run an installed DSH Web host under a new home, with upstream networking denied."""
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

check, root = Path(sys.argv[1]), Path(sys.argv[2])
cli = Path('/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh')
home = root / 'official'
home.mkdir()
bridge = root / 'fixture-mcp'
bridge.write_text("""#!/usr/bin/python3
import json, sys
for line in sys.stdin:
    request = json.loads(line)
    if 'id' not in request:
        continue
    result = {'tools': []}
    if request.get('method') == 'initialize':
        result = {'protocolVersion':request['params']['protocolVersion'], 'capabilities':{'tools':{}},'serverInfo':{'name':'fixture','version':'1'}}
    print(json.dumps({'jsonrpc':'2.0','id':request['id'],'result':result}),flush=True)
""")
bridge.chmod(0o700)
patch = Path(subprocess.check_output([check, home, '--observe', bridge], text=True).strip())
env = {'HOME':str(home), 'CFFIXED_USER_HOME':str(home), 'XDG_CONFIG_HOME':str(home),
       'DSH_HOME':str(home/'.dsh'), 'TMPDIR':str(root), 'PATH':'/usr/bin:/bin:/usr/sbin:/sbin', 'CI':'1'}
profile = (f'(version 1)(allow default)(deny file-read* (subpath "{Path.home()}"))'
           f'(deny file-write*)(allow file-write* (subpath "{root}") (literal "/dev/null"))'
           '(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))')
args = ['/usr/bin/sandbox-exec', '-p', profile, cli, 'web', '--patch', patch, '--no-open', '--host','127.0.0.1','--port','0']
with (root/'boot.log').open('wb') as log:
    proc = subprocess.Popen(args, env=env, cwd=home, stdout=log, stderr=log, start_new_session=True)
    try:
        current = home/'.dsh/storages/luma-usage/v1/current.json'
        for _ in range(160):
            if current.exists() or proc.poll() is not None:
                break
            time.sleep(0.15)
        assert current.is_file(), 'Official Harness did not publish an initial identity observation'
        record = json.loads(current.read_text())
        assert set(record) == {'v','account','observedMS','grantHash'} and record['v'] == 1 and record['account'] is None
        grant = (patch.parent/'account-observer-v1').read_bytes()
        assert record['grantHash'] == hashlib.sha256(grant).hexdigest()
        assert current.stat().st_mode & 0o777 == 0o600 and not (current.parent/'events.jsonl').exists()
        print('PASS official DSH Web loaded the generated overlay and emitted a signed-out snapshot with no inference or external network.')
    finally:
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
