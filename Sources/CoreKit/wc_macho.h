// Mach-O parser/writer and offline dependency resolution.
#pragma once
#include "wc_common.h"

namespace wc {

enum MachArch { ARCH_UNKNOWN=0, ARCH_ARM64=1, ARCH_ARM64E=2, ARCH_X86_64=3 };

struct MachSection {
    string seg, name;
    uint64_t addr=0, size=0;
    uint32_t offset=0, align=0, reloff=0, nreloc=0, flags=0, reserved1=0, reserved2=0, reserved3=0;
};
struct MachSegment {
    string name;
    uint64_t vmaddr=0, vmsize=0, fileoff=0, filesize=0;
    uint32_t maxprot=0, initprot=0, nsects=0, flags=0;
    vector<MachSection> sections;
};
struct FatSlice {
    uint32_t cputype=0, cpusubtype=0;
    uint64_t offset=0, size=0;
};
struct MachCommand {
    uint32_t cmd=0, cmdsize=0, offset=0;
    vector<uint8_t> raw;
};
struct MachInfo {
    bool fat=false;
    vector<string> archs;
    uint32_t cputype=0, cpusubtype=0, filetype=0;
    uint32_t magic=0, headerSize=32;
    uint32_t ncmds=0, sizeofcmds=0, flags=0;
    string minOS, sdk, platform;
    uint32_t buildVersionCmd=0, versionMinCmd=0;
    vector<string> loadDylibs, weakDylibs, reexportDylibs, rpaths;
    uint32_t cryptid=0; uint64_t cryptoff=0, cryptsize=0;
    uint32_t codeSigOff=0, codeSigSize=0;
    uint32_t symoff=0, nsyms=0, stroff=0, strsize=0;
    uint32_t freeSpace=0;
    vector<MachSegment> segments;
    vector<MachCommand> commands;
    vector<string> symbols;
    map<string,bool> featureFlags;
    vector<string> highRiskSymbols;
    string path;
};

uint32_t encode_version(const string& x_y_z);
string decode_version(uint32_t v);
string arch_name(uint32_t cputype,uint32_t cpusubtype);

class MachoFile {
public:
    vector<uint8_t> data;
    MachInfo info;
    string path;

    static Result parse_file(const string& path, MachoFile* out);
    static Result parse_bytes(vector<uint8_t> bytes, const string& path, MachoFile* out);
    Result save(const string& out_path = "") const;
    Result save_in_place() const;

    // Returns true when a load command was added/updated.  existingAction is
    // "added", "upgraded", "already", or "weakened".
    Result add_dylib(const string& name, bool weak, string* action=nullptr);
    Result add_rpath(const string& path, string* action=nullptr);
    Result set_min_os(const string& version);
    Result remove_code_signature_command();
    Result add_placeholder_code_signature(uint32_t* dataoff);

    // Shift all file-backed offsets after header extension.  Exposed for tests.
    Result extend_header(size_t extra, size_t old_header_end);
    uint32_t header_end() const { return info.headerSize + info.sizeofcmds; }
    const MachCommand* find_command(uint32_t cmd) const;
    MachCommand* find_command(uint32_t cmd);
    Result refresh_info();

    static Result thin_arm64(const string& fat_path,const string& out_path,string* arch_used=nullptr);
    static Result fat_slices(const vector<uint8_t>& bytes, vector<FatSlice>* slices);
    static bool is_macho(const vector<uint8_t>& bytes);
    static bool is_fat(const vector<uint8_t>& bytes);

    // Expand @executable_path/@loader_path/@rpath for one binary context.
    // binaryDir is the directory containing the Mach-O being inspected.
    // rpaths are the rpaths of that same binary.  Strong loads that cannot be
    // resolved are errors; weak loads produce warnings.
    struct ResolvedLoad { string raw; string expanded; bool exists; bool weak; bool system; };
    static vector<ResolvedLoad> resolve_loads(const string& binary_path,
                                              const vector<string>& rpaths,
                                              const string& app_root);
};

// Recursively check a Mach-O and its local dependencies.  contextRoot is the
// .app root; each binary's own directory is used for @executable_path and
// @loader_path.
struct DependencyIssue { string binary; string load; string expanded; string kind; };
Result check_binary_dependencies(const string& binary_path,const string& app_root,
                                vector<DependencyIssue>* errors,
                                vector<DependencyIssue>* warnings,
                                set<string>* visited=nullptr);

// Extract the arm64 slice from a fat binary into a new file.  If input is
// already thin it is copied.
Result thin_to_arm64(const string& in,const string& out);

} // namespace wc
