#include "IsletCore.h"
#include <arpa/inet.h>
#include <libproc.h>
#include <stdlib.h>
#include <unistd.h>

int32_t ISFreePort(void) {
    // 让系统分配临时端口。关闭探测套接字后仍可能发生竞争，启动后再验证归属。
    const int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct sockaddr_in addr = {
        .sin_len = sizeof(addr), .sin_family = AF_INET,
        .sin_addr.s_addr = htonl(INADDR_LOOPBACK)
    };
    socklen_t len = sizeof(addr);
    const bool ok = bind(fd, (struct sockaddr *)&addr, len) == 0 &&
                    getsockname(fd, (struct sockaddr *)&addr, &len) == 0;
    close(fd);
    return ok ? ntohs(addr.sin_port) : -1;
}

static bool isListener(int32_t pid, int fd, int32_t port) {
    struct socket_fdinfo info = {0};
    if (proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, &info, sizeof(info)) != sizeof(info))
        return false;
    if (info.psi.soi_family != AF_INET || info.psi.soi_kind != SOCKINFO_TCP) return false;
    const struct tcp_sockinfo *tcp = &info.psi.soi_proto.pri_tcp;
    return tcp->tcpsi_state == TSI_S_LISTEN &&
           tcp->tcpsi_ini.insi_laddr.ina_46.i46a_addr4.s_addr == htonl(INADDR_LOOPBACK) &&
           ntohs((uint16_t)tcp->tcpsi_ini.insi_lport) == port;
}

bool ISOwnsListener(int32_t pid, int32_t port) {
    if (pid <= 0 || port <= 0 || port > 65535) return false;
    const int size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (size <= 0 || size > 4 * 1024 * 1024) return false;
    // 两次查询之间子进程可能继续打开文件。预留空间，若仍未就绪交给 Swift 超时重试。
    const int capacity = size + 16 * sizeof(struct proc_fdinfo);
    struct proc_fdinfo *fds = malloc(capacity);
    if (!fds) return false;
    const int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, capacity);
    bool found = false;
    for (int i = 0; i < bytes / (int)sizeof(*fds); ++i) {
        if (fds[i].proc_fdtype == PROX_FDTYPE_SOCKET && isListener(pid, fds[i].proc_fd, port)) {
            found = true;
            break;
        }
    }
    free(fds);
    return found;
}
