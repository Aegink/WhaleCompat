// IPA probe and conversion pipeline.
#include "wc_ipa.h"
#include "wc_archive.h"
#include "wc_macho.h"
#include "wc_sign.h"
#include "wc_plugin.h"
#include <cstdlib>
#include <unistd.h>
#include <sys/stat.h>

namespace wc {

static string sha8(const string& s){ return sha256_hex(reinterpret_cast<const uint8_t*>(s.data()),s.size()).substr(0,8); }

static Json plist_json(const string& path){ auto p=Plist::parse_file(path); return p?p->root:Json(); }

bool is_protected_target_bundle_id(const string& bundleId){
    string b=lower(trim(bundleId));
    if(b.empty()) return false;
    // All Apple first-party/system apps are off-limits.
    if(starts_with(b,"com.apple.")) return true;
    // TrollStore itself and its persistence/helper family.  A plain prefix
    // also covers com.opa334.trollstorehelper etc.
    if(starts_with(b,"com.opa334.trollstore")) return true;
    static const char* const kExplicit[] = {
        "com.opa334.trollstore",
        "com.opa334.trollstorehelper",
        "com.opa334.trollstore-persistence",
    };
    for(const char* id:kExplicit) if(b==id) return true;
    return false;
}

bool is_high_risk_extension_point(const string& extensionPointId){
    string p=lower(trim(extensionPointId));
    if(p.empty()) return false;
    // Token substrings intentionally broad: a third-party keyboard/AutoFill/
    // VPN/file-provider extension is just as dangerous as the Apple one.
    static const char* const kTokens[] = {
        "keyboard",                 // com.apple.keyboard-service
        "credential",               // authentication-services-credential-provider
        "fileprovider",             // fileprovider-nonui / fileprovider-ui
        "networkextension",         // com.apple.networkextension.*
        "vpn",                      // VPN / content-filter / packet-tunnel
        "identitylookup",           // MessageFilter / ClassificationUI
        "callkit",                  // Call Directory / system call services
    };
    for(const char* tok:kTokens) if(p.find(tok)!=string::npos) return true;
    return false;
}

// Apple production builds (iOS and macOS) must never honor a plan-provided
// debug bypass.  The preprocessor removes the JSON field read entirely so a
// crafted plan cannot even reference the switch in an iOS binary.
// Test-only plan switches exist ONLY in host test binaries explicitly compiled
// with WC_HOST_TESTS_ENABLED (defined by Tests scripts only, never in project.yml
// or Xcode targets). Production / iOS (WHALE_IOS_BUILD) builds pre-process the
// JSON field strings out completely even if WC_HOST_TESTS_ENABLED leaked in.
bool high_risk_extension_debug_allowed(const Json& plan){
#if !defined(WHALE_IOS_BUILD) && defined(WC_HOST_TESTS_ENABLED)
    return plan.boolean("allowHighRiskExtensionTargets",false);
#else
    (void)plan;
    return false;
#endif
}

bool disk_reserve_test_bypass(const Json& plan){
#if !defined(WHALE_IOS_BUILD) && defined(WC_HOST_TESTS_ENABLED)
    return plan.boolean("allowLowDiskReserveForTests",false);
#else
    (void)plan;
    return false;
#endif
}

vector<string> all_macho_files(const string& root){
    vector<string> out;
    for(auto& f:list_files(root,true)){
        auto b=read_bytes(f); if(MachoFile::is_macho(b)) out.push_back(f);
    }
    return out;
}

Json probe_ipa(const string& input){
    Json j=Json::object(); j.set("ok",true); j.set("ipaPath",input);
    bool temp=false; string root=input;
    if(!is_dir(input)){
        string tmp=join_path(dir_name(input),".wc-probe-"+sha8(input)+"-"+timestamp_iso());
        mkdirs(tmp); vector<string> ex; auto r=extract_zip(input,tmp,&ex);
        if(!r){ j.set("ok",false); j.set("error",r.error); return j; }
        root=tmp; temp=true;
        j.set("sizeBytes",(int64_t)file_size(input)); j.set("sha256",sha256_file(input));
    } else {
        uint64_t total=0; for(auto&f:list_files(input,true)) total+=file_size(f);
        j.set("sizeBytes",(int64_t)total);
    }
    string app=find_app_bundle(root);
    if(app.empty()){ if(temp)remove_all(root); j.set("ok",false);j.set("error","未找到 .app"); return j; }
    Json info=plist_json(join_path(app,"Info.plist"));
    string bid=info.getStr("CFBundleIdentifier");
    j.set("bundleId",bid);
    j.set("executable",info.getStr("CFBundleExecutable"));
    j.set("displayName",info.getStr("CFBundleDisplayName",info.getStr("CFBundleName")));
    j.set("version",info.getStr("CFBundleShortVersionString"));
    j.set("build",info.getStr("CFBundleVersion"));
    j.set("minOSPlist",info.getStr("MinimumOSVersion"));
    string mainBin=find_app_executable(app,info);
    vector<string> machoList;
    int cryptCount=0; vector<string> encrypted;
    Json archs=Json::array(); string maxMin,maxSdk;
    struct ProbeBinary {
        string minOS,sdk;
        uint32_t freeSpace=0;
        bool encrypted=false;
        vector<string> archs, loadDylibs, weakDylibs, rpaths, highRisk;
        map<string,bool> features;
    };
    auto add_unique=[](vector<string>& dst,const string& value){
        for(const auto& x:dst) if(x==value) return;
        dst.push_back(value);
    };
    auto merge_info=[&](ProbeBinary& agg,const MachInfo& info){
        if(!info.minOS.empty()){
            if(agg.minOS.empty() || compare_versions(info.minOS,agg.minOS)>0) agg.minOS=info.minOS;
        }
        if(!info.sdk.empty()){
            if(agg.sdk.empty() || compare_versions(info.sdk,agg.sdk)>0) agg.sdk=info.sdk;
        }
        if(info.cryptid) agg.encrypted=true;
        agg.freeSpace=std::max(agg.freeSpace,info.freeSpace);
        for(const auto& a:info.archs) add_unique(agg.archs,a);
        for(const auto& x:info.loadDylibs) add_unique(agg.loadDylibs,x);
        for(const auto& x:info.weakDylibs) add_unique(agg.weakDylibs,x);
        for(const auto& x:info.rpaths) add_unique(agg.rpaths,x);
        for(const auto& x:info.highRiskSymbols) add_unique(agg.highRisk,x);
        for(const auto& [k,v]:info.featureFlags) if(v) agg.features[k]=true;
    };
    for(auto& bin:all_macho_files(app)){
        MachoFile mf; if(!MachoFile::parse_file(bin,&mf)) continue;
        vector<MachInfo> slices;
        if(mf.info.fat){
            vector<FatSlice> fatSlices;
            if(!MachoFile::fat_slices(mf.data,&fatSlices)) continue;
            for(const auto& fs:fatSlices){
                vector<uint8_t> slice(mf.data.begin()+fs.offset,
                                      mf.data.begin()+fs.offset+fs.size);
                MachoFile sm;
                if(MachoFile::parse_bytes(std::move(slice),bin,&sm)) slices.push_back(std::move(sm.info));
            }
        }else{
            slices.push_back(mf.info);
        }
        if(slices.empty()) continue;
        ProbeBinary agg;
        Json sliceJson=Json::array();
        for(const auto& info:slices){
            merge_info(agg,info);
            Json sj=Json::object();
            sj.set("arch",info.archs.empty()?"unknown":info.archs[0]);
            sj.set("minOS",info.minOS); sj.set("sdk",info.sdk);
            sj.set("cryptid",(int64_t)info.cryptid);
            sliceJson.push(sj);
        }
        Json item=Json::object(); item.set("path",relative_path(app,bin)); item.set("minOS",agg.minOS); item.set("sdk",agg.sdk);
        Json aa=Json::array(); for(auto&a:agg.archs)aa.push(a); item.set("archs",aa); item.set("slices",sliceJson);
        machoList.push_back(item.dump());
        if(!agg.minOS.empty() && (maxMin.empty()||compare_versions(agg.minOS,maxMin)>0)) maxMin=agg.minOS;
        if(!agg.sdk.empty() && (maxSdk.empty()||compare_versions(agg.sdk,maxSdk)>0)) maxSdk=agg.sdk;
        if(agg.encrypted){ cryptCount++; encrypted.push_back(relative_path(app,bin)); }
        for(auto&a:agg.archs){ bool exists=false; for(auto& x:archs.arr) if(x.as_string()==a) exists=true; if(!exists) archs.push(a); }
        if(bin==mainBin){
            j.set("loadCommandFreeSpaceMain",(int)agg.freeSpace);
            Json deps=Json::array(); for(auto&x:agg.loadDylibs)deps.push(x); for(auto&x:agg.weakDylibs)deps.push(x); j.set("mainDependencies",deps);
            Json rp=Json::array(); for(auto&x:agg.rpaths)rp.push(x); j.set("rpathMain",rp);
            Json ff=Json::object();
            for(auto&[k,v]:agg.features) ff.set(k,v);
            j.set("featureFlags",ff);
            Json hr=Json::array(); for(auto&x:agg.highRisk)hr.push(x); j.set("highRiskSymbols",hr);
        }
    }
    Json ml=Json::array(); for(auto&s:machoList){ auto p=Json::parse(s); if(p)ml.push(*p); }
    j.set("machOMinOSList",ml); j.set("minOSMachOMax",maxMin); j.set("sdkVersion",maxSdk);
    j.set("cryptidCount",cryptCount); Json ef=Json::array(); for(auto&x:encrypted)ef.push(x); j.set("encryptedFiles",ef);
    j.set("archs",archs);
    string lowerBundleId=lower(bid);
    bool isAppleApp=bid.size()>10 && lowerBundleId.rfind("com.apple.",0)==0;
    j.set("isAppleApp",isAppleApp);
    // New key (does not change isAppleApp semantics for existing consumers).
    j.set("isProtectedBundleId",is_protected_target_bundle_id(bid));
    j.set("alreadyConverted",file_exists(join_path(app,"Frameworks/WhaleSimConfig.plist")) || info.boolean("WhaleCompatConverted"));
    Json exts=Json::array();
    string plugIns=join_path(app,"PlugIns");
    if(is_dir(plugIns)) for(auto& e:list_dirs(plugIns)){
        if(!ends_with(e,".appex")) continue;
        Json ei=plist_json(join_path(e,"Info.plist")); string eb=find_app_executable(e,ei);
        string extPoint=ei.at("NSExtension").at("NSExtensionPointIdentifier").as_string();
        Json x=Json::object(); x.set("path",relative_path(app,e)); x.set("bundleId",ei.getStr("CFBundleIdentifier"));
        x.set("kind",extPoint);
        x.set("pointIdentifier",extPoint);
        x.set("highRiskExtension",is_high_risk_extension_point(extPoint));
        MachoFile mf; if(!eb.empty()&&MachoFile::parse_file(eb,&mf)) x.set("minOS",mf.info.minOS);
        exts.push(x);
    }
    j.set("extensions",exts);
    Json fws=Json::array(); string fwDir=join_path(app,"Frameworks");
    if(is_dir(fwDir)) for(auto&d:list_dirs(fwDir)) if(ends_with(d,".framework")) fws.push(base_name(d));
    j.set("embeddedFrameworks",fws);
    if(temp) remove_all(root);
    return j;
}

Result change_bundle_ids(const string& appDir,const string& newBundleId,const string& extensionPolicy,vector<string>* changed){
    string mainPlist=join_path(appDir,"Info.plist"); auto main=Plist::parse_file(mainPlist); if(!main)return Result::failure("main Info.plist missing");
    string oldId=main->root.getStr("CFBundleIdentifier");
    if(newBundleId.empty()||newBundleId==oldId) return Result::success();
    main->root.set("CFBundleIdentifier",newBundleId); main->write_file(mainPlist); if(changed)changed->push_back("Info.plist");
    auto rewriteAppId=[&](Plist& p,const string& path){
        string bid=p.root.getStr("CFBundleIdentifier");
        string suffix;
        if(starts_with(bid,oldId+".")) suffix=bid.substr(oldId.size()+1);
        else { suffix=base_name(dir_name(path)); if(ends_with(suffix,".appex")) suffix=suffix.substr(0,suffix.size()-5); }
        string nb=newBundleId+"."+suffix;
        p.root.set("CFBundleIdentifier",nb);
        Json ent=p.root.at("Entitlements"); // Info.plist does not contain entitlements; kept for future.
        (void)ent;
        p.write_file(path);
    };
    string plugIns=join_path(appDir,"PlugIns");
    if(is_dir(plugIns)) for(auto& e:list_dirs(plugIns)) if(ends_with(e,".appex")){
        string ep=join_path(e,"Info.plist"); auto p=Plist::parse_file(ep); if(!p)continue;
        string point=p->root.at("NSExtension").at("NSExtensionPointIdentifier").as_string();
        static const set<string> known={"com.apple.usernotifications.service","com.apple.widgetkit-extension",
            "com.apple.intents-service","com.apple.intents-ui-service","com.apple.fileprovider-nonui",
            "com.apple.fileprovider-ui","com.apple.share-services","com.apple.action-extension",
            "com.apple.app-extension","com.apple.identitylookup.message-filter","com.apple.identitylookup.classification-ui"};
        if(extensionPolicy=="remove" && (!known.count(point)||is_high_risk_extension_point(point))){ remove_all(e); if(changed)changed->push_back("removed unknown or high-risk extension "+relative_path(appDir,e)); continue; }
        rewriteAppId(*p,ep); if(changed)changed->push_back(relative_path(appDir,ep));
    }
    // Rewrite application-identifier team prefix in every embedded entitlement.
    // Each binary must use its OWNING bundle's rewritten bundleId (main app vs
    // its own .appex) — putting the main bundleId on an extension fails launch.
    auto owningBundleId=[&](const string& bin){
        if(starts_with(bin,plugIns+"/")){
            size_t relStart=plugIns.size()+1;
            size_t slash=bin.find('/',relStart);
            string top=(slash==string::npos)?bin:bin.substr(0,slash);
            auto pp=Plist::parse_file(join_path(top,"Info.plist"));
            if(pp&&!pp->root.getStr("CFBundleIdentifier").empty()) return pp->root.getStr("CFBundleIdentifier");
        }
        return newBundleId;
    };
    for(auto& bin:all_macho_files(appDir)){
        string xml=extract_entitlements_xml_file(bin); if(xml.empty())continue;
        auto pl=Plist::parse_xml(xml); if(!pl)continue;
        string aid=pl->root.getStr("application-identifier");
        auto dot=aid.find('.'); if(dot!=string::npos){
            string team=aid.substr(0,dot+1);
            pl->root.set("application-identifier",team+owningBundleId(bin));
            // Signing step reads this sidecar, applies cleaning, then deletes it
            // before packaging the output IPA.
            string entPath=bin+".whale-entitlements.plist"; write_file(entPath,pl->to_xml());
            if(changed)changed->push_back("entitlements "+relative_path(appDir,bin));
        }
    }
    return Result::success();
}

Result update_plist_minos(const string& appDir,const string& target,vector<string>* changed){
    for(auto& p:list_files(appDir,true)){
        if(base_name(p)!="Info.plist") continue;
        auto pl=Plist::parse_file(p); if(!pl)continue;
        if(pl->root.has("EncoreMinimumOSVersion")) continue; // preserve Encore marker
        if(pl->root.getStr("MinimumOSVersion")==target) continue;
        pl->root.set("MinimumOSVersion",target); pl->write_file(p);
        if(changed)changed->push_back(relative_path(appDir,p));
    }
    return Result::success();
}

Result remove_old_signatures(const string& appDir){
    remove_all(join_path(appDir,"_CodeSignature"));
    remove_all(join_path(appDir,"SC_Info"));
    remove_all(join_path(appDir,"embedded.mobileprovision"));
    for(auto& f:list_files(appDir,true)) if(base_name(f)=="embedded.mobileprovision") remove(f.c_str());
    return Result::success();
}

static string app_bundle_dir(const string& root){ string a=find_app_bundle(root); return a.empty()?root:a; }

// Defensive guard for the RAII temp cleanup: only ever remove fixed
// subdirectories of a plausibly-scoped conversion work dir.  Never remove
// "/" or the user's HOME itself, and never touch the finished output IPA or
// work/result.json (those are not in the cleanup list anyway).
static bool safe_cleanup_root(const string& work){
    if(work.empty() || work.size()<4) return false;
    string n=normalize_path(work);
    if(n=="/" || n=="." || n=="..") return false;
    const char* home=getenv("HOME");
    if(home && *home){
        string h=normalize_path(home);
        if(n==h) return false;
    }
    return true;
}

struct ScopedWorkCleanup {
    string work;
    string outIPA;
    bool armed=false;
    ~ScopedWorkCleanup(){
        if(!armed || !safe_cleanup_root(work)) return;
        remove_all(join_path(work,"unpacked"));
        remove_all(join_path(work,"encore-unpacked"));
        ::remove(join_path(work,"encore-output.ipa").c_str());
        if(!outIPA.empty()) ::remove((outIPA+".tmp").c_str());
    }
};

struct TargetRef { string binary; string container; string kind; string rel; };
static Result resolve_target(const string& app,const string& target,TargetRef* t,
                             bool allowHighRiskExt=false){
    if(target=="main"){
        Json info=plist_json(join_path(app,"Info.plist")); t->binary=find_app_executable(app,info);
        t->container=join_path(app,"Frameworks"); t->kind="main"; t->rel="main"; return Result::success();
    }
    if(starts_with(target,"appex:")){
        string rel=target.substr(6); string ex=join_path(app,rel);
        Json info=plist_json(join_path(ex,"Info.plist"));
        string point=info.at("NSExtension").at("NSExtensionPointIdentifier").as_string();
        if(is_high_risk_extension_point(point) && !allowHighRiskExt){
            return Result::failure("拒绝向高危系统扩展注入（"+point+
                "）：键盘/凭证提供/文件提供/网络VPN/来电过滤等扩展会被系统自动拉起并跨进程调用，"
                "注入动态库可能导致提权或绕过沙盒；该拦截为默认硬拒，普通 plan 无法绕过。");
        }
        t->binary=find_app_executable(ex,info);
        t->container=join_path(ex,"Frameworks"); t->kind="appex"; t->rel=rel; return Result::success();
    }
    if(starts_with(target,"framework:")){
        string rel=target.substr(10); t->binary=join_path(app,rel);
        // binary = <app>/Frameworks/Foo.framework/Foo; two dirname calls land
        // on <app>/Frameworks.  Appending "Frameworks" here previously created
        // the incorrect Frameworks/Frameworks container.
        t->container=dir_name(dir_name(t->binary));
        t->kind="framework"; t->rel=rel; return Result::success();
    }
    return Result::failure("未知 target: "+target);
}

static Json injection_result(const Json& plan,const string& app,const ProgressFn& prog,const volatile bool* cancel){
    Json summary=Json::array();
    vector<Json> injections;
    if(plan.has("injections")&&plan.at("injections").is_array()) injections=plan.at("injections").arr;
    // Compile-time enforced: false on Apple/iOS builds regardless of plan.
    const bool allowHighRiskExt=high_risk_extension_debug_allowed(plan);
    stable_sort(injections.begin(),injections.end(),[](const Json&a,const Json&b){return a.integer("order")<b.integer("order");});
    Json simAgg=Json::object(); bool hasSim=false;
    for(const Json& inj:injections){
        if(cancel&&*cancel) return Json{{"ok",false},{"error","已取消"},{"code",-1}};
        string src=inj.getStr("sourcePath"); if(src.empty()||!file_exists(src)) return Json{{"ok",false},{"error","插件源文件不存在: "+src}};
        bool weak=inj.boolean("weak");
        for(const Json& target:inj.at("targets").arr){
            TargetRef tr; auto rr=resolve_target(app,target.as_string(),&tr,allowHighRiskExt); if(!rr)return Json{{"ok",false},{"error",rr.error},{"code",30}};
            if(tr.binary.empty()||!file_exists(tr.binary)) return Json{{"ok",false},{"error","目标二进制不存在: "+target.as_string()}};
            mkdirs(tr.container);
            string base=base_name(src); string dest=join_path(tr.container,base);
            if(is_dir(src)){
                // framework bundle: copy whole directory.
                if(auto cr=copy_tree(src,dest);!cr) return Json{{"ok",false},{"error",cr.error}};
            } else {
                if(auto cr=copy_file(src,dest);!cr) return Json{{"ok",false},{"error",cr.error}};
            }
            MachoFile mf; if(auto pr=MachoFile::parse_file(tr.binary,&mf);!pr) return Json{{"ok",false},{"error",pr.error}};
            if(mf.info.fat){
                string thin=tr.binary+".arm64"; if(auto r=thin_to_arm64(tr.binary,thin);!r)return Json{{"ok",false},{"error",r.error}};
                remove(tr.binary.c_str()); rename(thin.c_str(),tr.binary.c_str());
                mf.data.clear(); if(auto pr2=MachoFile::parse_file(tr.binary,&mf);!pr2)return Json{{"ok",false},{"error",pr2.error}};
            }
            string loadName;
            if(is_dir(src)&&ends_with(lower(base),".framework")){
                string fw=base.substr(0,base.size()-10); loadName="@rpath/"+base+"/"+fw;
            } else loadName="@rpath/"+base;
            string action; if(auto ar=mf.add_dylib(loadName,weak,&action);!ar)return Json{{"ok",false},{"error",ar.error}};
            vector<string> rpaths;
            if(tr.kind=="main") rpaths.push_back("@executable_path/Frameworks");
            if(tr.kind=="appex"){ rpaths.push_back("@executable_path/Frameworks"); rpaths.push_back("@executable_path/../../Frameworks"); }
            if(tr.kind=="framework") rpaths.push_back("@loader_path/..");
            if(plan.has("rpathAdds")) for(auto&x:plan.at("rpathAdds").arr) rpaths.push_back(x.as_string());
            for(auto&rp:rpaths){ string ra; mf.add_rpath(rp,&ra); }
            if(auto sr=mf.save_in_place();!sr)return Json{{"ok",false},{"error",sr.error}};
            Json item=Json::object(); item.set("target",target.as_string()); item.set("file",dest); item.set("load",loadName); item.set("action",action); item.set("weak",weak);
            summary.push(item);
            if(inj.has("simConfig")&&!inj.at("simConfig").is_null()&&inj.at("simConfig").is_object()){
                hasSim=true; for(auto&[k,v]:inj.at("simConfig").obj) simAgg.set(k,v);
            }
            emit(prog,"progress","inject",55,"注入 "+base+" -> "+target.as_string());
        }
    }
    if(hasSim){
        if(!simAgg.has("Enabled")) simAgg.set("Enabled",true);
        string p=join_path(app,"Frameworks/WhaleSimConfig.plist"); mkdirs(dir_name(p));
        Plist pl; pl.root=simAgg; pl.write_file(p);
    }
    Json out=Json::object(); out.set("ok",true); out.set("injections",summary); return out;
}

Json run_conversion(const ConvertOptions& opt){
    Json result=Json::object(); result.set("ok",false);
    const Json& plan=opt.plan;
    string input=opt.inputIPA, work=opt.workDir, out=opt.outputIPA;
    string mode=plan.getStr("mode","directInject");
    string minOS=plan.getStr("targetMinOS","15.0");
    if(minOS.empty()) minOS="15.0";
    bool modifyMin=plan.boolean("modifyMachOMinOS",true);
    bool allowHigh=plan.boolean("allowExperimentalHighMinOS",false);
    int major=atoi(split(minOS,".").at(0).c_str());
    if(major>=26 && !allowHigh){
        return Json{{"ok",false},{"error","目标 minOS >=26 且未允许实验性高版本；请显式开启 allowExperimentalHighMinOS。"},{"code",26}};
    }
    if(auto r=mkdirs(work);!r)return Json{{"ok",false},{"error",r.error}};
    // RAII: every return after this point (failure, cancellation, success)
    // removes only the fixed temporary unpack dirs/files.  The finished
    // output IPA and work/result.json are intentionally preserved.
    ScopedWorkCleanup cleanup{work,out,true};
    // Disk budget: 4x input peak + 512MiB, plus a floor of max(8GiB, 10% of
    // the volume).  On Apple/iOS builds the test bypass is compiled out.
    uint64_t inputBytes=file_size(input);
    int64_t freeRaw=disk_free_bytes(work);
    // ObjC++ bridge supplies iOS volumeAvailableCapacityForImportantUsage (includes purgeable space);
    // take max so sandbox statvfs under-reporting never produces a false Code 28 (keep freeRaw<0 fallback).
    int64_t appFreeRaw=(int64_t)plan.integer64("appAvailableDiskBytes",0);
    if(freeRaw>=0 && appFreeRaw>freeRaw) freeRaw=appFreeRaw;
    uint64_t totalBytes=disk_total_bytes(work);
    string diskErr;
    bool diskOk=(freeRaw<0) ||
        check_disk_budget_with_reserve(inputBytes,(uint64_t)freeRaw,totalBytes,&diskErr);
    if(!diskOk && !disk_reserve_test_bypass(plan))
        return Json{{"ok",false},{"error",diskErr},{"code",28}};
    emit(opt.progress,"stage","unpack",5,"解包 IPA");
    string unpacked=join_path(work,"unpacked"); remove_all(unpacked); mkdirs(unpacked);
    vector<string> extracted;
    if(auto r=extract_zip(input,unpacked,&extracted);!r)return Json{{"ok",false},{"error","解包失败: "+r.error}};
    string app=app_bundle_dir(unpacked);
    if(app.empty())return Json{{"ok",false},{"error","IPA 内未找到 .app"}};
    // Protected target gate: never convert Apple system apps or the
    // TrollStore host/persistence bundle.  Runs before any mutation.
    string mainPlistPath=join_path(app,"Info.plist");
    auto mainPlistOpt=Plist::parse_file(mainPlistPath);
    Json mainInfo=mainPlistOpt?mainPlistOpt->root:Json::object();
    string mainBundleId=mainInfo.getStr("CFBundleIdentifier");
    if(!mainPlistOpt || !mainInfo.is_object() || mainBundleId.empty()){
        return Json{{"ok",false},{"passed",false},{"code",31},
            {"error","无法解析主 App 的 Info.plist 或缺少 CFBundleIdentifier，已拒绝转换以保证安全检查可执行。"}};
    }
    if(is_protected_target_bundle_id(mainBundleId)){
        return Json{{"ok",false},{"passed",false},{"code",29},
            {"error","禁止转换系统/保护应用或 TrollStore 本体（受保护 Bundle ID）: "+mainBundleId}};
    }
    // Cryptid gate (step 3).
    for(auto& bin:all_macho_files(app)){
        MachoFile mf; if(MachoFile::parse_file(bin,&mf)&&mf.info.cryptid){
            return Json{{"ok",false},{"error","二进制仍加密(cryptid!=0): "+relative_path(app,bin)},{"code",22}};
        }
    }
    string afterEncore=app;
    if(mode=="encore"||mode=="hybrid"){
        emit(opt.progress,"stage","encore",15,"运行 patch-helper/Encore 转换");
        string helper=plan.getStr("patchHelperPath"); string engine=plan.getStr("enginePackPath");
        if(helper.empty()||!file_exists(helper)) return Json{{"ok",false},{"error","patchHelperPath 无效: "+helper},{"code",24}};
        string mid=join_path(work,"encore-output.ipa"); remove(mid.c_str());
        vector<string> args={helper,"convert",input,mid,"--engine-dir",engine,"--json"};
        if(allowHigh) args.push_back("--allow-high-minos");
        map<string,string> env; env["WHALE_ENGINE_DIR"]=engine; env["ENCORE_TROLL_WORK"]=work;
        ProgressFn wrapped=[&](const ProgressEvent& e){
            if(e.type=="log"){
                auto pj=Json::parse(e.message);
                if(pj){
                    string ev=pj->getStr("event"), st=pj->getStr("stage");
                    if(ev=="done") emit(opt.progress,"done",st,100,pj->getStr("message","Encore 完成"));
                    else if(ev=="error") emit(opt.progress,"error",st,0,pj->getStr("message"),pj->as_int("code",1));
                    else emit(opt.progress,"stage",st,20,pj->getStr("message"));
                } else emit(opt.progress,"log","encore",20,e.message);
            } else emit(opt.progress,e.type,e.stage,e.percent,e.message,e.code);
        };
        auto rr=run_process(args,env,work,wrapped,opt.cancel,0);
        if(opt.cancel&&*opt.cancel)
            return Json{{"ok",false},{"error","已取消"},{"code",-1}};
        if(rr.exit_code!=0||!file_exists(mid)){
            return Json{{"ok",false},{"error","Encore/patch-helper 失败 exit="+std::to_string(rr.exit_code)+": "+rr.err+" "+rr.out},{"code",rr.exit_code}};
        }
        string encDir=join_path(work,"encore-unpacked"); remove_all(encDir); mkdirs(encDir);
        vector<string> ex2; if(auto r=extract_zip(mid,encDir,&ex2);!r)return Json{{"ok",false},{"error",r.error}};
        string a2=app_bundle_dir(encDir); if(a2.empty())return Json{{"ok",false},{"error","Encore 输出缺少 .app"}};
        remove_all(app); copy_tree(a2,app); afterEncore=app;
    }
    if(opt.cancel&&*opt.cancel) return Json{{"ok",false},{"error","已取消"},{"code",-1}};
    emit(opt.progress,"stage","inject",40,"复制插件并写入 LC_LOAD/RPATH");
    Json inj=injection_result(plan,app,opt.progress,opt.cancel);
    if(!inj.boolean("ok",true)) return inj;
    emit(opt.progress,"stage","minos",62,"统一 minOS 与 Bundle ID");
    Json bs=plan.at("bundleIdStrategy"); string bm=bs.getStr("mode","keep"), nb=bs.getStr("newBundleId");
    if(bm=="sibling"&&!nb.empty()){
        vector<string> changed; if(auto r=change_bundle_ids(app,nb,plan.at("extensionPolicy").getStr("unknownExtension","remove"),&changed);!r.ok) return Json{{"ok",false},{"passed",false},{"error","Bundle ID 共存改写失败: "+r.error}};
    }
    if(modifyMin){
        vector<string> changed; update_plist_minos(app,minOS,&changed);
        for(auto& bin:all_macho_files(app)){
            MachoFile mf; if(auto pr=MachoFile::parse_file(bin,&mf);pr&&!mf.info.fat){
                mf.set_min_os(minOS); mf.save_in_place();
            }
        }
    }
    remove_old_signatures(app);
    EntitlementOptions eo;
    Json ent=plan.at("entitlements");
    eo.stripGetTaskAllow=ent.boolean("stripGetTaskAllow",true);
    eo.stripPlatformApplication=ent.boolean("stripPlatformApplication",true);
    eo.stripRunUnsignedCode=ent.boolean("stripRunUnsignedCode",true);
    eo.stripRestrictedIOS15=ent.boolean("stripRestrictedIOS15",true);
    eo.stripDebugEntitlements=ent.boolean("stripDebugEntitlements",false);
    // Clean every embedded entitlement XML.  A binary that only carries a
    // DER entitlements slot (no XML) is treated as "had entitlements": we
    // emit an explicit empty cleaned plist so the re-signer never falls
    // back to the original (unwashed) XML, and the old DER superblob slot
    // is removed with the old LC_CODE_SIGNATURE.  A binary with no
    // entitlement slot at all is left untouched.
    map<string,string> entXml;
    set<string> removedAll;
    int entMachos=0;
    for(auto& bin:all_macho_files(app)){
        string sidecar=bin+".whale-entitlements.plist";
        string sidecarXml=file_exists(sidecar)?read_file(sidecar,false):"";
        if(file_exists(sidecar)) remove(sidecar.c_str());
        string old=sidecarXml.empty()?extract_entitlements_xml_file(bin):sidecarXml;
        bool derOnly=old.empty() && has_der_entitlements_slot(read_bytes(bin));
        if(old.empty() && !derOnly) continue;
        Json root;
        if(!old.empty()){
            auto parsed=Plist::parse_xml(old);
            if(!parsed){
                return Json{{"ok",false},{"passed",false},
                    {"error","无法解析 entitlements XML，已中止重签以避免原样保留危险权限: "+bin}};
            }
            root=parsed->root;
        } else {
            root=Json::object(); // DER-only: explicit empty cleaned plist
        }
        vector<string> removed=clean_entitlements(root,eo);
        for(const string& k:removed) removedAll.insert(k);
        Plist out; out.root=root;
        entXml[bin]=out.to_xml();
        ++entMachos;
    }
    Json removedKeysJson=Json::array();
    for(const string& k:removedAll) removedKeysJson.push(Json(k));
    string entSummary="Removed "+std::to_string(removedAll.size())+
                      " dangerous entitlement keys across "+
                      std::to_string(entMachos)+" Mach-O files";
    result.set("entitlementsRemovedKeys",removedKeysJson);
    result.set("entitlementsCleanSummary",entSummary);
    emit(opt.progress,"stage","sign",75,
         entMachos? (entSummary+"；按内到外重签") : "清理旧签名并按内到外重签");
    vector<string> machos=all_macho_files(app);
    sort(machos.begin(),machos.end(),[&](const string&a,const string&b){return std::count(a.begin(),a.end(),'/')>std::count(b.begin(),b.end(),'/');});
    string ldid=plan.getStr("ldidPath");
    for(auto& bin:machos){
        string id=base_name(bin);
        auto sr=sign_macho_file(bin,entXml.count(bin)?entXml[bin]:"",id,ldid);
        if(!sr.ok) return Json{{"ok",false},{"error","签名失败 "+bin+": "+sr.error}};
    }
    if(auto r=generate_code_resources(app);!r)return Json{{"ok",false},{"error","CodeResources 生成失败: "+r.error}};
    emit(opt.progress,"stage","verify",88,"运行离线硬门禁");
    ValidationReport vr=validate_app_bundle(app);
    Json vj=vr.to_json();
    if(!vr.passed){
        result.set("ok",false); result.set("passed",false); result.set("validation",vj);
        result.set("error","离线门禁失败: "+join(vr.errors,"; ")); return result;
    }
    emit(opt.progress,"stage","package",95,"流式打包 IPA");
    string tmpOut=out+".tmp"; remove(tmpOut.c_str());
    string appName=base_name(app);
    if(auto r=create_zip(app,tmpOut,"Payload/"+appName);!r)return Json{{"ok",false},{"error","打包失败: "+r.error}};
    if(rename(tmpOut.c_str(),out.c_str())!=0) return Json{{"ok",false},{"error","原子 rename 输出失败"}};
    // Note: create_zip enforces a+rX (0755 dirs / 0755 or 0644 files, S_IFDIR/S_IFREG
    // bits, Unix version-made-by) regardless of euid, so non-root conversion is safe.
    Json res=Json::object(); res.set("ok",true); res.set("passed",true); res.set("outputIPA",out); res.set("validation",vj); res.set("injections",inj.at("injections"));
    res.set("entitlementsRemovedKeys",removedKeysJson);
    res.set("entitlementsCleanSummary",entSummary);
    write_file(join_path(work,"result.json"),res.dump(2));
    emit(opt.progress,"done","done",100,"转换完成");
    return res;
}

Json run_plan_json(const string& inputIPA,const string& workDir,const string& outputIPA,const string& planJSON,
                   const ProgressFn& progress,const volatile bool* cancel){
    string err; auto plan=Json::parse(planJSON,&err);
    if(!plan) return Json{{"ok",false},{"error","planJSON 解析失败: "+err}};
    ConvertOptions o; o.inputIPA=inputIPA;o.workDir=workDir;o.outputIPA=outputIPA;o.plan=*plan;o.progress=progress;o.cancel=cancel;
    return run_conversion(o);
}

} // namespace wc
