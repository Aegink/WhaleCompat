/* Freestanding arm64 Mach-O fixture.  It intentionally uses no libc header;
 * the cross linker only needs a real MH_EXECUTE and LC_BUILD_VERSION.  The
 * embedded feature strings also exercise static behavior scanning. */
const char *wc_feature_markers =
    "Observation Synchronization DispatchQueue _swift async SwiftUI "
    "StoreKit EventKit AppIntents ActivityKit setHoverStyle LiquidGlass "
    "glassEffect operatingSystemVersion";

int main(void) {
    return 0;
}
