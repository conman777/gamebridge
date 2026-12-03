/* x64 fixture: suspend/inspect/resume threads that are busy making syscalls,
 * the way Chromium's stack-sampling profiler does.  A thread caught at a
 * host-code PC on its Windows stack must resume natively, not crash. */
#include <winsock2.h>
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

typedef LONG (NTAPI *yield_fn)(void);
typedef LONG (NTAPI *query_fn)(HANDLE, ULONG, void *, ULONG, ULONG *);

static volatile LONG stop;
static volatile LONG64 calls[4];

static DWORD WINAPI yield_worker(void *arg)
{
    yield_fn yield = (yield_fn)GetProcAddress(GetModuleHandleA("ntdll.dll"), "NtYieldExecution");
    LONG index = (LONG)(ULONG_PTR)arg;
    while (!stop) { yield(); calls[index]++; }
    return 0;
}

static DWORD WINAPI query_worker(void *arg)
{
    query_fn query = (query_fn)GetProcAddress(GetModuleHandleA("ntdll.dll"), "NtQueryInformationThread");
    LONG index = (LONG)(ULONG_PTR)arg;
    BYTE info[64];
    while (!stop) { query(GetCurrentThread(), 0, info, 48, NULL); calls[index]++; }
    return 0;
}

static DWORD WINAPI k32_yield_worker(void *arg)
{
    LONG index = (LONG)(ULONG_PTR)arg;
    while (!stop) { SwitchToThread(); calls[index]++; }
    return 0;
}

static DWORD WINAPI k32_query_worker(void *arg)
{
    LONG index = (LONG)(ULONG_PTR)arg;
    while (!stop) { GetThreadPriority(GetCurrentThread()); calls[index]++; }
    return 0;
}

static DWORD WINAPI unixcall_worker(void *arg)
{
    LONG index = (LONG)(ULONG_PTR)arg;
    char name[256];
    while (!stop) { gethostname(name, sizeof(name)); calls[index]++; }
    return 0;
}

int main(int argc, char **argv)
{
    int iterations = argc > 1 ? atoi(argv[1]) : 200000, i, t, nthreads;
    HANDLE threads[4];
    CONTEXT context;
    LONG64 total = 0;

    WSADATA wsa;
    setvbuf(stdout, NULL, _IONBF, 0);
    WSAStartup(MAKEWORD(2, 2), &wsa);
    {
        /* argv[3]: worker kinds: y/q = x64 ntdll stubs, Y/Q = kernel32 syscalls, H = ws2_32 unix call */
        const char *kinds = argc > 3 ? argv[3] : "yyqq";
        nthreads = (int)strlen(kinds);
        for (t = 0; t < nthreads; t++)
            threads[t] = CreateThread(NULL, 0, kinds[t] == 'y' ? yield_worker : kinds[t] == 'q' ? query_worker : kinds[t] == 'Y' ? k32_yield_worker : kinds[t] == 'H' ? unixcall_worker : k32_query_worker, (void *)(ULONG_PTR)t, 0, NULL);
    }
    if (argc > 2 && !strcmp(argv[2], "nosuspend")) { Sleep(iterations); iterations = 0; }
    for (i = 0; i < iterations; i++)
    {
        for (t = 0; t < nthreads; t++)
        {
            if (SuspendThread(threads[t]) == (DWORD)-1) { printf("SUSPEND_STRESS_FAIL suspend %lu\n", GetLastError()); return 2; }
            memset(&context, 0, sizeof(context));
            context.ContextFlags = CONTEXT_FULL;
            if (!GetThreadContext(threads[t], &context)) { printf("SUSPEND_STRESS_FAIL context %lu\n", GetLastError()); return 3; }
            ResumeThread(threads[t]);
        }
        if (i && !(i % 20000)) printf("SUSPEND_STRESS_PROGRESS %d\n", i);
    }
    stop = 1;
    WaitForMultipleObjects(nthreads, threads, TRUE, 10000);
    for (t = 0; t < nthreads; t++) total += calls[t];
    printf("SUSPEND_STRESS_PASS iterations=%d syscalls=%lld\n", iterations, total);
    return 0;
}
