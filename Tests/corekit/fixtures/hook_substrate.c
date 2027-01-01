// The undefined MSHookFunction reference is resolved by the test stub and
// causes the linked Mach-O to record /usr/lib/libsubstrate.dylib.
extern void MSHookFunction(void* target, void* replacement, void** original);

void whale_install_demo_hook(void) {
    MSHookFunction(0, 0, 0);
}
