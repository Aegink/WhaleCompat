// Plugin inspection, deb extraction and safe plugin-package import.
#pragma once
#include "wc_common.h"

namespace wc {

Json inspect_plugin(const string& path);
Json extract_deb_plugin(const string& deb_path,const string& out_dir);
Json import_plugin_package(const string& zip_path,const string& out_dir);

// Find the main executable of a .app bundle.
string find_app_executable(const string& app_dir,const Json& info_plist);

} // namespace wc
