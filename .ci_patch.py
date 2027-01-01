import base64, subprocess
from pathlib import Path
p = Path("Sources/RootBridge/RootBridge.swift")
s = p.read_text(encoding="utf-8")
x = base64.b64decode("c3Rkb3V0OiB3Y1N1YnByb2Nlc3NTdHJlYW0ocmVzdWx0LCBmYWxzZSksCiAgICAg" "ICAgICAgICAgICAgICAgICAgIHN0ZGVycjogd2NTdWJwcm9jZXNzU3RyZWFtKHJl" "c3VsdCwgdHJ1ZSks").decode("utf-8")
y = base64.b64decode("c3Rkb3V0OiByZXN1bHQuc3Rkb3V0LAogICAgICAgICAgICAgICAgICAgICAgICBz" "dGRlcnI6IHJlc3VsdC5zdGRlcnIs").decode("utf-8")
if s.count(x) != 1: raise SystemExit("anchor count mismatch")
s = s.replace(x, y)
p.write_text(s, encoding="utf-8")
got = subprocess.check_output(["git", "hash-object", "Sources/RootBridge/RootBridge.swift"], text=True).strip()
if got != "48dba9fc750dcf748ce78bbfb6d97ead0a15b0fa": raise SystemExit("blob mismatch: " + got)
print("BLOB VERIFIED OK")
