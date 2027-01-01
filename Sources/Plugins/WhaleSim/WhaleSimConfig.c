#include "WhaleSimConfig.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

static char* read_file(const char* path) {
    FILE* f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (n < 0) { fclose(f); return NULL; }
    char* buf = (char*)malloc((size_t)n + 1);
    if (!buf) { fclose(f); return NULL; }
    size_t rd = fread(buf, 1, (size_t)n, f);
    buf[rd] = 0;
    fclose(f);
    return buf;
}

static const char* after_key(const char* xml, const char* key) {
    if (!xml || !key) return NULL;
    size_t kn = strlen(key);
    (void)kn;
    char pat[256];
    int n = snprintf(pat, sizeof(pat), "<key>%s</key>", key);
    if (n <= 0 || (size_t)n >= sizeof(pat)) return NULL;
    const char* p = strstr(xml, pat);
    return p ? p + (size_t)n : NULL;
}

static void skip_ws(const char** p) {
    while (**p && isspace((unsigned char)**p)) (*p)++;
}

static int parse_bool_value(const char* p) {
    return p && strncmp(p, "<true/>", 7) == 0;
}

static int parse_string_value(const char* p, char* out, size_t outn) {
    if (!p || !out || outn == 0) return -1;
    const char* a = strstr(p, "<string>");
    if (!a) return -1;
    a += 8;
    const char* b = strstr(a, "</string>");
    if (!b || (size_t)(b - a) >= outn) return -1;
    memcpy(out, a, (size_t)(b - a));
    out[b - a] = 0;
    return 0;
}

static int parse_int_value(const char* p, int* out) {
    if (!p || !out) return -1;
    const char* a = strstr(p, "<integer>");
    if (!a) return -1;
    a += 9;
    *out = (int)strtol(a, NULL, 10);
    return 0;
}

int WhaleSimConfigParseXML(const char* xml, WhaleSimConfig* out) {
    if (!out) return -1;
    memset(out, 0, sizeof(*out));
    if (!xml) return -1;

    const char* p = after_key(xml, "Enabled");
    if (p) { skip_ws(&p); out->enabled = parse_bool_value(p); }

    p = after_key(xml, "Version");
    if (p) parse_string_value(p, out->version, sizeof(out->version));

    p = after_key(xml, "Build");
    if (p) parse_string_value(p, out->build, sizeof(out->build));

    p = after_key(xml, "Model");
    if (p) parse_string_value(p, out->model, sizeof(out->model));

    p = after_key(xml, "DeviceName");
    if (p) parse_string_value(p, out->device_name, sizeof(out->device_name));

    p = after_key(xml, "Idiom");
    if (p) {
        int v = 0;
        if (parse_int_value(p, &v) == 0) { out->idiom = v; out->has_idiom = 1; }
    }
    return 0;
}

int WhaleSimConfigParseFile(const char* path, WhaleSimConfig* out) {
    char* xml = read_file(path);
    if (!xml) return -1;
    int rc = WhaleSimConfigParseXML(xml, out);
    free(xml);
    return rc;
}
