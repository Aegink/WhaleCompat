#include "wc_core_c.h"
#include "wc_common.h"
#include "wc_ipa.h"
#include "wc_plugin.h"
#include "wc_macho.h"
#include "wc_sign.h"

#include <cstdlib>
#include <cstring>
#include <atomic>

using namespace wc;

static volatile bool g_cancel = false;

static char* dup_json(const Json& j){
    string s=j.dump(2);
    char* p=(char*)malloc(s.size()+1);
    if(p){ memcpy(p,s.data(),s.size()); p[s.size()]=0; }
    return p;
}
static char* dup_string(const string& s){ return dup_json(Json(s)); }

extern "C" char* wc_probe_ipa(const char* path){
    if(!path) return dup_json(Json{{"ok",false},{"error","null path"}});
    return dup_json(probe_ipa(path));
}

extern "C" char* wc_probe_binary(const char* path){
    Json j=Json::object();
    MachoFile mf; auto r=MachoFile::parse_file(path,&mf);
    if(!r){j.set("ok",false);j.set("error",r.error);return dup_json(j);}
    j.set("ok",true); j.set("path",path); j.set("sha256",sha256_file(path));
    j.set("sizeBytes",(int64_t)file_size(path)); j.set("archs",Json::array());
    for(auto&a:mf.info.archs) j.at("archs").push(a);
    j.set("minOS",mf.info.minOS); j.set("sdk",mf.info.sdk); j.set("cryptid",(int)mf.info.cryptid);
    j.set("freeSpace",(int)mf.info.freeSpace);
    Json d=Json::array(); for(auto&x:mf.info.loadDylibs)d.push(x); for(auto&x:mf.info.weakDylibs)d.push(x); j.set("linkedLibs",d);
    Json rp=Json::array(); for(auto&x:mf.info.rpaths)rp.push(x); j.set("rpaths",rp);
    Json ff=Json::object(); for(auto&[k,v]:mf.info.featureFlags)ff.set(k,v); j.set("featureFlags",ff);
    Json hr=Json::array(); for(auto&x:mf.info.highRiskSymbols)hr.push(x); j.set("highRiskSymbols",hr);
    return dup_json(j);
}

extern "C" char* wc_inspect_plugin(const char* path){
    if(!path) return dup_json(Json{{"ok",false},{"error","null path"}});
    return dup_json(inspect_plugin(path));
}
extern "C" char* wc_extract_deb_plugin(const char* deb,const char* out){
    if(!deb||!out) return dup_json(Json{{"ok",false},{"error","null argument"}});
    return dup_json(extract_deb_plugin(deb,out));
}
extern "C" char* wc_import_plugin_package(const char* zip,const char* out){
    if(!zip||!out) return dup_json(Json{{"ok",false},{"error","null argument"}});
    return dup_json(import_plugin_package(zip,out));
}
extern "C" char* wc_validate_ipa(const char* path){
    if(!path) return dup_json(Json{{"ok",false},{"error","null path"}});
    if(is_dir(path)){
        string app=find_app_bundle(path); if(app.empty()) app=path;
        return dup_json(validate_app_bundle(app).to_json());
    }
    return dup_json(validate_ipa_file(path).to_json());
}
extern "C" char* wc_sha256_file(const char* path){ return dup_string(sha256_file(path?path:"")); }

extern "C" char* wc_run_plan(const char* input,const char* work,const char* output,
                             const char* plan_json,WCCoreProgressCallback cb,void* user){
    g_cancel=false;
    ProgressFn fn;
    if(cb) fn=[cb,user](const ProgressEvent& e){ cb(e.type.c_str(),e.stage.c_str(),e.percent,e.message.c_str(),e.code,user); };
    Json r=run_plan_json(input?input:"",work?work:"",output?output:"",plan_json?plan_json:"",fn,&g_cancel);
    return dup_json(r);
}
extern "C" void wc_cancel_current_conversion(void){ g_cancel=true; }
extern "C" void wc_free_string(char* s){ free(s); }
