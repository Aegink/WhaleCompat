// CoreKit local security hardening tests.
//
// Usage: test_security <machoPath> <fixtureDir> <workBase>
//
// These tests only touch the caller-provided temp work base (/tmp/wc-sec-corekit).
// They never modify the repository.  The binary is built by run_tests.sh.
#include "wc_ipa.h"
#include "wc_sign.h"
#include "wc_archive.h"
#include "wc_common.h"
#include "wc_plugin.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sys/stat.h>
#include <unistd.h>

using namespace wc;

static int g_checks = 0, g_failures = 0;
#define CHECK(cond) do { \
    ++g_checks; \
    if(!(cond)){ ++g_failures; printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); } \
} while(0)
#define CHECK_TRUE(cond) CHECK(cond)

static string join2(const string&a,const string&b){ return join_path(a,b); }
static bool fileExists(const string&p){ return file_exists(p); }

static void writePlist(const string& path, const Json& root){
    Plist pl; pl.root=root; pl.write_file(path);
}

static Json baseInfoPlist(const string& bid,const string& exec){
    Json j=Json::object();
    j.set("CFBundleName",exec); j.set("CFBundleDisplayName",exec);
    j.set("CFBundleIdentifier",bid); j.set("CFBundleVersion","1");
    j.set("CFBundleShortVersionString","1.0"); j.set("CFBundleExecutable",exec);
    j.set("MinimumOSVersion","15.0"); j.set("CFBundleSupportedPlatforms",Json::array());
    return j;
}

// Build a minimal .app on disk.  If entXml is non-empty the main Mach-O is
// signed with that (possibly dangerous) entitlements XML.
static string makeApp(const string& appDir,const string& macho,
                       const string& bid,const string& exec,
                       const string& entXml){
    remove_all(appDir); mkdirs(appDir);
    string bin=join2(appDir,exec);
    copy_file(macho,bin); chmod(bin.c_str(),0755);
    writePlist(join2(appDir,"Info.plist"),baseInfoPlist(bid,exec));
    if(!entXml.empty()){
        SignResult sr=sign_macho_file(bin,entXml,exec,"");
        if(!sr.ok) printf("sign warning: %s\n",sr.error.c_str());
    }
    return appDir;
}

static string makeIpa(const string& appDir,const string& ipaPath,const string& appName){
    remove(ipaPath.c_str());
    Result r=create_zip(appDir,ipaPath,"Payload/"+appName);
    if(!r.ok) printf("create_zip failed: %s\n",r.error.c_str());
    return ipaPath;
}

static Json minimalPlan(const string& extraJson){
    Json plan=Json::object();
    plan.set("mode","directInject");
    plan.set("targetMinOS","15.0");
    plan.set("modifyMachOMinOS",true);
    // Deterministic host-test disk budget bypass; compiled out on Apple.
    plan.set("allowLowDiskReserveForTests",true);
    Json bs=Json::object(); bs.set("mode","keep");
    plan.set("bundleIdStrategy",bs);
    plan.set("entitlements",Json::object());
    plan.set("injections",Json::array());
    if(!extraJson.empty()){
        auto extra=Json::parse(extraJson);
        if(extra) for(auto& [k,v]:extra->obj) plan.set(k,v);
    }
    return plan;
}

static const char* kDangerXml =
"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
"<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
"<plist version=\"1.0\"><dict>\n"
"  <key>platform-application</key><true/>\n"
"  <key>get-task-allow</key><true/>\n"
"  <key>task_for_pid-allow</key><true/>\n"
"  <key>run-unsigned-code</key><true/>\n"
"  <key>dynamic-codesigning</key><true/>\n"
"  <key>no-sandbox</key><true/>\n"
"  <key>no-container</key><false/>\n"
"  <key>persona-mgmt</key><true/>\n"
"  <key>com.apple.private.security.no-sandbox</key><true/>\n"
"  <key>com.apple.private.security.no-container</key><true/>\n"
"  <key>com.apple.private.persona-mgmt</key><true/>\n"
"  <key>com.apple.private.persona.other</key><true/>\n"
"  <key>com.apple.private.cs.debugger</key><true/>\n"
"  <key>com.apple.system-task-ports</key><true/>\n"
"  <key>com.apple.system-task-ports.token.control</key><true/>\n"
"  <key>com.apple.private.security.storage.AppDataContainers</key><true/>\n"
"  <key>com.apple.private.MobileContainerManager</key><true/>\n"
"  <key>com.apple.private.tcc.manager</key><true/>\n"
"  <key>com.apple.private.security.container-required</key><false/>\n"
"  <key>application-groups</key><array><string>group.dev.whalecompat</string></array>\n"
"  <key>keychain-access-groups</key><array><string>$(AppIdentifierPrefix)group.x</string></array>\n"
"  <key>aps-environment</key><string>production</string>\n"
"  <key>com.apple.developer.team-identifier</key><string>TEAMID123</string>\n"
"</dict></plist>";

static const vector<string> kDangerKeys = {
    "platform-application","get-task-allow","task_for_pid-allow","run-unsigned-code",
    "dynamic-codesigning","no-sandbox","no-container","persona-mgmt",
    "com.apple.private.security.no-sandbox","com.apple.private.security.no-container",
    "com.apple.private.persona-mgmt","com.apple.private.persona.other",
    "com.apple.private.cs.debugger","com.apple.system-task-ports",
    "com.apple.system-task-ports.token.control",
    "com.apple.private.security.storage.AppDataContainers",
    "com.apple.private.MobileContainerManager","com.apple.private.tcc.manager"
};
static const vector<string> kPreservedKeys = {
    "application-groups","keychain-access-groups","aps-environment",
    "com.apple.developer.team-identifier"
};

// ---------------------------------------------------------------------------
// 1. Entitlements cleaning + gate consistency.
// ---------------------------------------------------------------------------
static void test_entitlements(const string& macho,const string& work){
    printf("== entitlements cleaning/gate ==\n");
    Json ent;
    auto pl=Plist::parse_xml(kDangerXml);
    CHECK(pl.has_value());
    if(pl) ent=pl->root;

    EntitlementOptions eo;
    vector<string> removed=clean_entitlements(ent,eo);
    for(const string& k:kDangerKeys)
        CHECK(!ent.has(k));
    for(const string& k:kPreservedKeys)
        CHECK(ent.has(k));
    // removed list is sorted + unique and contains every key.
    vector<string> sortedRemoved=removed;
    std::sort(sortedRemoved.begin(),sortedRemoved.end());
    CHECK(removed==sortedRemoved);
    CHECK(std::unique(removed.begin(),removed.end())==removed.end());
    for(const string& k:kDangerKeys){
        bool found=false;
        for(const string& r:removed) if(r==k){found=true;break;}
        CHECK(found);
    }

    for(const string& k:kDangerKeys)
        CHECK(is_forbidden_target_entitlement(k));
    for(const string& k:kPreservedKeys)
        CHECK(!is_forbidden_target_entitlement(k));
    CHECK(is_forbidden_target_entitlement("com.apple.private.security.storage."));
    CHECK(is_forbidden_target_entitlement("com.apple.private.security.storage.x"));
    CHECK(is_forbidden_target_entitlement("com.apple.private.security.filesystem"));
    CHECK(is_forbidden_target_entitlement("com.apple.rootless"));
    CHECK(is_forbidden_target_entitlement("com.apple.private.sandbox.profile"));
    CHECK(!is_forbidden_target_entitlement("com.apple.security.application-groups"));
    CHECK(!is_forbidden_target_entitlement("com.apple.developer.team-identifier"));

    // container-required: false removed, true preserved.
    Json cf; cf.set("com.apple.private.security.container-required",false);
    clean_entitlements(cf,eo); CHECK(!cf.has("com.apple.private.security.container-required"));
    Json ct; ct.set("com.apple.private.security.container-required",true);
    clean_entitlements(ct,eo); CHECK(ct.has("com.apple.private.security.container-required"));
    Json cs; cs.set("com.apple.private.security.container-required","false");
    clean_entitlements(cs,eo); CHECK(!cs.has("com.apple.private.security.container-required"));

    // Value-aware shared predicate.
    Json btrue(true), bfalse(false);
    CHECK(entitlement_should_strip("no-sandbox",btrue));
    CHECK(entitlement_should_strip("no-sandbox",bfalse)); // even false removed
    CHECK(!entitlement_should_strip("com.apple.private.security.container-required",btrue));
    CHECK(entitlement_should_strip("com.apple.private.security.container-required",bfalse));

    // Gate rejects an uncleaned binary carrying a forbidden key.
    string gateApp=join2(work,"gate.app");
    makeApp(gateApp,macho,"com.example.gate","Gate",kDangerXml);
    generate_code_resources(gateApp);
    ValidationReport vr=validate_app_bundle(gateApp);
    bool sawForbidden=false;
    for(const string& e:vr.errors) if(e.find("forbidden entitlement remains")!=string::npos) sawForbidden=true;
    CHECK(!vr.passed);
    CHECK(sawForbidden);

    // End-to-end conversion: dangerous ent stripped, summary exposed.
    string convApp=join2(work,"conv.app");
    makeApp(convApp,macho,"com.example.secconv","SecConv",kDangerXml);
    string ipa=join2(work,"secconv.ipa");
    makeIpa(convApp,ipa,"SecConv.app");
    string cwork=join2(work,"conv-work"); remove_all(cwork); mkdirs(cwork);
    string outIpa=join2(work,"secconv-out.ipa"); remove(outIpa.c_str());
    ConvertOptions opt; opt.inputIPA=ipa; opt.workDir=cwork; opt.outputIPA=outIpa;
    opt.plan=minimalPlan("");
    Json res=run_conversion(opt);
    CHECK(res.boolean("ok"));
    CHECK(res.boolean("passed"));
    CHECK(fileExists(outIpa));
    Json rk=res.at("entitlementsRemovedKeys");
    CHECK(rk.is_array());
    int hit=0;
    for(const Json& v:rk.arr){
        for(const string& k:kDangerKeys) if(v.as_string()==k){++hit;break;}
    }
    CHECK(hit==(int)kDangerKeys.size());
    string summary=res.getStr("entitlementsCleanSummary");
    CHECK(summary.find("dangerous entitlement keys")!=string::npos);

    // Verify the signed binary inside the output IPA has clean entitlements
    // and preserved normal capabilities.
    string verifyDir=join2(work,"verify-out"); remove_all(verifyDir); mkdirs(verifyDir);
    vector<string> ex;
    Result er=extract_zip(outIpa,verifyDir,&ex);
    CHECK(er.ok);
    string app=find_app_bundle(verifyDir);
    CHECK(!app.empty());
    auto infoPl=Plist::parse_file(join2(app,"Info.plist"));
    Json infoRoot=infoPl?infoPl->root:Json::object();
    string bin=find_app_executable(app,infoRoot);
    string xml=extract_entitlements_xml_file(bin);
    CHECK(!xml.empty());
    auto outPl=Plist::parse_xml(xml);
    CHECK(outPl.has_value());
    if(outPl){
        for(const string& k:kDangerKeys)
            CHECK(!outPl->root.has(k));
        for(const string& k:kPreservedKeys)
            CHECK(outPl->root.has(k));
    }
}

// ---------------------------------------------------------------------------
// 2. Protected bundle + high-risk appex.
// ---------------------------------------------------------------------------
static void test_protection(const string& macho,const string& work){
    printf("== protected bundle / appex ==\n");
    string app=join2(work,"safari.app");
    makeApp(app,macho,"com.apple.mobilesafari","Safari","");
    string ipa=join2(work,"safari.ipa"); makeIpa(app,ipa,"Safari.app");
    string cw=join2(work,"safari-work"); remove_all(cw); mkdirs(cw);
    ConvertOptions opt; opt.inputIPA=ipa; opt.workDir=cw; opt.outputIPA=join2(work,"safari-out.ipa");
    opt.plan=minimalPlan("");
    Json res=run_conversion(opt);
    CHECK(!res.boolean("ok"));
    CHECK(!res.boolean("passed"));
    CHECK(res.integer("code")==29);
    CHECK(res.getStr("error").find("受保护 Bundle ID")!=string::npos);

    CHECK(is_protected_target_bundle_id("com.apple.Preferences"));
    CHECK(is_protected_target_bundle_id("COM.APPLE.MobilePhone"));
    CHECK(is_protected_target_bundle_id("com.opa334.trollstore"));
    CHECK(is_protected_target_bundle_id("com.opa334.trollstorehelper"));
    CHECK(!is_protected_target_bundle_id("com.example.test"));

    // High-risk extension point detection.
    const vector<string> high={
        "com.apple.keyboard-service",
        "com.apple.authentication-services-credential-provider",
        "com.apple.fileprovider-nonui","com.apple.fileprovider-ui",
        "com.apple.networkextension.packet-tunnel",
        "com.apple.identitylookup.message-filter",
        "com.apple.callkit.call-directory"
    };
    for(const string& p:high) CHECK(is_high_risk_extension_point(p));
    const vector<string> safe={
        "com.apple.widgetkit-extension","com.apple.usernotifications.service",
        "com.apple.share-services","com.apple.action-extension",
        "com.apple.intents-service"
    };
    for(const string& p:safe) CHECK(!is_high_risk_extension_point(p));

    // Host-only debug switch default off, explicit on in non-Apple build.
    Json emptyPlan;
    CHECK(!high_risk_extension_debug_allowed(emptyPlan));
    Json allowPlan; allowPlan.set("allowHighRiskExtensionTargets",true);
    CHECK(high_risk_extension_debug_allowed(allowPlan));

    // End-to-end appex rejection.
    string kbdApp=join2(work,"kbd.app");
    makeApp(kbdApp,macho,"com.example.kbdhost","KbdHost","");
    string appexDir=join2(kbdApp,"PlugIns/Keyboard.appex");
    mkdirs(appexDir);
    copy_file(macho,join2(appexDir,"Keyboard"));
    writePlist(join2(appexDir,"Info.plist"),[](){
        Json p=baseInfoPlist("com.example.kbdhost.Keyboard","Keyboard");
        Json ext=Json::object();
        ext.set("NSExtensionPointIdentifier","com.apple.keyboard-service");
        p.set("NSExtension",ext);
        return p;
    }());
    string kbdIpa=join2(work,"kbd.ipa"); makeIpa(kbdApp,kbdIpa,"KbdHost.app");
    string kw=join2(work,"kbd-work"); remove_all(kw); mkdirs(kw);
    Json plan=minimalPlan("");
    Json one=Json::object();
    one.set("sourcePath",macho); one.set("weak",false); one.set("order",1);
    Json targets=Json::array(); targets.push(Json("appex:PlugIns/Keyboard.appex"));
    one.set("targets",targets);
    Json arr=Json::array(); arr.push(one);
    plan.set("injections",arr);
    ConvertOptions ko; ko.inputIPA=kbdIpa; ko.workDir=kw; ko.outputIPA=join2(work,"kbd-out.ipa");
    ko.plan=plan;
    Json kr=run_conversion(ko);
    CHECK(!kr.boolean("ok"));
    CHECK(kr.getStr("error").find("高危系统扩展")!=string::npos);

    // Normal main target still converts (regression guard).
    string okApp=join2(work,"ok.app");
    makeApp(okApp,macho,"com.example.normal","Normal","");
    string okIpa=join2(work,"ok.ipa"); makeIpa(okApp,okIpa,"Normal.app");
    string ow=join2(work,"ok-work"); remove_all(ow); mkdirs(ow);
    ConvertOptions oo; oo.inputIPA=okIpa; oo.workDir=ow; oo.outputIPA=join2(work,"ok-out.ipa");
    oo.plan=minimalPlan("");
    Json orr=run_conversion(oo);
    CHECK(orr.boolean("ok"));
}

// ---------------------------------------------------------------------------
// 3. Archive attacks.
// ---------------------------------------------------------------------------
static void expectExtractFail(const string& zipOrTar,const string& dest,bool tar){
    remove_all(dest); mkdirs(dest);
    vector<uint8_t> bytes=read_bytes(zipOrTar);
    Result r;
    if(tar) r=extract_tar(bytes,dest,nullptr);
    else r=extract_zip_bytes(bytes,dest,nullptr);
    CHECK(!r.ok);
}

static void test_archives(const string& fixture,const string& work){
    printf("== archive safety ==\n");
    const string base=work+"/arc";
    remove_all(base); mkdirs(base);

    // ZIP path traversal / NUL / backslash / drive / dot segments.
    struct Case{string file; string sentinel;};
    vector<Case> zcases={
        {"z_dotdot.zip",base+"/evil.txt"},
        {"z_abs.zip",""},
        {"z_payload_dotdot.zip",base+"/evil2.txt"},
        {"z_backslash.zip",""},
        {"z_drive.zip",""},
        {"z_nul.zip",""},
        {"z_dotdot_dot.zip",""},
    };
    for(auto& c:zcases){
        string z=join2(fixture,c.file);
        string dest=join2(base,c.file+"-x");
        expectExtractFail(z,dest,false);
        if(!c.sentinel.empty()) CHECK(!fileExists(c.sentinel));
    }

    // Symlink pivot: external attacker dir must not receive pwned.txt.
    string outside=join2(work,"attacker-outside");
    remove_all(outside); mkdirs(outside);
    string pivotDest=join2(base,"pivot-x");
    expectExtractFail(join2(fixture,"z_symlink_pivot.zip"),pivotDest,false);
    CHECK(!fileExists(join2(outside,"pwned.txt")));
    // The link itself must not have been created as a symlink to outside.
    struct stat st{};
    string link=join2(pivotDest,"dir_link");
    if(lstat(link.c_str(),&st)==0) CHECK(!S_ISLNK(st.st_mode));

    // Internal relative symlink is created and resolves inside root.
    string intDest=join2(base,"internal-x");
    remove_all(intDest); mkdirs(intDest);
    {
        vector<uint8_t> z=read_bytes(join2(fixture,"z_symlink_internal.zip"));
        Result r=extract_zip_bytes(z,intDest,nullptr);
        CHECK(r.ok);
        string L=join2(intDest,"A/Frameworks/L");
        struct stat lst{};
        CHECK(lstat(L.c_str(),&lst)==0 && S_ISLNK(lst.st_mode));
        char buf[256]={0};
        ssize_t n=readlink(L.c_str(),buf,sizeof(buf)-1);
        CHECK(n>0);
        string target(buf,n);
        CHECK(target=="B/lib.dylib");
    }

    // Escape symlinks rejected.
    string escDest=join2(base,"escape-x");
    expectExtractFail(join2(fixture,"z_symlink_escape.zip"),escDest,false);

    // setuid bit stripped.
    string suDest=join2(base,"setuid-x");
    remove_all(suDest); mkdirs(suDest);
    {
        vector<uint8_t> z=read_bytes(join2(fixture,"z_setuid.zip"));
        Result r=extract_zip_bytes(z,suDest,nullptr);
        CHECK(r.ok);
        string f=join2(suDest,"setuid_bin");
        struct stat st{};
        CHECK(stat(f.c_str(),&st)==0);
        CHECK((st.st_mode & 07000)==0);
        CHECK((st.st_mode & 0777)==0755);
    }

    // TAR: hardlink rejected, symlink pivot blocked, ./ prefixes allowed,
    // oversized size field rejected without crash.
    expectExtractFail(join2(fixture,"t_hardlink.tar"),join2(base,"hard-x"),true);
    string tarOut=join2(work,"attacker-tar"); remove_all(tarOut); mkdirs(tarOut);
    expectExtractFail(join2(fixture,"t_symlink_pivot.tar"),join2(base,"tarlink-x"),true);
    CHECK(!fileExists(join2(tarOut,"pwned.txt")));

    string normDest=join2(base,"normal-x");
    remove_all(normDest); mkdirs(normDest);
    {
        vector<uint8_t> t=read_bytes(join2(fixture,"t_normal.tar"));
        Result r=extract_tar(t,normDest,nullptr);
        CHECK(r.ok);
        CHECK(fileExists(join2(normDest,"usr/lib/libfoo.dylib")));
        CHECK(fileExists(join2(normDest,"usr/share/data.txt")));
    }
    expectExtractFail(join2(fixture,"t_bigsizefield.tar"),join2(base,"big-x"),true);

    // Resource budgets (pure).
    ExtractLimits tiny;
    tiny.maxEntryBytes=1024; tiny.maxTotalBytes=4096;
    string err;
    CHECK(!check_extract_budget(2048,0,tiny,&err));
    CHECK(!check_extract_budget(1024,4096,tiny,&err));
    CHECK(check_extract_budget(512,0,tiny,&err));
    CHECK(check_extract_budget(512,1024,tiny,&err));

    // Inflation bomb aborted at a tiny output cap.
    {
        vector<uint8_t> gz=read_bytes(join2(fixture,"bomb.gz"));
        vector<uint8_t> out;
        Result r=decompress_gzip(gz,&out,1u<<20);
        CHECK(!r.ok);
        CHECK(out.size()<=(1u<<20)+64);
    }
}

// ---------------------------------------------------------------------------
// 4. Disk budget pure function.
// ---------------------------------------------------------------------------
static void test_disk(){
    printf("== disk budget ==\n");
    const uint64_t GiB=1024ULL*1024*1024, MiB=1024ULL*1024;
    string err;
    // Small input, plentiful total but free below 8GiB floor.
    CHECK(!check_disk_budget_with_reserve(10*MiB,1ULL*GiB,10ULL*GiB,&err));
    // Exactly peak(512MiB for 0 input) + 8GiB floor.
    uint64_t peak0=512*MiB;
    CHECK(check_disk_budget_with_reserve(0,8*GiB+peak0,10ULL*GiB,&err));
    CHECK(!check_disk_budget_with_reserve(0,8*GiB+peak0-1,10ULL*GiB,&err));
    // 64GiB volume: 10%=6.4GiB < 8GiB -> floor 8GiB.
    CHECK(check_disk_budget_with_reserve(0,8*GiB+peak0,64ULL*GiB,&err));
    CHECK(!check_disk_budget_with_reserve(0,7*GiB+peak0,64ULL*GiB,&err));
    // 128GiB volume: 10%=12.8GiB wins (13,743,895,347 bytes, integer floor).
    uint64_t floor128=128ULL*GiB/10;
    CHECK(floor128==13743895347ULL);
    CHECK(check_disk_budget_with_reserve(0,floor128+peak0,128ULL*GiB,&err));
    CHECK(!check_disk_budget_with_reserve(0,8*GiB+peak0,128ULL*GiB,&err));
    // Overflowing input.
    CHECK(!check_disk_budget_with_reserve(UINT64_MAX,1ULL<<60,1ULL<<60,&err));
}

// ---------------------------------------------------------------------------
// 5. Temp cleanup + external output preservation.
// ---------------------------------------------------------------------------
static void test_cleanup(const string& macho,const string& work){
    printf("== temp cleanup ==\n");
    string app=join2(work,"cleanup.app");
    makeApp(app,macho,"com.apple.Preferences","Prefs","");
    string ipa=join2(work,"cleanup.ipa"); makeIpa(app,ipa,"Prefs.app");
    string cw=join2(work,"cleanup-work"); remove_all(cw); mkdirs(cw);
    string outIpa=join2(work,"cleanup-out.ipa");
    write_file(outIpa,"KEEP-ME");
    string inputHash=sha256_file(ipa);
    ConvertOptions opt; opt.inputIPA=ipa; opt.workDir=cw; opt.outputIPA=outIpa;
    opt.plan=minimalPlan("");
    Json res=run_conversion(opt);
    CHECK(!res.boolean("ok"));
    // unpacked removed; work dir itself and output preserved.
    CHECK(!fileExists(join2(cw,"unpacked")));
    CHECK(fileExists(cw));
    CHECK(fileExists(outIpa));
    CHECK(read_file(outIpa)=="KEEP-ME");
    CHECK(sha256_file(ipa)==inputHash);
}

// ---------------------------------------------------------------------------
// 6. Plugin package id traversal guard.
// ---------------------------------------------------------------------------
static void test_plugin_id(const string& fixture,const string& work){
    printf("== plugin id guard ==\n");
    string outDir=join2(work,"plugins"); remove_all(outDir); mkdirs(outDir);
    string evilZip=join2(fixture,"plugin_evil_id.zip");
    Json j=import_plugin_package(evilZip,outDir);
    CHECK(!j.boolean("ok"));
    // No directory escaped out of outDir (the traversal resolves one level
    // above work when outDir==work/plugins).
    CHECK(!fileExists(join2(work,"escaped-plugin")));
    CHECK(!fileExists(join2(dir_name(work),"escaped-plugin")));
    // And no single-level directory was created under the plugin store.
    CHECK(!fileExists(join2(outDir,"../../escaped-plugin")));
}

int main(int argc,char** argv){
    string macho = argc>1?argv[1]:"";
    string fixture = argc>2?argv[2]:"";
    string work = argc>3?argv[3]:"/tmp/wc-sec-corekit/run";
    remove_all(work); mkdirs(work);

    if(macho.empty()){
        fprintf(stderr, "FATAL: cross-compiled Mach-O fixture is required (no silent skips allowed)\n");
        return 2;
    } else {
        test_entitlements(macho,work);
        test_protection(macho,work);
        test_cleanup(macho,work);
    }
    test_archives(fixture,work);
    test_disk();
    test_plugin_id(fixture,work);

    printf("\n==== security tests: %d checks, %d failures ====\n",g_checks,g_failures);
    return g_failures?1:0;
}
