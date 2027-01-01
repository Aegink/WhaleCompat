// Ad-hoc code signing, CodeResources and entitlements cleaning.
#pragma once
#include "wc_macho.h"

namespace wc {

struct EntitlementOptions {
    bool stripGetTaskAllow=true;
    bool stripPlatformApplication=true;
    bool stripRunUnsignedCode=true;
    bool stripRestrictedIOS15=true;
    bool stripDebugEntitlements=false;
};

struct SignResult {
    bool ok=true;
    string error;
    string identifier;
    string entitlementsXml;
    bool usedExternalLdid=false;
};

string base64_encode(const vector<uint8_t>& data);
vector<uint8_t> base64_decode(const string& s);

// Unconditional denylist: an entitlement key that is a privileged escape /
// sandbox bypass / debug / task-port / container-manager / TCC / filesystem
// capability and must never remain in a target app.  This is the single
// source of truth shared by clean_entitlements() and the validate_app_bundle
// gate, so a key removed by cleaning can never be false-positive reported
// and a key that survives cleaning can never be missed by the gate.
//
// Note: value-dependent keys such as
// com.apple.private.security.container-required=false are handled by
// entitlement_should_strip(); a "true" container-required is kept.
bool is_forbidden_target_entitlement(const string& key);

// Whether a specific entitlement entry must be removed.  Combines the
// unconditional key denylist with value-aware rules (e.g.
// container-required=false).  clean_entitlements() and validate_app_bundle()
// both call this, guaranteeing cleaning and gating stay consistent.
bool entitlement_should_strip(const string& key, const Json& value);

// Remove forbidden entitlement keys.  This function never adds no-sandbox,
// persona-mgmt or platform-application, and preserves normal App Store
// capabilities such as application-groups, keychain-access-groups,
// aps-environment and com.apple.developer.*.
//
// The returned vector contains the sorted, de-duplicated bare key names that
// were removed (no " (forbidden)" suffix).  EntitlementOptions is retained for
// source compatibility; the dangerous denylist is unconditional regardless
// of its toggles.
vector<string> clean_entitlements(Json& ent,const EntitlementOptions& opt);

// Detect a DER-encoded entitlements slot (LC_CODE_SIGNATURE slot type 7,
// optionally magic 0xfade7171/0xfade7172).  The built-in re-signer never
// copies old superblob slots, but callers use this to distinguish a
// DER-only binary whose XML cannot be cleaned from a binary with no
// entitlements at all.
bool has_der_entitlements_slot(const vector<uint8_t>& macho);

// Extract the XML entitlement slot from an embedded signature.  Returns
// empty string when absent, DER-only, or malformed.
string extract_entitlements_xml(const vector<uint8_t>& macho);
string extract_entitlements_xml_file(const string& path);

// Sign a thin Mach-O in place.  When ldidPath is non-empty and executable,
// external ldid is used first; the built-in signer is the fallback.
SignResult sign_macho_file(const string& path,
                           const string& entitlementsXml = "",
                           const string& identifier = "",
                           const string& ldidPath = "");

Result generate_code_resources(const string& app_root,string* out_path=nullptr);
Result verify_code_resources(const string& app_root,Json* report=nullptr);

struct ValidationReport {
    bool passed=true;
    int machoCount=0, signedCount=0;
    vector<Json> checks;
    vector<string> errors;
    vector<string> warnings;
    Json to_json() const;
};
ValidationReport validate_app_bundle(const string& app_root);
ValidationReport validate_ipa_file(const string& ipa_path);

// Find Payload/*.app in an extracted directory or an .app path.
string find_app_bundle(const string& root);

} // namespace wc
