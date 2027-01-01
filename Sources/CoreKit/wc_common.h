// WhaleCompat CoreKit - common utilities.
// Copyright (C) 2026 WhaleCompat contributors.
// SPDX-License-Identifier: GPL-3.0-or-later
//
// This header is intentionally platform-neutral: the Linux unit tests and
// the iOS/macOS production build compile the same C++17 implementation.

#pragma once

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <sstream>
#include <string>
#include <vector>

namespace wc {

using std::string;
using std::vector;
using std::map;
using std::optional;
using std::set;
namespace fs = std::filesystem;

struct Result {
    bool ok = true;
    string error;
    int code = 0;
    Result() = default;
    Result(bool ok_, string error_ = "", int code_ = 0)
        : ok(ok_), error(std::move(error_)), code(code_) {}
    static Result success() { return Result(true); }
    static Result failure(string e, int code = 1) { return Result(false, std::move(e), code); }
    operator bool() const { return ok; }
};

string lower(string s);
string upper(string s);
string trim(const string& s);
string replace_all(string s, const string& from, const string& to);
vector<string> split(const string& s, const string& sep);
string join(const vector<string>& parts, const string& sep);
// Numeric dotted-version comparison.  Returns -1, 0, or 1.  Missing segments
// are treated as zero, so "15.0" == "15.0.0" and "15.9" < "15.10".
int compare_versions(const string& a, const string& b);
bool starts_with(const string& s, const string& p);
bool ends_with(const string& s, const string& p);
string base_name(const string& p);
string dir_name(const string& p);
string join_path(const string& a, const string& b);
string normalize_path(string p);
string relative_path(const string& base, const string& p);
bool is_within(const string& base, const string& target);
string to_hex(const uint8_t* p, size_t n);
string sha256_hex(const uint8_t* p, size_t n);
string sha1_hex(const uint8_t* p, size_t n);
string md5_hex(const uint8_t* p, size_t n);
string sha256_file(const string& path);
string sha1_file(const string& path);
string md5_file(const string& path);
uint32_t crc32_ieee(const uint8_t* p, size_t n, uint32_t crc = 0);
string read_file(const string& path, bool binary = true);
vector<uint8_t> read_bytes(const string& path);
Result write_file(const string& path, const string& data, bool binary = true);
Result write_bytes(const string& path, const vector<uint8_t>& data);
Result append_file(const string& path, const string& data);
bool file_exists(const string& p);
bool is_dir(const string& p);
bool is_file(const string& p);
uint64_t file_size(const string& p);
Result mkdirs(const string& p);
Result remove_all(const string& p);
Result copy_file(const string& from, const string& to, bool preserve_mode = true);
Result copy_tree(const string& from, const string& to);
vector<string> list_files(const string& dir, bool recursive = true);
vector<string> list_dirs(const string& dir);
int64_t disk_free_bytes(const string& path);
// Total capacity of the volume hosting path (f_blocks * f_frsize).
// Returns (uint64_t)-1 when statvfs fails.  Multiplication is overflow
// checked internally.
uint64_t disk_total_bytes(const string& path);
// Pure disk-budget gate used by the conversion pipeline.
//   peakNeed     = inputBytes * 4 + 512 MiB (unpack + Encore + resign + pack)
//   safetyReserve= max(8 GiB, totalBytes / 10)
// The function never touches the filesystem and is unit-testable with
// injected values.  On failure errMsg (when non-null) receives a Chinese
// human-readable explanation.
bool check_disk_budget_with_reserve(uint64_t inputBytes, uint64_t freeBytes,
                                    uint64_t totalBytes, string* errMsg = nullptr);
uint32_t unix_mode(const string& p);
Result set_unix_mode(const string& p, uint32_t mode);
string timestamp_iso();

// Minimal JSON value.  It supports object/array/string/number/bool/null and
// is sufficient for all WhaleCore C API and planJSON fields.
struct Json {
    enum Type { Null, Bool, Number, String, Array, Object } type = Null;
    bool b = false;
    double num = 0;
    string str;
    vector<Json> arr;
    map<string, Json> obj;

    Json() = default;
    Json(std::nullptr_t) : type(Null) {}
    Json(bool v) : type(Bool), b(v) {}
    Json(int v) : type(Number), num(v) {}
    Json(int64_t v) : type(Number), num(static_cast<double>(v)) {}
    Json(double v) : type(Number), num(v) {}
    Json(const char* v) : type(String), str(v ? v : "") {}
    Json(const string& v) : type(String), str(v) {}
    Json(vector<Json> v) : type(Array), arr(std::move(v)) {}
    Json(map<string, Json> v) : type(Object), obj(std::move(v)) {}
    Json(std::initializer_list<std::pair<const string, Json>> init) : type(Object) {
        for (const auto& p : init) obj[p.first] = p.second;
    }

    static Json object() { Json j; j.type = Object; return j; }
    static Json array() { Json j; j.type = Array; return j; }

    bool is_object() const { return type == Object; }
    bool is_array() const { return type == Array; }
    bool is_string() const { return type == String; }
    bool is_number() const { return type == Number; }
    bool is_bool() const { return type == Bool; }
    bool is_null() const { return type == Null; }
    bool has(const string& k) const { return type == Object && obj.count(k) > 0; }
    const Json& at(const string& k) const;
    Json& at(const string& k);
    string as_string(const string& def = "") const;
    int as_int(int def = 0) const;
    int64_t as_int64(int64_t def = 0) const;
    double as_double(double def = 0) const;
    bool as_bool(bool def = false) const;
    // Keyed object accessors.  These are intentionally named differently from
    // the value accessors because a single string argument would otherwise be
    // ambiguous between a default value and an object key.
    string getStr(const string& key,const string& def = "") const;
    int integer(const string& key,int def = 0) const;
    int64_t integer64(const string& key,int64_t def = 0) const;
    bool boolean(const string& key,bool def = false) const;
    string as_string(const string& key,const string& def) const;
    int as_int(const string& key,int def) const;
    int64_t as_int64(const string& key,int64_t def) const;
    bool as_bool(const string& key,bool def) const;
    vector<string> string_array() const;
    Json& set(const string& k, const Json& v);
    Json& set(const string& k, Json&& v);
    void push(const Json& v);
    string dump(int indent = 0) const;
    static optional<Json> parse(const string& text, string* err = nullptr);
};

// XML plist parser/writer.  The implementation intentionally keeps only the
// structures used by Apple Info.plist/entitlements/CodeResources files.
struct Plist {
    Json root;
    static optional<Plist> parse_xml(const string& text, string* err = nullptr);
    static optional<Plist> parse_data(const vector<uint8_t>& data, string* err = nullptr);
    static optional<Plist> parse_file(const string& path, string* err = nullptr);
    string to_xml() const;
    Result write_file(const string& path) const;
    const Json& get(const string& key) const;
    Json& get_or_create(const string& key);
};

struct ProgressEvent {
    string type = "log"; // stage|log|progress|error|done
    string stage;
    int percent = 0;
    string message;
    int code = 0;
};
using ProgressFn = std::function<void(const ProgressEvent&)>;

void emit(ProgressFn& fn, const string& type, const string& stage, int percent,
          const string& message, int code = 0);
void emit(const ProgressFn& fn, const string& type, const string& stage, int percent,
          const string& message, int code = 0);

// Process execution.  On Apple platforms posix_spawn is used; Linux test
// builds use fork/exec.  Output is line-buffered and forwarded.  cancel_flag
// is polled; when true the child receives SIGTERM and then SIGKILL.
struct ProcResult {
    int exit_code = -1;
    string out;
    string err;
    bool killed = false;
};
ProcResult run_process(const vector<string>& args,
                       const map<string, string>& env = {},
                       const string& cwd = "",
                       const ProgressFn& progress = nullptr,
                       const volatile bool* cancel = nullptr,
                       int timeout_seconds = 0);

} // namespace wc
