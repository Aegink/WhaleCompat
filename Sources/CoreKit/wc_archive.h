// ZIP/tar/deb helpers.  No external command is required for ZIP/tar.gz.
#pragma once
#include "wc_common.h"

namespace wc {

struct ZipEntry {
    string name;
    uint32_t mode = 0644;
    uint64_t compressed_size = 0;
    uint64_t uncompressed_size = 0;
    uint32_t crc32 = 0;
    bool directory = false;
};

// Extraction resource limits.  The defaults are generous for phone app
// bundles but cap a single archive member / total uncompressed output so a
// decompression bomb cannot exhaust memory or fill the disk.  Tests may
// inject smaller values through the ExtractLimits overloads.
struct ExtractLimits {
    uint64_t maxEntries = 100000;                       // kMaxArchiveEntries
    uint64_t maxEntryBytes = 2ULL * 1024 * 1024 * 1024; // 2 GiB per member
    uint64_t maxTotalBytes = 4ULL * 1024 * 1024 * 1024; // 4 GiB per archive
    uint64_t diskReserveBytes = 64ULL * 1024 * 1024;    // 64 MiB write margin
};
extern const ExtractLimits kDefaultExtractLimits;

// Pure budget check: an entry of entryBytes may be written when
// totalWritten + entryBytes stays within maxTotalBytes and entryBytes
// itself is within maxEntryBytes.  Overflow-safe.  Returns false and fills
// err (when non-null) on violation.
bool check_extract_budget(uint64_t entryBytes, uint64_t totalWritten,
                          const ExtractLimits& lim, string* err = nullptr);

// Strict path join used by every zip/tar entry.  Rejects NUL bytes,
// absolute paths, backslashes, drive letters, any ".." segment, excessive
// depth/length, and any result that escapes base.  Leading "./" segments
// (common in deb data.tar) are accepted.  On success *out is the normalized
// absolute target inside base.
bool safe_archive_join(const string& base, const string& entry, string* out);

Result extract_zip(const string& zip_path, const string& dest_dir,
                   vector<string>* extracted = nullptr,
                   bool preserve_permissions = true,
                   const ExtractLimits& limits = kDefaultExtractLimits);
Result extract_zip_bytes(const vector<uint8_t>& zip, const string& dest_dir,
                         vector<string>* extracted = nullptr,
                         const ExtractLimits& limits = kDefaultExtractLimits);
Result create_zip(const string& source_dir, const string& zip_path,
                  const string& base_prefix = "");

Result extract_tar(const vector<uint8_t>& tar_bytes, const string& dest_dir,
                   vector<string>* extracted = nullptr,
                   const ExtractLimits& limits = kDefaultExtractLimits);
Result extract_tar_gz(const vector<uint8_t>& gz_bytes, const string& dest_dir,
                     vector<string>* extracted = nullptr,
                     const ExtractLimits& limits = kDefaultExtractLimits);
Result decompress_gzip(const vector<uint8_t>& in, vector<uint8_t>* out,
                       uint64_t maxOutBytes = kDefaultExtractLimits.maxEntryBytes);
Result decompress_zstd(const vector<uint8_t>& in, vector<uint8_t>* out,
                       uint64_t maxOutBytes = kDefaultExtractLimits.maxEntryBytes);
Result decompress_xz(const vector<uint8_t>& in, vector<uint8_t>* out,
                     uint64_t maxOutBytes = kDefaultExtractLimits.maxEntryBytes);

// ar(1) archive member.  GNU deb uses names such as debian-binary,
// control.tar.gz and data.tar.xz (possibly with a trailing slash).
struct ArMember { string name; vector<uint8_t> data; };
Result parse_ar(const vector<uint8_t>& ar, vector<ArMember>* members);
Result extract_deb(const string& deb_path, const string& out_dir,
                   vector<string>* extracted_files = nullptr,
                   string* data_archive = nullptr);

} // namespace wc
