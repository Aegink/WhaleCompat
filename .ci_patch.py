from pathlib import Path
p = Path("Scripts/build.sh")
s = p.read_text()
old = '      "$WHALESIM_SRC" -o "$slice"\n'
new = '      "$WHALESIM_SRC" "$WHALESIM_DIR/WhaleSimConfig.c" -o "$slice"\n'
if s.count(old) != 1:
    raise SystemExit("anchor count mismatch: %d" % s.count(old))
p.write_text(s.replace(old, new, 1))
