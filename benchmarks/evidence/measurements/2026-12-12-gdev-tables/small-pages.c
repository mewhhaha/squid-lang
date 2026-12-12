// Linux-only control for the process-local page-size experiment.
#include <stdio.h>
#include <sys/prctl.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (prctl(PR_SET_THP_DISABLE, 1UL, 0UL, 0UL, 0UL)) {
        perror("prctl");
        return 1;
    }
    execv(COMPILER, argv);
    perror("execv");
    return 1;
}
