// Mach-O parser/writer implementation.
#include "wc_macho.h"
#include <cstring>
#include <algorithm>
#include <sys/stat.h>

namespace wc {

static uint32_t rd32(const uint8_t* p){return uint32_t(p[0])|(uint32_t(p[1])<<8)|(uint32_t(p[2])<<16)|(uint32_t(p[3])<<24);}
static uint64_t rd64(const uint8_t* p){uint64_t v=0;for(int i=0;i<8;i++)v|=uint64_t(p[i])<<(8*i);return v;}
static uint32_t rd32be(const uint8_t* p){return (uint32_t(p[0])<<24)|(uint32_t(p[1])<<16)|(uint32_t(p[2])<<8)|uint32_t(p[3]);}
static uint64_t rd64be(const uint8_t* p){uint64_t v=0;for(int i=0;i<8;i++)v=(v<<8)|p[i];return v;}
static void wr32(uint8_t* p,uint32_t v){for(int i=0;i<4;i++)p[i]=(v>>(8*i))&255;}
static void wr64(uint8_t* p,uint64_t v){for(int i=0;i<8;i++)p[i]=(v>>(8*i))&255;}
static string cstr(const uint8_t* p,size_t maxn){ size_t n=0; while(n<maxn&&p[n])++n; return string(reinterpret_cast<const char*>(p),n); }

uint32_t encode_version(const string& x_y_z) {
    vector<string> p=split(x_y_z,"."); uint32_t x=p.size()>0?strtoul(p[0].c_str(),nullptr,10):0;
    uint32_t y=p.size()>1?strtoul(p[1].c_str(),nullptr,10):0; uint32_t z=p.size()>2?strtoul(p[2].c_str(),nullptr,10):0;
    return (x<<16)|(y<<8)|z;
}
string decode_version(uint32_t v){ return std::to_string((v>>16)&0xffff)+" ."+std::to_string((v>>8)&0xff)+"."+std::to_string(v&0xff); }
string arch_name(uint32_t cputype,uint32_t subtype){
    if((cputype&0x00ffffff)==12){ if(subtype==2)return "arm64e"; return "arm64"; }
    if((cputype&0x00ffffff)==7) return "x86_64";
    return "unknown";
}

bool MachoFile::is_macho(const vector<uint8_t>& b){
    return b.size()>=4 && (rd32(b.data())==0xfeedfacf || rd32(b.data())==0xfeedface || is_fat(b));
}
bool MachoFile::is_fat(const vector<uint8_t>& b){ return b.size()>=4 && (rd32be(b.data())==0xcafebabe || rd32be(b.data())==0xcafebabf); }

Result MachoFile::fat_slices(const vector<uint8_t>& bytes, vector<FatSlice>* slices){
    if(!slices) return Result::failure("fat slice output is null");
    if(!is_fat(bytes)) return Result::failure("not a fat Mach-O");
    uint32_t magic=rd32be(bytes.data());
    uint32_t n=rd32be(bytes.data()+4);
    bool sixty_four=(magic==0xcafebabf);
    size_t entry_size=sixty_four?32:20;
    slices->clear();
    for(uint32_t i=0;i<n;i++){
        size_t base=8+entry_size*i;
        if(base+entry_size>bytes.size()) return Result::failure("truncated fat header entry");
        FatSlice s;
        s.cputype=rd32be(bytes.data()+base);
        s.cpusubtype=rd32be(bytes.data()+base+4);
        if(sixty_four){
            s.offset=rd64be(bytes.data()+base+8);
            s.size=rd64be(bytes.data()+base+16);
        }else{
            s.offset=rd32be(bytes.data()+base+8);
            s.size=rd32be(bytes.data()+base+12);
        }
        if(s.offset>bytes.size() || s.size>bytes.size()-s.offset)
            return Result::failure("fat slice extends beyond file");
        slices->push_back(s);
    }
    return Result::success();
}

static void scan_features(MachInfo& info,const vector<uint8_t>& data) {
    string all; all.resize(std::min<size_t>(data.size(), 32u*1024u*1024));
    for(size_t i=0;i<all.size();i++) all[i]=(char)tolower((unsigned char)data[i]);
    struct F { const char* key; vector<const char*> needles; };
    vector<F> fs={
        {"observation",{"observation","_$s10observation"}},
        {"synchronization",{"synchronization","synchronization"}},
        {"concurrency",{"dispatchqueue","_swift","async","actor","taskgroup"}},
        {"swiftui",{"swiftui","_$s7swiftui"}},
        {"storeKit",{"storekit","_$s9storekit"}},
        {"eventKit",{"eventkit","requestfullaccessreminders"}},
        {"appIntents",{"appintents"}},
        {"activityKit",{"activitykit"}},
        {"hoverStyle",{"sethoverstyle","hoverstyle"}},
        {"liquidGlass",{"liquidglass","glasseffect"}},
    };
    for(auto& f:fs){ bool hit=false; for(auto* n:f.needles) if(all.find(n)!=string::npos){hit=true;break;} info.featureFlags[f.key]=hit; }
    set<string> risky;
    vector<string> needles={"sethoverstyle:","operatingSystemVersion","requestFullAccessToReminders",
        "requestFullAccessToEvents","requestFullAccessToCalendars","model","systemVersion",
        "dispatch_queue_create","_swift_task","async"};
    auto add=[&](const string& s){ string l=lower(s); for(const string& n:needles) if(l.find(n)!=string::npos){ risky.insert(s); break; } };
    for(auto& s:info.symbols) add(s);
    // String table is often not exposed as nlist names for ObjC methods; scan
    // printable runs in the first 16 MiB for method selectors.
    for(size_t i=0;i<all.size();){
        size_t j=i; while(j<all.size() && isprint((unsigned char)all[j])) j++;
        if(j-i>=4 && j-i<=256) add(all.substr(i,j-i));
        i=j+1;
    }
    info.highRiskSymbols.assign(risky.begin(),risky.end());
    if(info.highRiskSymbols.size()>80) info.highRiskSymbols.resize(80);
}

Result MachoFile::parse_bytes(vector<uint8_t> bytes,const string& path_,MachoFile* out) {
    out->data=std::move(bytes); out->path=path_; out->info=MachInfo();
    auto& info=out->info;
    if(out->data.size()<32) return Result::failure("not a Mach-O: too small");
    uint32_t magic=rd32(out->data.data());
    uint32_t fatMagic=rd32be(out->data.data());
    info.magic=fatMagic==0xcafebabe||fatMagic==0xcafebabf ? fatMagic : magic;
    if(fatMagic==0xcafebabe||fatMagic==0xcafebabf){
        info.fat=true;
        vector<FatSlice> slices;
        if(auto fr=fat_slices(out->data,&slices);!fr) return fr;
        for(const auto& s:slices) info.archs.push_back(arch_name(s.cputype,s.cpusubtype));
        return Result::success();
    }
    if(magic!=0xfeedfacf && magic!=0xfeedface) return Result::failure("unsupported Mach-O magic");
    info.headerSize=magic==0xfeedfacf?32:28;
    info.cputype=rd32(out->data.data()+4); info.cpusubtype=rd32(out->data.data()+8); info.filetype=rd32(out->data.data()+12);
    info.ncmds=rd32(out->data.data()+16); info.sizeofcmds=rd32(out->data.data()+20); info.flags=rd32(out->data.data()+24);
    info.archs.push_back(arch_name(info.cputype,info.cpusubtype));
    if(info.headerSize+info.sizeofcmds>out->data.size()) return Result::failure("Mach-O load commands extend beyond file");
    size_t off=info.headerSize;
    uint32_t firstSectionOffset=UINT32_MAX;
    for(uint32_t ci=0;ci<info.ncmds;ci++){
        if(off+8>out->data.size()) return Result::failure("truncated load command header");
        uint32_t cmd=rd32(out->data.data()+off), cs=rd32(out->data.data()+off+4);
        if(cs<8||off+cs>out->data.size()) return Result::failure("invalid load command size");
        MachCommand mc; mc.cmd=cmd; mc.cmdsize=cs; mc.offset=(uint32_t)off; mc.raw.assign(out->data.begin()+off,out->data.begin()+off+cs);
        info.commands.push_back(mc);
        const uint8_t* p=out->data.data()+off;
        if(cmd==0x32){ info.buildVersionCmd=(uint32_t)off; info.platform=std::to_string(rd32(p+8)); info.minOS=decode_version(rd32(p+12)); info.sdk=decode_version(rd32(p+16)); }
        else if(cmd==0x25){ info.versionMinCmd=(uint32_t)off; info.minOS=decode_version(rd32(p+8)); if(info.sdk.empty()) info.sdk=decode_version(rd32(p+12)); }
        else if(cmd==0xc||cmd==0x80000018||cmd==0x8000001f){
            string name=cstr(p+24,cs-24);
            if(cmd==0xc) info.loadDylibs.push_back(name);
            else if(cmd==0x80000018) info.weakDylibs.push_back(name);
            else info.reexportDylibs.push_back(name);
        } else if(cmd==0x8000001c){ info.rpaths.push_back(cstr(p+12,cs-12)); }
        else if(cmd==0x21){ info.cryptoff=rd32(p+8); info.cryptsize=rd32(p+12); if(cs>=20) info.cryptid=rd32(p+16); }
        else if(cmd==0x2c){ info.cryptoff=rd64(p+8); info.cryptsize=rd64(p+16); if(cs>=28) info.cryptid=rd32(p+24); }
        else if(cmd==0x1d){ info.codeSigOff=rd32(p+8); info.codeSigSize=rd32(p+12); }
        else if(cmd==0x2){ info.symoff=rd32(p+8); info.nsyms=rd32(p+12); info.stroff=rd32(p+16); info.strsize=rd32(p+20); }
        else if(cmd==0x19){
            MachSegment seg; seg.name=cstr(p+8,16); seg.vmaddr=rd64(p+24); seg.vmsize=rd64(p+32); seg.fileoff=rd64(p+40); seg.filesize=rd64(p+48);
            seg.maxprot=rd32(p+56); seg.initprot=rd32(p+60); seg.nsects=rd32(p+64); seg.flags=rd32(p+68);
            size_t so=off+72;
            for(uint32_t si=0;si<seg.nsects && so+80<=off+cs;si++,so+=80){
                MachSection sec; sec.name=cstr(out->data.data()+so,16); sec.seg=cstr(out->data.data()+so+16,16);
                sec.addr=rd64(out->data.data()+so+32); sec.size=rd64(out->data.data()+so+40); sec.offset=rd32(out->data.data()+so+48);
                sec.align=rd32(out->data.data()+so+52); sec.reloff=rd32(out->data.data()+so+56); sec.nreloc=rd32(out->data.data()+so+60);
                sec.flags=rd32(out->data.data()+so+64); sec.reserved1=rd32(out->data.data()+so+68); sec.reserved2=rd32(out->data.data()+so+72); sec.reserved3=rd32(out->data.data()+so+76);
                seg.sections.push_back(sec); if(sec.offset && sec.offset<firstSectionOffset) firstSectionOffset=sec.offset;
            }
            info.segments.push_back(seg);
        }
        off += cs;
    }
    if(firstSectionOffset!=UINT32_MAX && firstSectionOffset>=info.headerSize+info.sizeofcmds)
        info.freeSpace=firstSectionOffset-(info.headerSize+info.sizeofcmds);
    // Symbol table strings.
    if(info.stroff && info.strsize && info.stroff+info.strsize<=out->data.size() && info.symoff && info.nsyms){
        const uint8_t* str=out->data.data()+info.stroff;
        for(uint32_t i=0;i<info.nsyms;i++){
            size_t no=info.symoff+i*16; if(no+16>out->data.size()) break;
            uint32_t nx=rd32(out->data.data()+no); if(nx>=info.strsize) continue;
            info.symbols.push_back(cstr(str+nx,info.strsize-nx));
        }
    }
    scan_features(info,out->data);
    return Result::success();
}

Result MachoFile::parse_file(const string& path,MachoFile* out){ auto b=read_bytes(path); if(b.empty())return Result::failure("cannot read Mach-O: "+path); return parse_bytes(std::move(b),path,out); }

Result MachoFile::save(const string& out_path) const { string p=out_path.empty()?path:out_path; return write_bytes(p,data); }
Result MachoFile::save_in_place() const { return save(path); }

const MachCommand* MachoFile::find_command(uint32_t cmd) const { for(auto&c:info.commands) if(c.cmd==cmd)return &c; return nullptr; }
MachCommand* MachoFile::find_command(uint32_t cmd){ for(auto&c:info.commands) if(c.cmd==cmd)return &c; return nullptr; }

Result MachoFile::refresh_info(){ MachoFile tmp; auto r=parse_bytes(data,path,&tmp); if(!r)return r; info=std::move(tmp.info); return Result::success(); }

Result MachoFile::extend_header(size_t extra,size_t old_end){
    if(extra==0) return Result::success();
    data.insert(data.begin()+old_end,extra,0);
    auto shift32=[&](uint32_t pos,uint32_t value){ if(value>=old_end && value!=0) wr32(data.data()+pos,value+(uint32_t)extra); };
    auto shift64=[&](uint64_t pos,uint64_t value){ if(value>=old_end && value!=0) wr64(data.data()+pos,value+extra); };
    for(auto& mc:info.commands){
        uint8_t* p=data.data()+mc.offset; uint32_t cmd=mc.cmd,cs=mc.cmdsize;
        if(cmd==0x19){
            uint64_t fileoff=rd64(p+40), filesize=rd64(p+48);
            if(fileoff>=old_end) wr64(p+40,fileoff+extra);
            else if(fileoff<=old_end && fileoff+filesize>old_end) wr64(p+48,filesize+extra);
            uint32_t nsects=rd32(p+64); size_t so=mc.offset+72;
            for(uint32_t i=0;i<nsects;i++,so+=80) shift32((uint32_t)(so+48),rd32(data.data()+so+48));
        } else if(cmd==0x1d){ shift32(mc.offset+8,rd32(p+8)); }
        else if(cmd==0x2){ shift32(mc.offset+8,rd32(p+8)); shift32(mc.offset+16,rd32(p+16)); }
        else if(cmd==0xb){
            // LC_DYSYMTAB: tocoff, modtaboff, extrefsymoff, indirectsymoff,
            // extreloff, locreloff.
            uint32_t offsets[]={32,36,44,52,60,68}; for(int o:offsets) shift32(mc.offset+o,rd32(p+o));
        } else if(cmd==0x22 || cmd==0x80000022){
            uint32_t offsets[]={8,16,24,32,40}; for(int o:offsets) shift32(mc.offset+o,rd32(p+o));
        } else if(cmd==0x21){ shift32(mc.offset+8,rd32(p+8)); }
        else if(cmd==0x2c){ shift64(mc.offset+8,rd64(p+8)); }
        else if(cmd==0x26 || cmd==0x29 || cmd==0x80000033 || cmd==0x80000034 || cmd==0x80000035){
            shift32(mc.offset+8,rd32(p+8));
        }
    }
    // Update ncmds/sizeofcmds later by caller after adding raw command.
    return Result::success();
}

static size_t align8(size_t n){ return (n+7)&~size_t(7); }

Result MachoFile::add_dylib(const string& name,bool weak,string* action){
    if(info.fat) return Result::failure("fat binary must be thinned before injection");
    for(auto& c:info.commands){
        if(c.cmd==0xc || c.cmd==0x80000018){
            const uint8_t* p=data.data()+c.offset; string existing=cstr(p+24,c.cmdsize-24);
            if(existing==name){
                uint32_t want=weak?0x80000018u:0xcu;
                if(c.cmd!=want){ wr32(data.data()+c.offset,want); c.cmd=want; if(action)*action=weak?"upgraded-weak":"upgraded-strong"; }
                else if(action)*action="already";
                return Result::success();
            }
        }
    }
    size_t old_end=header_end();
    size_t cmd_size=align8(24+name.size()+1);
    size_t need=cmd_size;
    if(info.freeSpace < cmd_size){
        size_t delta=align8(cmd_size-info.freeSpace+0x1000); // preserve page-ish spacing
        if(auto r=extend_header(delta,old_end);!r)return r;
        wr32(data.data()+16,info.ncmds+1); wr32(data.data()+20,info.sizeofcmds+(uint32_t)cmd_size);
    } else {
        wr32(data.data()+16,info.ncmds+1); wr32(data.data()+20,info.sizeofcmds+(uint32_t)cmd_size);
    }
    vector<uint8_t> cmd(cmd_size,0);
    wr32(cmd.data(),weak?0x80000018u:0xcu); wr32(cmd.data()+4,(uint32_t)cmd_size); wr32(cmd.data()+8,24);
    wr32(cmd.data()+12,2); wr32(cmd.data()+16,0x10000); wr32(cmd.data()+20,0x10000);
    memcpy(cmd.data()+24,name.data(),name.size());
    memcpy(data.data()+old_end,cmd.data(),cmd.size());
    if(action)*action="added";
    return refresh_info();
}

Result MachoFile::add_rpath(const string& path,string* action){
    if(info.fat) return Result::failure("fat binary must be thinned before rpath injection");
    for(auto& r:info.rpaths) if(r==path){ if(action)*action="already"; return Result::success(); }
    size_t old_end=header_end(); size_t cmd_size=align8(12+path.size()+1);
    if(info.freeSpace<cmd_size){ size_t delta=align8(cmd_size-info.freeSpace+0x1000); if(auto r=extend_header(delta,old_end);!r)return r; wr32(data.data()+16,info.ncmds+1); wr32(data.data()+20,info.sizeofcmds+(uint32_t)cmd_size); }
    else { wr32(data.data()+16,info.ncmds+1); wr32(data.data()+20,info.sizeofcmds+(uint32_t)cmd_size); }
    vector<uint8_t> cmd(cmd_size,0); wr32(cmd.data(),0x8000001cu); wr32(cmd.data()+4,(uint32_t)cmd_size); wr32(cmd.data()+8,12);
    memcpy(cmd.data()+12,path.data(),path.size()); memcpy(data.data()+old_end,cmd.data(),cmd.size());
    if(action) *action="added";
    return refresh_info();
}

Result MachoFile::set_min_os(const string& version){
    uint32_t v=encode_version(version);
    if(info.buildVersionCmd){ wr32(data.data()+info.buildVersionCmd+12,v); info.minOS=decode_version(v); }
    if(info.versionMinCmd){ wr32(data.data()+info.versionMinCmd+8,v); info.minOS=decode_version(v); }
    if(!info.buildVersionCmd && !info.versionMinCmd) return Result::failure("no LC_BUILD_VERSION/LC_VERSION_MIN_IPHONEOS");
    return Result::success();
}

Result MachoFile::remove_code_signature_command(){
    MachCommand* cs=find_command(0x1d); if(!cs) return Result::success();
    uint32_t off=rd32(data.data()+cs->offset+8), size=rd32(data.data()+cs->offset+12);
    if(off && size && uint64_t(off)+size==data.size()) data.resize(off);
    wr32(data.data()+cs->offset+8,0); wr32(data.data()+cs->offset+12,0);
    info.codeSigOff=0; info.codeSigSize=0;
    return Result::success();
}

Result MachoFile::add_placeholder_code_signature(uint32_t* dataoff){
    MachCommand* cs=find_command(0x1d);
    if(!cs){
        size_t old_end=header_end(); size_t cmd_size=16;
        if(info.freeSpace<cmd_size){ size_t delta=align8(cmd_size-info.freeSpace+0x1000); if(auto r=extend_header(delta,old_end);!r)return r; old_end+=delta; }
        wr32(data.data()+16,info.ncmds+1); wr32(data.data()+20,info.sizeofcmds+16);
        vector<uint8_t> c(16,0); wr32(c.data(),0x1d); wr32(c.data()+4,16); memcpy(data.data()+old_end,c.data(),16);
        if(auto r=refresh_info();!r)return r;
        cs=find_command(0x1d);
    }
    *dataoff=rd32(data.data()+cs->offset+8);
    return Result::success();
}

Result MachoFile::thin_arm64(const string& fat_path,const string& out_path,string* arch_used){
    auto bytes=read_bytes(fat_path); if(!is_fat(bytes)) return copy_file(fat_path,out_path);
    vector<FatSlice> slices;
    if(auto fr=fat_slices(bytes,&slices);!fr) return fr;
    uint64_t chosen_off=0,chosen_size=0; string chosen_name;
    for(const auto& s:slices){
        string an=arch_name(s.cputype,s.cpusubtype);
        if(an=="arm64e" || an=="arm64"){
            if(an=="arm64" || chosen_name.empty()){
                chosen_off=s.offset; chosen_size=s.size; chosen_name=an;
            }
        }
    }
    if(!chosen_off) return Result::failure("no arm64 slice in fat binary");
    vector<uint8_t> slice(bytes.begin()+chosen_off,bytes.begin()+chosen_off+chosen_size);
    if(arch_used)*arch_used=chosen_name;
    return write_bytes(out_path,slice);
}
Result thin_to_arm64(const string& in,const string& out){ string a; return MachoFile::thin_arm64(in,out,&a); }

vector<MachoFile::ResolvedLoad> MachoFile::resolve_loads(const string& binary_path,const vector<string>& rpaths,const string& app_root){
    vector<ResolvedLoad> out;
    MachoFile mf; if(!mf.parse_file(binary_path,&mf)) return out;
    string binDir=dir_name(normalize_path(binary_path));
    auto expand=[&](string raw){
        string s=raw;
        // @rpath can be replaced by each rpath; first try executable/loader.
        vector<string> candidates;
        if(starts_with(s,"@executable_path/")) candidates.push_back(join_path(binDir,s.substr(17)));
        if(starts_with(s,"@loader_path/")) candidates.push_back(join_path(binDir,s.substr(13)));
        if(starts_with(s,"@rpath/")){
            string tail=s.substr(7);
            for(auto& rp:rpaths){ string base=rp; if(starts_with(base,"@executable_path/")) base=join_path(binDir,base.substr(17)); else if(starts_with(base,"@loader_path/")) base=join_path(binDir,base.substr(13)); else if(base=="@executable_path"||base=="@loader_path") base=binDir; candidates.push_back(normalize_path(join_path(base,tail))); }
        }
        if(!candidates.empty()){
            for(auto& c:candidates) if(file_exists(c)) return c;
            return candidates[0];
        }
        if(s[0]=='/') return s;
        return normalize_path(join_path(binDir,s));
    };
    auto handle=[&](const string& raw,bool weak){
        ResolvedLoad r; r.raw=raw; r.weak=weak;
        r.system=starts_with(raw,"/usr/lib/")||starts_with(raw,"/System/")||starts_with(raw,"/Library/");
        r.expanded=expand(raw); r.exists=file_exists(r.expanded); out.push_back(r);
    };
    for(auto& x:mf.info.loadDylibs) handle(x,false);
    for(auto& x:mf.info.weakDylibs) handle(x,true);
    for(auto& x:mf.info.reexportDylibs) handle(x,false);
    return out;
}

Result check_binary_dependencies(const string& binary_path,const string& app_root,
                                 vector<DependencyIssue>* errors,vector<DependencyIssue>* warnings,
                                 set<string>* visited){
    string canon=normalize_path(binary_path);
    if(visited && !visited->insert(canon).second) return Result::success();
    MachoFile mf; auto pr=MachoFile::parse_file(binary_path,&mf); if(!pr) return pr;
    auto loads=MachoFile::resolve_loads(binary_path,mf.info.rpaths,app_root);
    for(auto& l:loads){
        if(l.system || l.exists) continue;
        DependencyIssue d{binary_path,l.raw,l.expanded,l.weak?"warning":"error"};
        if(l.weak){ if(warnings) warnings->push_back(d); }
        else if(errors) errors->push_back(d);
        else return Result::failure("missing strong dependency: "+l.raw);
    }
    for(auto& l:loads){
        if(l.system||!l.exists) continue;
        // Recurse into local Mach-O dylibs/framework binaries.
        MachoFile dep; if(dep.parse_file(l.expanded,&dep) && !dep.info.fat){
            check_binary_dependencies(l.expanded,app_root,errors,warnings,visited);
        }
    }
    return Result::success();
}

} // namespace wc
