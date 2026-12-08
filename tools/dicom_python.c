/* Launch the app's private Python runtime without a system Python installation. */
#include <dlfcn.h>
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    char executable[PATH_MAX], resolved[PATH_MAX], library[PATH_MAX];
    uint32_t size = sizeof executable;
    if (_NSGetExecutablePath(executable, &size) || !realpath(executable, resolved)) return 1;
    const char *root = dirname(resolved);
    if (snprintf(library, sizeof library, "%s/Python", root) >= sizeof library) return 1;
    setenv("PYTHONHOME", root, 1);
    setenv("PYTHONNOUSERSITE", "1", 1);
    setenv("PYTHONDONTWRITEBYTECODE", "1", 1);
    unsetenv("PYTHONPATH");
    void *python = dlopen(library, RTLD_NOW | RTLD_GLOBAL);
    if (!python) {
        fprintf(stderr, "%s\n", dlerror());
        return 1;
    }
    int (*run)(int, char **) = dlsym(python, "Py_BytesMain");
    return run ? run(argc, argv) : 1;
}
