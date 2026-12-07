import copy
import datetime
import hashlib
from pathlib import Path
import runpy

m = runpy.run_path(str(Path(__file__).resolve().parents[2]/"SystemProtection/package.py"))
team, cert = "TEST123456", b"synthetic profile certificate"
ent = {"com.apple.application-identifier":team+"."+m["EXT"], "com.apple.developer.team-identifier":team, m["CLIENT"]:True}
profile = {"Entitlements":ent,"TeamIdentifier":[team],"DeveloperCertificates":[cert],"Platform":["OSX"],"ProvisionsAllDevices":True,
           "ExpirationDate":datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(days=1)}
def check(p):
    return m["certified_entitlements"](p,m["EXT"],m["CLIENT"],hashlib.sha1(cert).hexdigest().upper())
assert check(profile)==ent
for key,value in [("TeamIdentifier",["OTHER00000"]),("DeveloperCertificates",[b"wrong"]),("ProvisionsAllDevices",False),
                  ("ExpirationDate",datetime.datetime(2010,1,1)),("Platform",["iOS"]),("ProvisionedDevices",[])]:
    try: check(dict(profile,**{key:value}))
    except ValueError: pass
    else: raise AssertionError(key)
for key,value in [(m["CLIENT"],False),("com.apple.application-identifier",team+".*"),("get-task-allow",True)]:
    tmp = copy.deepcopy(profile); tmp["Entitlements"][key]=value
    try: check(tmp)
    except ValueError: pass
    else: raise AssertionError(key)
print("PASS signing capability, certificate, team, explicit identifier, platform, distribution and expiry checks")
