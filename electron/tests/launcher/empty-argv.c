/* spec: electron/tests/launcher/run.py -- starts argv[1] with no arguments at all, not even its name */
#include <unistd.h>

int main(int argc, char **argv, char **envp) {
    char *none[] = {0};
    if (argc == 2) execve(argv[1], none, envp);
    return 99;
}
