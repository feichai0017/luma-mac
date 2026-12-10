"""Scoped reversible Desktop profile edits using a fake app identity and no user's home."""
import os
from pathlib import Path
import plistlib
import subprocess
import sys

check, stage = map(Path,sys.argv[1:3])
home = stage/'desktop patch 空间'
home.mkdir(mode=0o700)
app = home/'Applications/DeepSeek Harness.app/Contents'
app.mkdir(parents=True,mode=0o700)
(app/'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':'com.deepseek.dsh','CFBundlePackageType':'APPL'}))
dsh = home/'dsh workspace'
env = dict(PATH='/usr/bin:/bin',HOME=str(home),DSH_HOME=str(dsh),CFFIXED_USER_HOME=str(home))
patch = dsh/'profiles/desktop/cordis.patch.yml'
patch.parent.mkdir(parents=True,mode=0o700)
private = home/'Library/Application Support/Luma/HarnessLaunch'
def cmd(action,ok=True):
    res = subprocess.run([check, home, '--desktop-'+action],env=env,capture_output=True)
    assert (res.returncode == 0) == ok, (action,res.returncode,res.stderr[:180])
    return res.stdout.decode().strip()
assert cmd('check')=='disconnected'
for original in (
    '# 保留注释\n[]\n', '', '# empty 中文', '# empty\r\n',
    '# flow\n[  {"other":"会话"},  {"other":2} ]\n',
    '''---\n# plugin\n- insert:\n    - id: user-tool\n      name: abc\n      config:\n        expression: !!js (() => true)\n        other: |\n          中文文本\n# anchored text\n- remove: [legacy]\n...\n''',
    '# first\r\n- insert: [{id: one, name: other}]\r\n# end\r\n',
):
    patch.write_bytes(original.encode()); patch.chmod(0o600)
    assert cmd('connect')=='configured'
    before = patch.read_bytes()
    assert cmd('connect')=='configured' and patch.read_bytes()==before
    assert cmd('check')=='configured' and b'luma-workbench-mcp' not in before
    # Other coders and Web may write unrelated state after installation.
    (private/'account-observer-v1').write_text('12345678-1234-1234-1234-123456789012')
    (private/'account-observer-v1').chmod(0o600)
    assert cmd('disconnect')=='disconnected' and patch.read_bytes()==original.encode()
    assert (private/'account-observer-v1').is_file() and not (private/'desktop-account-observer-v1').exists()
# Desktop itself can re-serialize YAML; remove the owned row without dropping neighbors.
patch.write_text('[]\n')
cmd('connect')
import json
row = json.loads(patch.read_text())[0]['insert'][0]
g = row['config']['grant']
p = row['name']
rewritten = f'''# foreign\n- insert:\n    - id: foreign\n      name: "tool"\n- insert:\n    - id: luma-harness-desktop-account\n      name: "{p}"\n      config:\n        host: desktop\n        grant: {g}\n# keep\n- remove: ['a']\n'''
patch.write_text(rewritten)
assert cmd('check')=='configured'
assert cmd('disconnect')=='disconnected'
assert patch.read_text()=="# foreign\n- insert:\n    - id: foreign\n      name: \"tool\"\n# keep\n- remove: ['a']\n"
# The official desktop plugin manager appends a top-level override.
patch.write_text('[]\n'); cmd('connect')
row=json.loads(patch.read_text())[0]
patch.write_text(json.dumps([row,{'id':'luma-harness-desktop-account','disabled':True}]))
assert cmd('check')=='needsRepair'
assert cmd('connect')=='configured'
assert json.loads(patch.read_text())[1]['disabled'] is False
doc=json.loads(patch.read_text()); doc[1]['disabled']=True; patch.write_text(json.dumps(doc))
assert cmd('disconnect')=='disconnected'
assert json.loads(patch.read_text())==[]
# A pre-existing native override is meaningful again only on explicit reconnect.
patch.write_text(json.dumps([{'id':'luma-harness-desktop-account','disabled':True}]))
assert cmd('connect')=='configured' and json.loads(patch.read_text())[1]['disabled'] is False
cmd('disconnect')
# An owned scalar anchor may be referenced by another plugin. Revoke immediately,
# but reject the destructive edit and preserve the document byte-for-byte.
patch.write_text('[]\n'); cmd('connect')
a=json.loads(patch.read_text())[0]['insert'][0]
conflicted=f"- insert: [{{id: luma-harness-desktop-account,name: '{a['name']}',config: {{grant: {a['config']['grant']}, host: &platform desktop}}}}]\n- remove: [*platform]\n"
patch.write_text(conflicted)
cmd('disconnect',False)
assert patch.read_text()==conflicted and not (private/'desktop-account-observer-v1').exists()
# Never touch another extension, malformed YAML, a symbolic link, or an oversized file.
for bad in ['what: ever\n', '!unparsed [\n', '- insert: [{id: luma-harness-desktop-account, name: other}]\n', '#'+('x'*1048576), '#'+('x'*1048505)+'\n[]\n']:
    patch.write_text(bad)
    cmd('connect',False)
    assert patch.read_text()==bad and not (private/'desktop-account-observer-v1').exists()
patch.unlink()
foreign = home/'foreign.yml'
foreign.write_text('[]\n')
patch.symlink_to(foreign)
cmd('connect',False)
assert foreign.read_text()=='[]\n'
print('PASS desktop opt-in, scoped revocation, independent Web grant, round-trip YAML/Unicode/CRLF, reserialization, collisions and unsafe files.')
