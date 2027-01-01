#include "wc_plugin.h"
#include "wc_archive.h"
#include "wc_macho.h"

namespace wc {

static Json plugin_info_from_binary(const string& bin,const string& kind){
    Json j=Json::object();
    MachoFile mf; auto r=MachoFile::parse_file(bin,&mf);
    j.set("ok",r.ok);
    if(!r){ j.set("error",r.error); return j; }
    j.set("kind",kind); j.set("name",base_name(bin)); j.set("path",bin);
    j.set("sha256",sha256_file(bin)); j.set("sizeBytes",(int64_t)file_size(bin));
    Json archs=Json::array(); for(auto&a:mf.info.archs) archs.push(a);
    if(mf.info.archs.empty()) archs.push(mf.info.cputype?arch_name(mf.info.cputype,mf.info.cpusubtype):"unknown");
    j.set("archs",archs); j.set("minOS",mf.info.minOS); j.set("sdk",mf.info.sdk);
    Json libs=Json::array();
    for(auto&x:mf.info.loadDylibs) libs.push(x);
    for(auto&x:mf.info.weakDylibs) libs.push(x);
    for(auto&x:mf.info.reexportDylibs) libs.push(x);
    j.set("linkedLibs",libs);
    Json rp=Json::array(); for(auto&x:mf.info.rpaths) rp.push(x); j.set("rpaths",rp);
    string all, symbolText;
    for(auto&s:mf.info.symbols){ string ls=lower(s); all+=ls+"\n"; symbolText+=ls+"\n"; }
    // Include raw printable strings because ObjC selectors may not be in the
    // nlist symbol table of a stripped dylib.
    auto bytes=read_bytes(bin); string raw; raw.resize(std::min<size_t>(bytes.size(),16u*1024*1024));
    for(size_t i=0;i<raw.size();i++) raw[i]=(char)tolower((unsigned char)bytes[i]);
    all+=raw;
    string rawOriginal; rawOriginal.resize(raw.size());
    for(size_t i=0;i<raw.size();i++) rawOriginal[i]=(char)bytes[i];

    auto linked_contains=[&](const char* needle){
        for(const auto& lib:libs.arr){
            if(lower(lib.as_string()).find(needle)!=string::npos) return true;
        }
        return false;
    };
    auto contains_any=[](const string& hay,std::initializer_list<const char*> needles){
        for(const char* n:needles) if(hay.find(n)!=string::npos) return true;
        return false;
    };
    // A method/selector name containing "Substrate" is not evidence that the
    // plugin links the Substrate runtime.  Require a linked library, a known
    // hook symbol, or a concrete runtime path/framework string.
    bool linkedSubstrate=linked_contains("substrate");
    bool hookSymbol=contains_any(symbolText,{
        "mshookfunction","mshookmessageex","msfindsymbol","_mshook"
    });
    bool substratePath=contains_any(raw,{
        "cydiasubstrate.framework",
        "libsubstrate.dylib",
        "/library/mobilesubstrate/dynamiclibraries/"
    }) || rawOriginal.find("CydiaSubstrate")!=string::npos;
    bool substrate=linkedSubstrate || hookSymbol || substratePath;

    bool linkedElleKit=linked_contains("ellekit");
    bool elleKitPath=contains_any(raw,{"libellekit","ellekit.framework"}) ||
                     rawOriginal.find("ElleKit.framework")!=string::npos ||
                     symbolText.find("libellekit")!=string::npos;
    bool ellekit=linkedElleKit || elleKitPath;
    j.set("usesSubstrate",substrate); j.set("usesElleKit",ellekit);
    j.set("requiresJailbreak",substrate||ellekit);
    Json tags=Json::array(); vector<string> methods;
    auto tag=[&](const char* t){ bool exists=false; for(auto& x:tags.arr) if(x.as_string()==t) exists=true; if(!exists) tags.push(t); };
    if(all.find("operatingSystemVersion")!=string::npos || all.find("isOperatingSystemAtLeastVersion")!=string::npos ||
       all.find("systemversion")!=string::npos || all.find("operatingsystemversionstring")!=string::npos) tag("versionSimulation");
    if(all.find("sethoverstyle")!=string::npos || all.find("hoverstyle")!=string::npos) tag("hoverStyle");
    if(all.find("eventkit")!=string::npos || all.find("requestfullaccesstoreminders")!=string::npos) tag("eventKit");
    if(all.find("swiftui")!=string::npos || all.find("_swift")!=string::npos || all.find("swiftcompat")!=string::npos) tag("swiftCompat");
    if(all.find("storekit")!=string::npos) tag("storeKit");
    if(all.find("appintents")!=string::npos) tag("appIntents");
    for(const char* m:{"setHoverStyle:","operatingSystemVersion","operatingSystemVersionString",
                         "isOperatingSystemAtLeastVersion:","requestFullAccessToRemindersWithCompletion:",
                         "requestFullAccessToEventsWithCompletion:"}){
        if(all.find(lower(m))!=string::npos) methods.push_back(m);
    }
    j.set("behaviorTags",tags); Json ma=Json::array(); for(auto&m:methods)ma.push(m); j.set("methodTargets",ma);
    Json warns=Json::array();
    if(substrate) warns.push("插件链接 CydiaSubstrate/Substrate；根环境需提供兼容 Substrate 运行时。");
    if(ellekit) warns.push("插件使用 ElleKit；无根/无根环境需确认注入器支持。");
    j.set("warnings",warns);
    return j;
}

static string find_framework_binary(const string& fw){
    string name=base_name(fw); if(ends_with(name, ".framework")) name=name.substr(0,name.size()-10);
    string bin=join_path(fw,name); if(file_exists(bin)) return bin;
    for(auto& f:list_files(fw,false)) if(MachoFile::is_macho(read_bytes(f))) return f;
    return "";
}

Json inspect_plugin(const string& path){
    Json out=Json::object(); out.set("ok",true); out.set("path",path);
    if(!file_exists(path)) return Json{{"ok",false},{"error","插件路径不存在: "+path}};
    string lowerPath=lower(path);
    if(is_dir(path) && ends_with(lowerPath,".framework")){
        string bin=find_framework_binary(path); if(bin.empty()) return Json{{"ok",false},{"error","framework 内未找到 Mach-O"}};
        Json j=plugin_info_from_binary(bin,"framework"); j.set("frameworkDir",path); return j;
    }
    if(ends_with(lowerPath,".deb")){
        string tmp=join_path(dir_name(path),".wc-deb-"+sha256_file(path).substr(0,12));
        remove_all(tmp); vector<string> files; auto r=extract_deb(path,tmp,&files);
        if(!r) return Json{{"ok",false},{"error",r.error}};
        vector<string> bins;
        for(auto&f:files){ if(ends_with(lower(f),".dylib") || ends_with(lower(f),".framework")) bins.push_back(f); }
        Json items=Json::array();
        for(auto&b:bins){ Json j=plugin_info_from_binary(b,ends_with(lower(b),".framework")?"framework":"dylib"); items.push(j); }
        if(bins.empty()) return Json{{"ok",false},{"error","deb 中未找到 dylib/framework"}};
        Json first=items.at(0); first.set("kind","deb"); first.set("items",items); first.set("extractedDir",tmp);
        return first;
    }
    if(ends_with(lowerPath,".zip")){
        string tmp=join_path(dir_name(path),".wc-zip-"+sha256_file(path).substr(0,12));
        remove_all(tmp); vector<string> files; auto r=extract_zip(path,tmp,&files);
        if(!r) return Json{{"ok",false},{"error",r.error}};
        string manifestPath=join_path(tmp,"plugin.json");
        Json manifest;
        if(file_exists(manifestPath)){ auto pj=Json::parse(read_file(manifestPath)); if(pj) manifest=*pj; }
        string entry=manifest.getStr("entry");
        string bin;
        if(!entry.empty()) bin=join_path(tmp,entry);
        else for(auto&f:files) if(ends_with(lower(f),".dylib")){bin=f;break;}
        Json j;
        if(!bin.empty() && file_exists(bin)) j=plugin_info_from_binary(bin,"package");
        else j=Json::object();
        j.set("kind","package"); j.set("manifest",manifest); j.set("extractedDir",tmp); j.set("ok",true);
        return j;
    }
    if(MachoFile::is_macho(read_bytes(path))) return plugin_info_from_binary(path,"dylib");
    return Json{{"ok",false},{"error","不支持的插件类型（需要 .dylib/.framework/.deb/.zip）"}};
}

Json extract_deb_plugin(const string& deb_path,const string& out_dir){
    Json out=Json::object();
    if(!file_exists(deb_path)) return Json{{"ok",false},{"error","deb 不存在"}};
    string sha=sha256_file(deb_path).substr(0,8);
    string dest=join_path(out_dir,sha); mkdirs(dest);
    string tmp=join_path(out_dir,".tmp-"+sha); remove_all(tmp);
    vector<string> files; auto r=extract_deb(deb_path,tmp,&files);
    if(!r){remove_all(tmp);return Json{{"ok",false},{"error",r.error}};}
    vector<string> selected;
    for(auto&f:files){
        string lf=lower(f);
        bool substrate=lf.find("library/mobilesubstrate/dynamiclibraries/")!=string::npos;
        bool dylib=ends_with(lf,".dylib");
        bool framework=lf.find(".framework/")!=string::npos || ends_with(lf,".framework");
        if(substrate||dylib||framework){
            string rel=relative_path(tmp,f);
            string target=join_path(dest,rel);
            if(auto cr=copy_file(f,target);!cr){remove_all(tmp);return Json{{"ok",false},{"error",cr.error}};}
            selected.push_back(target);
        }
    }
    remove_all(tmp);
    if(selected.empty()) return Json{{"ok",false},{"error","deb 未包含可注入 dylib/framework；脚本未执行"}};
    Json items=Json::array();
    for(auto&p:selected) items.push(inspect_plugin(p));
    out.set("ok",true); out.set("pluginDir",dest); out.set("items",items); out.set("sha256",sha256_file(deb_path));
    return out;
}

Json import_plugin_package(const string& zip_path,const string& out_dir){
    Json out=Json::object();
    if(!file_exists(zip_path)) return Json{{"ok",false},{"error","插件包不存在"}};
    string tmp=join_path(out_dir,".import-"+sha256_file(zip_path).substr(0,8)); remove_all(tmp); mkdirs(tmp);
    vector<string> files; auto r=extract_zip(zip_path,tmp,&files);
    if(!r){remove_all(tmp);return Json{{"ok",false},{"error",r.error}};}
    string mp=join_path(tmp,"plugin.json");
    if(!file_exists(mp)){remove_all(tmp);return Json{{"ok",false},{"error","plugin.json 缺失"}};}
    string err; auto manifest=Json::parse(read_file(mp),&err);
    if(!manifest){remove_all(tmp);return Json{{"ok",false},{"error","plugin.json 非法: "+err}};}
    if(!manifest->is_object() || manifest->getStr("pluginId").empty()){remove_all(tmp);return Json{{"ok",false},{"error","plugin.json 缺少 pluginId"}};}
    string id=manifest->getStr("pluginId");
    // pluginId is used as a directory name under out_dir and then removed.
    // Reject any path separator / traversal / NUL / drive letter so a
    // malicious manifest cannot delete or copy outside the plugin store.
    bool safeId=!id.empty() && id!="." && id!=".." &&
                id.find('/')==string::npos && id.find('\\')==string::npos &&
                id.find('\0')==string::npos &&
                !(id.size()>=2 && id[1]==':');
    if(!safeId){remove_all(tmp);return Json{{"ok",false},{"error","非法 pluginId（只允许单级目录名）: "+id}};}
    for(auto&f:files){
        string rel=relative_path(tmp,f);
        if(!is_within(tmp,join_path(tmp,rel))){remove_all(tmp);return Json{{"ok",false},{"error","插件包含越界路径"}};}
    }
    string dest=join_path(out_dir,id);
    if(!is_within(out_dir,dest)){remove_all(tmp);return Json{{"ok",false},{"error","插件目标目录越界: "+id}};}
    remove_all(dest); mkdirs(dir_name(dest));
    if(auto cr=copy_tree(tmp,dest);!cr){remove_all(tmp);return Json{{"ok",false},{"error",cr.error}};}
    remove_all(tmp);
    out.set("ok",true); out.set("pluginDir",dest); out.set("manifest",*manifest);
    return out;
}

string find_app_executable(const string& app_dir,const Json& info){
    string exec=info.getStr("CFBundleExecutable");
    if(exec.empty()){ string n=base_name(app_dir); if(ends_with(n,".app")) exec=n.substr(0,n.size()-4); }
    string p=join_path(app_dir,exec);
    if(is_file(p)) return p;
    for(auto&f:list_files(app_dir,false)) if(MachoFile::is_macho(read_bytes(f))) return f;
    return "";
}

} // namespace wc
