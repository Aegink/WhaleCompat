//
//  WCCommandFilter.h
//  WhaleCompat
//
//  Compile-time/host-testable argv allowlist for the install-helper wrapper.
//
//  This header is intentionally C-only (no Foundation/Objective-C) so it can be
//  included directly by WCInstallHelperExtra.m and compiled with the system
//  cc/clang on Linux for table-driven security tests.
//
//  All values returned by wc_helper_filter_argv() are suggested process exit
//  codes.  Zero means allow; WC_COMMAND_FILTER_REJECTED (204) means reject.
//

#ifndef WC_COMMAND_FILTER_H
#define WC_COMMAND_FILTER_H

#include <stddef.h>
#include <string.h>

#define WC_COMMAND_FILTER_REJECTED 204
#define WC_COMMAND_FILTER_MAX_PATH_LENGTH 1024
#define WC_COMMAND_FILTER_MAX_BUNDLE_ID_LENGTH 255

#ifdef __cplusplus
extern "C" {
#endif

// Commands intentionally blocked by the WhaleCompat wrapper.  The pinned
// TrollStore 2.1.1 RootHelper also implements these official branches:
//
//   uninstall, uninstall-path, refresh, refresh-all, url-scheme, reboot,
//   enable-jit, modify-registration, transfer-apps, install-trollstore,
//   uninstall-trollstore, install-ldid, install-persistence-helper,
//   uninstall-persistence-helper, register-user-persistence-helper,
//   check-dev-mode, arm-dev-mode
//
// The wrapper has no default fallthrough to trollstore_root_main().  In
// particular, uninstall/uninstall-path and persistence-helper commands are
// blocked because they can delete application/shared containers or change the
// persistence installation.
static inline int wc_helper_filter_reject(char *errbuf, size_t errlen,
                                         const char *reason) {
    if (errbuf != NULL && errlen > 0) {
        errbuf[0] = '\0';
        if (reason != NULL) {
            strncpy(errbuf, reason, errlen - 1);
            errbuf[errlen - 1] = '\0';
        }
    }
    return WC_COMMAND_FILTER_REJECTED;
}

static inline int wc_helper_filter_is_ascii_alnum(char c) {
    return (c >= 'a' && c <= 'z') ||
           (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9');
}

static inline int wc_helper_filter_bundle_has_prefix(const char *bundleId,
                                                      const char *prefix) {
    size_t i = 0;
    if (bundleId == NULL || prefix == NULL) return 0;
    for (; prefix[i] != '\0'; ++i) {
        char a = bundleId[i];
        char b = prefix[i];
        if (a >= 'A' && a <= 'Z') a = (char)(a + ('a' - 'A'));
        if (b >= 'A' && b <= 'Z') b = (char)(b + ('a' - 'A'));
        if (a == '\0' || a != b) return 0;
    }
    return 1;
}

static inline int wc_helper_filter_is_valid_bundle_id(const char *bundleId) {
    size_t length;
    size_t i;

    if (bundleId == NULL) return 0;
    length = strlen(bundleId);
    if (length == 0 || length > WC_COMMAND_FILTER_MAX_BUNDLE_ID_LENGTH) return 0;

    // The first character must be alphanumeric.  This also rejects '-', '.',
    // '/', and path-like values such as "/etc" or "../../etc".
    if (!wc_helper_filter_is_ascii_alnum(bundleId[0])) return 0;

    for (i = 0; i < length; ++i) {
        char c = bundleId[i];
        if (!wc_helper_filter_is_ascii_alnum(c) && c != '.' && c != '-') {
            return 0;
        }
    }

    // Reject consecutive dots, including ".." path traversal segments.
    if (strstr(bundleId, "..") != NULL) return 0;

    // Protect Apple/system and TrollStore-owned identifiers.
    if (wc_helper_filter_bundle_has_prefix(bundleId, "com.apple.")) return 0;
    if (wc_helper_filter_bundle_has_prefix(bundleId, "com.opa334.trollstore")) {
        return 0;
    }

    return 1;
}

static inline int wc_helper_filter_path_has_unsafe_component(const char *path) {
    const char *p = path;

    if (path == NULL) return 1;

    while (*p != '\0') {
        const char *slash = strchr(p, '/');
        size_t componentLength = slash != NULL ? (size_t)(slash - p) : strlen(p);

        // Exact ".." segment and any component beginning with ".." (for
        // example "..hidden") are rejected.  The latter is a conservative
        // hidden-escape rule even though ordinary files may use that prefix.
        if (componentLength == 2 && p[0] == '.' && p[1] == '.') return 1;
        if (componentLength >= 2 && p[0] == '.' && p[1] == '.') return 1;

        if (slash == NULL) break;
        p = slash + 1;
    }

    return 0;
}

static inline int wc_helper_filter_is_valid_ipa_path(const char *path) {
    size_t length;
    size_t i;

    if (path == NULL) return 0;
    length = strlen(path);
    if (length == 0 || length >= WC_COMMAND_FILTER_MAX_PATH_LENGTH) return 0;

    // AppPaths produces absolute sandbox/application-support paths.  Require
    // an absolute path so relative traversal and cwd-dependent writes cannot
    // reach arbitrary locations.
    if (path[0] != '/') return 0;

    // Exact lower-case .ipa suffix.
    if (length < 5 || strcmp(path + length - 4, ".ipa") != 0) return 0;

    // Reject NUL (already impossible for a C string), newline/CR and other
    // C0 control characters, plus DEL, to prevent log/argument injection.
    for (i = 0; i < length; ++i) {
        unsigned char c = (unsigned char)path[i];
        if (c < 0x20 || c == 0x7f) return 0;
    }

    if (wc_helper_filter_path_has_unsafe_component(path)) return 0;

    // The final positional argument must never be interpreted as an option.
    if (path[0] == '-') return 0;

    return 1;
}

static inline int wc_helper_filter_is_install_option(const char *token) {
    return token != NULL &&
           (strcmp(token, "force") == 0 ||
            strcmp(token, "installd") == 0 ||
            strcmp(token, "custom") == 0 ||
            strcmp(token, "skip-uicache") == 0);
}

// Validate the complete process argv.
//
// argv[0] is the executable name and is not security-sensitive.  The command
// is argv[1].  Returns 0 when allowed and WC_COMMAND_FILTER_REJECTED (204)
// otherwise.  On rejection, errbuf receives a fixed ASCII reason without
// copying untrusted argv content.
static inline int wc_helper_filter_argv(int argc,
                                         const char *const *argv,
                                         char *errbuf,
                                         size_t errlen) {
    const char *command;

    if (errbuf != NULL && errlen > 0) errbuf[0] = '\0';

    if (argc <= 0 || argv == NULL || argv[0] == NULL) {
        return wc_helper_filter_reject(errbuf, errlen,
                                      "missing helper argv");
    }
    if (argc < 2 || argv[1] == NULL) {
        return wc_helper_filter_reject(errbuf, errlen,
                                      "missing helper subcommand");
    }

    command = argv[1];

    if (strcmp(command, "version") == 0) {
        if (argc != 2) {
            return wc_helper_filter_reject(errbuf, errlen,
                                          "version accepts no arguments");
        }
        return 0;
    }

    if (strcmp(command, "selftest") == 0) {
        if (argc != 2) {
            return wc_helper_filter_reject(errbuf, errlen,
                                          "selftest accepts no arguments");
        }
        return 0;
    }

    if (strcmp(command, "list-installed") == 0) {
        if (argc != 2) {
            return wc_helper_filter_reject(errbuf, errlen,
                                          "list-installed accepts no arguments");
        }
        return 0;
    }

    if (strcmp(command, "extract") == 0) {
        const char *bundleId;
        const char *outputPath;

        if (argc != 4) {
            return wc_helper_filter_reject(errbuf, errlen,
                                          "extract requires bundleId and absolute .ipa output path");
        }

        bundleId = argv[2];
        outputPath = argv[3];

        if (!wc_helper_filter_is_valid_bundle_id(bundleId)) {
            return wc_helper_filter_reject(errbuf, errlen,
                                          "invalid extract bundle identifier");
        }
        if (!wc_helper_filter_is_valid_ipa_path(outputPath)) {
            return wc_helper_filter_reject(errbuf, errlen,
                                          "invalid extract output path");
        }
        return 0;
    }

    if (strcmp(command, "install") == 0) {
        const char *ipaPath;
        int i;
        int seenForce = 0;
        int seenInstalld = 0;
        int seenCustom = 0;
        int seenSkipUICache = 0;
        int methodCount = 0;

        // The actual App constructor emits at most:
        // install [force] [custom|installd] [skip-uicache] <path>
        // The wider upper bound leaves room for a documented future token
        // while still rejecting every unknown/duplicate option below.
        if (argc < 3 || argc > 7) {
            return wc_helper_filter_reject(errbuf, errlen,
                                          "invalid install argument count");
        }

        ipaPath = argv[argc - 1];
        if (!wc_helper_filter_is_valid_ipa_path(ipaPath)) {
            return wc_helper_filter_reject(errbuf, errlen,
                                          "install requires an absolute .ipa path as its final argument");
        }

        // argv[1] is "install"; every token before the final IPA path is an
        // option.
        for (i = 2; i < argc - 1; ++i) {
            const char *token = argv[i];

            if (token == NULL) {
                return wc_helper_filter_reject(errbuf, errlen,
                                              "invalid install option");
            }

            if (strcmp(token, "force") == 0) {
                if (seenForce) {
                    return wc_helper_filter_reject(errbuf, errlen,
                                                  "duplicate force option");
                }
                seenForce = 1;
            } else if (strcmp(token, "installd") == 0) {
                if (seenInstalld) {
                    return wc_helper_filter_reject(errbuf, errlen,
                                                  "duplicate installd option");
                }
                seenInstalld = 1;
                methodCount++;
            } else if (strcmp(token, "custom") == 0) {
                if (seenCustom) {
                    return wc_helper_filter_reject(errbuf, errlen,
                                                  "duplicate custom option");
                }
                seenCustom = 1;
                methodCount++;
            } else if (strcmp(token, "skip-uicache") == 0) {
                if (seenSkipUICache) {
                    return wc_helper_filter_reject(errbuf, errlen,
                                                  "duplicate skip-uicache option");
                }
                seenSkipUICache = 1;
            } else {
                return wc_helper_filter_reject(errbuf, errlen,
                                              "unknown or disallowed install option");
            }
        }

        if (methodCount > 1) {
            return wc_helper_filter_reject(errbuf, errlen,
                                          "install accepts only one installation method");
        }

        return 0;
    }

    // Explicitly blocked official commands include, but are not limited to:
    // uninstall, uninstall-path, install-persistence-helper,
    // uninstall-persistence-helper, uninstall-trollstore, reboot,
    // transfer-apps, modify-registration, refresh, refresh-all,
    // url-scheme, enable-jit, install-trollstore, install-ldid,
    // register-user-persistence-helper, check-dev-mode and arm-dev-mode.
    return wc_helper_filter_reject(
        errbuf,
        errlen,
        "unsupported or disallowed helper command (allowlist only)"
    );
}

#ifdef __cplusplus
}
#endif

#endif // WC_COMMAND_FILTER_H
