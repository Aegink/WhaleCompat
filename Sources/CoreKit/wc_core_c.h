// Pure C API used by the ObjC++ bridge and Linux CLI/tests.
#ifndef WHALE_CORE_C_H
#define WHALE_CORE_C_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*WCCoreProgressCallback)(const char* type, const char* stage,
                                       int percent, const char* message,
                                       int code, void* user_data);

// All returned strings are malloc'd and must be released with wc_free_string.
char* wc_probe_ipa(const char* ipa_path);
char* wc_probe_binary(const char* path);
char* wc_inspect_plugin(const char* plugin_path);
char* wc_extract_deb_plugin(const char* deb_path, const char* out_dir);
char* wc_import_plugin_package(const char* zip_path, const char* out_dir);
char* wc_validate_ipa(const char* ipa_path);
char* wc_sha256_file(const char* path);

char* wc_run_plan(const char* input_ipa, const char* work_dir,
                  const char* output_ipa, const char* plan_json,
                  WCCoreProgressCallback progress, void* user_data);
void wc_cancel_current_conversion(void);
void wc_free_string(char* s);

#ifdef __cplusplus
}
#endif

#endif
