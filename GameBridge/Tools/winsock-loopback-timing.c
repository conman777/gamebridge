/* Task-owned UDP echo timing. Only 127.0.0.1, no game memory or external network. */
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <mswsock.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    char *end = NULL;
    long port;
    WSADATA data;
    SOCKET sock = INVALID_SOCKET;
    WSAEVENT event = WSA_INVALID_EVENT;
    struct sockaddr_in addr = {0};
    LARGE_INTEGER frequency, started, finished;
    unsigned errors = 0;
    unsigned iterations = 960, receive_delay_ms = 0;
    LPFN_WSARECVMSG receive_message = NULL;
    int packet_info = argc == 5 && !strcmp(argv[4], "--packet-info");
    int result = 1;
    if (argc != 2 && argc != 4 && !packet_info) return 2;
    port = strtol(argv[1], &end, 10);
    if (!*argv[1] || *end || port < 1024 || port > 65535) return 2;
    if (argc >= 4) {
        long delay = strtol(argv[2], &end, 10);
        if (!*argv[2] || *end || delay < 0 || delay > 100) return 2;
        receive_delay_ms = (unsigned)delay;
        long count = strtol(argv[3], &end, 10);
        if (!*argv[3] || *end || count < 4 || count > 128) return 2;
        iterations = (unsigned)count;
    }
    if (WSAStartup(MAKEWORD(2, 2), &data)) return 3;
    if (!QueryPerformanceFrequency(&frequency) || frequency.QuadPart <= 0) goto cleanup;
    if (!SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST)) goto cleanup;
    sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (sock == INVALID_SOCKET) goto cleanup;
    if (packet_info) {
        GUID function_id = WSAID_WSARECVMSG;
        DWORD returned;
        int enabled = 1;
        if (WSAIoctl(sock, SIO_GET_EXTENSION_FUNCTION_POINTER, &function_id, sizeof(function_id),
                     &receive_message, sizeof(receive_message), &returned, NULL, NULL) ||
            setsockopt(sock, IPPROTO_IP, IP_PKTINFO, (char *)&enabled, sizeof(enabled))) goto cleanup;
    }
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons((u_short)port);
    if (connect(sock, (struct sockaddr *)&addr, sizeof(addr))) goto cleanup;
    event = WSACreateEvent();
    if (event == WSA_INVALID_EVENT || WSAEventSelect(sock, event, FD_READ)) goto cleanup;
    puts("sequence,rtt_ms");
    ULONGLONG deadline = GetTickCount64() + 30000;
    for (unsigned i = 0; i < iterations; ++i) {
        if (GetTickCount64() >= deadline) {
            fputs("probe_total_deadline_exceeded=1\n", stderr);
            result = 5;
            goto cleanup;
        }
        unsigned long payload[2] = {htonl(0x4742544d), htonl(i)};
        int matched = 0;
        QueryPerformanceCounter(&started);
        if (send(sock, (char *)payload, sizeof(payload), 0) != sizeof(payload)) goto cleanup;
        for (;;) {
            QueryPerformanceCounter(&finished);
            double elapsed = (finished.QuadPart-started.QuadPart)*1000.0/frequency.QuadPart;
            if (elapsed >= 500) break;
            DWORD waited = WaitForSingleObject(event, (DWORD)(500-elapsed+0.999));
            WSANETWORKEVENTS events;
            if (waited != WAIT_OBJECT_0) break;
            if (WSAEnumNetworkEvents(sock, event, &events)) goto cleanup;
            if (!(events.lNetworkEvents & FD_READ) || events.iErrorCode[FD_READ_BIT]) break;
            char reply[64];
            if (receive_delay_ms) Sleep(receive_delay_ms);
            int n;
            if (packet_info) {
                char control[256];
                WSABUF buffer = {.len=sizeof(reply), .buf=reply};
                WSAMSG message = {.lpBuffers=&buffer, .dwBufferCount=1,
                                  .Control={.len=sizeof(control), .buf=control}};
                DWORD length = 0;
                int info_count = 0;
                n = receive_message(sock, &message, &length, NULL, NULL) == 0 ? (int)length : SOCKET_ERROR;
                if (n != SOCKET_ERROR) {
                    for (WSACMSGHDR *header = WSA_CMSG_FIRSTHDR(&message); header; header = WSA_CMSG_NXTHDR(&message, header)) {
                        if (header->cmsg_level != IPPROTO_IP || header->cmsg_type != IP_PKTINFO ||
                            header->cmsg_len != WSA_CMSG_LEN(sizeof(IN_PKTINFO))) goto cleanup;
                        IN_PKTINFO *info = (IN_PKTINFO *)WSA_CMSG_DATA(header);
                        if (info->ipi_addr.s_addr != htonl(INADDR_LOOPBACK)) goto cleanup;
                        ++info_count;
                    }
                    if (info_count != 1 || (message.dwFlags & MSG_CTRUNC)) goto cleanup;
                }
            } else n = recv(sock, reply, sizeof(reply), 0);
            QueryPerformanceCounter(&finished);
            if (n == sizeof(payload) && !memcmp(reply, payload, sizeof(payload))) {
                matched = 1;
                printf("%u,%.6f\n", i,
                       (finished.QuadPart-started.QuadPart)*1000.0/frequency.QuadPart);
                break;
            }
            if (n == SOCKET_ERROR && WSAGetLastError() != WSAEWOULDBLOCK) goto cleanup;
            if ((finished.QuadPart-started.QuadPart)*1000.0/frequency.QuadPart >= 500) break;
        }
        if (!matched && ++errors >= 3) break;
        Sleep(16);
    }
    fprintf(stderr, "probe_timeouts=%u\n", errors);
    result = errors ? 4 : 0;
cleanup:
    if (result == 1) fprintf(stderr, "probe_error=%d\n", WSAGetLastError());
    if (sock != INVALID_SOCKET) closesocket(sock);
    if (event != WSA_INVALID_EVENT) WSACloseEvent(event);
    WSACleanup();
    return result;
}
