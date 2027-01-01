// Ad-hoc signing and CodeResources implementation.
#include "wc_sign.h"
#include "wc_archive.h"
#include <cctype>
#include <cstdio>
#include <cstring>
#include <fstream>

namespace wc {

static uint32_t rd32(const uint8_t* p){return uint32_t(p[0])|(uint32_t(p[1])<<8)|(uint32_t(p[2])<<16)|(uint32_t(p[3])<<24);}
static void wr32(uint8_t* p,uint32_t v){for(int i=0;i<4;i++)p[i]=(v>>(8*i))&255;}
static void wr64(uint8_t* p,uint64_t v){for(int i=0;i<8;i++)p[i]=(v>>(8*i))&255;}

static const char* B64="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
string base64_encode(const vector<uint8_t>& d){
    string out; out.reserve((d.size()+2)/3*4);
    for(size_t i=0;i<d.size();i+=3){
        uint32_t v=(uint32_t)d[i]<<16; if(i+1<d.size())v|=(uint32_t)d[i+1]<<8; if(i+2<d.size())v|=d[i+2];
        out+=B64[(v>>18)&63]; out+=B64[(v>>12)&63]; out+=(i+1<d.size())?B64[(v>>6)&63]:'='; out+=(i+2<d.size())?B64[v&63]:'=';
    }
    return out;
}
vector<uint8_t> base64_decode(const string& s){
    vector<int> tab(256,-1); for(int i=0;i<64;i++)tab[(unsigned char)B64[i]]=i;
    vector<uint8_t> out; int acc=0,bits=0;
    for(char c:s){ if(c=='='||isspace((unsigned char)c))continue; int v=tab[(unsigned char)c]; if(v<0)continue; acc=(acc<<6)|v; bits+=6; if(bits>=8){bits-=8;out.push_back((acc>>bits)&255);} }
    return out;
}

namespace {

// Exact dangerous entitlement keys.  Every one is removed regardless of
// its value (true or false): e.g. "no-sandbox=false" / "get-task-allow=false"
// must not survive as a residual key, because TrollStore/rootless helpers
// key off presence of the key rather than its boolean value in some paths.
const char* const kForbiddenExact[] = {
    "platform-application",
    "get-task-allow",
    "task_for_pid-allow",
    "run-unsigned-code",
    "dynamic-codesigning",
    "no-sandbox",
    "no-container",
    "persona-mgmt",
    "com.apple.private.security.no-sandbox",
    "com.apple.private.security.no-container",
    "com.apple.private.persona-mgmt",
    "com.apple.private.cs.debugger",
    "com.apple.private.skip-library-validation",
    "com.apple.private.security.storage.AppDataContainers",
    "com.apple.private.MobileContainerManager",
    "com.apple.private.container-manager",
    "com.apple.private.security.filesystem",
    "com.apple.private.filesystem",
    "com.apple.private.rootless",
    "com.apple.rootless",
    "com.apple.private.tcc.manager",
    "com.apple.private.security.tcc",
    "com.apple.private.installd",
    "com.apple.private.mobileinstall",
    "com.apple.private.softwareinstallation",
};

// Prefixes covering whole families of private escape / sandbox / install /
// task-port / storage entitlements.  Matches both the bare prefix and any
// dot-suffixed child key (e.g. com.apple.system-task-ports.control and
// .token.control, com.apple.private.persona.*).
const char* const kForbiddenPrefixes[] = {
    "com.apple.private.persona",
    "com.apple.system-task-ports",
    "com.apple.private.security.storage.",
    "com.apple.private.MobileContainerManager",
    "com.apple.private.container-manager",
    "com.apple.private.security.filesystem",
    "com.apple.private.filesystem",
    "com.apple.private.rootless",
    "com.apple.rootless",
    "com.apple.private.tcc.manager",
    "com.apple.private.security.tcc",
    "com.apple.private.sandbox",
    "com.apple.private.security.sandbox",
    "com.apple.private.installd",
    "com.apple.private.mobileinstall",
    "com.apple.private.softwareinstallation",
    "com.apple.private.cs.",
    "com.apple.private.security.cs.",
};

bool match_exact(const string& key) {
    for(const char* k:kForbiddenExact) if(key==k) return true;
    return false;
}
bool match_prefix(const string& key) {
    for(const char* p:kForbiddenPrefixes) if(starts_with(key,p)) return true;
    return false;
}

} // namespace

bool is_forbidden_target_entitlement(const string& key){
    return match_exact(key) || match_prefix(key);
}

bool entitlement_should_strip(const string& key,const Json& value){
    if(is_forbidden_target_entitlement(key)) return true;
    // A negative container-required flag makes TrollStore's RootHelper skip
    // writing com.apple.private.security.container-required, which breaks
    // container mapping.  Remove the key (the system/TrollStore then writes
    // the required true value); an explicit true is preserved.
    if(key=="com.apple.private.security.container-required"){
        if(value.is_bool() && !value.b) return true;
        if(value.is_number() && value.num==0) return true;
        if(value.is_string() && lower(value.str)=="false") return true;
    }
    return false;
}

vector<string> clean_entitlements(Json& ent,const EntitlementOptions& opt){
    (void)opt; // denylist is unconditional; options retained for API compatibility
    vector<string> removed;
    if(!ent.is_object()) return removed;
    for(auto it=ent.obj.begin();it!=ent.obj.end();){
        if(entitlement_should_strip(it->first,it->second)){
            removed.push_back(it->first);
            it=ent.obj.erase(it);
        } else ++it;
    }
    std::sort(removed.begin(),removed.end());
    removed.erase(std::unique(removed.begin(),removed.end()),removed.end());
    return removed;
}

// Locate the LC_CODE_SIGNATURE superblob slice of a whole Mach-O buffer.
// Returns false when the binary has no code signature command.
static bool locate_code_signature_blob(const vector<uint8_t>& m,size_t* off,size_t* size){
    MachoFile mf;
    // parse_bytes copies the buffer; the Mach-O header/load commands are what
    // we need, and the caller keeps ownership of m.
    if(MachoFile::parse_bytes(m,"",&mf) && mf.info.codeSigOff && mf.info.codeSigSize){
        size_t o=mf.info.codeSigOff, n=mf.info.codeSigSize;
        if(o+n<=m.size()){ *off=o; *size=n; return true; }
    }
    return false;
}

// Parse a superblob (base/len) and return the XML entitlements body (slot 5).
static string parse_xml_entitlements_slot(const uint8_t* base,size_t len){
    if(!base || len<12 || rd32(base)!=0xfade0cc0) return "";
    uint32_t count=rd32(base+8);
    for(uint32_t i=0;i<count && 12+i*8+8<=len;i++){
        uint32_t type=rd32(base+12+i*8), off=rd32(base+16+i*8);
        if(type!=5 || off+8>len) continue;
        uint32_t magic=rd32(base+off), blobLen=rd32(base+off+4);
        if(magic!=0xfade0c05 || blobLen<8 || off+blobLen>len) continue;
        string body(reinterpret_cast<const char*>(base+off+8),blobLen-8);
        if(body.find("<?xml")!=string::npos || body.find("<plist")!=string::npos) return body;
    }
    return "";
}

// Whether a superblob (base/len) contains a DER entitlements slot (type 7).
static bool superblob_has_der_slot(const uint8_t* base,size_t len){
    if(!base || len<12 || rd32(base)!=0xfade0cc0) return false;
    uint32_t count=rd32(base+8);
    for(uint32_t i=0;i<count && 12+i*8+8<=len;i++){
        uint32_t type=rd32(base+12+i*8), off=rd32(base+16+i*8);
        // Slot type 7 is DER entitlements.  The blob magic is 0xfade7171 in
        // current toolchains (an older/alternate value 0xfade7172 is also
        // accepted).  Require a readable header to avoid false positives on
        // unrelated bytes.
        if(type!=7 || off+8>len) continue;
        uint32_t magic=rd32(base+off);
        if(magic==0xfade7171 || magic==0xfade7172) return true;
    }
    return false;
}

bool has_der_entitlements_slot(const vector<uint8_t>& m){
    size_t off=0,size=0;
    if(locate_code_signature_blob(m,&off,&size))
        return superblob_has_der_slot(m.data()+off,size);
    // Fallback: scan for a superblob header (e.g. signature located outside
    // the standard load-command path).
    for(size_t i=0;i+12<=m.size();++i){
        if(rd32(m.data()+i)==0xfade0cc0 &&
           superblob_has_der_slot(m.data()+i,m.size()-i)) return true;
    }
    return false;
}

string extract_entitlements_xml(const vector<uint8_t>& m){
    size_t off=0,size=0;
    if(locate_code_signature_blob(m,&off,&size)){
        string body=parse_xml_entitlements_slot(m.data()+off,size);
        if(!body.empty()) return body;
    }
    // Fallback: scan every candidate superblob (the superblob lives at the
    // end of the Mach-O and is not at file offset 0).
    for(size_t i=0;i+12<=m.size();++i){
        if(rd32(m.data()+i)!=0xfade0cc0) continue;
        string body=parse_xml_entitlements_slot(m.data()+i,m.size()-i);
        if(!body.empty()) return body;
    }
    return "";
}
string extract_entitlements_xml_file(const string& path){ auto b=read_bytes(path); return extract_entitlements_xml(b); }

static vector<uint8_t> build_code_directory(const vector<uint8_t>& code,size_t codeLimit,const string& ident){
    const uint32_t page=4096; uint32_t slots=(uint32_t)((codeLimit+page-1)/page);
    uint32_t identOff=88; string id=ident.empty()?"whalecompat.adhoc":ident;
    uint32_t hashOff=(identOff+(uint32_t)id.size()+1+7)&~7u;
    uint32_t cdLen=hashOff+slots*32;
    vector<uint8_t> cd(cdLen,0);
    wr32(cd.data(),0xfade0c02); wr32(cd.data()+4,cdLen); wr32(cd.data()+8,0x20400);
    wr32(cd.data()+12,0x20002); wr32(cd.data()+16,hashOff); wr32(cd.data()+20,identOff);
    wr32(cd.data()+24,0); wr32(cd.data()+28,slots); wr32(cd.data()+32,(uint32_t)codeLimit);
    cd[36]=32; cd[37]=2; cd[38]=0; cd[39]=12; // SHA-256, pageSize=2^12
    wr32(cd.data()+40,0); wr32(cd.data()+44,0); wr32(cd.data()+48,0); wr32(cd.data()+52,0);
    wr64(cd.data()+56,codeLimit); wr64(cd.data()+64,0); wr64(cd.data()+72,0); wr64(cd.data()+80,0);
    memcpy(cd.data()+identOff,id.data(),id.size()); cd[identOff+id.size()]=0;
    for(uint32_t i=0;i<slots;i++){
        size_t start=(size_t)i*page, n=std::min<size_t>(page,codeLimit-start);
        string h=sha256_hex(code.data()+start,n);
        for(int j=0;j<32;j++){ unsigned x; sscanf(h.c_str()+2*j,"%2x",&x); cd[hashOff+i*32+j]=(uint8_t)x; }
    }
    return cd;
}

SignResult sign_macho_file(const string& path,const string& entitlementsXml,const string& identifier,const string& ldidPath){
    SignResult sr;
    MachoFile mf; auto pr=MachoFile::parse_file(path,&mf); if(!pr){sr.ok=false;sr.error=pr.error;return sr;}
    if(mf.info.fat){sr.ok=false;sr.error="fat binary must be thinned before signing";return sr;}
    string entXml=entitlementsXml;
    if(entXml.empty()) entXml=extract_entitlements_xml(mf.data);
    // External ldid is optional.  It must be a real executable and its result
    // is still independently verified by validate_app_bundle.
    if(!ldidPath.empty() && file_exists(ldidPath)){
        string entPath=path+".entitlements.tmp";
        if(!entXml.empty()) write_file(entPath,entXml);
        vector<string> args={ldidPath};
        if(!entXml.empty()) args.push_back("-S"+entPath); else args.push_back("-S");
        args.push_back(path);
        auto rr=run_process(args);
        remove(entPath.c_str());
        if(rr.exit_code==0){ sr.usedExternalLdid=true; sr.identifier=identifier; return sr; }
        // Fall through to built-in ad-hoc signer if external tool fails.
    }
    if(auto r=mf.remove_code_signature_command();!r){sr.ok=false;sr.error=r.error;return sr;}
    uint32_t sigDataOff=0;
    if(auto r=mf.add_placeholder_code_signature(&sigDataOff);!r){sr.ok=false;sr.error=r.error;return sr;}
    const size_t codeLimit=mf.data.size();
    string ident=identifier.empty()?base_name(path):identifier;
    vector<uint8_t> ent;
    if(!entXml.empty()){ ent.resize(8+entXml.size()); wr32(ent.data(),0xfade0c05); wr32(ent.data()+4,(uint32_t)ent.size()); memcpy(ent.data()+8,entXml.data(),entXml.size()); }
    uint32_t count=ent.empty()?1:2;
    // Compute the CD length first, then write the final LC_CODE_SIGNATURE
    // fields before hashing.  Those fields are inside the signed code range.
    vector<uint8_t> cdProbe=build_code_directory(mf.data,codeLimit,ident);
    uint32_t blobLen=12+count*8+(uint32_t)cdProbe.size()+(uint32_t)ent.size();
    MachCommand* cs=mf.find_command(0x1d);
    if(!cs){sr.ok=false;sr.error="code signature command disappeared";return sr;}
    wr32(mf.data.data()+cs->offset+8,(uint32_t)codeLimit);
    wr32(mf.data.data()+cs->offset+12,blobLen);
    vector<uint8_t> cd=build_code_directory(mf.data,codeLimit,ident);
    vector<uint8_t> super(blobLen,0);
    wr32(super.data(),0xfade0cc0); wr32(super.data()+4,blobLen); wr32(super.data()+8,count);
    uint32_t off=12+count*8;
    wr32(super.data()+12,0); wr32(super.data()+16,off);
    memcpy(super.data()+off,cd.data(),cd.size()); off+=cd.size();
    if(!ent.empty()){ wr32(super.data()+20,5); wr32(super.data()+24,off); memcpy(super.data()+off,ent.data(),ent.size()); off+=ent.size(); }
    // Append signature blob at the pre-computed code limit.
    if(codeLimit!=mf.data.size()){sr.ok=false;sr.error="code limit moved during signing";return sr;}
    mf.data.insert(mf.data.end(),super.begin(),super.end());
    if(auto r=mf.save_in_place();!r){sr.ok=false;sr.error=r.error;return sr;}
    sr.entitlementsXml=entXml; sr.identifier=identifier.empty()?base_name(path):identifier;
    return sr;
}

static bool excluded_resource(const string& rel){
    return rel=="_CodeSignature/CodeResources" || starts_with(rel,"_CodeSignature/") ||
           rel=="embedded.mobileprovision" || ends_with(rel,".DS_Store");
}

Result generate_code_resources(const string& app_root,string* out_path){
    string sigDir=join_path(app_root,"_CodeSignature"); if(auto r=mkdirs(sigDir);!r)return r;
    vector<string> files=list_files(app_root,true);
    string xml="<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<dict>\n";
    xml+="\t<key>files</key>\n\t<dict>\n";
    vector<std::pair<string,string>> entries;
    for(auto& abs:files){
        string rel=relative_path(app_root,abs);
        if(excluded_resource(rel)) continue;
        string sha1=sha1_file(abs), sha256=sha256_file(abs);
        if(sha1.empty()||sha256.empty()) return Result::failure("hash failed: "+rel);
        entries.push_back({rel,sha256});
        xml+="\t\t<key>"+replace_all(rel,"&","&amp;")+"</key>\n\t\t<data>";
        // sha1 is returned as hex; convert to raw bytes then base64.
        vector<uint8_t> raw1; for(size_t i=0;i<sha1.size();i+=2){unsigned x;sscanf(sha1.c_str()+i,"%2x",&x);raw1.push_back((uint8_t)x);}
        xml+=base64_encode(raw1)+"</data>\n";
    }
    xml+="\t</dict>\n\t<key>files2</key>\n\t<dict>\n";
    for(auto& [rel,sha256]:entries){
        string sha1=sha1_file(join_path(app_root,rel));
        vector<uint8_t> raw256,raw1;
        for(size_t i=0;i<sha256.size();i+=2){unsigned x;sscanf(sha256.c_str()+i,"%2x",&x);raw256.push_back((uint8_t)x);}
        for(size_t i=0;i<sha1.size();i+=2){unsigned x;sscanf(sha1.c_str()+i,"%2x",&x);raw1.push_back((uint8_t)x);}
        xml+="\t\t<key>"+replace_all(rel,"&","&amp;")+"</key>\n\t\t<dict>\n";
        xml+="\t\t\t<key>hash</key><data>"+base64_encode(raw256)+"</data>\n";
        xml+="\t\t\t<key>hash2</key><data>"+base64_encode(raw1)+"</data>\n";
        xml+="\t\t</dict>\n";
    }
    xml+="\t</dict>\n";
    xml+="\t<key>rules</key>\n\t<dict>\n";
    xml+="\t\t<key>files</key><dict><key>cdhash</key><true/><key>optional</key><true/></dict>\n";
    xml+="\t\t<key>files2</key><dict><key>cdhash</key><true/><key>optional</key><true/></dict>\n";
    xml+="\t</dict>\n";
    xml+="\t<key>rules2</key>\n\t<dict>\n";
    xml+="\t\t<key>files</key><dict><key>cdhash</key><true/><key>optional</key><true/></dict>\n";
    xml+="\t\t<key>files2</key><dict><key>cdhash</key><true/><key>optional</key><true/></dict>\n";
    xml+="\t</dict>\n</dict>\n</plist>\n";
    string out=join_path(sigDir,"CodeResources");
    if(auto r=write_file(out,xml);!r)return r;
    if(out_path)*out_path=out;
    return Result::success();
}

static string hex_of_b64_data(const Json& v){ vector<uint8_t> b=base64_decode(v.as_string()); return to_hex(b.data(),b.size()); }

Result verify_code_resources(const string& app_root,Json* report){
    string path=join_path(app_root,"_CodeSignature/CodeResources");
    auto pl=Plist::parse_file(path); if(!pl) return Result::failure("CodeResources unreadable");
    Json files=pl->get("files"), files2=pl->get("files2");
    if(!files.is_object()||!files2.is_object()) return Result::failure("CodeResources missing files/files2");
    vector<string> actual;
    for(auto& abs:list_files(app_root,true)){
        string rel=relative_path(app_root,abs); if(excluded_resource(rel))continue; actual.push_back(rel);
        string sha1=sha1_file(abs), sha256=sha256_file(abs);
        if(!files.has(rel)) return Result::failure("CodeResources missing "+rel);
        if(hex_of_b64_data(files.at(rel))!=sha1) return Result::failure("SHA-1 mismatch: "+rel);
        if(!files2.has(rel)) return Result::failure("files2 missing "+rel);
        const Json& f2=files2.at(rel);
        if(hex_of_b64_data(f2.at("hash"))!=sha256) return Result::failure("SHA-256 mismatch: "+rel);
        if(f2.has("hash2") && hex_of_b64_data(f2.at("hash2"))!=sha1) return Result::failure("SHA-1 files2 mismatch: "+rel);
    }
    for(auto& [k,v]:files.obj) if(std::find(actual.begin(),actual.end(),k)==actual.end()) return Result::failure("CodeResources extra file: "+k);
    if(report){ report->set("expected",(int)actual.size()); report->set("verified",(int)actual.size()); }
    return Result::success();
}

static bool verify_cd_hashes(const vector<uint8_t>& macho,uint32_t sigOff,const vector<uint8_t>& sig,string* err){
    if(sig.size()<12 || rd32(sig.data())!=0xfade0cc0){*err="missing SuperBlob";return false;}
    uint32_t count=rd32(sig.data()+8); uint32_t cdOff=0,cdLen=0;
    for(uint32_t i=0;i<count;i++){ uint32_t type=rd32(sig.data()+12+i*8),off=rd32(sig.data()+16+i*8); if(type==0){cdOff=off;break;} }
    if(!cdOff || cdOff+36>sig.size()){*err="missing CodeDirectory";return false;}
    const uint8_t* cd=sig.data()+cdOff; cdLen=rd32(cd+4);
    if(rd32(cd)!=0xfade0c02 || cdOff+cdLen>sig.size()){*err="bad CodeDirectory";return false;}
    uint32_t hashOff=rd32(cd+16), slots=rd32(cd+28), codeLimit=rd32(cd+32);
    uint8_t hashSize=cd[36], pageShift=cd[39];
    if(hashSize!=32 || pageShift!=12){*err="unsupported hash/page";return false;}
    if(codeLimit>macho.size() || (sigOff && codeLimit>sigOff)){*err="codeLimit beyond file";return false;}
    for(uint32_t i=0;i<slots;i++){
        uint32_t start=i<<pageShift, n=std::min<uint32_t>(1u<<pageShift,codeLimit-start);
        string got=sha256_hex(macho.data()+start,n);
        char exp[65]; for(int j=0;j<32;j++) snprintf(exp+2*j,3,"%02x",cd[hashOff+i*32+j]);
        if(got!=exp){*err="page hash mismatch "+std::to_string(i);return false;}
    }
    return true;
}

ValidationReport validate_app_bundle(const string& app_root){
    ValidationReport rep;
    vector<string> machos;
    for(auto& abs:list_files(app_root,true)){
        auto b=read_bytes(abs); if(MachoFile::is_macho(b)) machos.push_back(abs);
    }
    rep.machoCount=(int)machos.size();
    Json sigCheck=Json::object(); sigCheck.set("name","codeSignatureBlob"); sigCheck.set("passed",true);
    Json entCheck=Json::object(); entCheck.set("name","entitlementsClean"); entCheck.set("passed",true);
    Json depCheck=Json::object(); depCheck.set("name","loadCommandResolution"); depCheck.set("passed",true);
    for(auto& path:machos){
        MachoFile mf; if(!MachoFile::parse_file(path,&mf)){ rep.errors.push_back("cannot parse Mach-O: "+path); sigCheck.set("passed",false); continue; }
        if(mf.info.fat){ rep.warnings.push_back("fat binary not thinned: "+relative_path(app_root,path)); continue; }
        if(!mf.info.codeSigOff || !mf.info.codeSigSize){ rep.errors.push_back("unsigned Mach-O: "+relative_path(app_root,path)); sigCheck.set("passed",false); continue; }
        rep.signedCount++;
        vector<uint8_t> sig(mf.data.begin()+mf.info.codeSigOff,mf.data.begin()+mf.info.codeSigOff+mf.info.codeSigSize);
        string err; if(!verify_cd_hashes(mf.data,mf.info.codeSigOff,sig,&err)){ rep.errors.push_back(relative_path(app_root,path)+": "+err); sigCheck.set("passed",false); }
        string xml=extract_entitlements_xml(mf.data);
        if(!xml.empty()){
            auto pl=Plist::parse_xml(xml); if(!pl || !pl->root.is_object()){rep.errors.push_back("malformed or non-dict entitlements XML: "+path);entCheck.set("passed",false);}
            else {
                // Shared with clean_entitlements(): any surviving key that the
                // cleaner would strip fails the gate, regardless of value.
                for(auto& [k,v]:pl->root.obj){
                    if(entitlement_should_strip(k,v)){
                        rep.errors.push_back("forbidden entitlement remains: "+k+" ("+relative_path(app_root,path)+")");
                        entCheck.set("passed",false);
                    }
                }
            }
        } else if(has_der_entitlements_slot(mf.data)){
            // A DER-only entitlements slot cannot be audited/cleaned from XML
            // here.  The re-signer must replace it with a cleaned XML slot;
            // failing closed prevents an unwashed DER blob from shipping.
            rep.errors.push_back("DER-only entitlements must be re-signed from cleaned XML: "+relative_path(app_root,path));
            entCheck.set("passed",false);
        }
    }
    Json resCheck=Json::object(); resCheck.set("name","codeResourcesExact"); resCheck.set("passed",true);
    Json crReport; auto cr=verify_code_resources(app_root,&crReport);
    if(!cr){ resCheck.set("passed",false); resCheck.set("detail",cr.error); rep.errors.push_back(cr.error); }
    else resCheck.set("detail","all resource hashes match");
    vector<DependencyIssue> derrors,dwarnings; set<string> visited;
    for(auto& path:machos){
        check_binary_dependencies(path,app_root,&derrors,&dwarnings,&visited);
    }
    for(auto& d:derrors){ rep.errors.push_back(d.binary+" -> "+d.load+": "+d.expanded); depCheck.set("passed",false); }
    for(auto& d:dwarnings) rep.warnings.push_back(d.binary+" -> "+d.load+" (weak)");
    sigCheck.set("detail",std::to_string(rep.signedCount)+"/"+std::to_string(rep.machoCount)+" signed");
    entCheck.set("detail","forbidden keys absent; app groups preserved by cleaning step");
    depCheck.set("detail",std::to_string(derrors.size())+" strong load errors, "+std::to_string(dwarnings.size())+" weak warnings");
    rep.checks.push_back(sigCheck); rep.checks.push_back(resCheck); rep.checks.push_back(entCheck); rep.checks.push_back(depCheck);
    rep.passed=rep.errors.empty();
    return rep;
}

Json ValidationReport::to_json() const {
    Json j=Json::object(); j.set("ok",true); j.set("passed",passed); j.set("machOCount",machoCount); j.set("signedMachOCount",signedCount);
    Json arr=Json::array(); for(auto& c:checks) arr.push(c); j.set("checks",arr);
    Json es=Json::array(); for(auto&e:errors)es.push(e); j.set("errors",es);
    Json ws=Json::array(); for(auto&w:warnings)ws.push(w); j.set("warnings",ws);
    return j;
}

string find_app_bundle(const string& root){
    if(is_dir(root) && file_exists(join_path(root,"Info.plist"))) return root;
    string fallback;
    for(auto& f:list_files(root,true)){
        if(base_name(f)!="Info.plist") continue;
        string app=dir_name(f);
        if(!ends_with(app,".app")) continue;
        if(relative_path(root,app).find("Payload/")==0 || relative_path(root,app)=="Payload") return app;
        if(fallback.empty()) fallback=app;
    }
    return fallback;
}

ValidationReport validate_ipa_file(const string& ipa_path){
    string tmp=join_path(dir_name(ipa_path),".wc-validate-"+timestamp_iso());
    mkdirs(tmp); vector<string> files; auto r=extract_zip(ipa_path,tmp,&files);
    ValidationReport rep;
    if(!r){rep.passed=false;rep.errors.push_back(r.error);remove_all(tmp);return rep;}
    string app=find_app_bundle(tmp);
    if(app.empty()){rep.passed=false;rep.errors.push_back("no .app bundle in IPA");remove_all(tmp);return rep;}
    rep=validate_app_bundle(app); remove_all(tmp); return rep;
}

} // namespace wc
