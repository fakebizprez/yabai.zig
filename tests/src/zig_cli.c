/* CLI golden-fixture tests (headless-safe daemon invocations).
 *
 * The daemon binary under test is the freshly built ../bin/yabai-zig (repo
 * root bin/ relative to the tests/ working directory). Only invocations
 * that exit without a display server or a running daemon are pinned:
 * --help/-h (stdout), --version/-v (stdout, shape only), and bare -m
 * (client-side usage error on stderr, captured via 2>&1). Message
 * commands that reach the socket (-m <args>) are daemon-state dependent
 * and are deliberately NOT pinned here.
 *
 * --version is shape-checked (yabai-zig-vMajor.Minor.Patch, an optional
 * +commit[-dirty] suffix, newline) instead of byte-compared so version bumps
 * and new commits do not break the suite. The
 * tests/data/version.txt golden is a record-time reference only; the
 * suite asserts it is well-formed, never that live output equals it.
 * A binary built from a git checkout must carry the commit suffix, so an
 * installed build can be matched to the source it came from.
 *
 * Bump procedure: after a version change, re-run ./bin/yabai-zig --help and
 * --version headless and overwrite tests/data/help.txt,
 * tests/data/version.txt, and
 * tests/data/m_no_args.txt if the usage text changed.
 */

#define CLI_OUT_MAX 8192

static char cli_bin_path[256];
static char cli_data_dir[256];

static bool cli_paths_init(void)
{
    static bool done = false;
    static bool ok = false;
    if (done) return ok;
    done = true;

    static const char *roots[] = { "..", "../.." };
    int i = 0;
    for (i = 0; i < array_count(roots); ++i) {
        snprintf(cli_bin_path, sizeof(cli_bin_path), "%s/bin/yabai-zig", roots[i]);
        FILE *probe = fopen(cli_bin_path, "rb");
        if (probe) {
            fclose(probe);
            snprintf(cli_data_dir, sizeof(cli_data_dir), "%s/tests/data", roots[i]);
            ok = true;
            return ok;
        }
    }

    cli_bin_path[0] = '\0';
    cli_data_dir[0] = '\0';
    return ok;
}

struct cli_output
{
    char bytes[CLI_OUT_MAX];
    int length;
    int exited_zero;
};

static bool cli_run(const char *args, struct cli_output *out)
{
    char cmd[512];
    snprintf(cmd, sizeof(cmd), "%s %s", cli_bin_path, args);

    FILE *pipe = popen(cmd, "r");
    if (!pipe) return false;

    out->length = 0;
    size_t n = fread(out->bytes, 1, sizeof(out->bytes) - 1, pipe);
    out->length = (int) n;
    out->bytes[n] = '\0';
    out->exited_zero = pclose(pipe) == 0;

    /* A full buffer with more output pending would silently truncate. */
    return n < sizeof(out->bytes) - 1;
}

static bool cli_read_golden(const char *name, struct cli_output *out)
{
    char path[512];
    snprintf(path, sizeof(path), "%s/%s", cli_data_dir, name);

    FILE *file = fopen(path, "rb");
    if (!file) return false;

    size_t n = fread(out->bytes, 1, sizeof(out->bytes) - 1, file);
    fclose(file);

    out->length = (int) n;
    out->bytes[n] = '\0';
    return n < sizeof(out->bytes) - 1;
}

/* Shape check for "yabai-zig-v<major>.<minor>.<patch>[+<commit>[-dirty]]\n":
 * components must be non-negative decimal integers, the optional commit is 7
 * to 40 lowercase hex digits, and there are no extra trailing bytes.
 * has_commit (may be NULL) reports whether the commit suffix is present. */
static bool cli_version_shape_ok(const char *s, int n, bool *has_commit)
{
    int major = 0;
    int minor = 0;
    int patch = 0;
    int consumed = 0;
    bool commit = false;

    if (has_commit) *has_commit = false;
    if (n <= 0) return false;
    if (sscanf(s, "yabai-zig-v%d.%d.%d%n", &major, &minor, &patch, &consumed) != 3) return false;
    if (major < 0 || minor < 0 || patch < 0) return false;

    const char *p = s + consumed;
    if (*p == '+') {
        int digits = 0;
        for (++p; (*p >= '0' && *p <= '9') || (*p >= 'a' && *p <= 'f'); ++p) ++digits;
        if (digits < 7 || digits > 40) return false;
        if (strncmp(p, "-dirty", 6) == 0) p += 6;
        commit = true;
    }

    if (p != s + n - 1 || p[0] != '\n' || p[1] != '\0') return false;
    if (has_commit) *has_commit = commit;
    return true;
}

TEST_FUNC(zig_cli_help_golden,
{
    TEST_CHECK(cli_paths_init(), true);

    struct cli_output live = {0};
    struct cli_output alias = {0};
    struct cli_output golden = {0};

    TEST_CHECK(cli_run("--help", &live), true);
    TEST_CHECK(live.exited_zero, 1);
    TEST_CHECK(cli_run("-h", &alias), true);
    TEST_CHECK(alias.exited_zero, 1);
    TEST_CHECK(cli_read_golden("help.txt", &golden), true);

    TEST_CHECK(live.length, golden.length);
    TEST_CHECK(alias.length, golden.length);
    if (live.length == golden.length) {
        TEST_CHECK(memcmp(live.bytes, golden.bytes, (size_t) golden.length), 0);
    }
    if (alias.length == golden.length) {
        TEST_CHECK(memcmp(alias.bytes, golden.bytes, (size_t) golden.length), 0);
    }
})

static const char *cli_help_domains[] = {
    "config", "display", "space", "window", "query", "rule", "signal",
};

TEST_FUNC(zig_cli_help_domains,
{
    TEST_CHECK(cli_paths_init(), true);

    struct cli_output golden = {0};
    TEST_CHECK(cli_read_golden("help.txt", &golden), true);

    int i = 0;
    for (i = 0; i < array_count(cli_help_domains); ++i) {
        char args[64];
        struct cli_output live = {0};
        snprintf(args, sizeof(args), "--help %s", cli_help_domains[i]);

        TEST_CHECK(cli_run(args, &live), true);
        TEST_CHECK(live.exited_zero, 1);
        TEST_CHECK(live.length, golden.length);
        if (live.length == golden.length) {
            TEST_CHECK(memcmp(live.bytes, golden.bytes, (size_t) golden.length), 0);
        }
    }
})

TEST_FUNC(zig_cli_version_shape,
{
    TEST_CHECK(cli_paths_init(), true);

    struct cli_output live = {0};
    struct cli_output alias = {0};
    struct cli_output golden = {0};
    bool live_commit = false;
    bool alias_commit = false;

    TEST_CHECK(cli_run("--version", &live), true);
    TEST_CHECK(live.exited_zero, 1);
    TEST_CHECK(cli_version_shape_ok(live.bytes, live.length, &live_commit), true);

    TEST_CHECK(cli_run("-v", &alias), true);
    TEST_CHECK(alias.exited_zero, 1);
    TEST_CHECK(cli_version_shape_ok(alias.bytes, alias.length, &alias_commit), true);
    TEST_CHECK(strcmp(live.bytes, alias.bytes) == 0, true);

    /* Built from a git checkout, the binary must say which commit it is. */
    char git_path[512];
    snprintf(git_path, sizeof(git_path), "%s/../../.git", cli_data_dir);
    if (access(git_path, F_OK) == 0) {
        TEST_CHECK(live_commit, true);
        TEST_CHECK(alias_commit, true);
    }

    /* The version golden is a record-time reference: it must itself be
     * well-formed, but live output is never byte-compared against it. */
    TEST_CHECK(cli_read_golden("version.txt", &golden), true);
    TEST_CHECK(cli_version_shape_ok(golden.bytes, golden.length, NULL), true);
})

/* Kept at file scope: the commas in an initializer would split TEST_FUNC's arguments. */
static const struct { const char *text; bool ok; bool commit; } cli_version_cases[] = {
    { "yabai-zig-v7.1.25\n",                                                  true,  false },
    { "yabai-zig-v7.1.25+f9d0154\n",                                          true,  true  },
    { "yabai-zig-v7.1.25+f9d0154-dirty\n",                                    true,  true  },
    { "yabai-zig-v7.1.25+f9d01540123456789abcdef0123456789abcdef0\n",         true,  true  },
    { "yabai-zig-v7.1\n",                                                     false, false },
    { "yabai-zig-v7.1.25",                                                    false, false },
    { "yabai-zig-v7.1.25+\n",                                                 false, false },
    { "yabai-zig-v7.1.25+f9d015\n",                                           false, false },
    { "yabai-zig-v7.1.25+F9D0154\n",                                          false, false },
    { "yabai-zig-v7.1.25+f9d0154-dirt\n",                                     false, false },
    { "yabai-zig-v7.1.25+f9d0154-dirty-dirty\n",                              false, false },
    { "yabai-zig-v7.1.25+f9d01540123456789abcdef0123456789abcdef01\n",        false, false },
    { "yabai-zig-v7.1.25 f9d0154\n",                                          false, false },
    { "yabai-zig-v7.1.25+f9d0154\n\n",                                        false, false },
};

TEST_FUNC(zig_cli_version_shape_cases,
{
    for (int i = 0; i < array_count(cli_version_cases); ++i) {
        bool commit = true;
        TEST_CHECK(cli_version_shape_ok(cli_version_cases[i].text, (int) strlen(cli_version_cases[i].text), &commit), cli_version_cases[i].ok);
        TEST_CHECK(commit, cli_version_cases[i].commit);
    }
})

TEST_FUNC(zig_cli_message_no_args,
{
    TEST_CHECK(cli_paths_init(), true);

    struct cli_output live = {0};
    struct cli_output alias = {0};
    struct cli_output golden = {0};

    /* Bare -m fails client-side before touching the socket, so the
     * usage error is deterministic with or without a running daemon. */
    TEST_CHECK(cli_run("-m 2>&1", &live), true);
    TEST_CHECK(live.exited_zero, 0);
    TEST_CHECK(cli_run("--message 2>&1", &alias), true);
    TEST_CHECK(alias.exited_zero, 0);
    TEST_CHECK(cli_read_golden("m_no_args.txt", &golden), true);

    TEST_CHECK(live.length, golden.length);
    TEST_CHECK(alias.length, golden.length);
    if (live.length == golden.length) {
        TEST_CHECK(memcmp(live.bytes, golden.bytes, (size_t) golden.length), 0);
    }
    if (alias.length == golden.length) {
        TEST_CHECK(memcmp(alias.bytes, golden.bytes, (size_t) golden.length), 0);
    }
})
