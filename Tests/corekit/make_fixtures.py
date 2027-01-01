#!/usr/bin/env python3
"""Generate small real-world-style CoreKit test fixtures.

The Mach-O binaries themselves are produced by the shell test script with
clang/lld; this helper only builds IPA/deb/zip containers and plists.
"""
import argparse, os, pathlib, plistlib, shutil, tarfile, zipfile, io


def write_plist(path, data):
    path = pathlib.Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        plistlib.dump(data, f, fmt=plistlib.FMT_XML)


def make_ipa(a):
    root = pathlib.Path(a.out)
    if root.exists():
        shutil.rmtree(root)
    app = root / "Payload" / "Example.app"
    app.mkdir(parents=True)
    shutil.copy2(a.main, app / "Example")
    os.chmod(app / "Example", 0o755)
    write_plist(app / "Info.plist", {
        "CFBundleName": "Example", "CFBundleDisplayName": "Example",
        "CFBundleIdentifier": "com.example.original",
        "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
        "CFBundleExecutable": "Example", "MinimumOSVersion": "14.0",
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "DTPlatformName": "iphoneos", "DTPlatformVersion": "17.0",
    })

    ext = app / "PlugIns" / "Note.appex"
    ext.mkdir(parents=True)
    shutil.copy2(a.main, ext / "Note")
    os.chmod(ext / "Note", 0o755)
    write_plist(ext / "Info.plist", {
        "CFBundleName": "Note", "CFBundleIdentifier": "com.example.original.Note",
        "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
        "CFBundleExecutable": "Note", "MinimumOSVersion": "14.0",
        "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"},
    })

    fw = app / "Frameworks" / "Foo.framework"
    fw.mkdir(parents=True)
    shutil.copy2(a.main, fw / "Foo")
    os.chmod(fw / "Foo", 0o755)
    write_plist(fw / "Info.plist", {
        "CFBundleName": "Foo", "CFBundleIdentifier": "com.example.original.Foo",
        "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
        "CFBundleExecutable": "Foo", "MinimumOSVersion": "14.0",
    })

    (app / "Resources").mkdir()
    (app / "Resources" / "asset.txt").write_text("hello\n")
    (app / "Frameworks" / "libBundled.dylib").write_bytes(b"not a real mach-o resource\n")
    os.chmod(app / "Frameworks" / "libBundled.dylib", 0o755)

    ipa = root / "Example.ipa"
    with zipfile.ZipFile(ipa, "w", zipfile.ZIP_DEFLATED) as z:
        for p in sorted(app.rglob("*")):
            if p.is_file():
                z.write(p, p.relative_to(root).as_posix())
    print(ipa)


def make_deb(a):
    out = pathlib.Path(a.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    if out.exists():
        out.unlink()

    preinst = b"#!/bin/sh\necho preinst-ran > /tmp/wc-deb-preinst-ran\n"
    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w:gz") as tf:
        def add_bytes(name, content, mode=0o755):
            info = tarfile.TarInfo(name)
            info.size = len(content)
            info.mode = mode
            tf.addfile(info, io.BytesIO(content))

        add_bytes("./preinst", preinst, 0o755)
        dylib = pathlib.Path(a.plugin).read_bytes()
        add_bytes("./Library/MobileSubstrate/DynamicLibraries/WhaleSim.dylib", dylib)
        add_bytes("./Library/MobileSubstrate/DynamicLibraries/WhaleSim.plist",
                  b'{"Filter":{"Bundles":["com.example.original"]}}\n', 0o644)

    def ar_member(name, content):
        header = (name.encode().ljust(16) + b"0".ljust(12) + b"0".ljust(6) +
                  b"0".ljust(6) + b"100644".ljust(8) +
                  str(len(content)).encode().ljust(10) + b"`\n")
        return header + content + (b"\n" if len(content) % 2 else b"")

    deb = out
    deb.write_bytes(
        b"!<arch>\n" +
        ar_member("debian-binary", b"2.0\n") +
        ar_member("control.tar.gz", b"") +
        ar_member("data.tar.gz", data.getvalue())
    )
    print(deb)


def make_bad_zip(a):
    out = pathlib.Path(a.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    if out.exists():
        out.unlink()
    with zipfile.ZipFile(out, "w") as z:
        z.writestr("plugin.json",
                   '{"pluginId":"evil","entry":"evil.dylib"}\n')
        z.writestr("evil.dylib", b"not mach-o")
        # The extractor must reject this before writing outside dest.
        z.writestr("../../../../tmp/wc-zip-slip-evil", b"escaped\n")
    print(out)


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("ipa")
    p.add_argument("--main", required=True)
    p.add_argument("--plugin", required=True)
    p.add_argument("--out", required=True)
    p.set_defaults(func=make_ipa)

    p = sub.add_parser("deb")
    p.add_argument("--plugin", required=True)
    p.add_argument("--out", required=True)
    p.set_defaults(func=make_deb)

    p = sub.add_parser("bad-zip")
    p.add_argument("--out", required=True)
    p.set_defaults(func=make_bad_zip)

    a = ap.parse_args()
    a.func(a)


if __name__ == "__main__":
    main()
