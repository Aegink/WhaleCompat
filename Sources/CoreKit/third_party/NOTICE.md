# Third-party code and system dependencies

CoreKit does **not** vendor third-party source libraries in this directory.
The JSON parser/writer, XML plist parser/writer, ZIP/tar/deb handling,
SHA/MD5/CRC implementations, Mach-O editing, ad-hoc signing, and CodeResources
generation are implemented directly in `wc_*.cpp` and `wc_*.h`.

System dependencies:

- `zlib` (`-lz`): ZIP DEFLATE compression/decompression. zlib is distributed under
  the zlib license.
- `libzstd` / `liblzma`: loaded optionally with `dlopen` for zstd/xz compressed
  archives. CoreKit does not link them at build time and provides a clear
  unavailable-error path when the runtime libraries are absent.

The test suite uses LLVM 17 `clang`/`ld.lld`/`llvm-objdump`/`llvm-readobj` only
  to generate and independently inspect real arm64 Mach-O fixtures. These
  tools are not linked into the CoreKit product.
