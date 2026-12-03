#!/usr/bin/env python3
"""Compile the TCP enumeration handler from a Wine sock.c against scripted socket states."""
import pathlib
import subprocess
import sys
import tempfile


HARNESS = r"""
#include <assert.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

enum { WS_SOCK_STREAM = 1, WS_AF_INET = 2, WS_AF_INET6 = 3, ESTABLISHED = 4, CLOSED = 5 };
enum { STATUS_BUFFER_TOO_SMALL = 1 };
typedef int MIB_TCP_STATE;
typedef size_t data_size_t;

struct object_ops { int unused; };
static const struct object_ops sock_ops;
struct object { const struct object_ops *ops; };
struct process { unsigned int id; };
struct address {
    struct { struct { unsigned int WS_s_addr; } sin_addr; unsigned short sin_port; } in;
    struct { char sin6_addr[16]; unsigned int sin6_scope_id; unsigned short sin6_port; } in6;
};
struct sock {
    struct object object;
    int type, family, fd, peer_addr_len;
    struct address addr, peer_addr;
};
union tcp_connection {
    struct { int family, state; unsigned int owner; } common;
    struct {
        int family, state;
        unsigned int owner, local_addr, remote_addr;
        unsigned short local_port, remote_port;
    } ipv4;
    struct {
        int family, state;
        unsigned int owner;
        char local_addr[16], remote_addr[16];
        unsigned int local_scope_id, remote_scope_id;
        unsigned short local_port, remote_port;
    } ipv6;
};
struct request { MIB_TCP_STATE state_filter; };
struct reply { unsigned int count; };
#define DECL_HANDLER(name) static void name(const struct request *req, struct reply *reply)

static unsigned int pass;
static int states[2][2];
static size_t max_reply_size, payload_size;
static void *payload;
static int error;

static MIB_TCP_STATE get_tcp_socket_state(int socket) { return states[pass][socket]; }
static int get_unix_fd(int fd) { return fd; }
static size_t get_reply_max_size(void) { return max_reply_size; }
static void set_error(int status) { error = status; }
static void *mem_alloc(size_t size) { void *p = malloc(size); assert(p); return p; }
static void set_reply_data_ptr(void *data, size_t size) {
    assert(size <= max_reply_size);
    payload = data;
    payload_size = size;
}

/* One handle changes state between enumeration passes while remaining open. */
static void enum_handles_of_type(const struct object_ops *ops,
                                int (*callback)(struct process *, struct object *, void *), void *info) {
    struct process owner = { .id = 7 };
    assert(pass < 2);
    for (int fd = 0; fd < 2; fd++) {
        struct sock socket = { .object.ops = ops, .type = WS_SOCK_STREAM, .family = WS_AF_INET, .fd = fd };
        if (callback(&owner, &socket.object, info)) break;
    }
    pass++;
}
"""

CHECKS = r"""
static void verify(unsigned int before, unsigned int after, unsigned int limit,
                   unsigned int count, int expected_error, unsigned int rows) {
    const struct request request = { .state_filter = ESTABLISHED };
    struct reply reply = {0};
    for (int fd = 0; fd < 2; fd++) {
        states[0][fd] = (unsigned int)fd < before ? ESTABLISHED : CLOSED;
        states[1][fd] = (unsigned int)fd < after ? ESTABLISHED : CLOSED;
    }
    pass = 0;
    error = 0;
    payload = NULL;
    payload_size = 0;
    max_reply_size = limit * sizeof(union tcp_connection);
    get_tcp_connections(&request, &reply);
    assert(reply.count == count);
    assert(error == expected_error);
    assert(payload_size == rows * sizeof(union tcp_connection));
    if (rows) {
        assert(((union tcp_connection *)payload)->common.owner == 7);
        assert(((union tcp_connection *)payload)->common.state == ESTABLISHED);
    }
    free(payload);
}

int main(void) {
    verify(1, 2, 1, 2, STATUS_BUFFER_TOO_SMALL, 0); /* growth */
    verify(2, 1, 2, 1, 0, 1); /* shrink */
    verify(1, 0, 1, 0, 0, 0); /* all sockets leave the filter */
    verify(2, 2, 0, 2, STATUS_BUFFER_TOO_SMALL, 0); /* NSI count query */
    verify(2, 2, 2, 2, 0, 2); /* complete reply */
    return 0;
}
"""


def main():
    source = pathlib.Path(sys.argv[1]).read_text()
    start = source.index("struct enum_tcp_connection_info\n")
    end = source.index("struct enum_udp_endpoint_info\n", start)
    with tempfile.TemporaryDirectory(prefix="gamebridge-tcp-test-") as directory:
        c_file = pathlib.Path(directory) / "tcp.c"
        executable = pathlib.Path(directory) / "tcp-tests"
        c_file.write_text(HARNESS + source[start:end] + CHECKS)
        subprocess.run(
            ["/usr/bin/clang", "-arch", "arm64", "-fsanitize=address", "-Wall", "-Wextra",
             "-Werror", str(c_file), "-o", str(executable)],
            check=True,
        )
        subprocess.run([str(executable)], check=True)
    print("TCP enumeration passed all five cases under AddressSanitizer.")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: test-wineserver-tcp-enumeration.py /path/to/wine/server/sock.c")
    main()
