#include "CGuardian.h"

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <util.h>

pid_t guardian_spawn_in_terminal(const char *path, char *const argv[], char *const envp[], const char *directory,
                                 const struct winsize *size, int *master) {
    struct winsize window = *size;
    int descriptor = -1;
    pid_t pid = forkpty(&descriptor, NULL, NULL, &window);
    if (pid < 0) return -1;
    if (pid == 0) {
        // Las señales ignoradas o frenadas de quien abre pasan por el exec: el programa arranca con las de siempre.
        struct sigaction action;
        memset(&action, 0, sizeof action);
        action.sa_handler = SIG_DFL;
        sigemptyset(&action.sa_mask);
        for (int number = 1; number < NSIG; number++) {
            if (number != SIGKILL && number != SIGSTOP) sigaction(number, &action, NULL);
        }
        sigset_t none;
        sigemptyset(&none);
        sigprocmask(SIG_SETMASK, &none, NULL);
        if (directory) (void)chdir(directory);
        execve(path, argv, envp);
        _exit(127);
    }
    fcntl(descriptor, F_SETFD, FD_CLOEXEC);
    *master = descriptor;
    return pid;
}

int guardian_spawn_detached(const char *path, char *const argv[], char *const envp[], int listener, pid_t *pid) {
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t actions;
    int error = posix_spawnattr_init(&attributes);
    if (error) return error;
    error = posix_spawn_file_actions_init(&actions);
    if (error) {
        posix_spawnattr_destroy(&attributes);
        return error;
    }
    sigset_t all, none;
    sigfillset(&all);
    sigemptyset(&none);
    posix_spawnattr_setsigdefault(&attributes, &all);
    posix_spawnattr_setsigmask(&attributes, &none);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK);
    // macOS no la documenta, pero la usan los depuradores y los navegadores. Si un día no está, los permisos
    // quedan a nombre de quien lo abre, que en macOS 27 también alcanza.
    int (*disclaim)(posix_spawnattr_t *, int) = (int (*)(posix_spawnattr_t *, int))dlsym(RTLD_DEFAULT, "responsibility_spawnattrs_setdisclaim");
    if (disclaim) disclaim(&attributes, 1);
    for (int standard = 0; standard < 3; standard++) {
        posix_spawn_file_actions_addopen(&actions, standard, "/dev/null", O_RDWR, 0);
    }
    if (listener < 0) {}
    else if (listener == 3) posix_spawn_file_actions_addinherit_np(&actions, 3);
    else posix_spawn_file_actions_adddup2(&actions, listener, 3);
    error = posix_spawn(pid, path, &actions, &attributes, argv, envp);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    return error;
}

ssize_t guardian_send_with_descriptor(int socket, const void *data, size_t length, int fd) {
    struct iovec part = {.iov_base = (void *)data, .iov_len = length};
    union {
        struct cmsghdr header;
        char space[CMSG_SPACE(sizeof(int))];
    } control;
    memset(&control, 0, sizeof control);
    struct msghdr message = {.msg_iov = &part, .msg_iovlen = 1, .msg_control = control.space, .msg_controllen = sizeof control.space};
    struct cmsghdr *header = CMSG_FIRSTHDR(&message);
    header->cmsg_level = SOL_SOCKET;
    header->cmsg_type = SCM_RIGHTS;
    header->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(header), &fd, sizeof fd);
    ssize_t sent;
    do sent = sendmsg(socket, &message, 0);
    while (sent < 0 && errno == EINTR);
    return sent;
}

ssize_t guardian_receive_with_descriptor(int socket, void *data, size_t length, int *fd) {
    struct iovec part = {.iov_base = data, .iov_len = length};
    union {
        struct cmsghdr header;
        char space[CMSG_SPACE(sizeof(int))];
    } control;
    memset(&control, 0, sizeof control);
    struct msghdr message = {.msg_iov = &part, .msg_iovlen = 1, .msg_control = control.space, .msg_controllen = sizeof control.space};
    *fd = -1;
    ssize_t received;
    do received = recvmsg(socket, &message, 0);
    while (received < 0 && errno == EINTR);
    if (received < 0) return -1;
    for (struct cmsghdr *header = CMSG_FIRSTHDR(&message); header; header = CMSG_NXTHDR(&message, header)) {
        if (header->cmsg_level != SOL_SOCKET || header->cmsg_type != SCM_RIGHTS || header->cmsg_len < CMSG_LEN(sizeof(int))) continue;
        memcpy(fd, CMSG_DATA(header), sizeof *fd);
        fcntl(*fd, F_SETFD, FD_CLOEXEC);
    }
    return received;
}

int guardian_peer_token(int socket, audit_token_t *token) {
    socklen_t length = sizeof *token;
    return getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, token, &length);
}
