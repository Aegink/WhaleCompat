#include "wc_ipa.h"
#include "wc_sign.h"
#include "wc_archive.h"
#include <iostream>
#include <fstream>
#include <sstream>
#include <sys/stat.h>
using namespace wc;

static string gRoot;
static int gFails = 0;
static int gChecks = 0;
static void ck(bool ok, const string& name) {
    ++gChecks;
    std::cout << (ok ? "PASS: " : "FAIL: ") << name << "\n";
    if (!ok) ++gFails;
}
static void cpBin(const string& a, const string& b) {
    std::ifstream in(a, std::ios::binary);
    std::ofstream out(b, std::ios::binary);
    out << in.rdbuf();
    out.close();
    chmod(b.c_str(), 0755);
}
static string readEntXml(const string& p) { return read_file(p, false); }

static string makeApp(const string& dirName, const string& bundleId, const string& infoPlistFile,
                      const string& machoPath, const string& entXmlPath, bool withExt) {
    string rootDir = gRoot + "/" + dirName;
    string payload = rootDir + "/Payload";
    string app = payload + "/TestApp.app";
    mkdirs(app);
    string appBin = app + "/TestApp";
    cpBin(machoPath, appBin);
    if (!infoPlistFile.empty()) cpBin(infoPlistFile, app + "/Info.plist");
    string ent = readEntXml(entXmlPath);
    sign_macho_file(appBin, ent, bundleId, "");
    if (withExt) {
        string eapp = app + "/PlugIns/Ext.appex";
        mkdirs(eapp);
        cpBin(machoPath, eapp + "/TestExt");
        cpBin(gRoot + "/fixtures/ext_info.xml.plist", eapp + "/Info.plist");
        sign_macho_file(eapp + "/TestExt", readEntXml(gRoot + "/fixtures/ext_ent.plist"), "com.example.app.shareext", "");
    }
    string ipa = rootDir + ".ipa";
    create_zip(payload, ipa);
    return ipa;
}

static Json runPlan(const string& ipa, const string& tag, const string& planJson) {
    ConvertOptions co;
    co.inputIPA = ipa;
    co.workDir = gRoot + "/cw-" + tag;
    co.outputIPA = gRoot + "/out-" + tag + ".ipa";
    co.plan = *Json::parse(planJson);
    return run_conversion(co);
}

int main(int argc, char** argv) {
    string macho = argv[1];
    gRoot = argv[2];
    mkdirs(gRoot);
    mkdirs(gRoot + "/fixtures");
    // copy fixture inputs into gRoot/fixtures
    const char* fnames[] = {"safari_info.xml.plist","normal_info.xml.plist","ext_info.xml.plist",
                            "safari_info.bin.plist","ts_info.bin.plist","normal_info.bin.plist",
                            "main_ent.plist","ext_ent.plist","clean_ent.plist"};
    for (auto f : fnames) cpBin(string(argv[3]) + "/" + f, gRoot + "/fixtures/" + f);

    // 1. Plist parser directly on real XML DOCTYPE and bplist00 files.
    auto px = Plist::parse_file(gRoot + "/fixtures/safari_info.xml.plist");
    ck(px && px->root.is_object() && px->root.getStr("CFBundleIdentifier") == "com.apple.mobilesafari",
       "XML DOCTYPE Info.plist parses to dict with real bundleId");
    auto pb = Plist::parse_file(gRoot + "/fixtures/normal_info.bin.plist");
    ck(pb && pb->root.is_object() && pb->root.getStr("CFBundleIdentifier") == "com.example.app" &&
       pb->root.getStr("CFBundleName") == "普通测试App",
       "bplist00 binary Info.plist (incl UTF-16 string) parses to dict");

    // 2. Protected bundle gate with real XML and binary Info.plist.
    string basePlan = R"({"mode":"directInject","targetMinOS":"15.0","modifyMachOMinOS":false,"allowLowDiskReserveForTests":true,"bundleIdStrategy":{"mode":"keep"},"injections":[],"plugins":[],"rpathAdds":[]})";
    string pXml = makeApp("prot-xml", "com.apple.mobilesafari", gRoot + "/fixtures/safari_info.xml.plist", macho, gRoot + "/fixtures/clean_ent.plist", false);
    Json rXml = runPlan(pXml, "prot-xml", basePlan);
    ck(!rXml.boolean("ok", true) && rXml.integer("code") == 29, "protected XML Info.plist rejected with code 29");
    string pBin1 = makeApp("prot-bin-safari", "com.apple.mobilesafari", gRoot + "/fixtures/safari_info.bin.plist", macho, gRoot + "/fixtures/clean_ent.plist", false);
    Json rBin1 = runPlan(pBin1, "prot-bin1", basePlan);
    ck(!rBin1.boolean("ok", true) && rBin1.integer("code") == 29, "protected binary bplist Safari Info.plist rejected with code 29");
    string pBin2 = makeApp("prot-bin-ts", "com.opa334.trollstore", gRoot + "/fixtures/ts_info.bin.plist", macho, gRoot + "/fixtures/clean_ent.plist", false);
    Json rBin2 = runPlan(pBin2, "prot-bin2", basePlan);
    ck(!rBin2.boolean("ok", true) && rBin2.integer("code") == 29, "protected binary bplist TrollStore Info.plist rejected with code 29");

    // 3. Missing bundleId Info.plist fails closed (code 31).
    string noBidDir = gRoot + "/nobid";
    mkdirs(noBidDir + "/Payload/N.app");
    cpBin(macho, noBidDir + "/Payload/N.app/TestApp");
    Plist np; np.root = *Json::parse(R"({"CFBundleExecutable":"TestApp","MinimumOSVersion":"15.0"})");
    np.write_file(noBidDir + "/Payload/N.app/Info.plist");
    sign_macho_file(noBidDir + "/Payload/N.app/TestApp", readEntXml(gRoot + "/fixtures/clean_ent.plist"), "TestApp", "");
    create_zip(noBidDir + "/Payload", gRoot + "/nobid.ipa");
    Json rNoBid = runPlan(gRoot + "/nobid.ipa", "nobid", basePlan);
    ck(!rNoBid.boolean("ok", true) && rNoBid.integer("code") == 31, "missing CFBundleIdentifier fails closed with code 31");

    // 4. Full sibling conversion pipeline: bundle IDs + application-identifier + cleaning + no sidecars.
    string sibIpa = makeApp("sibling-app", "com.example.app", gRoot + "/fixtures/normal_info.xml.plist", macho, gRoot + "/fixtures/main_ent.plist", true);
    string sibPlanStr = R"({"mode":"directInject","targetMinOS":"15.0","modifyMachOMinOS":false,"allowLowDiskReserveForTests":true,"bundleIdStrategy":{"mode":"sibling","newBundleId":"com.example.app.whale"},"extensionPolicy":{"unknownExtension":"keep"},"entitlements":{"stripGetTaskAllow":true,"stripPlatformApplication":true,"stripRunUnsignedCode":true},"injections":[],"plugins":[],"rpathAdds":[]})";
    Json sibRes = runPlan(sibIpa, "sib", sibPlanStr);
    if (!sibRes.boolean("ok", false)) std::cerr << sibRes.dump(0).substr(0, 500) << "\n";
    ck(sibRes.boolean("ok", false), "sibling run_conversion succeeds");
    ck(sibRes.at("entitlementsRemovedKeys").is_array() && sibRes.at("entitlementsRemovedKeys").arr.size() >= 4,
       "result contains non-empty entitlementsRemovedKeys summary");
    string outDir = gRoot + "/sib-out";
    mkdirs(outDir);
    extract_zip(gRoot + "/out-sib.ipa", outDir);
    string uapp = outDir + "/Payload/TestApp.app";
    auto umb = Plist::parse_file(uapp + "/Info.plist");
    auto ueb = Plist::parse_file(uapp + "/PlugIns/Ext.appex/Info.plist");
    ck(umb && umb->root.getStr("CFBundleIdentifier") == "com.example.app.whale", "output main CFBundleIdentifier rewritten to .whale");
    ck(ueb && ueb->root.getStr("CFBundleIdentifier") == "com.example.app.whale.shareext", "output ext CFBundleIdentifier rewritten to .whale.shareext");
    auto men = Plist::parse_xml(extract_entitlements_xml_file(uapp + "/TestApp"));
    auto een = Plist::parse_xml(extract_entitlements_xml_file(uapp + "/PlugIns/Ext.appex/TestExt"));
    ck(men && men->root.is_object(), "main signed entitlement root is <dict> (not string)");
    ck(een && een->root.is_object(), "ext signed entitlement root is <dict>");
    if (men && men->root.is_object()) {
        ck(men->root.getStr("application-identifier") == "TEAM1.com.example.app.whale", "main signed application-identifier updated to main .whale id");
        ck(!men->root.has("get-task-allow") && !men->root.has("com.apple.private.security.no-sandbox") &&
           !men->root.has("com.apple.private.persona-mgmt"), "all private/get-task-allow keys stripped from main");
        ck(men->root.has("keychain-access-groups") && men->root.has("com.apple.developer.team-identifier"),
           "legitimate keychain-access-groups and team-identifier preserved");
    }
    if (een && een->root.is_object()) {
        ck(een->root.getStr("application-identifier") == "TEAM1.com.example.app.whale.shareext", "ext signed application-identifier uses ext bundleId (not main id)");
        ck(!een->root.has("get-task-allow") && !een->root.has("com.apple.private.security.container-required"), "ext get-task-allow and false container-required stripped");
    }
    bool sidecarLeft = false;
    for (auto& f : list_files(uapp, true)) if (f.find(".whale-entitlements.plist") != string::npos) sidecarLeft = true;
    ck(!sidecarLeft, "no .whale-entitlements.plist sidecar files remain in IPA");
    auto vr = validate_app_bundle(uapp);
    ck(vr.passed, "offline hard gate validate_app_bundle passes on sibling IPA");

    // 5. Non-dict entitlements XML root must fail validate_app_bundle.
    string ndDir = gRoot + "/nondict-app";
    mkdirs(ndDir);
    string ndBin = ndDir + "/TestApp";
    cpBin(macho, ndBin);
    sign_macho_file(ndBin, "<?xml version=\"1.0\"?><plist version=\"1.0\"><string></string></plist>", "TestApp", "");
    Plist crp; crp.root = *Json::parse(R"({"CFBundleIdentifier":"com.example.app","CFBundleExecutable":"TestApp"})");
    crp.write_file(ndDir + "/Info.plist");
    generate_code_resources(ndDir);
    auto vrBad = validate_app_bundle(ndDir);
    bool foundNonDict = false;
    for (auto& e : vrBad.errors) if (e.find("non-dict entitlements") != string::npos) foundNonDict = true;
    ck(!vrBad.passed && foundNonDict, "non-dict (<string>) entitlements root fails offline gate");

    // 6. Zip permission normalization (TrollStore 181 icon-cache registration fix):
    //    0660/02770/setgid on disk or in input external_attr must never leak into output IPA.
    {
        string ps = gRoot + "/perm-src";
        string papp = ps + "/Test.app";
        mkdirs(papp + "/sub");
        write_file(papp + "/Info.plist", "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>x</string></dict></plist>");
        write_file(papp + "/data.txt", "hello-perm");
        vector<uint8_t> mbytes = {0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0};
        write_bytes(papp + "/FakeMachO", mbytes);
        write_file(papp + "/run.sh", "#!/bin/sh\necho hi\n");
        (void)chmod((papp + "/data.txt").c_str(), 0660);
        (void)chmod((papp + "/FakeMachO").c_str(), 0600); // Mach-O must still become 0755 via magic detection
        (void)chmod((papp + "/run.sh").c_str(), 0600);
        (void)chmod((papp + "/sub").c_str(), 02770);

        string pzip = gRoot + "/perm-out.zip";
        ck(create_zip(ps, pzip, "Payload").ok, "create_zip on 0660/02770 tree succeeds");

        auto le16 = [](const vector<uint8_t>& b, size_t o) -> uint16_t { return uint16_t(b[o] | (b[o + 1] << 8)); };
        auto le32 = [](const vector<uint8_t>& b, size_t o) -> uint32_t {
            return uint32_t(b[o]) | (uint32_t(b[o + 1]) << 8) | (uint32_t(b[o + 2]) << 16) | (uint32_t(b[o + 3]) << 24);
        };
        vector<uint8_t> zb = read_bytes(pzip);
        size_t eocd = zb.size() - 22;
        while (eocd > 0 && le32(zb, eocd) != 0x06054b50) --eocd;
        uint16_t count = le16(zb, eocd + 10);
        size_t cp = le32(zb, eocd + 16);
        int badUnixVer = 0, badDirMode = 0, badFileMode = 0, badExecMode = 0, badSetid = 0, seenData = 0, seenMachO = 0, seenScript = 0, dirEntries = 0;
        for (int i = 0; i < count; ++i) {
            if (le32(zb, cp) != 0x02014b50) { ++badUnixVer; break; }
            uint16_t vmb = le16(zb, cp + 4);
            if ((vmb >> 8) != 3) ++badUnixVer; // must be made by Unix (3)
            uint32_t extattr = le32(zb, cp + 38);
            uint32_t mode = (extattr >> 16) & 0xFFFF;
            uint16_t nl = le16(zb, cp + 28), xl = le16(zb, cp + 30), cl = le16(zb, cp + 32);
            string nm(reinterpret_cast<const char*>(zb.data() + cp + 46), nl);
            if (mode & 07000) ++badSetid;
            if (!nm.empty() && nm.back() == '/') {
                ++dirEntries;
                if (mode != 0040755 || !(extattr & 0x10)) ++badDirMode;
            } else if (nm.size() >= 9 && nm.substr(nm.size() - 9) == "FakeMachO") {
                ++seenMachO; if (mode != 0100755) ++badExecMode;
            } else if (nm.size() >= 6 && nm.substr(nm.size() - 6) == "run.sh") {
                ++seenScript; if (mode != 0100755) ++badExecMode;
            } else {
                if (mode != 0100644) ++badFileMode;
                if (nm.find("data.txt") != string::npos) ++seenData;
            }
            cp += 46 + nl + xl + cl;
        }
        ck(badUnixVer == 0, "all zip central entries have Unix version-made-by (3)");
        ck(badDirMode == 0 && dirEntries >= 3, "explicit directory entries all carry S_IFDIR|0755 and DOS dir flag");
        ck(badFileMode == 0 && seenData == 1, "ordinary 0660/0600 input files become 0644 with S_IFREG in zip");
        ck(badExecMode == 0 && seenMachO == 1 && seenScript == 1, "Mach-O (even mode 0600) and shebang scripts become 0755");
        ck(badSetid == 0, "no setuid/setgid/sticky bits survive into zip external_attr");

        // Simulate an external zip explicitly declaring 0660 files and 02770 dirs.
        vector<uint8_t> rz = zb;
        cp = le32(rz, eocd + 16);
        for (int i = 0; i < count; ++i) {
            uint16_t nl = le16(rz, cp + 28), xl = le16(rz, cp + 30), cl = le16(rz, cp + 32);
            string nm(reinterpret_cast<const char*>(rz.data() + cp + 46), nl);
            uint32_t m;
            if (!nm.empty() && nm.back() == '/') m = 0042770;
            else if (nm.find("FakeMachO") != string::npos || nm.find("run.sh") != string::npos) m = 0100755;
            else m = 0100660;
            uint32_t ext = (m << 16);
            for (int k = 0; k < 4; ++k) rz[cp + 38 + k] = uint8_t((ext >> (8 * k)) & 0xFF);
            cp += 46 + nl + xl + cl;
        }
        string rzip = gRoot + "/perm-restrictive-input.zip";
        write_bytes(rzip, rz);
        string rout = gRoot + "/perm-extract-out";
        remove_all(rout); mkdirs(rout);
        vector<string> ex2;
        auto er = extract_zip(rzip, rout, &ex2);
        ck(er.ok, "extract_zip of restrictive 0660/02770 zip succeeds: " + (er.ok ? string("ok") : er.error));
        ck((unix_mode(rout + "/Payload/Test.app/data.txt") & 07777) == 0644, "extracted 0660 file normalized to 0644");
        ck((unix_mode(rout + "/Payload/Test.app/FakeMachO") & 07777) == 0755, "extracted executable file stays 0755");
        ck((unix_mode(rout + "/Payload/Test.app/sub") & 07777) == 0755, "extracted 02770 directory normalized to 0755");
        // Even if an executable lost its +x bit on disk (e.g. input mode 0600 -> 0644),
        // create_zip re-detects Mach-O/shebang and emits 0755 in the output archive.
        write_bytes(rout + "/Payload/Test.app/lostx", vector<uint8_t>{0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0});
        (void)chmod((rout + "/Payload/Test.app/lostx").c_str(), 0600);
        string rezip = gRoot + "/perm-rezip.zip";
        ck(create_zip(rout + "/Payload", rezip).ok, "re-create_zip after extract succeeds");
    }

    std::cout << "plist/sibling security tests: " << gChecks << " checks, " << gFails << " failures\n";
    return gFails ? 1 : 0;
}
