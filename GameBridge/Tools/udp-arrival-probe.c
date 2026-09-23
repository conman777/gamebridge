/* Validate macOS UDP socket arrival timestamps using only our own loopback data. */
#include <arpa/inet.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

int main(int argc, char **argv) {
    int monotonic = argc == 2 && !strcmp(argv[1], "--monotonic");
    if (argc > 2 || (argc == 2 && !monotonic)) return 2;
    int rx = socket(AF_INET, SOCK_DGRAM, 0), tx = socket(AF_INET, SOCK_DGRAM, 0), one = 1;
    struct sockaddr_in addr = {.sin_len = sizeof(addr), .sin_family = AF_INET,
                               .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t addrlen = sizeof(addr);
    struct timeval timeout = {.tv_sec = 1};
    mach_timebase_info_data_t scale;
    unsigned delays[] = {0, 5, 20, 80};
    int passed = 1;
    if (rx < 0 || tx < 0 || bind(rx, (struct sockaddr *)&addr, sizeof(addr)) ||
        getsockname(rx, (struct sockaddr *)&addr, &addrlen) ||
        setsockopt(rx, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) ||
        setsockopt(rx, SOL_SOCKET, monotonic ? SO_TIMESTAMP_MONOTONIC : SO_TIMESTAMP, &one, sizeof(one)) ||
        mach_timebase_info(&scale)) {
        perror("timestamp fixture setup");
        return 1;
    }
    printf("{\"clock\":\"%s\",\"samples\":[", monotonic ? "mach" : "wall");
    for (unsigned i = 0; i < sizeof(delays)/sizeof(delays[0]); ++i) {
        uint64_t payload = 0x4742544d00000000ULL + i, received = 0, arrival = 0;
        union { struct cmsghdr alignment; char bytes[512]; } control;
        struct iovec iov = {.iov_base = &received, .iov_len = sizeof(received)};
        struct msghdr message = {.msg_iov = &iov, .msg_iovlen = 1,
                                 .msg_control = control.bytes, .msg_controllen = sizeof(control)};
        if (sendto(tx, &payload, sizeof(payload), 0, (struct sockaddr *)&addr, sizeof(addr)) != sizeof(payload)) {
            perror("loopback send"); return 1;
        }
        if (delays[i]) usleep(delays[i] * 1000);
        ssize_t count = recvmsg(rx, &message, 0);
        uint64_t received_at = mach_absolute_time();
        struct timeval wall_now, wall_arrival = {0};
        gettimeofday(&wall_now, NULL);
        for (struct cmsghdr *header = CMSG_FIRSTHDR(&message); header; header = CMSG_NXTHDR(&message, header)) {
            if (header->cmsg_level == SOL_SOCKET && header->cmsg_type == SCM_TIMESTAMP_MONOTONIC &&
                header->cmsg_len >= CMSG_LEN(sizeof(arrival)))
                memcpy(&arrival, CMSG_DATA(header), sizeof(arrival));
            if (header->cmsg_level == SOL_SOCKET && header->cmsg_type == SCM_TIMESTAMP &&
                header->cmsg_len >= CMSG_LEN(sizeof(wall_arrival)))
                memcpy(&wall_arrival, CMSG_DATA(header), sizeof(wall_arrival));
        }
        double queued_ms = arrival && received_at >= arrival ?
            (double)(received_at - arrival) * scale.numer / scale.denom / 1000000.0 : -1;
        if (!monotonic)
            queued_ms = wall_arrival.tv_sec ? (wall_now.tv_sec - wall_arrival.tv_sec) * 1000.0 +
                (wall_now.tv_usec - wall_arrival.tv_usec) / 1000.0 : -1;
        int good = count == sizeof(payload) && received == payload && !(message.msg_flags & MSG_CTRUNC) &&
                   queued_ms >= 0 && queued_ms >= (double)delays[i] - 2.0 && queued_ms < delays[i] + 30.0;
        if (!good) passed = 0;
        printf("%s{\"deliberate_delay_ms\":%u,\"socket_queue_ms\":%.3f,\"pass\":%s}",
               i ? "," : "", delays[i], queued_ms, good ? "true" : "false");
    }
    close(rx); close(tx);
    printf("],\"pass\":%s}\n", passed ? "true" : "false");
    return passed ? 0 : 1;
}
