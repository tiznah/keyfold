// Supply relative helper paths when the bundled gpg asks to start gpg-agent.
// No environment changes, passphrase handling, keyring selection, or shell.
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static char *adjacent(const char *base, const char *suffix) {
    char *name;
    if (asprintf(&name, "%s/%s", base, suffix) < 0) exit(1);
    return name;
}

int main(int argc, char **argv) {
    char file[PATH_MAX], base[PATH_MAX];
    uint32_t size = sizeof file;
    if (_NSGetExecutablePath(file, &size) != 0 || !realpath(file, base)) return 1;
    char *slash = strrchr(base, '/');
    if (!slash || argc < 1) return 1;
    *slash = 0;
    char **args = calloc((size_t)argc + 6, sizeof *args);
    if (!args) return 1;
    args[0] = adjacent(base, "gpg-agent");
    args[1] = "--pinentry-program";
    args[2] = adjacent(base, "pinentry-mac.app/Contents/MacOS/pinentry-mac");
    args[3] = "--scdaemon-program";
    args[4] = adjacent(base, "scdaemon");
    args[5] = "--no-allow-external-cache";
    for (int i = 1; i < argc; i++) args[i + 5] = argv[i];
    execv(args[0], args);
    perror("Keyfold could not start its local GnuPG agent");
    return 1;
}
