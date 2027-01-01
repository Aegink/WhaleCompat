// ZIP/tar/deb implementation with untrusted-archive hardening:
//  * strict safe_join (NUL, backslash, drive letters, any ".." segment,
//    depth/length caps, lexical containment);
//  * no symlink pivot: every created directory/file ancestor is lstat'd and
//    rejected when it is a symlink, regular files use O_NOFOLLOW;
//  * tar hardlinks and device/fifo/socket entries are rejected; ZIP/tar
//    symlinks are created only in a second phase after relative-target
//    containment validation;
//  * setuid/setgid/sticky bits are stripped from extracted modes;
//  * entry count, per-entry and total decompressed byte caps plus a disk
//    reserve check prevent decompression bombs and disk-fill attacks.
#include "wc_archive.h"
#include <set>
#include <zlib.h>
#include <dlfcn.h>
#include <cstring>
#include <cerrno>
#include <cstdint>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

namespace wc {

const ExtractLimits kDefaultExtractLimits;

static uint16_t rd16(const uint8_t* p){return uint16_t(p[0]|(p[1]<<8));}
static uint32_t rd32(const uint8_t* p){return uint32_t(p[0])|(uint32_t(p[1])<<8)|(uint32_t(p[2])<<16)|(uint32_t(p[3])<<24);}
static void wr16(vector<uint8_t>& b,uint16_t v){b.push_back(v&255);b.push_back(v>>8);}
static void wr32(vector<uint8_t>& b,uint32_t v){for(int i=0;i<4;i++)b.push_back((v>>(8*i))&255);}

bool check_extract_budget(uint64_t entryBytes,uint64_t totalWritten,
                          const ExtractLimits& lim,string* err){
    if(entryBytes>lim.maxEntryBytes){
        if(err)*err="单个解压条目超过大小安全上限";
        return false;
    }
    if(totalWritten>lim.maxTotalBytes ||
       entryBytes>lim.maxTotalBytes-totalWritten){
        if(err)*err="累计解压字节超过安全上限（疑似解压炸弹）";
        return false;
    }
    return true;
}

static string mb(uint64_t bytes){ return std::to_string(bytes/1024/1024)+"MB"; }

static Result ensure_disk_for(const string& dest,uint64_t bytes,
                              const ExtractLimits& lim){
    int64_t free=disk_free_bytes(dest);
    if(free<0) return Result::success(); // statvfs unavailable: do not block
    uint64_t need=bytes+lim.diskReserveBytes;
    if((uint64_t)free<need)
        return Result::failure("目标磁盘空间不足：写入约需 "+mb(bytes)+
            "（另留 64MB 余量），可用 "+mb((uint64_t)free));
    return Result::success();
}

bool safe_archive_join(const string& base,const string& entry,string* out){
    if(entry.empty()) return false;
    if(entry.find('\0')!=string::npos) return false;          // NUL truncation
    if(entry[0]=='/' || entry[0]=='\\') return false;        // absolute
    if(entry.find('\\')!=string::npos) return false;         // Windows sep
    // Drive letter / colon in the first path component (C: or C:\...).
    size_t firstSlash=entry.find('/');
    string firstSeg=firstSlash==string::npos?entry:entry.substr(0,firstSlash);
    if(firstSeg.find(':')!=string::npos) return false;
    if(entry.size()>4096) return false;
    int depth=0;
    for(const string& seg:split(entry,"/")){
        if(seg.empty() || seg==".") continue;                 // ./ prefixes
        if(seg=="..") return false;                           // any traversal
        if(++depth>64) return false;
    }
    string n=normalize_path(entry);
    if(n==".." || starts_with(n,"../")) return false;
    string target=normalize_path(join_path(base,n));
    if(target.find('\0')!=string::npos) return false;
    if(!is_within(base,target)) return false;
    *out=target;
    return true;
}

// Create every directory component of target, refusing any existing symlink
// along the way (lstat, never follow).  target must already be within root.
static Result safe_mkdir_p(const string& root,const string& target){
    string rel=relative_path(root,target);
    if(rel.empty() || rel=="." || starts_with(rel,"..")) return Result::success();
    string cur=root;
    for(const string& comp:split(rel,"/")){
        if(comp.empty()||comp==".") continue;
        cur=join_path(cur,comp);
        struct stat st{};
        if(lstat(cur.c_str(),&st)==0){
            if(S_ISLNK(st.st_mode))
                return Result::failure("拒绝穿越符号链接目录: "+cur);
            if(!S_ISDIR(st.st_mode))
                return Result::failure("路径不是目录: "+cur);
        } else if(errno==ENOENT){
            if(mkdir(cur.c_str(),0755)!=0 && errno!=EEXIST)
                return Result::failure("创建目录失败: "+cur+": "+strerror(errno));
            if(lstat(cur.c_str(),&st)!=0 || S_ISLNK(st.st_mode) || !S_ISDIR(st.st_mode))
                return Result::failure("目录创建竞争/类型异常: "+cur);
        } else {
            return Result::failure("检查目录失败: "+cur+": "+strerror(errno));
        }
        // Always normalize directories to 0755 (never inherit 02770/0700/setgid
        // from the input archive or a group container's umask).
        if((st.st_mode & 07777)!=0755) (void)chmod(cur.c_str(),0755);
    }
    return Result::success();
}

// Regular-file write that never follows a final symlink (O_NOFOLLOW),
// verifies the result is a regular file, and strips setuid/setgid/sticky.
static Result safe_write_file(const string& root,const string& target,
                             const vector<uint8_t>& data,uint32_t mode){
    if(auto r=safe_mkdir_p(root,dir_name(target));!r) return r;
    int fd=open(target.c_str(),O_WRONLY|O_CREAT|O_TRUNC|O_NOFOLLOW,0600);
    if(fd<0) return Result::failure("打开文件失败: "+target+": "+strerror(errno));
    size_t off=0;
    while(off<data.size()){
        ssize_t w=write(fd,data.data()+off,data.size()-off);
        if(w<0){
            if(errno==EINTR) continue;
            close(fd); unlink(target.c_str());
            return Result::failure("写入失败: "+target+": "+strerror(errno));
        }
        off+=(size_t)w;
    }
    struct stat st{};
    if(fstat(fd,&st)!=0 || !S_ISREG(st.st_mode)){
        close(fd); unlink(target.c_str());
        return Result::failure("写入结果不是常规文件: "+target);
    }
    // a+rX semantics for regular files: 0755 when executable, otherwise 0644.
    // Always strip 07000 (setuid/setgid/sticky) and never emit 0660/0600 modes.
    uint32_t m=(mode&0111)?0755:0644;
    if(fchmod(fd,m)!=0){
        close(fd); unlink(target.c_str());
        return Result::failure("设置权限失败: "+target);
    }
    if(close(fd)!=0){ unlink(target.c_str()); return Result::failure("关闭文件失败: "+target); }
    return Result::success();
}

struct PendingSymlink { string path; string target; };

// A symlink target must be relative and, lexically resolved from the link's
// directory, remain inside the extraction root.  Absolute targets and
// "../" escapes are rejected.
static Result validate_symlink_target(const string& root,const string& linkPath,
                                     const string& target){
    if(target.empty() || target.find('\0')!=string::npos)
        return Result::failure("空或含 NUL 的符号链接目标");
    if(target[0]=='/' || target[0]=='\\')
        return Result::failure("拒绝绝对路径符号链接目标: "+target);
    string resolved=normalize_path(join_path(dir_name(linkPath),target));
    if(!is_within(root,resolved))
        return Result::failure("符号链接目标逃逸解压目录: "+target);
    return Result::success();
}

static Result create_pending_symlinks(const string& root,
                                     vector<PendingSymlink>& links){
    for(const auto& L:links){
        if(auto r=safe_mkdir_p(root,dir_name(L.path));!r) return r;
        if(auto r=validate_symlink_target(root,L.path,L.target);!r) return r;
        struct stat st{};
        if(lstat(L.path.c_str(),&st)==0)
            return Result::failure("符号链接路径已存在，拒绝覆盖: "+L.path);
        if(symlink(L.target.c_str(),L.path.c_str())!=0)
            return Result::failure("创建符号链接失败: "+L.path+": "+strerror(errno));
    }
    return Result::success();
}

static Result inflate_raw(const vector<uint8_t>& in,vector<uint8_t>* out,
                          bool gzip,uint64_t maxOut){
    z_stream z{};
    int bits=gzip?31:-15;
    if(inflateInit2(&z,bits)!=Z_OK) return Result::failure("inflate init failed");
    size_t inPos=0;
    uint64_t cap=std::min<uint64_t>(std::max<uint64_t>(4096,in.size()*8+4096),maxOut);
    if(cap<4096) cap=maxOut>0?maxOut:4096;
    out->resize((size_t)cap);
    z.next_out=reinterpret_cast<Bytef*>(out->data()); z.avail_out=(uInt)cap;
    while(true){
        if(z.avail_in==0 && inPos<in.size()){
            uInt chunk=(uInt)std::min<uint64_t>(in.size()-inPos,1ULL<<20);
            z.next_in=const_cast<Bytef*>(in.data()+inPos);
            z.avail_in=chunk; inPos+=chunk;
        }
        if(z.avail_out==0){
            if(out->size()>=maxOut){ inflateEnd(&z); return Result::failure("解压超出大小安全上限"); }
            uint64_t cur=out->size();
            uint64_t next=cur*2;
            if(next>maxOut || next<cur) next=maxOut;
            if(next<=cur){ inflateEnd(&z); return Result::failure("解压超出大小安全上限"); }
            out->resize((size_t)next);
            z.next_out=reinterpret_cast<Bytef*>(out->data()+cur);
            z.avail_out=(uInt)(next-cur);
        }
        int r=inflate(&z,Z_NO_FLUSH);
        if(r==Z_STREAM_END){
            out->resize(z.total_out); inflateEnd(&z); return Result::success();
        }
        if(r==Z_OK) continue;
        if(r==Z_BUF_ERROR && z.avail_out>0 && z.avail_in==0 && inPos>=in.size()){
            inflateEnd(&z); return Result::failure("压缩数据被截断");
        }
        inflateEnd(&z);
        return Result::failure(string("inflate failed: ")+(z.msg?z.msg:std::to_string(r)));
    }
}

Result decompress_gzip(const vector<uint8_t>& in,vector<uint8_t>* out,uint64_t maxOut){
    return inflate_raw(in,out,true,maxOut);
}

Result decompress_zstd(const vector<uint8_t>& in,vector<uint8_t>* out,uint64_t maxOut) {
    static void* h=dlopen("libzstd.so.1",RTLD_NOW); if(!h) h=dlopen("libzstd.so",RTLD_NOW);
    if(!h) return Result::failure("zstd unavailable");
    using size_t_fn=size_t(*)(void*,size_t,const void*,size_t);
    using content_fn=unsigned long long(*)(const void*,size_t);
    auto dec=(size_t_fn)dlsym(h,"ZSTD_decompress"); auto size=(content_fn)dlsym(h,"ZSTD_getFrameContentSize");
    if(!dec||!size) return Result::failure("zstd symbols unavailable");
    unsigned long long want=size(in.data(),in.size());
    if(want==0xFFFFFFFFFFFFFFFFULL || want==0xFFFFFFFFFFFFFFFEULL) return Result::failure("unknown zstd content size");
    if(want>maxOut) return Result::failure("zstd 解压超出大小安全上限");
    out->resize((size_t)want);
    size_t n=dec(out->data(),out->size(),in.data(),in.size());
    if(n>out->size()) return Result::failure("zstd decompress error");
    out->resize(n); return Result::success();
}

Result decompress_xz(const vector<uint8_t>& in,vector<uint8_t>* out,uint64_t maxOut) {
    static void* h=dlopen("liblzma.so.5",RTLD_NOW); if(!h) h=dlopen("liblzma.so",RTLD_NOW);
    if(!h) return Result::failure("xz/lzma unavailable");
    struct Lzma { const uint8_t* next_in; size_t avail_in; uint64_t total_in; uint8_t* next_out; size_t avail_out; uint64_t total_out; const void* allocator; void* internal; int action; char reserved[80]; };
    using init_fn=int(*)(Lzma*,uint64_t,uint32_t);
    using code_fn=int(*)(Lzma*,int);
    using end_fn=void(*)(Lzma*);
    auto init=(init_fn)dlsym(h,"lzma_auto_decoder"); auto code=(code_fn)dlsym(h,"lzma_code"); auto end=(end_fn)dlsym(h,"lzma_end");
    if(!init||!code||!end) return Result::failure("lzma symbols unavailable");
    Lzma s{}; int r=init(&s, UINT64_MAX, 0); if(r!=0) return Result::failure("lzma init failed "+std::to_string(r));
    uint64_t cap=std::min<uint64_t>(std::max<uint64_t>(1<<20,in.size()*8),maxOut);
    out->resize((size_t)cap);
    s.next_in=in.data(); s.avail_in=in.size(); s.next_out=out->data(); s.avail_out=cap;
    while(true){
        if(s.avail_out==0){
            if(out->size()>=maxOut){ end(&s); return Result::failure("xz 解压超出大小安全上限"); }
            uint64_t used=out->size()-s.avail_out;
            uint64_t next=out->size()*2;
            if(next>maxOut || next<out->size()) next=maxOut;
            if(next<=out->size()){ end(&s); return Result::failure("xz 解压超出大小安全上限"); }
            out->resize((size_t)next);
            s.next_out=out->data()+used; s.avail_out=(size_t)(next-used);
        }
        r=code(&s,0); // LZMA_RUN
        if(r==1){ out->resize(out->size()-s.avail_out); end(&s); return Result::success(); }
        if(r!=0){ end(&s); return Result::failure("lzma decode failed "+std::to_string(r)); }
        if(s.avail_in==0 && s.avail_out>0){ end(&s); out->resize(out->size()-s.avail_out); return Result::success(); }
    }
}

Result extract_zip_bytes(const vector<uint8_t>& zip,const string& dest_dir,
                         vector<string>* extracted,const ExtractLimits& lim) {
    if(zip.size()<22) return Result::failure("zip too small");
    // Backward EOCD search (bounded by the 64KiB comment window).
    const size_t kMaxComment=65557;
    size_t scanFrom=zip.size()>kMaxComment?zip.size()-kMaxComment:0;
    size_t eocd=string::npos;
    size_t pos=zip.size()-22;
    while(true){
        if(rd32(zip.data()+pos)==0x06054b50){eocd=pos;break;}
        if(pos==0 || pos<=scanFrom) break;
        --pos;
    }
    if(eocd==string::npos) return Result::failure("zip central directory not found");
    uint16_t entries=rd16(zip.data()+eocd+10);
    uint32_t cd_size=rd32(zip.data()+eocd+12);
    uint32_t cd_off=rd32(zip.data()+eocd+16);
    if(cd_off>zip.size() || cd_size>zip.size()-cd_off)
        return Result::failure("zip central directory out of range");
    if((uint64_t)cd_off+cd_size>eocd)
        return Result::failure("zip central directory overlaps EOCD");
    if(auto r=safe_mkdir_p(dest_dir,dest_dir);!r) return r;
    struct stat destSt{};
    if(lstat(dest_dir.c_str(),&destSt)==0 && S_ISLNK(destSt.st_mode))
        return Result::failure("解压目标目录是符号链接，拒绝写入: "+dest_dir);

    size_t p=cd_off;
    uint64_t totalWritten=0, entryCount=0;
    vector<PendingSymlink> pending;
    for(uint16_t i=0;i<entries;i++){
        if(p+46>zip.size()||rd32(zip.data()+p)!=0x02014b50) return Result::failure("bad zip central header");
        uint16_t method=rd16(zip.data()+p+10);
        uint32_t crc=rd32(zip.data()+p+16);
        uint32_t csize=rd32(zip.data()+p+20), usize=rd32(zip.data()+p+24);
        uint16_t nlen=rd16(zip.data()+p+28), elen=rd16(zip.data()+p+30), clen=rd16(zip.data()+p+32);
        uint32_t extattr=rd32(zip.data()+p+38); uint32_t local=rd32(zip.data()+p+42);
        if(p+46+(size_t)nlen+(size_t)elen+(size_t)clen>zip.size())
            return Result::failure("zip central entry truncated");
        string name(reinterpret_cast<const char*>(zip.data()+p+46),nlen);
        p += 46+nlen+elen+clen;
        if(++entryCount>lim.maxEntries) return Result::failure("zip 条目数超过安全上限");
        string target;
        if(!safe_archive_join(dest_dir,name,&target))
            return Result::failure("zip-slip/非法路径被拒绝: "+name);

        uint32_t mode=(extattr>>16)&0xFFFF;
        uint32_t ftype=mode&0170000;
        bool nameDir=ends_with(name,"/");
        bool isLnk=(ftype==0120000);
        bool isDir=(ftype==0040000) || (ftype==0 && nameDir);
        bool isReg=(ftype==0100000) || (ftype==0);
        if(ftype!=0 && !isLnk && !isDir && !isReg)
            return Result::failure("拒绝特殊文件类型（设备/FIFO/socket）: "+name);

        if(isDir){
            if(auto r=safe_mkdir_p(dest_dir,target);!r) return r;
            if(extracted) extracted->push_back(target);
            continue;
        }
        if(local+30>zip.size()) return Result::failure("bad local zip header");
        uint16_t ln=rd16(zip.data()+local+26), le=rd16(zip.data()+local+28);
        size_t dataoff=local+30+ln+le;
        if(dataoff>zip.size() || (size_t)csize>zip.size()-dataoff)
            return Result::failure("zip data out of range: "+name);
        vector<uint8_t> raw(zip.begin()+dataoff,zip.begin()+dataoff+csize);
        vector<uint8_t> data;
        if(method==0) data=raw;
        else if(method==8){
            if(auto r=inflate_raw(raw,&data,false,lim.maxEntryBytes);!r)
                return Result::failure(name+": "+r.error);
        } else return Result::failure("unsupported zip method "+std::to_string(method));

        if(isLnk){
            string linkTarget(reinterpret_cast<const char*>(data.data()),data.size());
            while(!linkTarget.empty() &&
                  (linkTarget.back()=='\0'||linkTarget.back()=='\n'||linkTarget.back()=='\r'))
                linkTarget.pop_back();
            if(linkTarget.empty() || linkTarget.find('\0')!=string::npos)
                return Result::failure("非法 zip 符号链接目标: "+name);
            if(auto r=validate_symlink_target(dest_dir,target,linkTarget);!r) return r;
            pending.push_back({target,linkTarget});
            continue;
        }

        if(data.size()!=usize) return Result::failure("zip size mismatch: "+name);
        if((uint64_t)usize>lim.maxEntryBytes)
            return Result::failure("zip 单条目超过大小上限: "+name);
        string budgetErr;
        if(!check_extract_budget(usize,totalWritten,lim,&budgetErr))
            return Result::failure(budgetErr+": "+name);
        if(auto r=ensure_disk_for(dest_dir,usize,lim);!r) return r;
        if(crc32_ieee(data.data(),data.size())!=crc) return Result::failure("zip CRC mismatch: "+name);
        uint32_t writeMode=mode? (mode&0777):0644;
        if(auto r=safe_write_file(dest_dir,target,data,writeMode);!r) return r;
        totalWritten+=data.size();
        if(extracted) extracted->push_back(target);
    }
    if(auto r=create_pending_symlinks(dest_dir,pending);!r) return r;
    return Result::success();
}

Result extract_zip(const string& zip_path,const string& dest_dir,vector<string>* extracted,
                   bool preserve_permissions,const ExtractLimits& limits){
    (void)preserve_permissions; // modes are always sanitized (setuid stripped)
    auto bytes=read_bytes(zip_path); if(bytes.empty()) return Result::failure("cannot read zip: "+zip_path);
    return extract_zip_bytes(bytes,dest_dir,extracted,limits);
}

static bool looks_like_macho_or_script(const vector<uint8_t>& d){
    if(d.size()>=2 && d[0]=='#' && d[1]=='!') return true;
    if(d.size()<4) return false;
    const uint8_t m0=d[0],m1=d[1],m2=d[2],m3=d[3];
    // 32/64-bit Mach-O (little or big endian) and fat Mach-O magic.
    return (m0==0xFE&&m1==0xED&&m2==0xFA&&(m3==0xCE||m3==0xCF)) ||
           ((m0==0xCE||m0==0xCF)&&m1==0xFA&&m2==0xED&&m3==0xFE) ||
           (m0==0xCA&&m1==0xFE&&m2==0xBA&&m3==0xBE) ||
           (m0==0xBE&&m1==0xBA&&m2==0xFE&&m3==0xCA);
}

Result create_zip(const string& source_dir,const string& zip_path,const string& base_prefix) {
    if(auto r=mkdirs(dir_name(zip_path));!r) return r;
    vector<string> files=list_files(source_dir,true);
    vector<uint8_t> out; vector<vector<uint8_t>> central;
    uint32_t offset=0;

    // Emit explicit 0755 directory entries (a+rX) so extractors never create
    // implicit directories with 02770/0700 permissions inherited from umask.
    set<string> dirs;
    string cleanPrefix=base_prefix;
    while(!cleanPrefix.empty() && cleanPrefix.back()=='/') cleanPrefix.pop_back();
    if(!cleanPrefix.empty()) dirs.insert(cleanPrefix);
    // Walk non-symlink directories on disk so empty resource dirs are preserved.
    vector<string> queue{source_dir};
    for(size_t qi=0;qi<queue.size();++qi){
        for(const string& sub:list_dirs(queue[qi])){
            struct stat st{};
            if(lstat(sub.c_str(),&st)!=0 || S_ISLNK(st.st_mode) || !S_ISDIR(st.st_mode)) continue;
            string relDir=relative_path(source_dir,sub);
            if(relDir.empty() || relDir=="." || starts_with(relDir,"..")) continue;
            queue.push_back(sub);
            string full=cleanPrefix.empty()?relDir:join_path(cleanPrefix,relDir);
            dirs.insert(full);
        }
    }
    vector<string> relPaths;
    for(const string& abs:files){
        string rel=relative_path(source_dir,abs);
        if(!base_prefix.empty()) rel=join_path(base_prefix,rel);
        relPaths.push_back(rel);
        string cur;
        vector<string> segs=split(rel,"/");
        for(size_t i=0;i+1<segs.size();++i){
            cur=cur.empty()?segs[i]:join_path(cur,segs[i]);
            if(!cur.empty()) dirs.insert(cur);
        }
    }
    auto writeEntry=[&](const string& name,const vector<uint8_t>& data,const vector<uint8_t>& comp,
                        uint16_t method,uint32_t crc,uint32_t fullMode,uint32_t dosAttr){
        vector<uint8_t> lh; wr32(lh,0x04034b50); wr16(lh,20); wr16(lh,0x0800); wr16(lh,method); wr16(lh,0); wr16(lh,0);
        wr32(lh,crc); wr32(lh,(uint32_t)comp.size()); wr32(lh,(uint32_t)data.size()); wr16(lh,(uint16_t)name.size()); wr16(lh,0);
        lh.insert(lh.end(),name.begin(),name.end()); lh.insert(lh.end(),comp.begin(),comp.end());
        out.insert(out.end(),lh.begin(),lh.end());
        vector<uint8_t> ch; wr32(ch,0x02014b50); wr16(ch,0x0314); wr16(ch,20); wr16(ch,0x0800); wr16(ch,method); wr16(ch,0); wr16(ch,0);
        wr32(ch,crc); wr32(ch,(uint32_t)comp.size()); wr32(ch,(uint32_t)data.size()); wr16(ch,(uint16_t)name.size()); wr16(ch,0); wr16(ch,0); wr16(ch,0); wr16(ch,0);
        wr32(ch,((fullMode&0xFFFF)<<16)|dosAttr); wr32(ch,offset); ch.insert(ch.end(),name.begin(),name.end()); central.push_back(ch);
        offset += (uint32_t)lh.size();
    };
    for(const string& d:dirs){
        string arc=d+"/";
        // Best-effort on-disk directory mode normalization for source_dir.
        writeEntry(arc,{}, {},0,0,0040755,0x10);
    }
    for(size_t idx=0;idx<files.size();++idx){
        const string& abs=files[idx];
        const string& rel=relPaths[idx];
        vector<uint8_t> data=read_bytes(abs); uint32_t crc=crc32_ieee(data.data(),data.size());
        vector<uint8_t> comp; uLongf cs=compressBound(data.size()); comp.resize(cs);
        z_stream z{}; if(deflateInit2(&z,Z_DEFAULT_COMPRESSION,Z_DEFLATED,-15,8,Z_DEFAULT_STRATEGY)!=Z_OK) return Result::failure("deflate init");
        z.next_in=data.data(); z.avail_in=(uInt)data.size(); z.next_out=comp.data(); z.avail_out=(uInt)comp.size();
        deflate(&z,Z_FINISH); cs=z.total_out; deflateEnd(&z); comp.resize(cs);
        // a+rX: executables/Mach-O/scripts get 0755, all other files get 0644.
        bool execBit=(unix_mode(abs)&0111)!=0;
        uint32_t perm=(execBit||looks_like_macho_or_script(data))?0755:0644;
        (void)chmod(abs.c_str(),perm);
        writeEntry(rel,data,comp,8,crc,0100000|perm,0);
    }
    uint32_t cd_off=(uint32_t)out.size();
    for(auto& c:central) out.insert(out.end(),c.begin(),c.end());
    uint32_t cd_size=(uint32_t)(out.size()-cd_off);
    vector<uint8_t> e; wr32(e,0x06054b50); wr16(e,0); wr16(e,0); wr16(e,(uint16_t)central.size()); wr16(e,(uint16_t)central.size()); wr32(e,cd_size); wr32(e,cd_off); wr16(e,0);
    out.insert(out.end(),e.begin(),e.end());
    return write_bytes(zip_path,out);
}

static string octal_field(const uint8_t* p,size_t n){ string s; for(size_t i=0;i<n;i++) if(p[i]>='0'&&p[i]<='7') s.push_back((char)p[i]); return s.empty()?"0":s; }

// Extract a PAX record field (e.g. "path=") from an extended header data block.
static string pax_field(const uint8_t* d,size_t n,const char* key){
    string s(reinterpret_cast<const char*>(d),n);
    size_t pos=0;
    while(pos<s.size()){
        size_t nl=s.find('\n',pos);
        if(nl==string::npos) nl=s.size();
        string rec=s.substr(pos,nl-pos);
        size_t sp=rec.find(' ');
        if(sp!=string::npos){
            string body=rec.substr(sp+1);
            string k=key;
            if(body.size()>=k.size() && body.compare(0,k.size(),k)==0)
                return body.substr(k.size());
        }
        if(nl>=s.size()) break;
        pos=nl+1;
    }
    return "";
}

Result extract_tar(const vector<uint8_t>& tar,const string& dest,
                   vector<string>* extracted,const ExtractLimits& lim) {
    if(auto r=safe_mkdir_p(dest,dest);!r) return r;
    struct stat destSt{};
    if(lstat(dest.c_str(),&destSt)==0 && S_ISLNK(destSt.st_mode))
        return Result::failure("解压目标目录是符号链接: "+dest);

    size_t p=0;
    uint64_t totalWritten=0, entryCount=0;
    string longName, longLink;
    vector<PendingSymlink> pending;
    while(p+512<=tar.size()){
        const uint8_t* h=tar.data()+p;
        if(h[0]==0) break;
        string name(reinterpret_cast<const char*>(h),100); name=name.c_str();
        string prefix(reinterpret_cast<const char*>(h+345),155); prefix=prefix.c_str();
        if(!longName.empty()){ name=longName; longName.clear(); }
        else if(!prefix.empty()) name=prefix+"/"+name;

        errno=0;
        unsigned long long sizeULL=strtoull(octal_field(h+124,12).c_str(),nullptr,8);
        if(errno==ERANGE) return Result::failure("tar size field overflow: "+name);
        uint64_t size=(uint64_t)sizeULL;
        char type=(char)h[156];
        size_t dataoff=p+512;
        if(dataoff>tar.size() || size>tar.size()-dataoff)
            return Result::failure("tar truncated: "+name);
        uint64_t pad=(512-(size%512))%512;
        if(size>UINT64_MAX-pad || dataoff>UINT64_MAX-size-pad)
            return Result::failure("tar block offset overflow: "+name);
        size_t next=(size_t)(dataoff+size+pad);

        // GNU long name / long link and PAX extended headers are metadata;
        // their data block is consumed and the value applied to the next entry.
        if(type=='L' || type=='K'){
            size_t avail=(size_t)size;
            string val(reinterpret_cast<const char*>(tar.data()+dataoff),avail);
            size_t z=val.find('\0'); if(z!=string::npos) val=val.substr(0,z);
            if(type=='L') longName=val; else longLink=val;
            p=next; continue;
        }
        if(type=='x' || type=='g'){
            string path=pax_field(tar.data()+dataoff,(size_t)size,"path=");
            string link=pax_field(tar.data()+dataoff,(size_t)size,"linkpath=");
            if(!path.empty()) longName=path;
            if(!link.empty()) longLink=link;
            p=next; continue;
        }

        string target;
        if(!safe_archive_join(dest,name,&target))
            return Result::failure("tar path rejected: "+name);

        if(++entryCount>lim.maxEntries) return Result::failure("tar 条目数超过安全上限");

        if(type=='1'){
            return Result::failure("拒绝硬链接条目（不可信归档不允许 hardlink 越界风险）: "+name);
        }
        if(type=='5'){
            if(auto r=safe_mkdir_p(dest,target);!r) return r;
            if(extracted) extracted->push_back(target);
        } else if(type=='2'){
            string linkTarget;
            if(!longLink.empty()){ linkTarget=longLink; longLink.clear(); }
            else {
                linkTarget=string(reinterpret_cast<const char*>(h+157),100);
                linkTarget=linkTarget.c_str();
            }
            if(linkTarget.empty() || linkTarget.find('\0')!=string::npos)
                return Result::failure("非法 tar 符号链接目标: "+name);
            if(auto r=validate_symlink_target(dest,target,linkTarget);!r) return r;
            pending.push_back({target,linkTarget});
        } else if(type=='0' || type=='\0'){
            if(size>lim.maxEntryBytes)
                return Result::failure("tar 单条目超过大小上限: "+name);
            string budgetErr;
            if(!check_extract_budget(size,totalWritten,lim,&budgetErr))
                return Result::failure(budgetErr+": "+name);
            if(auto r=ensure_disk_for(dest,size,lim);!r) return r;
            vector<uint8_t> d(tar.begin()+dataoff,tar.begin()+dataoff+size);
            uint32_t mode=(uint32_t)strtoul(octal_field(h+100,8).c_str(),nullptr,8);
            if(auto r=safe_write_file(dest,target,d,mode);!r) return r;
            totalWritten+=size;
            if(extracted) extracted->push_back(target);
        } else {
            // '3' char device, '4' block device, '6' fifo, and any other
            // unsupported special type.
            return Result::failure("拒绝特殊 tar 条目类型 '"+string(1,type)+"': "+name);
        }
        p=next;
    }
    if(auto r=create_pending_symlinks(dest,pending);!r) return r;
    return Result::success();
}
Result extract_tar_gz(const vector<uint8_t>& gz,const string& dest,vector<string>* ex,
                      const ExtractLimits& lim){
    vector<uint8_t> tar;
    auto r=decompress_gzip(gz,&tar,lim.maxEntryBytes); if(!r)return r;
    return extract_tar(tar,dest,ex,lim);
}

Result parse_ar(const vector<uint8_t>& ar,vector<ArMember>* members) {
    if(ar.size()<8 || string(reinterpret_cast<const char*>(ar.data()),8)!="!<arch>\n") return Result::failure("not an ar archive");
    size_t p=8;
    while(p+60<=ar.size()){
        string name(reinterpret_cast<const char*>(ar.data()+p),16); name=trim(name);
        string size_s(reinterpret_cast<const char*>(ar.data()+p+48),10); size_s=trim(size_s);
        uint64_t size=strtoull(size_s.c_str(),nullptr,10);
        if(p+60+size>ar.size()) return Result::failure("ar member truncated");
        ArMember m; m.name=name; m.data.assign(ar.begin()+p+60,ar.begin()+p+60+size); members->push_back(std::move(m));
        p += 60+size; if(p%2) p++;
    }
    return Result::success();
}

Result extract_deb(const string& deb_path,const string& out_dir,vector<string>* extracted,
                   string* data_archive) {
    auto ar=read_bytes(deb_path); vector<ArMember> ms; auto r=parse_ar(ar,&ms); if(!r)return r;
    if(auto x=mkdirs(out_dir);!x)return x;
    string data_path;
    for(auto& m:ms){
        string n=m.name;
        if(n=="debian-binary"||starts_with(n,"control.tar")) continue;
        if(starts_with(n,"data.tar")){
            data_path=join_path(out_dir,base_name(n)); write_bytes(data_path,m.data);
            vector<string> files;
            if(ends_with(n,".gz")) r=extract_tar_gz(m.data,out_dir,&files);
            else if(ends_with(n,".xz")){ vector<uint8_t> raw; auto z=decompress_xz(m.data,&raw); if(!z)return z; r=extract_tar(raw,out_dir,&files); }
            else if(ends_with(n,".zst")){ vector<uint8_t> raw; auto z=decompress_zstd(m.data,&raw); if(!z)return z; r=extract_tar(raw,out_dir,&files); }
            else r=extract_tar(m.data,out_dir,&files);
            if(!r)return r;
            if(extracted) extracted->insert(extracted->end(),files.begin(),files.end());
            if(data_archive)*data_archive=n;
        }
    }
    if(data_path.empty()) return Result::failure("deb has no data.tar member");
    return Result::success();
}

} // namespace wc
