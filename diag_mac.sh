#!/usr/bin/env bash
set -uo pipefail
git fetch origin main
git checkout -B main origin/main
find Scripts Tests -name '*.sh' -exec chmod +x {} +
for app in /Applications/Xcode_16.4.app /Applications/Xcode_*.app; do
  if [ -d "$app/Contents/Developer" ] && ! echo "$app" | grep -q beta; then
    export DEVELOPER_DIR="$app/Contents/Developer"
    break
  fi
done
export PATH="$DEVELOPER_DIR/usr/bin:$PATH"
xcodebuild -version > /tmp/xcv.txt 2>&1
python3 Scripts/generate_appicon.py > /tmp/icon.txt 2>&1 || true
for pkg in openssl@3 libarchive pkg-config; do
  brew list "$pkg" >/dev/null 2>&1 || brew install "$pkg"
done
OPENSSL_PREFIX="$(brew --prefix openssl@3)"
LIBARCHIVE_PREFIX="$(brew --prefix libarchive)"
export PKG_CONFIG_PATH="$OPENSSL_PREFIX/lib/pkgconfig:$LIBARCHIVE_PREFIX/lib/pkgconfig"
export CPPFLAGS="-I$OPENSSL_PREFIX/include -I$LIBARCHIVE_PREFIX/include"
export CFLAGS="-I$OPENSSL_PREFIX/include -I$LIBARCHIVE_PREFIX/include"
python3 -m pip install --quiet pyyaml || python3 -m pip install --quiet --break-system-packages pyyaml
python3 Scripts/fetch_deps.py > /tmp/fetch_deps.txt 2>&1 || true
bash Scripts/build.sh --release --no-bundled-engine --engine-version 0.6.10 > /tmp/diag_build.log 2>&1
RC=$?
{
  echo "BUILD_RC=$RC"
  cat /tmp/xcv.txt
  echo "--- ERRORS ---"
  grep -n -E -B2 -A6 "error:|BUILD FAILED|Command SwiftCompile failed|PhaseScriptExecution failed" /tmp/diag_build.log | head -n 300 || true
  echo "--- TAIL ---"
  tail -n 120 /tmp/diag_build.log
} > /tmp/report.txt
git config user.name bot
git config user.email bot@localhost
git checkout -B ci-errors origin/main
cp /tmp/report.txt ci-errors.txt
git add -f ci-errors.txt
git commit -m "ci-errors diagnostic"
git push --force origin HEAD:refs/heads/ci-errors
