#include "WhaleSimConfig.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char** argv) {
    const char* xml =
        "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict>"
        "<key>Enabled</key><true/>"
        "<key>Version</key><string>17.4.1</string>"
        "<key>Build</key><string>21E236</string>"
        "<key>Model</key><string>iPhone15,2</string>"
        "<key>DeviceName</key><string>Whale iPhone</string>"
        "<key>Idiom</key><integer>1</integer>"
        "</dict></plist>";
    WhaleSimConfig c;
    assert(WhaleSimConfigParseXML(xml, &c) == 0);
    assert(c.enabled == 1);
    assert(strcmp(c.version, "17.4.1") == 0);
    assert(strcmp(c.build, "21E236") == 0);
    assert(strcmp(c.model, "iPhone15,2") == 0);
    assert(strcmp(c.device_name, "Whale iPhone") == 0);
    assert(c.idiom == 1 && c.has_idiom == 1);

    WhaleSimConfig disabled;
    assert(WhaleSimConfigParseXML(
        "<plist><dict><key>Enabled</key><false/>"
        "<key>Version</key><string>15.0</string></dict></plist>",
        &disabled) == 0);
    assert(disabled.enabled == 0);
    assert(strcmp(disabled.version, "15.0") == 0);
    assert(disabled.has_idiom == 0);

    if (argc > 1) {
        WhaleSimConfig fileCfg;
        assert(WhaleSimConfigParseFile(argv[1], &fileCfg) == 0);
        assert(fileCfg.enabled == 0);
        assert(strcmp(fileCfg.version, "17.4") == 0);
        assert(strcmp(fileCfg.build, "") == 0);
        assert(strcmp(fileCfg.model, "") == 0);
        assert(fileCfg.has_idiom == 1 && fileCfg.idiom == 0);
    }
    printf("WhaleSimConfig C tests passed\n");
    return 0;
}
