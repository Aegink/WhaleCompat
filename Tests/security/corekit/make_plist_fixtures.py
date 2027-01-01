#!/usr/bin/env python3
"""Generate real Apple-format XML (with DOCTYPE) and binary bplist00 plists
so plist parser & entitlement pipeline tests exercise production formats."""
import plistlib
import sys
from pathlib import Path

out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)

base = {
    "CFBundleExecutable": "TestApp",
    "MinimumOSVersion": "15.0",
    "CFBundleVersion": "1",
    "CFBundleShortVersionString": "1.0",
}

def write_xml(name, obj):
    (out / name).write_bytes(plistlib.dumps(obj, fmt=plistlib.FMT_XML))

def write_bin(name, obj):
    (out / name).write_bytes(plistlib.dumps(obj, fmt=plistlib.FMT_BINARY))

safari = dict(base, CFBundleIdentifier="com.apple.mobilesafari")
ts = dict(base, CFBundleIdentifier="com.opa334.trollstore")
normal = dict(base, CFBundleIdentifier="com.example.app")
ext = dict(base, CFBundleIdentifier="com.example.app.shareext", CFBundleExecutable="TestExt")
ext["NSExtension"] = {"NSExtensionPointIdentifier": "com.apple.share-services"}

write_xml("safari_info.xml.plist", safari)
write_xml("normal_info.xml.plist", normal)
write_xml("ext_info.xml.plist", ext)
write_bin("safari_info.bin.plist", safari)
write_bin("ts_info.bin.plist", ts)
write_bin("normal_info.bin.plist", dict(normal, CFBundleName="普通测试App"))

main_ent = {
    "application-identifier": "TEAM1.com.example.app",
    "get-task-allow": True,
    "com.apple.private.security.no-sandbox": True,
    "com.apple.private.persona-mgmt": True,
    "keychain-access-groups": ["TEAM1.com.example.app"],
    "com.apple.developer.team-identifier": "TEAM1",
}
ext_ent = {
    "application-identifier": "TEAM1.com.example.app.shareext",
    "get-task-allow": True,
    "com.apple.private.security.container-required": False,
}
clean_ent = {"application-identifier": "TEAM1.com.example.app"}
write_xml("main_ent.plist", main_ent)
write_xml("ext_ent.plist", ext_ent)
write_xml("clean_ent.plist", clean_ent)
print("plist fixtures written to", out)
