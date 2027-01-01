import base64, subprocess
from pathlib import Path
EDITS = [
    ('Sources/App/Services/EnginePackRuntime.swift', 1,
     "dXNlckluZm9bVVJMU2Vzc2lvbi5Eb3dubG9hZFRhc2suUmVzdW1lRGF0YV0gYXM/" "IERhdGE=",
     "dXNlckluZm9bIk5TVVJMU2Vzc2lvbkRvd25sb2FkVGFza1Jlc3VtZURhdGEiXSBh" "cz8gRGF0YQ=="),
    ('Sources/App/Views/WorkspaceDetailView.swift', 1,
     "QnV0dG9uKCLliKDpmaTlt6XkvZzljLrojYnnqL8iLCByb2xlOiAuZGVzdHJ1Y3Rp" "dmUsIHN5c3RlbUltYWdlOiAidHJhc2giKQ==",
     "QnV0dG9uKCLliKDpmaTlt6XkvZzljLrojYnnqL8iLCBzeXN0ZW1JbWFnZTogInRy" "YXNoIiwgcm9sZTogLmRlc3RydWN0aXZlKQ=="),
    ('Sources/RootBridge/RootBridge.swift', 1,
     "Y29tcGFyaXNvbiAhPSBOU0NvbXBhcmlzb25SZXN1bHQub3JkZXJlZERlc2NlbmRp" "bmc=",
     "Y29tcGFyaXNvbiAhPSBDb21wYXJpc29uUmVzdWx0Lm9yZGVyZWREZXNjZW5kaW5n"),
    ('Sources/RootBridge/RootBridge.swift', 1,
     "c3Rkb3V0OiB3Y1N1YnByb2Nlc3NTdHJlYW0ocmVzdWx0LCBmYWxzZSksCiAgICAg" "ICAgICAgICAgICBzdGRlcnI6IHdjU3VicHJvY2Vzc1N0cmVhbShyZXN1bHQsIHRy" "dWUpLA==",
     "c3Rkb3V0OiByZXN1bHQuc3Rkb3V0LAogICAgICAgICAgICAgICAgc3RkZXJyOiBy" "ZXN1bHQuc3RkZXJyLA=="),
    ('Sources/RootBridge/RootBridge.swift', 1,
     "bGV0IGRhdGEgPSB3Y1N1YnByb2Nlc3NTdHJlYW0ocmVzdWx0LCBmYWxzZSkuZGF0" "YSh1c2luZzogLnV0Zjgp",
     "bGV0IGRhdGEgPSByZXN1bHQuc3Rkb3V0LmRhdGEodXNpbmc6IC51dGY4KQ=="),
]
EXPECTED = {'Sources/App/Services/EnginePackRuntime.swift': 'c60770cde49ce57014ae15399b7b60363baffaf9', 'Sources/App/Views/WorkspaceDetailView.swift': '75adcd5ce5792855457eec699efffde28056f749', 'Sources/RootBridge/RootBridge.swift': '65e735364dabfd14ae60353f27a1c7680a456612'}
byfile = {}
for p, cnt, xb, yb in EDITS:
    byfile.setdefault(p, []).append((base64.b64decode(xb).decode("utf-8"), base64.b64decode(yb).decode("utf-8"), cnt))
for p, items in byfile.items():
    fp = Path(p); s = fp.read_text(encoding="utf-8")
    for x, y, cnt in items:
        if s.count(x) != cnt: raise SystemExit("anchor count mismatch in " + p)
        s = s.replace(x, y)
    fp.write_text(s, encoding="utf-8")
for p, eb in EXPECTED.items():
    got = subprocess.check_output(["git", "hash-object", p], text=True).strip()
    if got != eb: raise SystemExit("blob mismatch in " + p + ": " + got)
print("ALL BLOBS VERIFIED OK")
