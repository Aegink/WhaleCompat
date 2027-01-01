/* Real arm64 dylib fixture containing ObjC selector/Substrate strings.
 * The scanner is string/metadata based and does not require a full SDK. */
#ifndef NULL
#define NULL ((void *)0)
#endif
const char *wc_behavior_markers[] = {
    "setHoverStyle:",
    "operatingSystemVersion",
    "operatingSystemVersionString",
    "CydiaSubstrate",
    "Substrate",
    NULL
};

int wc_plugin_entry(void) {
    return 0;
}
