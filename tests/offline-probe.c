// Run as a child of the restricted Swift test. Use loopback addresses only.
// No DNS name is resolved, and no message, credential or request is sent.
#include <arpa/inet.h>
#include <errno.h>
#include <servers/bootstrap.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static void require_denial(int result, const char *operation) {
    int error = errno;
    if (result == -1 && (error == EPERM || error == EACCES)) return;
    fprintf(stderr, "FAIL  %s returned %d, errno %d\n", operation, result, error);
    exit(1);
}

static void check_ip(int family, int type, struct sockaddr *address) {
    int fd = socket(family, type, 0);
    if (fd < 0) {
        require_denial(fd, "socket");
        return;
    }
    require_denial(bind(fd, address, address->sa_len), "bind");
    require_denial(connect(fd, address, address->sa_len), "connect");
    close(fd);
}

int main(void) {
    struct sockaddr_in v4 = {
        .sin_len = sizeof(v4), .sin_family = AF_INET,
        .sin_addr.s_addr = htonl(INADDR_LOOPBACK), .sin_port = htons(51889)
    };
    struct sockaddr_in6 v6 = {
        .sin6_len = sizeof(v6), .sin6_family = AF_INET6,
        .sin6_addr = IN6ADDR_LOOPBACK_INIT, .sin6_port = htons(51889)
    };
    check_ip(AF_INET, SOCK_STREAM, (struct sockaddr *)&v4);
    check_ip(AF_INET6, SOCK_STREAM, (struct sockaddr *)&v6);
    check_ip(AF_INET, SOCK_DGRAM, (struct sockaddr *)&v4);
    check_ip(AF_INET6, SOCK_DGRAM, (struct sockaddr *)&v6);
    puts("PASS  Child cannot bind or connect on IPv4 or IPv6 TCP or UDP loopback");

    struct sockaddr_un dns = {
        .sun_len = sizeof(dns), .sun_family = AF_UNIX,
        .sun_path = "/private/var/run/mDNSResponder"
    };
    if (access(dns.sun_path, F_OK) == 0) {
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0) return 1;
        require_denial(connect(fd, (struct sockaddr *)&dns, sizeof(dns)), "resolver socket");
        close(fd);
        puts("PASS  Child cannot open the system DNS resolver socket");
    }
    const name_t services[] = {"com.apple.dnssd.service", "com.apple.nsurlsessiond", "com.apple.networkd"};
    for (size_t i = 0; i < sizeof(services) / sizeof(services[0]); i++) {
        mach_port_t service = MACH_PORT_NULL;
        kern_return_t result = bootstrap_look_up(bootstrap_port, services[i], &service);
        if (result != BOOTSTRAP_NOT_PRIVILEGED && result != BOOTSTRAP_UNKNOWN_SERVICE) {
            fprintf(stderr, "FAIL  %s lookup returned %d\n", services[i], result);
            return 1;
        }
    }
    puts("PASS  DNS-SD, background URL session and networkd Mach services unavailable");
    return 0;
}
