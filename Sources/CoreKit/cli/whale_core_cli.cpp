// Linux/macOS command-line driver for CoreKit.  This file is intentionally
// outside the App target's source glob so `main()` never reaches iOS.
#include "../wc_common.h"
#include "../wc_ipa.h"
#include "../wc_plugin.h"
#include "../wc_macho.h"
#include "../wc_sign.h"

#include <iostream>

using namespace wc;

static volatile bool g_cancel{false};

static void progress(const ProgressEvent& e){
    std::cerr << "[" << e.type << "/" << e.stage << "] " << e.percent << "% " << e.message << "\n";
}

static int print_json(const Json& j){
    std::cout << j.dump(2) << "\n";
    return j.boolean("ok",true) ? 0 : 1;
}

static int run_plan(int argc,char** argv){
    if(argc<6){ std::cerr<<"usage: run-plan <input.ipa> <workdir> <output.ipa> <plan.json>\n"; return 2; }
    string input=argv[2], work=argv[3], output=argv[4], planPath=argv[5];
    string planText=read_file(planPath);
    if(planText.empty()){ std::cerr<<"cannot read plan: "<<planPath<<"\n"; return 2; }
    Json r=run_plan_json(input,work,output,planText,progress,&g_cancel);
    return print_json(r);
}

int main(int argc,char** argv){
    if(argc<2){
        std::cerr << "whale_core_cli commands:\n"
                  << "  probe-ipa <ipa-or-app>\n  probe-binary <macho>\n"
                  << "  inspect-plugin <dylib|framework|deb|zip>\n"
                  << "  extract-deb <deb> <outdir>\n  import-plugin <zip> <outdir>\n"
                  << "  validate <ipa-or-app>\n  sha256 <file>\n"
                  << "  run-plan <input> <work> <output> <plan.json>\n";
        return 2;
    }
    string cmd=argv[1];
    if(cmd=="probe-ipa" && argc>=3) return print_json(probe_ipa(argv[2]));
    if(cmd=="probe-binary" && argc>=3){
        MachoFile mf; Json j=Json::object();
        auto r=MachoFile::parse_file(argv[2],&mf);
        if(!r){j.set("ok",false);j.set("error",r.error);return print_json(j);}
        j.set("ok",true); j.set("path",argv[2]); j.set("sha256",sha256_file(argv[2]));
        j.set("minOS",mf.info.minOS); j.set("sdk",mf.info.sdk); j.set("freeSpace",(int)mf.info.freeSpace);
        Json a=Json::array(); for(auto&x:mf.info.archs)a.push(x); j.set("archs",a);
        Json d=Json::array(); for(auto&x:mf.info.loadDylibs)d.push(x); for(auto&x:mf.info.weakDylibs)d.push(x); j.set("linkedLibs",d);
        Json rp=Json::array(); for(auto&x:mf.info.rpaths)rp.push(x); j.set("rpaths",rp);
        Json ff=Json::object(); for(auto&[k,v]:mf.info.featureFlags)ff.set(k,v); j.set("featureFlags",ff);
        return print_json(j);
    }
    if(cmd=="inspect-plugin" && argc>=3) return print_json(inspect_plugin(argv[2]));
    if(cmd=="extract-deb" && argc>=4) return print_json(extract_deb_plugin(argv[2],argv[3]));
    if(cmd=="import-plugin" && argc>=4) return print_json(import_plugin_package(argv[2],argv[3]));
    if(cmd=="validate" && argc>=3){
        if(is_dir(argv[2])){ string app=find_app_bundle(argv[2]); if(app.empty())app=argv[2]; return print_json(validate_app_bundle(app).to_json()); }
        return print_json(validate_ipa_file(argv[2]).to_json());
    }
    if(cmd=="sha256" && argc>=3){ std::cout<<sha256_file(argv[2])<<"\n"; return 0; }
    if(cmd=="run-plan") return run_plan(argc,argv);
    std::cerr<<"unknown command: "<<cmd<<"\n"; return 2;
}
