// A single, user-authorized session. No daemon, persistent DNS settings,
// user-supplied commands, profiles or credentials cross this boundary.
#include <SystemConfiguration/SystemConfiguration.h>
#include <errno.h>
#include <fcntl.h>
#include <net/if.h>
#include <net/if_utun.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/kern_control.h>
#include <sys/socket.h>
#include <sys/sys_domain.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

static int run(char *const args[]) {
    char *const env[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C", NULL};
    pid_t pid;
    if (posix_spawn(&pid, args[0], NULL, NULL, args, env) != 0) return -1;
    int status;
    while (waitpid(pid, &status, 0) < 0) if (errno != EINTR) return -1;
    return WIFEXITED(status) && !WEXITSTATUS(status) ? 0 : -1;
}

static int open_tun(char name[IFNAMSIZ]) {
    int fd = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
    if (fd < 0 || fcntl(fd, F_SETFD, FD_CLOEXEC) < 0) return -1;
    struct ctl_info info = {0};
    strlcpy(info.ctl_name, UTUN_CONTROL_NAME, sizeof(info.ctl_name));
    if (ioctl(fd, CTLIOCGINFO, &info) < 0) return -1;
    // Unit zero lets Darwin allocate a free interface atomically.
    struct sockaddr_ctl addr = {
        .sc_len = sizeof(addr), .sc_family = AF_SYSTEM,
        .ss_sysaddr = AF_SYS_CONTROL, .sc_id = info.ctl_id, .sc_unit = 0
    };
    socklen_t len = IFNAMSIZ;
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0 ||
        getsockopt(fd, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, name, &len) < 0 ||
        strncmp(name, "utun", 4) != 0 || !if_nametoindex(name)) return -1;
    if (run((char *[]){"/sbin/ifconfig", name, "inet", "198.18.0.1", "198.18.0.1",
                       "netmask", "255.254.0.0", "mtu", "1500", "up", NULL}) ||
        run((char *[]){"/sbin/ifconfig", name, "inet6", "fd00::1", "prefixlen", "126", "alias", NULL})) return -1;
    return fd;
}

static int send_fd(int peer, int fd) {
    union { struct cmsghdr align; char buf[CMSG_SPACE(sizeof(int))]; } control = {0};
    struct iovec io = {.iov_base = "F", .iov_len = 1};
    struct msghdr msg = {.msg_iov = &io, .msg_iovlen = 1,
                         .msg_control = control.buf, .msg_controllen = sizeof(control.buf)};
    struct cmsghdr *c = CMSG_FIRSTHDR(&msg);
    c->cmsg_level = SOL_SOCKET;
    c->cmsg_type = SCM_RIGHTS;
    c->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(c), &fd, sizeof(fd));
    return sendmsg(peer, &msg, 0) == 1 ? 0 : -1;
}

static int attach_routes(char *name) {
    // More-specific routes (LAN, loopback and existing split routes) win.
    // All routes are interface routes and disappear with this utun. Never
    // replace an existing route or delete a route by destination on cleanup.
    // Match sing-tun's Darwin subranges. Leave 0/8 and 00::/8 (including
    // the default-route lookup destinations) outside our capture.
    char *prefixes[] = {"1.0.0.0/8", "2.0.0.0/7", "4.0.0.0/6", "8.0.0.0/5",
                        "16.0.0.0/4", "32.0.0.0/3", "64.0.0.0/2", "128.0.0.0/1",
                        "100::/8", "200::/7", "400::/6", "800::/5",
                        "1000::/4", "2000::/3", "4000::/2", "8000::/1"};
    for (size_t i = 0; i < sizeof(prefixes) / sizeof(*prefixes); ++i) {
        char *family = strchr(prefixes[i], ':') ? "-inet6" : "-inet";
        if (run((char *[]){"/sbin/route", "-n", "add", family, "-net",
                           prefixes[i], "-interface", name, NULL})) return -1;
    }
    return 0;
}

// A supplemental resolver scoped to this dynamic-store session disappears
// even on a crash. The actual resolver selection happens inside sing-box.
static SCDynamicStoreRef add_dns(void) {
    SCDynamicStoreRef store = SCDynamicStoreCreate(NULL, CFSTR("XDial"), NULL, NULL);
    if (!store) return NULL;
    const void *address[] = { CFSTR("198.18.0.2") }, *match[] = { CFSTR("") };
    CFArrayRef servers = CFArrayCreate(NULL, address, 1, &kCFTypeArrayCallBacks);
    CFArrayRef domains = CFArrayCreate(NULL, match, 1, &kCFTypeArrayCallBacks);
    int priority = 1;
    CFNumberRef order = CFNumberCreate(NULL, kCFNumberIntType, &priority);
    const void *keys[] = {kSCPropNetDNSServerAddresses, kSCPropNetDNSSupplementalMatchDomains, kSCPropNetDNSSearchOrder};
    const void *values[] = {servers, domains, order};
    CFDictionaryRef dns = CFDictionaryCreate(NULL, keys, values, 3, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    Boolean ok = SCDynamicStoreAddTemporaryValue(store, CFSTR("State:/Network/Service/XDialSession/DNS"), dns);
    CFRelease(servers); CFRelease(domains); CFRelease(order); CFRelease(dns);
    if (!ok) { CFRelease(store); return NULL; }
    return store;
}

int main(int argc, char **argv) {
    if (argc != 3 || geteuid() != 0) return 2;
    signal(SIGPIPE, SIG_IGN);
    alarm(120);
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    if (strlcpy(addr.sun_path, argv[1], sizeof(addr.sun_path)) >= sizeof(addr.sun_path)) return 3;
    addr.sun_len = SUN_LEN(&addr);
    int peer = socket(AF_UNIX, SOCK_STREAM, 0);
    if (peer < 0 || fcntl(peer, F_SETFD, FD_CLOEXEC) < 0 ||
        connect(peer, (struct sockaddr *)&addr, addr.sun_len) < 0) return 4;
    pid_t pid = 0;
    socklen_t len = sizeof(pid);
    if (getsockopt(peer, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) < 0 ||
        pid <= 1 || pid != strtol(argv[2], NULL, 10)) return 5;
    char name[IFNAMSIZ] = {0};
    int fd = open_tun(name);
    if (fd < 0 || send_fd(peer, fd)) return 6;
    // First route only the internal DNS peer. Wait for the host to prove that
    // packets cross the real utun in both directions before capturing traffic.
    char request;
    if (read(peer, &request, 1) != 1 || request != 'P') return 7;
    if (run((char *[]){"/sbin/route", "-n", "add", "-inet", "-host", "198.18.0.2",
                       "-interface", name, NULL}) || write(peer, "P", 1) != 1) return 7;
    if (read(peer, &request, 1) != 1 || request != 'A') return 8;
    alarm(15);
    if (attach_routes(name) || write(peer, "A", 1) != 1) return 8;
    // The original OS resolver stays active until TCP and UDP work with the
    // new routes. Never persist a DNS server on a network service.
    if (read(peer, &request, 1) != 1 || request != 'D') return 9;
    SCDynamicStoreRef store = add_dns();
    if (!store || write(peer, "D", 1) != 1) return 9;
    alarm(0);
    // EOF also covers a crash or forced exit of the menu-bar app.
    while (read(peer, &request, 1) < 0 && errno == EINTR) {}
    CFRelease(store);
    close(fd);
    close(peer);
    return 0;
}
