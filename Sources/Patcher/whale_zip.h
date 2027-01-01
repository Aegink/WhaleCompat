// whale_zip.h - minimal, self-contained ZIP reader used by the WhaleCompat
// `convert` path.  Pure C++17 + zlib (no Foundation), so it can be syntax
// checked and functionally tested on Linux.
//
// It extracts a regular ZIP archive (the IPA container format) into a
// destination directory, preserving Unix permission bits and symlinks.
// It deliberately never executes anything from the archive.  Path traversal
// (absolute paths, `..` components) is rejected.
//
// This is a best-effort reader for the subset an IPA uses: stored (0) and
// deflated (8) entries, data descriptors are not needed because we seek the
// central directory.  ZIP64 extra fields are handled for sizes/offsets.
#pragma once

#include <zlib.h>

#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <string>
#include <vector>

namespace whalezip {

namespace detail {

inline uint16_t u16(const unsigned char *p) {
    return static_cast<uint16_t>(p[0] | (p[1] << 8));
}
inline uint32_t u32(const unsigned char *p) {
    return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) | (static_cast<uint32_t>(p[3]) << 24);
}
inline uint64_t u64(const unsigned char *p) {
    uint64_t v = 0;
    for (int i = 0; i < 8; ++i) v |= static_cast<uint64_t>(p[i]) << (8 * i);
    return v;
}

inline bool readAt(FILE *f, uint64_t off, void *buf, size_t n) {
    if (fseeko(f, static_cast<off_t>(off), SEEK_SET) != 0) return false;
    return fread(buf, 1, n, f) == n;
}

// Find the End of Central Directory record, searching the trailing 64KiB.
// Returns its file offset, or UINT64_MAX when absent.
inline uint64_t findEOCD(FILE *f, uint64_t size) {
    const size_t kScan = 65536 + 22;
    size_t len = static_cast<size_t>(std::min<uint64_t>(size, kScan));
    std::vector<unsigned char> tail(len);
    if (fseeko(f, static_cast<off_t>(size - len), SEEK_SET) != 0) return UINT64_MAX;
    if (fread(tail.data(), 1, len, f) != len) return UINT64_MAX;
    for (size_t i = len; i-- >= 4;) {
        if (tail[i] == 0x50 && tail[i + 1] == 0x4b && tail[i + 2] == 0x05 && tail[i + 3] == 0x06)
            return size - len + i;
    }
    return UINT64_MAX;
}

struct Entry {
    std::string name;
    uint64_t localOffset = 0;
    uint64_t compressedSize = 0;
    uint64_t uncompressedSize = 0;
    uint16_t method = 0;
    uint16_t flags = 0;
    uint32_t externalAttr = 0;
    bool isDirectory = false;
    bool isSymlink = false;
};

// Parse the central directory.  `eocdOff` is the EOCD offset; ZIP64 locator
// / record are followed when the classic fields are sentinels.
inline bool parseCentral(FILE *f, uint64_t eocdOff, std::vector<Entry> &out, std::string &err) {
    unsigned char eocd[22];
    if (!readAt(f, eocdOff, eocd, sizeof eocd)) { err = "cannot read EOCD"; return false; }
    uint16_t total = u16(eocd + 10);
    uint32_t cdSize = u32(eocd + 12);
    uint32_t cdOffset = u32(eocd + 16);

    if (total == 0xffff || cdOffset == 0xffffffff || cdSize == 0xffffffff) {
        // ZIP64 EOCD locator sits immediately before the classic EOCD.
        unsigned char loc[20];
        if (!readAt(f, eocdOff - 20, loc, sizeof loc) || u32(loc) != 0x07064b50) {
            err = "ZIP64 locator missing"; return false;
        }
        uint64_t z64eocd = u64(loc + 8);
        unsigned char z[56];
        if (!readAt(f, z64eocd, z, sizeof z) || u32(z) != 0x06064b50) {
            err = "ZIP64 EOCD missing"; return false;
        }
        total = static_cast<uint16_t>(u64(z + 32));
        cdSize = static_cast<uint32_t>(u64(z + 40));
        cdOffset = static_cast<uint32_t>(u64(z + 48));
    }

    std::vector<unsigned char> cd(cdSize);
    if (!readAt(f, cdOffset, cd.data(), cdSize)) { err = "cannot read central directory"; return false; }

    size_t p = 0;
    for (uint16_t i = 0; i < total; ++i) {
        if (p + 46 > cd.size() || u32(cd.data() + p) != 0x02014b50) {
            err = "central directory is corrupt"; return false;
        }
        Entry e;
        e.method = u16(cd.data() + p + 10);
        e.flags = u16(cd.data() + p + 8);
        e.compressedSize = u32(cd.data() + p + 20);
        e.uncompressedSize = u32(cd.data() + p + 24);
        uint16_t nameLen = u16(cd.data() + p + 28);
        uint16_t extraLen = u16(cd.data() + p + 30);
        uint16_t commentLen = u16(cd.data() + p + 32);
        e.externalAttr = u32(cd.data() + p + 38);
        e.localOffset = u32(cd.data() + p + 42);
        if (p + 46 + nameLen > cd.size()) { err = "central directory name truncated"; return false; }
        e.name.assign(reinterpret_cast<const char *>(cd.data() + p + 46), nameLen);

        // ZIP64 extra fields replace the sentinel sizes/offset.
        size_t ep = p + 46 + nameLen;
        size_t end = ep + extraLen;
        while (ep + 4 <= end) {
            uint16_t id = u16(cd.data() + ep);
            uint16_t sz = u16(cd.data() + ep + 2);
            if (id == 0x0001 && ep + 4 + sz <= end) {
                size_t q = ep + 4;
                if (e.uncompressedSize == 0xffffffff) { e.uncompressedSize = u64(cd.data() + q); q += 8; }
                if (e.compressedSize == 0xffffffff) { e.compressedSize = u64(cd.data() + q); q += 8; }
                if (e.localOffset == 0xffffffff) { e.localOffset = u64(cd.data() + q); q += 8; }
            }
            ep += 4 + sz;
        }

        uint32_t mode = (e.externalAttr >> 16) & 0xffff;
        e.isDirectory = (mode & 0170000) == 0040000 || (!e.name.empty() && e.name.back() == '/');
        e.isSymlink = (mode & 0170000) == 0120000;
        out.push_back(std::move(e));
        p += 46 + nameLen + extraLen + commentLen;
    }
    return true;
}

// Validate and join an archive entry name under dest.  Rejects absolute
// paths and `..` traversal.  Returns the absolute target path, or empty on
// rejection.
inline std::string safeJoin(const std::string &dest, const std::string &name) {
    std::string n = name;
    while (!n.empty() && (n.front() == '/' || n.front() == '\\')) n.erase(n.begin());
    // Normalize backslashes (some ZIP writers use them).
    for (char &c : n) if (c == '\\') c = '/';
    std::vector<std::string> parts;
    size_t start = 0;
    while (start <= n.size()) {
        size_t slash = n.find('/', start);
        std::string seg = n.substr(start, slash == std::string::npos ? std::string::npos : slash - start);
        if (seg.empty() || seg == ".") { /* skip */ }
        else if (seg == "..") return "";
        else parts.push_back(seg);
        if (slash == std::string::npos) break;
        start = slash + 1;
    }
    std::string out = dest;
    if (!out.empty() && out.back() != '/') out.push_back('/');
    for (const auto &s : parts) { out += s; out.push_back('/'); }
    if (!parts.empty()) out.pop_back();
    return out;
}

inline bool makeParents(const std::string &path) {
    size_t pos = 0;
    while (true) {
        size_t slash = path.find('/', pos + 1);
        if (slash == std::string::npos) break;
        std::string dir = path.substr(0, slash);
        if (dir.empty()) { pos = slash; continue; }
        if (mkdir(dir.c_str(), 0755) != 0 && errno != EEXIST) return false;
        pos = slash;
    }
    return true;
}

}  // namespace detail

// Extract `zipPath` into `destDir`.  Returns false and sets `err` on failure.
inline bool extract(const std::string &zipPath, const std::string &destDir, std::string &err) {
    FILE *f = fopen(zipPath.c_str(), "rb");
    if (!f) { err = "cannot open zip: " + zipPath; return false; }
    if (fseeko(f, 0, SEEK_END) != 0) { fclose(f); err = "cannot seek zip"; return false; }
    uint64_t size = static_cast<uint64_t>(ftello(f));

    uint64_t eocd = detail::findEOCD(f, size);
    if (eocd == UINT64_MAX) { fclose(f); err = "not a zip (no EOCD)"; return false; }

    std::vector<detail::Entry> entries;
    if (!detail::parseCentral(f, eocd, entries, err)) { fclose(f); return false; }

    if (mkdir(destDir.c_str(), 0755) != 0 && errno != EEXIST) {
        fclose(f); err = "cannot create destination: " + destDir; return false;
    }

    for (const detail::Entry &e : entries) {
        std::string target = detail::safeJoin(destDir, e.name);
        if (target.empty()) { err = "unsafe zip entry path: " + e.name; fclose(f); return false; }

        // Local header: 30 bytes + name + extra.
        unsigned char lh[30];
        if (!detail::readAt(f, e.localOffset, lh, sizeof lh) || detail::u32(lh) != 0x04034b50) {
            err = "bad local header for " + e.name; fclose(f); return false;
        }
        uint16_t nameLen = detail::u16(lh + 26);
        uint16_t extraLen = detail::u16(lh + 28);
        uint64_t dataOff = e.localOffset + 30 + nameLen + extraLen;

        if (e.isDirectory) {
            if (mkdir(target.c_str(), 0755) != 0 && errno != EEXIST) {
                err = "cannot create dir " + target; fclose(f); return false;
            }
            continue;
        }

        if (!detail::makeParents(target)) { err = "cannot create parents for " + target; fclose(f); return false; }

        std::vector<unsigned char> compressed(static_cast<size_t>(e.compressedSize));
        if (e.compressedSize && !detail::readAt(f, dataOff, compressed.data(), compressed.size())) {
            err = "cannot read entry data: " + e.name; fclose(f); return false;
        }

        std::vector<unsigned char> out;
        if (e.method == 0) {
            out = std::move(compressed);
        } else if (e.method == 8) {
            out.resize(static_cast<size_t>(e.uncompressedSize));
            z_stream zs;
            std::memset(&zs, 0, sizeof zs);
            if (inflateInit2(&zs, -15) != Z_OK) { err = "inflate init failed for " + e.name; fclose(f); return false; }
            zs.next_in = compressed.data();
            zs.avail_in = static_cast<uInt>(compressed.size());
            zs.next_out = out.data();
            zs.avail_out = static_cast<uInt>(out.size());
            int rc = inflate(&zs, Z_FINISH);
            inflateEnd(&zs);
            if (rc != Z_STREAM_END) { err = "inflate failed for " + e.name; fclose(f); return false; }
        } else {
            err = "unsupported compression method " + std::to_string(e.method) + " for " + e.name;
            fclose(f); return false;
        }

        if (e.isSymlink) {
            // The stored bytes are the link target.
            std::string linkTarget(reinterpret_cast<const char *>(out.data()), out.size());
            unlink(target.c_str());
            if (symlink(linkTarget.c_str(), target.c_str()) != 0) {
                err = "cannot symlink " + target + " -> " + linkTarget; fclose(f); return false;
            }
        } else {
            int fd = open(target.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
            if (fd < 0) { err = "cannot create file " + target; fclose(f); return false; }
            size_t done = 0;
            while (done < out.size()) {
                ssize_t n = write(fd, out.data() + done, out.size() - done);
                if (n <= 0) { close(fd); err = "write failed for " + target; fclose(f); return false; }
                done += static_cast<size_t>(n);
            }
            close(fd);
            uint32_t mode = (e.externalAttr >> 16) & 0xffff;
            if (mode & 0111) chmod(target.c_str(), 0755);
            else chmod(target.c_str(), 0644);
        }
    }

    fclose(f);
    return true;
}

}  // namespace whalezip
