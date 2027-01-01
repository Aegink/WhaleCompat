//
//  wc_filter_test.c
//  WhaleCompat security tests
//
//  Direct table-driven tests for the production-only C header
//  Sources/Helper/WCCommandFilter.h.  The same binary also supports a
//  per-argv subprocess mode used by the Swift constructor cross-check:
//
//      wc_filter_test --expect 0 install /tmp/App.ipa
//

#include "../../../Sources/Helper/WCCommandFilter.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    int expected;
    const char *argv[16];
} FilterCase;

static int failures = 0;
static int assertionCount = 0;
static int allowedCount = 0;
static int rejectedCount = 0;

static int run_filter(const char *const *argv, int argc, char *error, size_t errorLength) {
    return wc_helper_filter_argv(argc, argv, error, errorLength);
}

static void check_case(const FilterCase *testCase, size_t index) {
    char error[256] = {0};
    int argc = 0;
    int actual;

    while (argc < 16 && testCase->argv[argc] != NULL) {
        argc++;
    }

    assertionCount++;
    if (testCase->expected == 0) allowedCount++;
    else rejectedCount++;

    actual = run_filter(testCase->argv, argc, error, sizeof(error));
    if (actual != testCase->expected) {
        failures++;
        printf("FAIL case %zu: expected %d, got %d, error='%s'\n",
               index, testCase->expected, actual, error);
    }
}

static int run_builtin_suite(void) {
    const FilterCase cases[] = {
        // Allowed exact forms.
        {0, {"install-helper", "version", NULL}},
        {0, {"install-helper", "selftest", NULL}},
        {0, {"install-helper", "list-installed", NULL}},
        {0, {"install-helper", "extract", "com.example.app",
             "/var/mobile/Containers/Data/Application/UUID/out.ipa", NULL}},
        {0, {"install-helper", "install", "/var/mobile/Documents/App.ipa", NULL}},
        {0, {"install-helper", "install", "force", "/tmp/App.ipa", NULL}},
        {0, {"install-helper", "install", "custom", "/tmp/App.ipa", NULL}},
        {0, {"install-helper", "install", "installd", "/tmp/App.ipa", NULL}},
        {0, {"install-helper", "install", "force", "custom", "/tmp/App.ipa", NULL}},
        {0, {"install-helper", "install", "force", "installd",
             "skip-uicache", "/tmp/App.ipa", NULL}},
        {0, {"install-helper", "install", "skip-uicache", "force",
             "installd", "/tmp/App.ipa", NULL}},
        {0, {"install-helper", "install", "force", "/tmp/App.ipa", NULL}},
        {0, {"install-helper", "install", "/var/mobile/My App.ipa", NULL}},

        // Missing/empty command.
        {204, {NULL}},
        {204, {"install-helper", NULL}},
        {204, {"install-helper", "unknown-command", NULL}},

        // Explicitly blocked official commands, including argument shapes.
        {204, {"install-helper", "uninstall", "com.example.app", NULL}},
        {204, {"install-helper", "uninstall", "com.apple.Preferences", NULL}},
        {204, {"install-helper", "uninstall", "custom", "com.example.app", NULL}},
        {204, {"install-helper", "uninstall-path", "/var/containers/x.app", NULL}},
        {204, {"install-helper", "uninstall-path", "custom", "/var/containers/x.app", NULL}},
        {204, {"install-helper", "install-persistence-helper",
               "com.example.system", "/tmp/persistence", "/tmp/roothelper", NULL}},
        {204, {"install-helper", "uninstall-persistence-helper", NULL}},
        {204, {"install-helper", "uninstall-trollstore", NULL}},
        {204, {"install-helper", "uninstall-trollstore", "preserve-apps", NULL}},
        {204, {"install-helper", "reboot", NULL}},
        {204, {"install-helper", "transfer-apps", NULL}},
        {204, {"install-helper", "modify-registration", "/var/x.app", "System", NULL}},
        {204, {"install-helper", "refresh", NULL}},
        {204, {"install-helper", "refresh-all", NULL}},
        {204, {"install-helper", "url-scheme", "enable", NULL}},
        {204, {"install-helper", "enable-jit", "com.example.app", NULL}},
        {204, {"install-helper", "install-trollstore", "/tmp/ts.tar", NULL}},
        {204, {"install-helper", "install-ldid", "/tmp/ldid", "1.0", NULL}},
        {204, {"install-helper", "register-user-persistence-helper",
               "com.example.app", NULL}},
        {204, {"install-helper", "check-dev-mode", NULL}},
        {204, {"install-helper", "arm-dev-mode", NULL}},

        // install argument validation.
        {204, {"install-helper", "install", NULL}},
        {204, {"install-helper", "install", "--shell", "/tmp/App.ipa", NULL}},
        {204, {"install-helper", "install", "foo", "/tmp/App.ipa", NULL}},
        {204, {"install-helper", "install", "reboot", "/tmp/App.ipa", NULL}},
        {204, {"install-helper", "install", "reboot", NULL}},
        {204, {"install-helper", "install", "uninstall-trollstore", NULL}},
        {204, {"install-helper", "install", "-force", NULL}},
        {204, {"install-helper", "install", "force", "force", "/tmp/App.ipa", NULL}},
        {204, {"install-helper", "install", "custom", "installd",
               "/tmp/App.ipa", NULL}},
        {204, {"install-helper", "install", "skip-uicache", "skip-uicache",
               "/tmp/App.ipa", NULL}},
        {204, {"install-helper", "install", "../outside.ipa", NULL}},
        {204, {"install-helper", "install", "/a/../b.ipa", NULL}},
        {204, {"install-helper", "install", "/a/../../b.ipa", NULL}},
        {204, {"install-helper", "install", "/a/b.deb", NULL}},
        {204, {"install-helper", "install", "/a/b.plist", NULL}},
        {204, {"install-helper", "install", "/tmp/a\nb.ipa", NULL}},
        {204, {"install-helper", "install", "/tmp/a\rb.ipa", NULL}},
        {204, {"install-helper", "install", "relative/App.ipa", NULL}},

        // extract argument validation.
        {204, {"install-helper", "extract", "com.example.app", NULL}},
        {204, {"install-helper", "extract", "com.example.app",
               "/tmp/out.ipa", "extra", NULL}},
        {204, {"install-helper", "extract", "com.apple.Preferences",
               "/tmp/out.ipa", NULL}},
        {204, {"install-helper", "extract", "../../etc", "/tmp/out.ipa", NULL}},
        {204, {"install-helper", "extract", "-rf", "/tmp/out.ipa", NULL}},
        {204, {"install-helper", "extract", "com.opa334.trollstore",
               "/tmp/out.ipa", NULL}},
        {204, {"install-helper", "extract", "com.example.app", "/tmp/out.txt", NULL}},
        {204, {"install-helper", "extract", "com.example.app", "../out.ipa", NULL}},
        {204, {"install-helper", "extract", "com.example.app", "/tmp/a\nb.ipa", NULL}},

        // Exact argc for simple commands.
        {204, {"install-helper", "version", "extra", NULL}},
        {204, {"install-helper", "selftest", "extra", NULL}},
        {204, {"install-helper", "list-installed", "force", NULL}},
    };

    size_t count = sizeof(cases) / sizeof(cases[0]);
    size_t i;

    for (i = 0; i < count; i++) {
        check_case(&cases[i], i);
    }

    printf("C WCCommandFilter assertions: %d (%d allowed, %d rejected)\n",
           assertionCount, allowedCount, rejectedCount);
    if (failures == 0) {
        printf("C WCCommandFilter suite PASSED\n");
        return 0;
    }

    printf("C WCCommandFilter suite FAILED: %d failure(s)\n", failures);
    return 1;
}

int main(int argc, char *argv[]) {
    if (argc >= 2 && strcmp(argv[1], "--self-test") == 0) {
        return run_builtin_suite();
    }

    if (argc >= 4 && strcmp(argv[1], "--expect") == 0) {
        int expected = atoi(argv[2]);
        int suppliedArgc = argc - 3;
        int filterArgc = suppliedArgc + 1;
        const char **filterArgv = calloc((size_t)filterArgc + 1, sizeof(*filterArgv));
        char error[256] = {0};
        int actual;
        int i;

        if (filterArgv == NULL) {
            fprintf(stderr, "allocation failure\n");
            return 2;
        }

        // The filter treats argv[0] as the executable name and argv[1] as the
        // first subcommand.  Swift supplies only the command arguments.
        filterArgv[0] = "install-helper";
        for (i = 0; i < suppliedArgc; i++) {
            filterArgv[i + 1] = argv[i + 3];
        }

        actual = wc_helper_filter_argv(filterArgc, filterArgv,
                                       error, sizeof(error));
        free(filterArgv);

        if (actual != expected) {
            fprintf(stderr, "expected %d but got %d: %s\n",
                    expected, actual, error);
            return 1;
        }
        printf("PASS expected=%d actual=%d\n", expected, actual);
        return 0;
    }

    fprintf(stderr, "usage: %s --self-test | --expect <code> <argv...>\n", argv[0]);
    return 2;
}
