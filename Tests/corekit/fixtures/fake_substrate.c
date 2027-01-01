// Minimal implementation used only to produce a real LC_LOAD_DYLIB for
// /usr/lib/libsubstrate.dylib in the cross-built hook fixture.
void MSHookFunction(void* target, void* replacement, void** original) {
    (void)target;
    (void)replacement;
    (void)original;
}
