// IPA probing and the §3.2 conversion pipeline.
#pragma once
#include "wc_common.h"

namespace wc {

Json probe_ipa(const string& ipa_or_app);

struct ConvertOptions {
    string inputIPA;
    string workDir;
    string outputIPA;
    Json plan;
    ProgressFn progress;
    const volatile bool* cancel=nullptr;
};

Json run_conversion(const ConvertOptions& opt);
Json run_plan_json(const string& inputIPA,const string& workDir,const string& outputIPA,
                   const string& planJSON,const ProgressFn& progress=nullptr,
                   const volatile bool* cancel=nullptr);

// Exposed for the C API/CLI and tests.
Result change_bundle_ids(const string& appDir,const string& newBundleId,
                         const string& extensionPolicy,vector<string>* changed=nullptr);
Result update_plist_minos(const string& appDir,const string& targetMinOS,
                          vector<string>* changed=nullptr);
Result remove_old_signatures(const string& appDir);
vector<string> all_macho_files(const string& root);

// True for system / protected bundle IDs that must never be converted
// (com.apple.* and the TrollStore host app / its persistence helpers).
// Case-insensitive.  The com.apple.* prefix is covered even though it is
// already reported by probe_ipa's isAppleApp; this is the conversion gate.
bool is_protected_target_bundle_id(const string& bundleId);

// True for appex extension points that are auto-launched / cross-process
// privileged services (keyboard, credential/AutoFill, file provider,
// network/VPN/content filter, identity lookup, CallKit directory).
// Ordinary extensions such as widgetkit / notifications / share are not
// matched.  Case-insensitive substring matching.
bool is_high_risk_extension_point(const string& extensionPointId);

// Whether a plan may explicitly opt into injecting a high-risk appex.
// On Apple production builds (and iOS builds) this is compiled out: the
// plan field is ignored at compile time and the gate can never be bypassed
// by a crafted JSON plan.  Host (non-Apple) test builds may opt in only with
// an explicit "allowHighRiskExtensionTargets": true.
bool high_risk_extension_debug_allowed(const Json& plan);

// Test-only disk-floor bypass.  Compiled out entirely on Apple/iOS builds;
// on other hosts it requires an explicit
// "allowLowDiskReserveForTests": true in the plan.
bool disk_reserve_test_bypass(const Json& plan);

} // namespace wc
