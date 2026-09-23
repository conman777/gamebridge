#include <errno.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
extern int platform_probe(int exercise);

int main(int argc, char **argv) {
    if (argc != 2) return 64;
    if (!strcmp(argv[1], "--child-baseline")) return platform_probe(0);
    if (!strcmp(argv[1], "--child-exercise")) return platform_probe(1);
    if (strcmp(argv[1], "--baseline") && strcmp(argv[1], "--4k")) return 64;
    char raw_path[PATH_MAX], own_path[PATH_MAX];
    uint32_t path_size = sizeof(raw_path);
    if (_NSGetExecutablePath(raw_path, &path_size) || !realpath(raw_path, own_path)) return 66;
    setbuf(stdout, NULL);
    struct sigaction child_signal = {0};
    child_signal.sa_handler = SIG_DFL;
    sigemptyset(&child_signal.sa_mask);
    if (sigaction(SIGCHLD, &child_signal, NULL)) return 67;
    int four_k = !strcmp(argv[1], "--4k");
    posix_spawnattr_t attr;
    int result = posix_spawnattr_init(&attr);
    if (result) return 65;
    if (four_k) result = posix_spawnattr_set_4k_page_size_np(&attr);
    printf("{\"stage\":\"spawn_attribute\",\"request_4k\":%s,\"result\":%d}\n",
           four_k ? "true" : "false", result);
    if (result) { posix_spawnattr_destroy(&attr); return 1; }
    char *child_args[] = { own_path, four_k ? "--child-exercise" : "--child-baseline", NULL };
    pid_t child = -1;
    result = posix_spawn(&child, own_path, NULL, &attr, child_args, environ);
    posix_spawnattr_destroy(&attr);
    printf("{\"stage\":\"spawn\",\"result\":%d}\n", result);
    if (result) return 2;
    int status = 0;
    for (int i = 0; i < 200; ++i) {
        pid_t waited = waitpid(child, &status, WNOHANG);
        if (waited == child) {
            int code = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
            int sig = WIFSIGNALED(status) ? WTERMSIG(status) : 0;
            printf("{\"stage\":\"child_exit\",\"exit_code\":%d,\"signal\":%d}\n", code, sig);
            return code == 0 && sig == 0 ? 0 : 3;
        }
        if (waited < 0 && errno != EINTR) {
            printf("{\"stage\":\"wait_error\",\"errno\":%d}\n", errno);
            /* Ownership is uncertain after a wait failure; never signal a
             * possibly reused PID. */
            return 5;
        }
        usleep(50000);
    }
    kill(child, SIGKILL);
    while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
    puts("{\"stage\":\"child_timeout_or_wait_error\",\"pass\":false}");
    return 4;
}
