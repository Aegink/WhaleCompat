import base64, subprocess
from pathlib import Path
p = Path("Sources/App/Services/AppSupport.swift")
s = p.read_text(encoding="utf-8")
x = base64.b64decode("ICAgICAgICBsZXQgY29yZSA9IHR5cGUob2Y6IFdoYWxlQ29yZSkKICAgICAgICBy" "ZXR1cm4gY29yZS5zaGEyNTYob2ZGaWxlOiB1cmwucGF0aCk=").decode("utf-8")
y = base64.b64decode("ICAgICAgICByZXR1cm4gKFdoYWxlQ29yZQogICAgICAgICAgICAuc2hhMjU2KG9m" "RmlsZTogdXJsLnBhdGgpKQ==").decode("utf-8")
if s.count(x) != 1: raise SystemExit("anchor count mismatch")
p.write_text(s.replace(x, y), encoding="utf-8")
got = subprocess.check_output(["git", "hash-object", "Sources/App/Services/AppSupport.swift"], text=True).strip()
if got != "fcf78135dd09f6ad1aa93d6becbba30c2338da55": raise SystemExit("blob mismatch: " + got)
subprocess.run(["python3", "Sources/App/tools/check_sources.py"], check=True)
print("BLOB VERIFIED OK")
