// WhaleCompat CoreKit common implementation.
#include "wc_common.h"

#include <array>
#include <cerrno>
#include <cmath>
#include <cctype>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <limits>
#include <sstream>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#include <signal.h>
#include <poll.h>

#if defined(__APPLE__)
#include <spawn.h>
extern "C" char** environ;
#endif

namespace wc {

string lower(string s) {
    for (char& c : s) c = static_cast<char>(tolower(static_cast<unsigned char>(c)));
    return s;
}
string upper(string s) {
    for (char& c : s) c = static_cast<char>(toupper(static_cast<unsigned char>(c)));
    return s;
}
string trim(const string& s) {
    size_t a = 0, b = s.size();
    while (a < b && isspace(static_cast<unsigned char>(s[a]))) ++a;
    while (b > a && isspace(static_cast<unsigned char>(s[b - 1]))) --b;
    return s.substr(a, b - a);
}
string replace_all(string s, const string& from, const string& to) {
    if (from.empty()) return s;
    size_t p = 0;
    while ((p = s.find(from, p)) != string::npos) {
        s.replace(p, from.size(), to);
        p += to.size();
    }
    return s;
}
vector<string> split(const string& s, const string& sep) {
    vector<string> out;
    if (sep.empty()) { out.push_back(s); return out; }
    size_t p = 0;
    while (true) {
        size_t q = s.find(sep, p);
        if (q == string::npos) { out.push_back(s.substr(p)); break; }
        out.push_back(s.substr(p, q - p));
        p = q + sep.size();
    }
    return out;
}
string join(const vector<string>& parts, const string& sep) {
    string out;
    for (size_t i = 0; i < parts.size(); ++i) {
        if (i) out += sep;
        out += parts[i];
    }
    return out;
}
int compare_versions(const string& a, const string& b) {
    vector<string> pa = split(a, "."), pb = split(b, ".");
    size_t n = std::max(pa.size(), pb.size());
    for (size_t i = 0; i < n; ++i) {
        long long x = i < pa.size() ? strtoll(pa[i].c_str(), nullptr, 10) : 0;
        long long y = i < pb.size() ? strtoll(pb[i].c_str(), nullptr, 10) : 0;
        if (x < y) return -1;
        if (x > y) return 1;
    }
    return 0;
}
bool starts_with(const string& s, const string& p) { return s.size() >= p.size() && s.compare(0, p.size(), p) == 0; }
bool ends_with(const string& s, const string& p) { return s.size() >= p.size() && s.compare(s.size()-p.size(), p.size(), p) == 0; }
string base_name(const string& p) {
    string x = normalize_path(p);
    while (x.size() > 1 && x.back() == '/') x.pop_back();
    auto i = x.find_last_of('/');
    return i == string::npos ? x : x.substr(i + 1);
}
string dir_name(const string& p) {
    string x = normalize_path(p);
    auto i = x.find_last_of('/');
    if (i == string::npos) return ".";
    if (i == 0) return "/";
    return x.substr(0, i);
}
string join_path(const string& a, const string& b) {
    if (a.empty()) return b;
    if (b.empty()) return a;
    if (b[0] == '/') return b;
    if (a.back() == '/') return a + b;
    return a + "/" + b;
}
string normalize_path(string p) {
    if (p.empty()) return ".";
    bool abs = p[0] == '/';
    vector<string> parts;
    for (auto& x : split(p, "/")) {
        if (x.empty() || x == ".") continue;
        if (x == "..") { if (!parts.empty() && parts.back() != "..") parts.pop_back(); else if (!abs) parts.push_back(".."); }
        else parts.push_back(x);
    }
    string out = abs ? "/" : "";
    for (size_t i = 0; i < parts.size(); ++i) { if (i) out += '/'; out += parts[i]; }
    if (out.empty()) out = abs ? "/" : ".";
    return out;
}
string relative_path(const string& base, const string& p) {
    fs::path b(normalize_path(base)), x(normalize_path(p));
    std::error_code ec;
    auto r = fs::relative(x, b, ec);
    if (ec) return normalize_path(p);
    return r.generic_string();
}
bool is_within(const string& base, const string& target) {
    string b = normalize_path(base), t = normalize_path(target);
    if (b == "/") return starts_with(t, "/");
    return t == b || starts_with(t, b + "/");
}

string to_hex(const uint8_t* p, size_t n) {
    static const char* h = "0123456789abcdef";
    string s; s.resize(n * 2);
    for (size_t i = 0; i < n; ++i) { s[2*i]=h[p[i]>>4]; s[2*i+1]=h[p[i]&15]; }
    return s;
}

namespace {
struct ShaCtx { uint32_t h[5]; uint64_t len; uint8_t buf[64]; };
uint32_t rotl(uint32_t x, int n) { return (x << n) | (x >> (32-n)); }
uint32_t rotr(uint32_t x, int n) { return (x >> n) | (x << (32-n)); }
void sha1_block(ShaCtx& c, const uint8_t* p) {
    uint32_t w[80];
    for (int i=0;i<16;i++) w[i]=(p[i*4]<<24)|(p[i*4+1]<<16)|(p[i*4+2]<<8)|p[i*4+3];
    for (int i=16;i<80;i++) w[i]=rotl(w[i-3]^w[i-8]^w[i-14]^w[i-16],1);
    uint32_t a=c.h[0],b=c.h[1],d=c.h[2],e=c.h[3],f=c.h[4];
    for (int i=0;i<80;i++) {
        uint32_t k, g;
        if(i<20){k=0x5A827999;g=(b&d)|((~b)&e);}
        else if(i<40){k=0x6ED9EBA1;g=b^d^e;}
        else if(i<60){k=0x8F1BBCDC;g=(b&d)|(b&e)|(d&e);}
        else {k=0xCA62C1D6;g=b^d^e;}
        uint32_t t=rotl(a,5)+g+f+k+w[i];
        f=e;e=d;d=c.h[2];c.h[2]=b;b=a;a=t;
    }
    c.h[0]+=a;c.h[1]+=b;c.h[2]+=d;c.h[3]+=e;c.h[4]+=f;
}
string sha1_final(const uint8_t* data, size_t n) {
    ShaCtx c{{0x67452301,0xEFCDAB89,0x98BADCFE,0x10325476,0xC3D2E1F0},0,{}};
    size_t i=0;
    for(;i+64<=n;i+=64){sha1_block(c,data+i);c.len+=64;}
    uint8_t last[64]; memset(last,0,sizeof(last));
    memcpy(last,data+i,n-i); last[n-i]=0x80;
    uint64_t bits=(c.len+n)*8;
    for(int k=0;k<8;k++) last[56+k]=bits>>(56-8*k);
    sha1_block(c,last);
    uint8_t out[20];
    for(int j=0;j<5;j++){out[j*4]=c.h[j]>>24;out[j*4+1]=c.h[j]>>16;out[j*4+2]=c.h[j]>>8;out[j*4+3]=c.h[j];}
    return to_hex(out,20);
}
}

string sha1_hex(const uint8_t* p, size_t n) { return sha1_final(p,n); }

string sha256_hex(const uint8_t* data, size_t n) {
    static const uint32_t K[64]={
0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2};
    uint32_t h[8]={0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
    uint64_t len=0; size_t i=0;
    auto block=[&](const uint8_t* q){
        uint32_t w[64];
        for(int t=0;t<16;t++) w[t]=(q[t*4]<<24)|(q[t*4+1]<<16)|(q[t*4+2]<<8)|q[t*4+3];
        for(int t=16;t<64;t++){
            uint32_t s0=rotr(w[t-15],7)^rotr(w[t-15],18)^(w[t-15]>>3);
            uint32_t s1=rotr(w[t-2],17)^rotr(w[t-2],19)^(w[t-2]>>10);
            w[t]=w[t-16]+s0+w[t-7]+s1;
        }
        uint32_t a=h[0],b=h[1],c=h[2],d=h[3],e=h[4],f=h[5],g=h[6],hh=h[7];
        for(int t=0;t<64;t++){
            uint32_t S1=rotr(e,6)^rotr(e,11)^rotr(e,25);
            uint32_t ch=(e&f)^((~e)&g);
            uint32_t t1=hh+S1+ch+K[t]+w[t];
            uint32_t S0=rotr(a,2)^rotr(a,13)^rotr(a,22);
            uint32_t maj=(a&b)^(a&c)^(b&c);
            uint32_t t2=S0+maj;
            hh=g;g=f;f=e;e=d+t1;d=c;c=b;b=a;a=t1+t2;
        }
        h[0]+=a;h[1]+=b;h[2]+=c;h[3]+=d;h[4]+=e;h[5]+=f;h[6]+=g;h[7]+=hh;
    };
    for(;i+64<=n;i+=64){block(data+i);len+=64;}
    uint8_t last[128]; memset(last,0,sizeof(last));
    memcpy(last,data+i,n-i); last[n-i]=0x80;
    uint64_t bits=(len+n)*8;
    int pad = (n-i)<56 ? 64 : 128;
    for(int k=0;k<8;k++) last[pad-8+k]=bits>>(56-8*k);
    block(last);
    if(pad==128) block(last+64);
    uint8_t out[32];
    for(int j=0;j<8;j++){out[j*4]=h[j]>>24;out[j*4+1]=h[j]>>16;out[j*4+2]=h[j]>>8;out[j*4+3]=h[j];}
    return to_hex(out,32);
}
string md5_hex(const uint8_t* data, size_t n) {
    // RFC1321 compact implementation.
    static const int SHIFT[4][4]={{7,12,17,22},{5,9,14,20},{4,11,16,23},{6,10,15,21}};
    auto S=[&](int j){ return SHIFT[j/16][j%4]; };
    static const uint32_t K[64]={0xd76aa478,0xe8c7b756,0x242070db,0xc1bdceee,0xf57c0faf,0x4787c62a,0xa8304613,0xfd469501,
        0x698098d8,0x8b44f7af,0xffff5bb1,0x895cd7be,0x6b901122,0xfd987193,0xa679438e,0x49b40821,
        0xf61e2562,0xc040b340,0x265e5a51,0xe9b6c7aa,0xd62f105d,0x02441453,0xd8a1e681,0xe7d3fbc8,
        0x21e1cde6,0xc33707d6,0xf4d50d87,0x455a14ed,0xa9e3e905,0xfcefa3f8,0x676f02d9,0x8d2a4c8a,
        0xfffa3942,0x8771f681,0x6d9d6122,0xfde5380c,0xa4beea44,0x4bdecfa9,0xf6bb4b60,0xbebfbc70,
        0x289b7ec6,0xeaa127fa,0xd4ef3085,0x04881d05,0xd9d4d039,0xe6db99e5,0x1fa27cf8,0xc4ac5665,
        0xf4292244,0x432aff97,0xab9423a7,0xfc93a039,0x655b59c3,0x8f0ccc92,0xffeff47d,0x85845dd1,
        0x6fa87e4f,0xfe2ce6e0,0xa3014314,0x4e0811a1,0xf7537e82,0xbd3af235,0x2ad7d2bb,0xeb86d391};
    uint32_t a0=0x67452301,b0=0xefcdab89,c0=0x98badcfe,d0=0x10325476;
    uint64_t bits=n*8; size_t i=0;
    auto block=[&](const uint8_t* p){
        uint32_t m[16]; for(int j=0;j<16;j++) m[j]=p[j*4]|(p[j*4+1]<<8)|(p[j*4+2]<<16)|(p[j*4+3]<<24);
        uint32_t a=a0,b=b0,c=c0,d=d0;
        for(int j=0;j<64;j++){
            uint32_t f,g;
            if(j<16){f=(b&c)|((~b)&d);g=j;}
            else if(j<32){f=(d&b)|((~d)&c);g=(5*j+1)%16;}
            else if(j<48){f=b^c^d;g=(3*j+5)%16;}
            else {f=c^(b|(~d));g=(7*j)%16;}
            uint32_t tmp=d; d=c; c=b; b=b+rotl(a+f+K[j]+m[g],S(j)); a=tmp;
        }
        a0+=a;b0+=b;c0+=c;d0+=d;
    };
    for(;i+64<=n;i+=64) block(data+i);
    uint8_t last[128]; memset(last,0,sizeof(last)); memcpy(last,data+i,n-i); last[n-i]=0x80;
    int pad=(n-i)<56?64:128;
    for(int k=0;k<8;k++) last[pad-8+k]=bits>>(56-8*k);
    block(last); if(pad==128) block(last+64);
    uint8_t out[16]; uint32_t v[4]={a0,b0,c0,d0};
    for(int j=0;j<4;j++) for(int k=0;k<4;k++) out[j*4+k]=v[j]>>(8*k);
    return to_hex(out,16);
}

string sha256_file(const string& path) {
    // IPA files are processed as file-backed bytes in this toolkit; the
    // one-shot implementation avoids platform CryptoKit/CommonCrypto.
    string all = read_file(path);
    return sha256_hex(reinterpret_cast<const uint8_t*>(all.data()), all.size());
}
string sha1_file(const string& path){ auto d=read_bytes(path); return sha1_hex(d.data(),d.size()); }
string md5_file(const string& path){ auto d=read_bytes(path); return md5_hex(d.data(),d.size()); }

uint32_t crc32_ieee(const uint8_t* p, size_t n, uint32_t crc) {
    static uint32_t table[256]; static bool init=false;
    if(!init){for(uint32_t i=0;i<256;i++){uint32_t c=i;for(int k=0;k<8;k++)c=(c&1)?(0xEDB88320u^(c>>1)):(c>>1);table[i]=c;}init=true;}
    crc ^= 0xffffffffu;
    for(size_t i=0;i<n;i++) crc=table[(crc^p[i])&255]^(crc>>8);
    return crc^0xffffffffu;
}

string read_file(const string& path, bool) {
    std::ifstream f(path, std::ios::binary);
    if(!f) return "";
    return string((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
}
vector<uint8_t> read_bytes(const string& path) {
    std::ifstream f(path, std::ios::binary); vector<uint8_t> out;
    if(!f) return out;
    f.seekg(0,std::ios::end); std::streamoff n=f.tellg();
    if(n<0) return out;
    f.seekg(0);
    out.resize(static_cast<size_t>(n));
    if(n>0) f.read(reinterpret_cast<char*>(out.data()), n);
    if(!f && !f.eof()) out.clear();
    return out;
}
Result write_file(const string& path, const string& data, bool) {
    return write_bytes(path, vector<uint8_t>(data.begin(), data.end()));
}
Result write_bytes(const string& path, const vector<uint8_t>& data) {
    if(auto r=mkdirs(dir_name(path)); !r) return r;
    std::ofstream f(path, std::ios::binary|std::ios::trunc);
    if(!f) return Result::failure("无法写入文件: "+path);
    f.write(reinterpret_cast<const char*>(data.data()), (std::streamsize)data.size());
    if(!f) return Result::failure("写入失败: "+path);
    return Result::success();
}
Result append_file(const string& path, const string& data) {
    std::ofstream f(path, std::ios::binary|std::ios::app); if(!f) return Result::failure("无法追加文件");
    f<<data; return f?Result::success():Result::failure("追加失败");
}
bool file_exists(const string& p){ std::error_code ec; return fs::exists(p,ec); }
bool is_dir(const string& p){ std::error_code ec; return fs::is_directory(p,ec); }
bool is_file(const string& p){ std::error_code ec; return fs::is_regular_file(p,ec); }
uint64_t file_size(const string& p){ std::error_code ec; return fs::file_size(p,ec); }
Result mkdirs(const string& p){ std::error_code ec; fs::create_directories(p,ec); return ec?Result::failure(ec.message()):Result::success(); }
Result remove_all(const string& p){ std::error_code ec; fs::remove_all(p,ec); return ec?Result::failure(ec.message()):Result::success(); }
Result copy_file(const string& from, const string& to, bool preserve_mode) {
    if(auto r=mkdirs(dir_name(to));!r) return r;
    std::error_code ec; fs::copy_file(from,to,fs::copy_options::overwrite_existing,ec);
    if(ec) return Result::failure("复制失败 "+from+" -> "+to+": "+ec.message());
    if(preserve_mode){ struct stat st{}; if(::stat(from.c_str(),&st)==0) ::chmod(to.c_str(),st.st_mode & 07777); }
    return Result::success();
}
Result copy_tree(const string& from, const string& to) {
    std::error_code ec; fs::create_directories(to,ec);
    for(auto& e: fs::recursive_directory_iterator(from,ec)) {
        string rel=relative_path(from,e.path().string());
        string dst=join_path(to,rel);
        if(e.is_directory()){ if(auto r=mkdirs(dst);!r) return r; }
        else if(e.is_regular_file()){ if(auto r=copy_file(e.path().string(),dst);!r) return r; }
    }
    return Result::success();
}
vector<string> list_files(const string& dir, bool recursive) {
    vector<string> out; std::error_code ec;
    if(!fs::exists(dir,ec)) return out;
    if(recursive){
        for(auto& e: fs::recursive_directory_iterator(dir,ec)) if(e.is_regular_file(ec)) out.push_back(e.path().string());
    } else {
        for(auto& e: fs::directory_iterator(dir,ec)) if(e.is_regular_file(ec)) out.push_back(e.path().string());
    }
    std::sort(out.begin(),out.end()); return out;
}
vector<string> list_dirs(const string& dir) {
    vector<string> out; std::error_code ec;
    for(auto& e: fs::directory_iterator(dir,ec)) if(e.is_directory(ec)) out.push_back(e.path().string());
    std::sort(out.begin(),out.end()); return out;
}
int64_t disk_free_bytes(const string& path) {
    struct statvfs s{}; if(statvfs(path.c_str(),&s)!=0) return -1;
    return (int64_t)s.f_bavail*(int64_t)s.f_frsize;
}
uint64_t disk_total_bytes(const string& path) {
    struct statvfs s{}; if(statvfs(path.c_str(),&s)!=0) return UINT64_MAX;
    // Overflow-safe product (f_blocks/f_frsize are unsigned long).
    if(s.f_frsize != 0 && s.f_blocks > UINT64_MAX / s.f_frsize) return UINT64_MAX;
    return (uint64_t)s.f_blocks * (uint64_t)s.f_frsize;
}

static string human_bytes(uint64_t bytes) {
    const char* units[]={"B","KB","MB","GB","TB"};
    double v=(double)bytes; int u=0;
    while(v>=1024.0 && u<4){ v/=1024.0; ++u; }
    char buf[64]; snprintf(buf,sizeof(buf),"%.1f%s",v,units[u]);
    return buf;
}

bool check_disk_budget_with_reserve(uint64_t inputBytes, uint64_t freeBytes,
                                    uint64_t totalBytes, string* errMsg) {
    const uint64_t kMiB=1024ULL*1024ULL;
    const uint64_t kGiB=1024ULL*1024ULL*1024ULL;
    // peakNeed = input*4 + 512MiB, overflow-checked.
    uint64_t peakNeed=0;
    if(inputBytes > (UINT64_MAX - 512ULL*kMiB)/4) {
        if(errMsg) *errMsg="输入文件过大，无法估算磁盘峰值需求";
        return false;
    }
    peakNeed=inputBytes*4 + 512ULL*kMiB;
    // Fixed 8GiB safety floor (totalBytes kept in signature for API compatibility; 10% of a
    // 256GB volume is ~25.6GB, which falsely blocks phones with >14GB free).
    (void)totalBytes;
    uint64_t eightGiB = uint64_t(8)*kGiB;
    uint64_t safetyReserve = eightGiB;
    uint64_t required=0;
    if(peakNeed > UINT64_MAX - safetyReserve) {
        if(errMsg) *errMsg="磁盘峰值需求计算溢出";
        return false;
    }
    required=peakNeed+safetyReserve;
    if(freeBytes >= required) return true;
    if(errMsg){
        *errMsg="磁盘空间不足：转换峰值约需 "+human_bytes(peakNeed)+
                 "，安全底线 "+human_bytes(safetyReserve)+
                 "，当前可用 "+human_bytes(freeBytes)+
                 "（至少保留 8GiB 安全底线）。请清理缓存/旧产物后再转换。";
    }
    return false;
}
uint32_t unix_mode(const string& p){ struct stat st{}; if(stat(p.c_str(),&st)!=0) return 0644; return st.st_mode & 07777; }
Result set_unix_mode(const string& p, uint32_t mode){ if(chmod(p.c_str(),mode)!=0) return Result::failure("chmod failed"); return Result::success(); }
string timestamp_iso(){ time_t t=time(nullptr); struct tm tmv{}; gmtime_r(&t,&tmv); char b[32]; strftime(b,sizeof(b),"%Y-%m-%dT%H:%M:%SZ",&tmv); return b; }

// ---------- JSON ----------
const Json& Json::at(const string& k) const { static Json null; auto it=obj.find(k); return it==obj.end()?null:it->second; }
Json& Json::at(const string& k){ return obj[k]; }
string Json::as_string(const string& def) const { return type==String?str:def; }
int Json::as_int(int def) const { return type==Number?(int)num:def; }
int64_t Json::as_int64(int64_t def) const { return type==Number?(int64_t)num:def; }
double Json::as_double(double def) const { return type==Number?num:def; }
bool Json::as_bool(bool def) const { return type==Bool?b:def; }
string Json::as_string(const string& key,const string& def) const { return has(key)?at(key).as_string(def):def; }
int Json::as_int(const string& key,int def) const { return has(key)?at(key).as_int(def):def; }
int64_t Json::as_int64(const string& key,int64_t def) const { return has(key)?at(key).as_int64(def):def; }
bool Json::as_bool(const string& key,bool def) const { return has(key)?at(key).as_bool(def):def; }
string Json::getStr(const string& key,const string& def) const { return as_string(key,def); }
int Json::integer(const string& key,int def) const { return as_int(key,def); }
int64_t Json::integer64(const string& key,int64_t def) const { return as_int64(key,def); }
bool Json::boolean(const string& key,bool def) const { return as_bool(key,def); }
vector<string> Json::string_array() const { vector<string> r; if(type==Array) for(auto& v:arr) r.push_back(v.as_string()); return r; }
Json& Json::set(const string& k, const Json& v){ type=Object; obj[k]=v; return *this; }
Json& Json::set(const string& k, Json&& v){ type=Object; obj[k]=std::move(v); return *this; }
void Json::push(const Json& v){ type=Array; arr.push_back(v); }

namespace {
struct JParser {
    const string& s; size_t p=0; string err;
    JParser(const string& x):s(x){}
    void ws(){while(p<s.size()&&isspace((unsigned char)s[p]))++p;}
    bool fail(string e){err=std::move(e);return false;}
    bool parse(Json& out){ ws(); if(p>=s.size()) return fail("empty json"); return value(out); }
    bool value(Json& out){
        ws(); if(p>=s.size()) return fail("unexpected end");
        char c=s[p];
        if(c=='{') return object(out);
        if(c=='[') return array(out);
        if(c=='"'){ string x; if(string_(x)){out=x;return true;} return false; }
        if(c=='t'||c=='f'){ if(s.compare(p,4,"true")==0){p+=4;out=true;return true;} if(s.compare(p,5,"false")==0){p+=5;out=false;return true;} return fail("bad bool"); }
        if(s.compare(p,4,"null")==0){p+=4;out=Json();return true;}
        return number(out);
    }
    bool string_(string& out){
        if(s[p++]!='"') return fail("expected string");
        while(p<s.size()){
            char c=s[p++];
            if(c=='"') return true;
            if(c=='\\'){ if(p>=s.size()) return fail("bad escape"); char e=s[p++]; switch(e){case '"':out+='"';break;case '\\':out+='\\';break;case '/':out+='/';break;case 'b':out+='\b';break;case 'f':out+='\f';break;case 'n':out+='\n';break;case 'r':out+='\r';break;case 't':out+='\t';break;case 'u':{
                if(p+4>s.size()) return fail("bad unicode");
                unsigned u=(unsigned)strtoul(s.substr(p,4).c_str(),nullptr,16);
                p+=4;
                if(u>=0xD800&&u<=0xDBFF&&p+6<=s.size()&&s[p]=='\\'&&s[p+1]=='u'){ unsigned l=(unsigned)strtoul(s.substr(p+2,4).c_str(),nullptr,16); p+=6; u=0x10000+((u-0xD800)<<10)+(l-0xDC00);} 
                char buf[5]; int n=0; if(u<0x80) buf[n++]=u; else if(u<0x800){buf[n++]=0xC0|(u>>6);buf[n++]=0x80|(u&63);} else if(u<0x10000){buf[n++]=0xE0|(u>>12);buf[n++]=0x80|((u>>6)&63);buf[n++]=0x80|(u&63);} else {buf[n++]=0xF0|(u>>18);buf[n++]=0x80|((u>>12)&63);buf[n++]=0x80|((u>>6)&63);buf[n++]=0x80|(u&63);} out.append(buf,n); break;}
                default: out+=e;
            }} else out+=c;
        }
        return fail("unterminated string");
    }
    bool number(Json& out){
        size_t q=p; if(s[p]=='-') ++p; while(p<s.size()&&(isdigit((unsigned char)s[p])||s[p]=='.'||s[p]=='e'||s[p]=='E'||s[p]=='+'||s[p]=='-')) ++p;
        if(p==q) return fail("bad number");
        string t=s.substr(q,p-q); char* end=nullptr; double v=strtod(t.c_str(),&end); if(end==t.c_str()) return fail("bad number"); out=v; return true;
    }
    bool object(Json& out){
        out=Json::object(); ++p; ws(); if(p<s.size()&&s[p]=='}'){++p;return true;}
        while(true){
            ws(); string k; if(!string_(k)) return false; ws(); if(p>=s.size()||s[p++]!=':') return fail("expected colon");
            Json v; if(!value(v)) return false; out.obj[k]=std::move(v); ws();
            if(p>=s.size()) return fail("unterminated object");
            if(s[p]==','){++p;continue;} if(s[p]=='}'){++p;return true;} return fail("expected comma");
        }
    }
    bool array(Json& out){
        out=Json::array(); ++p; ws(); if(p<s.size()&&s[p]==']'){++p;return true;}
        while(true){ Json v; if(!value(v)) return false; out.arr.push_back(std::move(v)); ws(); if(p>=s.size()) return fail("unterminated array"); if(s[p]==','){++p;continue;} if(s[p]==']'){++p;return true;} return fail("expected comma"); }
    }
};
void dump_string(string& out,const string& s){
    out+='"'; for(unsigned char c:s){ switch(c){case '"':out+="\\\"";break;case '\\':out+="\\\\";break;case '\n':out+="\\n";break;case '\r':out+="\\r";break;case '\t':out+="\\t";break;default: if(c<0x20){char b[8];snprintf(b,sizeof(b),"\\u%04x",c);out+=b;} else out+=(char)c;} } out+='"';
}
void dump_json(string& out,const Json& j,int ind,int depth){
    string pad(ind*depth,' '), pad2(ind*(depth+1),' ');
    switch(j.type){
      case Json::Null: out+="null"; break;
      case Json::Bool: out+=j.b?"true":"false"; break;
      case Json::Number: { std::ostringstream o; o<<std::setprecision(17)<<j.num; out+=o.str(); break; }
      case Json::String: dump_string(out,j.str); break;
      case Json::Array:
        if(j.arr.empty()){out+="[]";break;} out+="[\n";
        for(size_t i=0;i<j.arr.size();i++){out+=pad2;dump_json(out,j.arr[i],ind,depth+1);if(i+1<j.arr.size())out+=',';out+='\n';} out+=pad+']'; break;
      case Json::Object:
        if(j.obj.empty()){out+="{}";break;} out+="{\n"; size_t i=0;
        for(auto& [k,v]:j.obj){out+=pad2;dump_string(out,k);out+=": ";dump_json(out,v,ind,depth+1);if(++i<j.obj.size())out+=',';out+='\n';} out+=pad+'}'; break;
    }
}
} // namespace

string Json::dump(int indent) const { string out; dump_json(out,*this,indent,0); return out; }
optional<Json> Json::parse(const string& text, string* err) { JParser p(text); Json j; if(!p.parse(j)){if(err)*err=p.err;return std::nullopt;} return j; }

// ---------- XML plist ----------
namespace {
struct XNode { string name; map<string,string> attrs; string text; vector<XNode> children; };
struct XParser {
    string s; size_t p=0; string err;
    XParser(string x):s(std::move(x)){}
    void ws(){while(p<s.size()&&isspace((unsigned char)s[p]))++p;}
    // Skip whitespace, processing instructions (<?...?>), comments (<!--...-->)
    // and DOCTYPE (<!DOCTYPE ...>, optionally with [...] internal subset).
    // Must LOOP so consecutive declarations (xml decl followed by DOCTYPE) are
    // both skipped before we try to read the root element.
    bool skip_misc(){
        while(true){
            ws();
            if(p>=s.size()) return true;
            if(s[p]!='<') return true;
            if(s.compare(p,2,"<?")==0){
                size_t e=s.find("?>",p+2); if(e==string::npos) return false;
                p=e+2; continue;
            }
            if(s.compare(p,4,"<!--")==0){
                size_t e=s.find("-->",p+4); if(e==string::npos) return false;
                p=e+3; continue;
            }
            if(s.size()-p>=9 && s.compare(p,9,"<!DOCTYPE")==0){
                size_t q=p+9; int depth=0; char quote=0;
                for(;q<s.size();++q){
                    char ch=s[q];
                    if(quote){ if(ch==quote) quote=0; continue; }
                    if(ch=='"'||ch=='\''){ quote=ch; continue; }
                    if(ch=='[') depth++;
                    else if(ch==']'){ if(depth>0) depth--; }
                    else if(ch=='>' && depth==0){ break; }
                }
                if(q>=s.size()) return false;
                p=q+1; continue;
            }
            return true;
        }
    }
    void skip_decl(){ (void)skip_misc(); }
    bool parse(XNode& root){
        while(p<s.size()){
            if(!skip_misc()) return false;
            ws();
            if(p>=s.size()) return true;
            if(s[p]!='<'){ ++p; continue; }
            if(p+1>=s.size()) return false;
            if(s[p+1]=='/') return true;
            XNode n;
            if(!open_tag(n)) return false;
            if(n.attrs.count("/") && n.attrs["/"]=="1"){ root.children.push_back(std::move(n)); return true; }
            if(!parse_children(n)) return false;
            root.children.push_back(std::move(n));
            return true;
        }
        return true;
    }
    bool parse_children(XNode& n){
        while(p<s.size()){
            if(!skip_misc()) return false;
            ws();
            size_t next=s.find('<',p);
            if(next==string::npos){ n.text=unesc(trim(s.substr(p))); p=s.size(); return false; }
            string text=trim(s.substr(p,next-p));
            if(!text.empty()) n.text=unesc(text);
            p=next;
            if(p+1>=s.size()) return false;
            if(s.compare(p,2,"</")==0){
                size_t e=s.find('>',p); if(e==string::npos) return false;
                string close=trim(s.substr(p+2,e-p-2));
                p=e+1;
                return close==n.name;
            }
            XNode c;
            if(!open_tag(c)) return false;
            if(c.attrs.count("/") && c.attrs["/"]=="1"){ n.children.push_back(std::move(c)); continue; }
            if(!parse_children(c)) return false;
            n.children.push_back(std::move(c));
        }
        return false;
    }
    bool open_tag(XNode& n){
        if(p>=s.size()||s[p]!='<') return false;
        p++; // '<'
        size_t e=s.find('>',p); if(e==string::npos)return false;
        string t=s.substr(p,e-p); p=e+1;
        if(!t.empty()&&t.back()=='/'){t.pop_back(); n.attrs["/"]="1";}
        size_t sp=t.find_first_of(" \t\r\n");
        n.name=trim(t.substr(0,sp));
        if(n.name.empty() || n.name[0]=='!' || n.name[0]=='?') return false;
        string attrs=sp==string::npos?"":t.substr(sp+1);
        size_t q=0; while(q<attrs.size()){ while(q<attrs.size()&&isspace((unsigned char)attrs[q]))q++; if(q>=attrs.size())break; size_t a=attrs.find('=',q); if(a==string::npos)break; string k=trim(attrs.substr(q,a-q)); q=a+1; while(q<attrs.size()&&isspace((unsigned char)attrs[q]))q++; if(q>=attrs.size()||attrs[q]!='"')break; q++; size_t b=attrs.find('"',q); if(b==string::npos)break; n.attrs[k]=unesc(attrs.substr(q,b-q)); q=b+1; }
        return true;
    }
    static string unesc(string x){ string o; for(size_t i=0;i<x.size();i++){if(x[i]=='&'&&i+1<x.size()){if(x.compare(i+1,3,"amp")==0){o+='&';i+=4;}else if(x.compare(i+1,3,"lt")==0){o+='<';i+=3;}else if(x.compare(i+1,3,"gt")==0){o+='>';i+=3;}else if(x.compare(i+1,5,"quot")==0){o+='"';i+=5;}else if(x.compare(i+1,4,"apos")==0){o+='\'';i+=4;}else o+=x[i];}else o+=x[i];} return o; }
};
Json node_json(const XNode& n) {
    if(n.name=="plist" && !n.children.empty()) return node_json(n.children[0]);
    if(n.name=="dict"){ Json o=Json::object(); for(size_t i=0;i+1<n.children.size();i+=2){ string k=n.children[i].text; o.set(k,node_json(n.children[i+1])); } return o; }
    if(n.name=="array"){ Json a=Json::array(); for(auto& c:n.children) a.push(node_json(c)); return a; }
    if(n.name=="true") return true;
    if(n.name=="false") return false;
    if(n.name=="integer") return Json(static_cast<int64_t>(strtoll(n.text.c_str(),nullptr,10)));
    if(n.name=="real") return Json(strtod(n.text.c_str(),nullptr));
    if(n.name=="string") return Json(n.text);
    if(n.name=="data") return Json(n.text);
    if(n.name=="date") return Json(n.text);
    return Json(n.text);
}
void xml_escape(string& out,const string& s){ for(char c:s){ if(c=='&')out+="&amp;"; else if(c=='<')out+="&lt;"; else if(c=='>')out+="&gt;"; else if(c=='"')out+="&quot;"; else out+=c; } }
void write_node(string& out,const Json& j,const string& tag,int depth) {
    string pad(depth,'\t');
    switch(j.type){
      case Json::Object:
        out+=pad+"<dict>\n"; for(auto& [k,v]:j.obj){out+=pad+"\t<key>";xml_escape(out,k);out+="</key>\n";write_node(out,v,"",depth+1);} out+=pad+"</dict>\n"; break;
      case Json::Array:
        out+=pad+"<array>\n"; for(auto&v:j.arr) write_node(out,v,"",depth+1); out+=pad+"</array>\n"; break;
      case Json::Bool: out+=pad+(j.b?"<true/>":"<false/>")+"\n"; break;
      case Json::Number: {
        std::ostringstream o;
        if(std::floor(j.num)==j.num && std::fabs(j.num)<9e18){ o<<(long long)j.num; out+=pad+"<integer>"+o.str()+"</integer>\n"; }
        else { o<<j.num; out+=pad+"<real>"+o.str()+"</real>\n"; }
        break;
      }
      default: out+=pad+"<string>"; xml_escape(out,j.as_string()); out+="</string>\n";
    }
}
} // namespace

optional<Plist> Plist::parse_xml(const string& text, string* err) {
    XParser xp(text); XNode doc;
    if(!xp.parse(doc)){ if(err)*err="plist parse failed"; return std::nullopt; }
    const XNode* rootNode=nullptr;
    for(const auto& c:doc.children){ if(c.name=="plist"){ rootNode=&c; break; } }
    if(!rootNode){ for(const auto& c:doc.children){ if(!c.name.empty()&&c.name[0]!='!'){ rootNode=&c; break; } } }
    if(!rootNode || (rootNode->name=="plist" && rootNode->children.empty())){ if(err)*err="plist has no root element"; return std::nullopt; }
    Plist p; p.root=node_json(rootNode->name=="plist"?rootNode->children[0]:*rootNode); return p;
}

// Minimal, bounds-checked bplist00 reader.  Uses strict budgets on recursion
// depth, visited node count and decoded byte size so crafted DAG-shaped binary
// plists cannot blow up memory or CPU exponentially.
namespace {
struct BPlistReader {
    const vector<uint8_t>& b;
    size_t objStart=0, objEnd=0;
    uint64_t numObjects=0, topIndex=0;
    size_t offsetIntSize=0, objRefSize=0;
    vector<uint64_t> offsets;
    vector<uint8_t> state; // 0=unvisited, 1=visiting, 2=done
    vector<Json> memo;
    uint64_t visitedBudget=0, byteBudget=0;

    explicit BPlistReader(const vector<uint8_t>& data):b(data),state(),memo(){}

    uint64_t beUInt(size_t pos, size_t len, bool* ok=nullptr) const {
        if(pos>b.size() || len>b.size()-pos || len>8){ if(ok)*ok=false; return 0; }
        uint64_t v=0; for(size_t i=0;i<len;i++) v=(v<<8)|b[pos+i];
        if(ok)*ok=true;
        return v;
    }

    bool lengthAt(size_t& pos, uint8_t info, uint64_t* out) const {
        if(info<0xF){ *out=info; return pos<=objEnd; }
        if(pos>=objEnd) return false;
        uint8_t m=b[pos++];
        if((m>>4)!=0x1 || (m&0xF)>3) return false;
        size_t sz=size_t(1)<<(m&0xF);
        if(pos+sz>objEnd) return false;
        *out=beUInt(pos,sz); pos+=sz;
        return true;
    }

    static void appendUtf8(string& out, uint32_t cp){
        if(cp<0x80) out.push_back(char(cp));
        else if(cp<0x800){ out.push_back(char(0xC0|(cp>>6))); out.push_back(char(0x80|(cp&0x3F))); }
        else if(cp<0x10000){ out.push_back(char(0xE0|(cp>>12))); out.push_back(char(0x80|((cp>>6)&0x3F))); out.push_back(char(0x80|(cp&0x3F))); }
        else { out.push_back(char(0xF0|(cp>>18))); out.push_back(char(0x80|((cp>>12)&0x3F))); out.push_back(char(0x80|((cp>>6)&0x3F))); out.push_back(char(0x80|(cp&0x3F))); }
    }

    optional<Json> decode(uint64_t idx, int depth){
        if(idx>=numObjects || depth>256) return std::nullopt;
        if(state[idx]==2) return memo[idx];
        if(state[idx]==1) return std::nullopt; // cycle
        if(--visitedBudget==0) return std::nullopt;
        size_t pos=offsets[idx];
        if(pos>=objEnd) return std::nullopt;
        uint8_t marker=b[pos++];
        uint8_t type=marker>>4, info=marker&0xF;
        state[idx]=1;
        Json result;
        if(type==0x0){
            if(info==0x8) result=Json(false);
            else if(info==0x9) result=Json(true);
            else result=Json(nullptr);
        } else if(type==0x1){
            if(info>3) return std::nullopt;
            size_t sz=size_t(1)<<info;
            if(pos+sz>objEnd) return std::nullopt;
            int64_t v=(int64_t)beUInt(pos,sz);
            if(sz<8 && (v & (int64_t(1)<<(sz*8-1)))) v |= -((int64_t(1))<<(sz*8)); // sign extend
            result=Json(v); pos+=sz;
        } else if(type==0x2){
            if(info==2 && pos+4<=objEnd){
                uint32_t u=(uint32_t)beUInt(pos,4); float f; std::memcpy(&f,&u,4);
                if(!std::isfinite(f)) return std::nullopt;
                result=Json((double)f); pos+=4;
            } else if(info==3 && pos+8<=objEnd){
                uint64_t u=beUInt(pos,8); double d; std::memcpy(&d,&u,8);
                if(!std::isfinite(d)) return std::nullopt;
                result=Json(d); pos+=8;
            } else return std::nullopt;
        } else if(type==0x4 || type==0x5){
            uint64_t len=0;
            if(!lengthAt(pos,info,&len)) return std::nullopt;
            if(len>objEnd-pos) return std::nullopt;
            if(len>byteBudget) return std::nullopt;
            byteBudget-=len;
            string s((const char*)b.data()+pos,(size_t)len);
            result=Json(s); pos+=(size_t)len;
        } else if(type==0x6){
            uint64_t chars=0;
            if(!lengthAt(pos,info,&chars) || chars>byteBudget/2 || chars*2>objEnd-pos) return std::nullopt;
            byteBudget-=chars*2;
            string s; s.reserve((size_t)chars*2);
            for(uint64_t i=0;i<chars;i++){
                uint32_t u=(uint32_t)beUInt(pos+(size_t)i*2,2); 
                if(u>=0xD800 && u<=0xDBFF && i+1<chars){
                    uint32_t lo=(uint32_t)beUInt(pos+(size_t)(i+1)*2,2);
                    if(lo>=0xDC00 && lo<=0xDFFF){ u=0x10000+((u-0xD800)<<10)+(lo-0xDC00); i++; }
                    else u=0xFFFD;
                } else if(u>=0xDC00 && u<=0xDFFF) u=0xFFFD;
                appendUtf8(s,u);
            }
            result=Json(s); pos+=(size_t)chars*2;
        } else if(type==0xA || type==0xB){
            uint64_t count=0;
            if(!lengthAt(pos,info,&count) || count>(objEnd-pos)/objRefSize) return std::nullopt;
            result=Json::array();
            for(uint64_t i=0;i<count;i++){
                uint64_t ref=beUInt(pos+(size_t)i*objRefSize,objRefSize);
                if(ref>=numObjects) return std::nullopt;
                auto child=decode(ref,depth+1);
                if(!child) return std::nullopt;
                result.push(*child);
            }
        } else if(type==0xD){
            uint64_t count=0;
            if(!lengthAt(pos,info,&count) || count>(objEnd-pos)/(2*objRefSize)) return std::nullopt;
            result=Json::object();
            size_t valBase=pos+(size_t)count*objRefSize;
            for(uint64_t i=0;i<count;i++){
                uint64_t kr=beUInt(pos+(size_t)i*objRefSize,objRefSize);
                uint64_t vr=beUInt(valBase+(size_t)i*objRefSize,objRefSize);
                if(kr>=numObjects || vr>=numObjects) return std::nullopt;
                auto k=decode(kr,depth+1);
                auto v=decode(vr,depth+1);
                if(!k || !v || !k->is_string()) return std::nullopt;
                result.set(k->str,*v);
            }
        } else return std::nullopt;
        state[idx]=2; memo[idx]=result; pos=pos; return result;
    }

    optional<Json> parse(){
        if(b.size()<40) return std::nullopt;
        const size_t tr=b.size()-32;
        if(std::memcmp(b.data()+tr,"bplist00",8)!=0 && (tr<8 || std::memcmp(b.data(),"bplist00",8)!=0)) return std::nullopt;
        offsetIntSize=b[tr+6]; objRefSize=b[tr+7];
        if(offsetIntSize<1||offsetIntSize>8||objRefSize<1||objRefSize>8) return std::nullopt;
        numObjects=beUInt(tr+8,8); topIndex=beUInt(tr+16,8); uint64_t tableOff=beUInt(tr+24,8);
        if(numObjects==0 || numObjects>10000000ULL || topIndex>=numObjects) return std::nullopt;
        if(tableOff>tr || numObjects>(tr-tableOff)/offsetIntSize) return std::nullopt;
        objStart=8; objEnd=(size_t)tableOff;
        offsets.resize((size_t)numObjects);
        for(uint64_t i=0;i<numObjects;i++){
            uint64_t off=beUInt((size_t)tableOff+(size_t)i*offsetIntSize,offsetIntSize);
            if(off<objStart || off>=objEnd) return std::nullopt;
            offsets[(size_t)i]=off;
        }
        state.assign((size_t)numObjects,0); memo.resize((size_t)numObjects);
        visitedBudget=4000000; byteBudget=256ULL*1024*1024;
        return decode(topIndex,0);
    }
};
} // namespace

optional<Plist> Plist::parse_data(const vector<uint8_t>& data, string* err){
    if(data.empty()){ if(err)*err="empty plist"; return std::nullopt; }
    if(data.size()>=8 && std::memcmp(data.data(),"bplist00",8)==0){
        BPlistReader r(data);
        auto root=r.parse();
        if(!root){ if(err)*err="invalid binary plist"; return std::nullopt; }
        Plist p; p.root=*root; return p;
    }
    // Allow UTF-8 BOM before XML declaration.
    size_t off=(data.size()>=3 && data[0]==0xEF && data[1]==0xBB && data[2]==0xBF)?3:0;
    return parse_xml(string((const char*)data.data()+off,data.size()-off),err);
}
optional<Plist> Plist::parse_file(const string& path, string* err){
    auto d=read_bytes(path);
    if(d.empty()){ if(err)*err="empty plist"; return std::nullopt; }
    return parse_data(d,err);
}
string Plist::to_xml() const {
    string out="<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n";
    write_node(out,root,"",0); out+="</plist>\n"; return out;
}
Result Plist::write_file(const string& path) const { return wc::write_file(path,to_xml()); }
const Json& Plist::get(const string& key) const { static Json n; return root.has(key)?root.at(key):n; }
Json& Plist::get_or_create(const string& key){ if(!root.is_object()) root=Json::object(); return root.at(key); }

void emit(ProgressFn& fn,const string& type,const string& stage,int percent,const string& message,int code){ if(fn) fn({type,stage,percent,message,code}); }
void emit(const ProgressFn& fn,const string& type,const string& stage,int percent,const string& message,int code){ if(fn) fn({type,stage,percent,message,code}); }

ProcResult run_process(const vector<string>& args,const map<string,string>& env,const string& cwd,const ProgressFn& progress,const volatile bool* cancel,int timeout) {
    ProcResult r; if(args.empty()){r.exit_code=-1;r.err="empty command";return r;}
    map<string,string> fullEnv;
    for(char** e=environ;e&&*e;e++){ string kv=*e; auto p=kv.find('='); if(p!=string::npos) fullEnv[kv.substr(0,p)]=kv.substr(p+1); }
    for(auto&[k,v]:env) fullEnv[k]=v;
    int outp[2], errp[2]; if(pipe(outp)||pipe(errp)){r.err="pipe failed";return r;}
    pid_t pid=-1;
#if defined(__APPLE__)
    posix_spawn_file_actions_t actions; posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions,outp[1],1); posix_spawn_file_actions_adddup2(&actions,errp[1],2);
    posix_spawn_file_actions_addclose(&actions,outp[0]); posix_spawn_file_actions_addclose(&actions,errp[0]);
    vector<char*> argv; for(auto&a:args)argv.push_back(const_cast<char*>(a.c_str())); argv.push_back(nullptr);
    vector<char*> ev; for(auto&[k,v]:fullEnv){string e=k+"="+v; ev.push_back(strdup(e.c_str()));} ev.push_back(nullptr);
    if(posix_spawnp(&pid,args[0].c_str(),&actions,nullptr,argv.data(),ev.data())!=0){r.err="spawn failed";close(outp[0]);close(outp[1]);close(errp[0]);close(errp[1]);return r;}
    for(auto* e:ev) free(e);
#else
    pid=fork(); if(pid==0){ dup2(outp[1],1); dup2(errp[1],2); close(outp[0]);close(outp[1]);close(errp[0]);close(errp[1]); if(!cwd.empty() && chdir(cwd.c_str())!=0) _exit(126); vector<char*> argv; for(auto&a:args)argv.push_back(const_cast<char*>(a.c_str())); argv.push_back(nullptr);
        vector<string> es; for(auto&[k,v]:fullEnv) es.push_back(k+"="+v); vector<char*> ep; for(auto&s:es)ep.push_back(s.data()); ep.push_back(nullptr);
        execvpe(args[0].c_str(),argv.data(),ep.data()); _exit(127);
    }
#endif
    close(outp[1]); close(errp[1]);
    fcntl(outp[0],F_SETFL,O_NONBLOCK); fcntl(errp[0],F_SETFL,O_NONBLOCK);
    string lineOut, lineErr; time_t start=time(nullptr);
    auto drain=[&](int fd,string& line,bool isErr){ char tmp[4096]; ssize_t n; while((n=read(fd,tmp,sizeof(tmp)))>0){ for(ssize_t i=0;i<n;i++){ char c=tmp[i]; if(c=='\n'){ if(progress) emit(progress,"log","",0,line); if(isErr) r.err+=line+"\n"; else r.out+=line+"\n"; line.clear(); } else if(c!='\r') line.push_back(c); } } };
    while(true){
        if(cancel && *cancel){ kill(pid,SIGTERM); r.killed=true; }
        if(timeout>0 && time(nullptr)-start>timeout){ kill(pid,SIGKILL); r.err+="timeout"; }
        struct pollfd fds[2]{{outp[0],POLLIN,0},{errp[0],POLLIN,0}};
        int pr=poll(fds,2,100);
        if(pr>0){ if(fds[0].revents&(POLLIN|POLLHUP)) drain(outp[0],lineOut,false); if(fds[1].revents&(POLLIN|POLLHUP)) drain(errp[0],lineErr,true); }
        int status=0; pid_t w=waitpid(pid,&status,WNOHANG); if(w==pid){ drain(outp[0],lineOut,false); drain(errp[0],lineErr,true); if(!lineOut.empty()) r.out+=lineOut+"\n"; if(!lineErr.empty()) r.err+=lineErr+"\n"; r.exit_code=WIFEXITED(status)?WEXITSTATUS(status):-1; break; }
    }
    close(outp[0]); close(errp[0]);
    return r;
}

} // namespace wc
