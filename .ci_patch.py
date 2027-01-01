import base64, subprocess
from pathlib import Path
EDITS = [
    ('Sources/App/Services/AppState.swift', 1,
     "cGx1Z2luLmZpbGVQYXRoLmxhc3RQYXRoQ29tcG9uZW50",
     "KHBsdWdpbi5maWxlUGF0aCBhcyBOU1N0cmluZykubGFzdFBhdGhDb21wb25lbnQ="),
    ('Sources/App/Services/AppSupport.swift', 1,
     "V2hhbGVDb3JlLnNoYTI1Nk9mRmlsZSh1cmwucGF0aCk=",
     "V2hhbGVDb3JlLnNoYTI1NihvZkZpbGU6IHVybC5wYXRoKQ=="),
    ('Sources/App/Services/EnginePackRuntime.swift', 1,
     "VVJMU2Vzc2lvbkRvd25sb2FkVGFza1Jlc3VtZURhdGE=",
     "VVJMU2Vzc2lvbi5Eb3dubG9hZFRhc2suUmVzdW1lRGF0YQ=="),
    ('Sources/App/Views/HistoryDiagnosticsView.swift', 1,
     "LmZpbGVJbXBvcnRlcihpc1ByZXNlbnRlZDogJHNob3dpbmdDcmFzaEltcG9ydGVy" "LCBhbGxvd2VkQ29udGVudFR5cGVzOiBbVVRUeXBlKGZpbGVuYW1lRXh0ZW5zaW9u" "OiAiaXBzIikgPz8gLmRhdGEsIC5kYXRhXSkgeyByZXN1bHQgaW4=",
     "LmZpbGVJbXBvcnRlcihpc1ByZXNlbnRlZDogJHNob3dpbmdDcmFzaEltcG9ydGVy" "LCBhbGxvd2VkQ29udGVudFR5cGVzOiBbVVRUeXBlKGZpbGVuYW1lRXh0ZW5zaW9u" "OiAiaXBzIikgPz8gLmRhdGEsIC5kYXRhXSwgYWxsb3dzTXVsdGlwbGVTZWxlY3Rp" "b246IGZhbHNlKSB7IHJlc3VsdCBpbg=="),
    ('Sources/App/Views/SettingsView.swift', 1,
     "LmZpbGVJbXBvcnRlcihpc1ByZXNlbnRlZDogJHNob3dpbmdEZWJJbXBvcnRlciwg" "YWxsb3dlZENvbnRlbnRUeXBlczogW1VUVHlwZShmaWxlbmFtZUV4dGVuc2lvbjog" "ImRlYiIpID8/IC5kYXRhLCAuZGF0YV0pIHsgcmVzdWx0IGlu",
     "LmZpbGVJbXBvcnRlcihpc1ByZXNlbnRlZDogJHNob3dpbmdEZWJJbXBvcnRlciwg" "YWxsb3dlZENvbnRlbnRUeXBlczogW1VUVHlwZShmaWxlbmFtZUV4dGVuc2lvbjog" "ImRlYiIpID8/IC5kYXRhLCAuZGF0YV0sIGFsbG93c011bHRpcGxlU2VsZWN0aW9u" "OiBmYWxzZSkgeyByZXN1bHQgaW4="),
    ('Sources/App/Views/InstalledAppsView.swift', 1,
     "LmZpbGVJbXBvcnRlcihpc1ByZXNlbnRlZDogJGltcG9ydGluZ0lQQSwgYWxsb3dl" "ZENvbnRlbnRUeXBlczogW1VUVHlwZShmaWxlbmFtZUV4dGVuc2lvbjogImlwYSIp" "ID8/IC5kYXRhLCBVVFR5cGUoZmlsZW5hbWVFeHRlbnNpb246ICJ0aXBhIikgPz8g" "LmRhdGFdKSB7IHJlc3VsdCBpbg==",
     "LmZpbGVJbXBvcnRlcihpc1ByZXNlbnRlZDogJGltcG9ydGluZ0lQQSwgYWxsb3dl" "ZENvbnRlbnRUeXBlczogW1VUVHlwZShmaWxlbmFtZUV4dGVuc2lvbjogImlwYSIp" "ID8/IC5kYXRhLCBVVFR5cGUoZmlsZW5hbWVFeHRlbnNpb246ICJ0aXBhIikgPz8g" "LmRhdGFdLCBhbGxvd3NNdWx0aXBsZVNlbGVjdGlvbjogZmFsc2UpIHsgcmVzdWx0" "IGlu"),
    ('Sources/App/Views/InstalledAppsView.swift', 1,
     "ICAgIHZhciBib2R5OiBzb21lIFZpZXcgewogICAgICAgIE5hdmlnYXRpb25WaWV3" "IHsKICAgICAgICAgICAgWlN0YWNrIHsKICAgICAgICAgICAgICAgIENvbG9yLndo" "YWxlQmFja2dyb3VuZC5pZ25vcmVzU2FmZUFyZWEoKQ==",
     "ICAgIHByaXZhdGUgdmFyIG5hdmlnYXRpb25TaGVsbDogc29tZSBWaWV3IHsKICAg" "ICAgICBOYXZpZ2F0aW9uVmlldyB7CiAgICAgICAgICAgIFpTdGFjayB7CiAgICAg" "ICAgICAgICAgICBDb2xvci53aGFsZUJhY2tncm91bmQuaWdub3Jlc1NhZmVBcmVh" "KCk="),
    ('Sources/App/Views/InstalledAppsView.swift', 1,
     "ICAgICAgICB9CiAgICAgICAgLm9uQXBwZWFyIHsgaWYgYXBwcy5pc0VtcHR5IHsg" "VGFzayB7IGF3YWl0IHJlbG9hZCgpIH0gfSB9",
     "ICAgICAgICB9CiAgICB9CgogICAgdmFyIGJvZHk6IHNvbWUgVmlldyB7CiAgICAg" "ICAgbmF2aWdhdGlvblNoZWxsCiAgICAgICAgICAgIC5vbkFwcGVhciB7IGlmIGFw" "cHMuaXNFbXB0eSB7IFRhc2sgeyBhd2FpdCByZWxvYWQoKSB9IH0gfQ=="),
    ('Sources/App/Views/WorkspaceDetailView.swift', 1,
     "LmZpbGVJbXBvcnRlcihpc1ByZXNlbnRlZDogJHNob3dpbmdDcmFzaEltcG9ydGVy" "LCBhbGxvd2VkQ29udGVudFR5cGVzOiBbVVRUeXBlKGZpbGVuYW1lRXh0ZW5zaW9u" "OiAiaXBzIikgPz8gLmRhdGEsIC5kYXRhXSkgeyByZXN1bHQgaW4=",
     "LmZpbGVJbXBvcnRlcihpc1ByZXNlbnRlZDogJHNob3dpbmdDcmFzaEltcG9ydGVy" "LCBhbGxvd2VkQ29udGVudFR5cGVzOiBbVVRUeXBlKGZpbGVuYW1lRXh0ZW5zaW9u" "OiAiaXBzIikgPz8gLmRhdGEsIC5kYXRhXSwgYWxsb3dzTXVsdGlwbGVTZWxlY3Rp" "b246IGZhbHNlKSB7IHJlc3VsdCBpbg=="),
    ('Sources/App/Views/WorkspaceDetailView.swift', 1,
     "VGV4dChGb3JtYXR0ZXJzLmJ5dGVzKGF2YWlsYWJsZSkpLmZvbnQoLmNhcHRpb24u" "Ym9sZCgpLmZvcmVncm91bmRDb2xvcihhdmFpbGFibGUgPCByZXF1aXJlbWVudCA/" "IC53aGFsZVJpc2sgOiAud2hhbGVHb29kKSk=",
     "VGV4dChGb3JtYXR0ZXJzLmJ5dGVzKGF2YWlsYWJsZSkpLmZvbnQoLmNhcHRpb24u" "Ym9sZCgpKS5mb3JlZ3JvdW5kQ29sb3IoYXZhaWxhYmxlIDwgcmVxdWlyZW1lbnQg" "PyBDb2xvci53aGFsZVJpc2sgOiBDb2xvci53aGFsZUdvb2Qp"),
    ('Sources/App/Views/WorkspaceDetailView.swift', 1,
     "ICAgIHZhciBib2R5OiBzb21lIFZpZXcgewogICAgICAgIE5hdmlnYXRpb25WaWV3" "IHs=",
     "ICAgIHByaXZhdGUgdmFyIG5hdmlnYXRpb25TaGVsbDogc29tZSBWaWV3IHsKICAg" "ICAgICBOYXZpZ2F0aW9uVmlldyB7"),
    ('Sources/App/Views/WorkspaceDetailView.swift', 1,
     "ICAgICAgICAuc2hlZXQoaXNQcmVzZW50ZWQ6ICRzaG93aW5nUGx1Z2luUGlja2Vy" "KSB7CiAgICAgICAgICAgIFBsdWdpblBpY2tlclNoZWV0KGRyYWZ0OiAkZHJhZnQs" "IHBsdWdpbnM6IGFwcFN0YXRlLnBsdWdpbnMpIHsKICAgICAgICAgICAgICAgIHN5" "bmNNYW51YWxQbGFuKCkKICAgICAgICAgICAgICAgIHBlcnNpc3QoKQogICAgICAg" "ICAgICB9CiAgICAgICAgfQogICAgICAgIC5jb25maXJtYXRpb25EaWFsb2coIuim" "huebluWQjOWQjeW6lOeUqO+8nyIsIGlzUHJlc2VudGVkOiAkc2hvd2luZ0ZvcmNl" "Q29uZmlybSwgdGl0bGVWaXNpYmlsaXR5OiAudmlzaWJsZSkgew==",
     "ICAgICAgICAuc2hlZXQoaXNQcmVzZW50ZWQ6ICRzaG93aW5nUGx1Z2luUGlja2Vy" "KSB7CiAgICAgICAgICAgIFBsdWdpblBpY2tlclNoZWV0KGRyYWZ0OiAkZHJhZnQs" "IHBsdWdpbnM6IGFwcFN0YXRlLnBsdWdpbnMpIHsKICAgICAgICAgICAgICAgIHN5" "bmNNYW51YWxQbGFuKCkKICAgICAgICAgICAgICAgIHBlcnNpc3QoKQogICAgICAg" "ICAgICB9CiAgICAgICAgfQogICAgfQoKICAgIHZhciBib2R5OiBzb21lIFZpZXcg" "ewogICAgICAgIG5hdmlnYXRpb25TaGVsbAogICAgICAgIC5jb25maXJtYXRpb25E" "aWFsb2coIuimhuebluWQjOWQjeW6lOeUqO+8nyIsIGlzUHJlc2VudGVkOiAkc2hv" "d2luZ0ZvcmNlQ29uZmlybSwgdGl0bGVWaXNpYmlsaXR5OiAudmlzaWJsZSkgew=="),
    ('Sources/RootBridge/RootBridge.swift', 1,
     "ICAgICAgICB2YXIgcGFyc2VFcnJvcjogTlNFcnJvcj8KICAgICAgICBsZXQgbWlu" "T1MgPSBXQ1N1YnByb2Nlc3MubWluaW11bU9TVmVyc2lvbkZvck1hY2hPKGF0UGF0" "aDogcGF0aCwgZXJyb3I6ICZwYXJzZUVycm9yKQ==",
     "ICAgICAgICBsZXQgbWluT1MgPSB0cnk/IFdDU3VicHJvY2Vzcy5taW5pbXVtT1NW" "ZXJzaW9uRm9yTWFjaE8oYXRQYXRoOiBwYXRoKQ=="),
    ('Sources/RootBridge/RootBridge.swift', 1,
     "Y29tcGFyaXNvbiAhPSAub3JkZXJlZERlc2NlbmRpbmc=",
     "Y29tcGFyaXNvbiAhPSBOU0NvbXBhcmlzb25SZXN1bHQub3JkZXJlZERlc2NlbmRp" "bmc="),
    ('Sources/RootBridge/RootBridge.swift', 7,
     "cmVzdWx0LnN0ZG91dA==",
     "d2NTdWJwcm9jZXNzU3RyZWFtKHJlc3VsdCwgZmFsc2Up"),
    ('Sources/RootBridge/RootBridge.swift', 5,
     "cmVzdWx0LnN0ZGVycg==",
     "d2NTdWJwcm9jZXNzU3RyZWFtKHJlc3VsdCwgdHJ1ZSk="),
    ('Sources/RootBridge/RootBridge.swift', 1,
     "cHJveHlDbGFzcy5wZXJmb3JtKHNlbGVjdG9yLCAiY29tLm9wYTMzNC5Ucm9sbFN0" "b3JlIik=",
     "cHJveHlDbGFzcy5wZXJmb3JtKHNlbGVjdG9yLCB3aXRoOiAiY29tLm9wYTMzNC5U" "cm9sbFN0b3JlIik="),
    ('Sources/RootBridge/RootBridge.swift', 1,
     "ICAgIHByaXZhdGUgZnVuYyBjdXJyZW50RW50aXRsZW1lbnRzKCkgLT4gW1N0cmlu" "ZzogQW55XT8gewogICAgICAgIHZhciBjb2RlOiBTZWNDb2RlPwogICAgICAgIGd1" "YXJkIFNlY0NvZGVDb3B5U2VsZihbXSwgJmNvZGUpID09IGVyclNlY1N1Y2Nlc3Ms" "IGxldCBjb2RlIGVsc2UgeyByZXR1cm4gbmlsIH0KCiAgICAgICAgdmFyIGluZm9y" "bWF0aW9uOiBDRkRpY3Rpb25hcnk/CiAgICAgICAgZ3VhcmQgU2VjQ29kZUNvcHlT" "aWduaW5nSW5mb3JtYXRpb24oY29kZSwga1NlY0NTU2lnbmluZ0luZm9ybWF0aW9u" "LCAmaW5mb3JtYXRpb24pID09IGVyclNlY1N1Y2Nlc3MsCiAgICAgICAgICAgICAg" "bGV0IGluZm8gPSBpbmZvcm1hdGlvbiBhcz8gW1N0cmluZzogQW55XSBlbHNlIHsK" "ICAgICAgICAgICAgcmV0dXJuIG5pbAogICAgICAgIH0KICAgICAgICByZXR1cm4g" "aW5mb1trU2VjQ29kZUluZm9FbnRpdGxlbWVudHNEaWN0IGFzIFN0cmluZ10gYXM/" "IFtTdHJpbmc6IEFueV0KICAgIH0=",
     "ICAgIHByaXZhdGUgZnVuYyBjdXJyZW50RW50aXRsZW1lbnRzKCkgLT4gW1N0cmlu" "ZzogQW55XT8gewogICAgICAgIGd1YXJkIGxldCBleGVjUGF0aCA9IEJ1bmRsZS5t" "YWluLmV4ZWN1dGFibGVQYXRoLAogICAgICAgICAgICAgIGxldCBkYXRhID0gdHJ5" "PyBEYXRhKGNvbnRlbnRzT2Y6IFVSTChmaWxlVVJMV2l0aFBhdGg6IGV4ZWNQYXRo" "KSksCiAgICAgICAgICAgICAgZGF0YS5jb3VudCA+IDMyIGVsc2UgeyByZXR1cm4g" "bmlsIH0KICAgICAgICBmdW5jIGJlMzIoXyBvOiBJbnQpIC0+IFVJbnQzMiB7CiAg" "ICAgICAgICAgIHJldHVybiAoVUludDMyKGRhdGFbb10pIDw8IDI0KSB8IChVSW50" "MzIoZGF0YVtvICsgMV0pIDw8IDE2KSB8IChVSW50MzIoZGF0YVtvICsgMl0pIDw8" "IDgpIHwgVUludDMyKGRhdGFbbyArIDNdKQogICAgICAgIH0KICAgICAgICBmdW5j" "IGxlMzIoXyBvOiBJbnQpIC0+IFVJbnQzMiB7CiAgICAgICAgICAgIHJldHVybiAo" "VUludDMyKGRhdGFbbyArIDNdKSA8PCAyNCkgfCAoVUludDMyKGRhdGFbbyArIDJd" "KSA8PCAxNikgfCAoVUludDMyKGRhdGFbbyArIDFdKSA8PCA4KSB8IFVJbnQzMihk" "YXRhW29dKQogICAgICAgIH0KICAgICAgICB2YXIgb2ZmID0gMAogICAgICAgIGlm" "IGJlMzIoMCkgPT0gMHhDQUZFQkFCRSAmJiBkYXRhLmNvdW50ID49IDI4IHsKICAg" "ICAgICAgICAgbGV0IG5mYXQgPSBJbnQoYmUzMig0KSkKICAgICAgICAgICAgZm9y" "IGkgaW4gMC4uPG5mYXQgewogICAgICAgICAgICAgICAgbGV0IGIgPSA4ICsgaSAq" "IDIwCiAgICAgICAgICAgICAgICBsZXQgY3B1dHlwZSA9IGJlMzIoYikKICAgICAg" "ICAgICAgICAgIGlmIGNwdXR5cGUgPT0gMHgwMTAwMDAwQyB8fCBjcHV0eXBlID09" "IDB4ODEwMDAwMEMgewogICAgICAgICAgICAgICAgICAgIG9mZiA9IEludChiZTMy" "KGIgKyA4KSkKICAgICAgICAgICAgICAgICAgICBicmVhawogICAgICAgICAgICAg" "ICAgfQogICAgICAgICAgICB9CiAgICAgICAgfQogICAgICAgIGd1YXJkIG9mZiA+" "PSAwLCBvZmYgKyAzMiA8PSBkYXRhLmNvdW50LCBsZTMyKG9mZikgPT0gMHhGRUVE" "RkFDRiBlbHNlIHsgcmV0dXJuIG5pbCB9CiAgICAgICAgbGV0IG5jbWRzID0gSW50" "KGxlMzIob2ZmICsgMTYpKQogICAgICAgIHZhciBsYyA9IG9mZiArIDMyCiAgICAg" "ICAgZm9yIF8gaW4gMC4uPG5jbWRzIHsKICAgICAgICAgICAgZ3VhcmQgbGMgKyAx" "NiA8PSBkYXRhLmNvdW50IGVsc2UgeyBicmVhayB9CiAgICAgICAgICAgIGxldCBj" "bWQgPSBsZTMyKGxjKQogICAgICAgICAgICBsZXQgY21kc2l6ZSA9IEludChsZTMy" "KGxjICsgNCkpCiAgICAgICAgICAgIGlmIGNtZCA9PSAweDFkIHsKICAgICAgICAg" "ICAgICAgIGxldCBjc09mZiA9IEludChsZTMyKGxjICsgOCkpCiAgICAgICAgICAg" "ICAgICBsZXQgY3NTaXplID0gSW50KGxlMzIobGMgKyAxMikpCiAgICAgICAgICAg" "ICAgICBndWFyZCBjc09mZiA+PSAwLCBjc1NpemUgPiAwLCBjc09mZiArIGNzU2l6" "ZSA8PSBkYXRhLmNvdW50IGVsc2UgeyByZXR1cm4gbmlsIH0KICAgICAgICAgICAg" "ICAgIGxldCBjcyA9IGRhdGEuc3ViZGF0YShpbjogY3NPZmYuLjwoY3NPZmYgKyBj" "c1NpemUpKQogICAgICAgICAgICAgICAgZ3VhcmQgbGV0IHNSYW5nZSA9IGNzLnJh" "bmdlKG9mOiBEYXRhKCI8P3htbCIudXRmOCkpLAogICAgICAgICAgICAgICAgICAg" "ICAgbGV0IGVSYW5nZSA9IGNzLnJhbmdlKG9mOiBEYXRhKCI8L3BsaXN0PiIudXRm" "OCkpLAogICAgICAgICAgICAgICAgICAgICAgc1JhbmdlLmxvd2VyQm91bmQgPCBl" "UmFuZ2UudXBwZXJCb3VuZCBlbHNlIHsgcmV0dXJuIG5pbCB9CiAgICAgICAgICAg" "ICAgICBsZXQgeG1sID0gY3Muc3ViZGF0YShpbjogc1JhbmdlLmxvd2VyQm91bmQu" "LjxlUmFuZ2UudXBwZXJCb3VuZCkKICAgICAgICAgICAgICAgIHJldHVybiAodHJ5" "PyBQcm9wZXJ0eUxpc3RTZXJpYWxpemF0aW9uLnByb3BlcnR5TGlzdChmcm9tOiB4" "bWwsIG9wdGlvbnM6IFtdLCBmb3JtYXQ6IG5pbCkpIGFzPyBbU3RyaW5nOiBBbnld" "CiAgICAgICAgICAgIH0KICAgICAgICAgICAgaWYgY21kc2l6ZSA8PSAwIHsgYnJl" "YWsgfQogICAgICAgICAgICBsYyArPSBjbWRzaXplCiAgICAgICAgfQogICAgICAg" "IHJldHVybiBuaWwKICAgIH0="),
    ('Sources/RootBridge/RootBridge.swift', 1,
     "aW1wb3J0IFNlY3VyaXR5Cg==",
     "aW1wb3J0IFNlY3VyaXR5Cgpwcml2YXRlIGZ1bmMgd2NTdWJwcm9jZXNzU3RyZWFt" "KF8gcmVzdWx0OiBXQ1N1YnByb2Nlc3NSZXN1bHQsIF8gaXNTdGRlcnI6IEJvb2wp" "IC0+IFN0cmluZyB7CiAgICBsZXQga2V5cyA9IGlzU3RkZXJyID8gWyJfX3N0ZGVy" "cnAiLCAic3RkZXJyIl0gOiBbIl9fc3Rkb3V0cCIsICJzdGRvdXQiXQogICAgZm9y" "IGtleSBpbiBrZXlzIHsKICAgICAgICBsZXQgc2VsID0gTlNTZWxlY3RvckZyb21T" "dHJpbmcoa2V5KQogICAgICAgIGlmIHJlc3VsdC5yZXNwb25kcyh0bzogc2VsKSB7" "CiAgICAgICAgICAgIHJldHVybiByZXN1bHQucGVyZm9ybShzZWwpPy50YWtlVW5y" "ZXRhaW5lZFZhbHVlKCkgYXM/IFN0cmluZyA/PyAiIgogICAgICAgIH0KICAgIH0K" "ICAgIHJldHVybiAiIgp9Cg=="),
]
EXPECTED = {
    'Sources/App/Services/AppState.swift': '72f03b8193de23e264dfd644490b7ee5a6e0713e',
    'Sources/App/Services/AppSupport.swift': 'e39853c02b427d9057a6d2112fbe7db689cbb465',
    'Sources/App/Services/EnginePackRuntime.swift': '3961948bfba15da6ff2b16f8ff6428edc233c472',
    'Sources/App/Views/HistoryDiagnosticsView.swift': '5d589cc58b6fb08048f3a4cb93c63ceca97b68f0',
    'Sources/App/Views/SettingsView.swift': 'aa1cee4f1368cdb3fd60b5edc7ca29266e760b39',
    'Sources/App/Views/InstalledAppsView.swift': '3e870cf4d7803f04c2d998fcc559d12f44bb20f0',
    'Sources/App/Views/WorkspaceDetailView.swift': 'e3c4c93be21bf29bcc2e121ce00a49e08a3c1999',
    'Sources/RootBridge/RootBridge.swift': 'dcfd038ed354c4470ed548617877c363a1d95ef1',
}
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
print("ALL 8 BLOBS VERIFIED OK")
