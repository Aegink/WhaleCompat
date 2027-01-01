# WhaleCompat CoreKit

Linux-testable C++17 Mach-O/IPA/signing/injection kernel for WhaleCompat.
The public C ABI is declared in `wc_core_c.h`; the ObjC++ bridge is in
`../CoreBridge/WhaleCore.mm`.

## Build and test

```bash
Tests/corekit/run_tests.sh
```

The script uses `g++`/`gcc` and, when available, LLVM 17 at
`/home/user/toolchains/llvm17/bin` (override with `LLVM17_BIN`). It creates real
arm64 Mach-O fixtures, runs unit and end-to-end tests, and independently checks
generated load commands with `llvm-objdump` and `llvm-readobj`.

Individual binaries are written under `${WC_BUILD_DIR:-/tmp/wc-corekit-tests}`:

- `whale_core_cli` — command-line probe/extract/import/validate/run-plan driver.
- `test_core` — Mach-O, entitlement, signing, resource, dependency and
  pipeline unit tests.
- `test_whalesim_config` — pure-C WhaleSim configuration parser tests.
- `test_cancel` — C-API cooperative cancellation test.

## Scope notes

- CoreKit is pure C++17 and does not require Foundation, UIKit, CommonCrypto,
  or an Apple SDK for its Linux tests.
- `WhaleCore.mm` is a thin NSDictionary/JSON bridge and is not compiled on Linux.
- WhaleSim's runtime swizzling is iOS-only; its configuration parser is pure C
  and is tested on Linux.
- No iOS device or App Store validation is performed by these tests.
