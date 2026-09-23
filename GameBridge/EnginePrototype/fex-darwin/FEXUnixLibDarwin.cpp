// SPDX-License-Identifier: MIT
// Experimental Darwin adapter for the pinned FEX UnixLib ABI. See README.md.
#include "FEXUnixLib.h"
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <fcntl.h>
#include <mutex>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#if !defined(__APPLE__) || !defined(__aarch64__)
#error This prototype must be built natively for arm64 Darwin.
#endif

using NTSTATUS = int32_t;
using unixlib_entry_t = NTSTATUS (*)(void*);
constexpr NTSTATUS STATUS_SUCCESS = 0;
constexpr NTSTATUS STATUS_NOT_SUPPORTED = static_cast<int32_t>(0xC00000BBu);
constexpr NTSTATUS STATUS_INTERNAL_ERROR = static_cast<int32_t>(0xC00000E5u);
constexpr NTSTATUS STATUS_INVALID_PARAMETER = static_cast<int32_t>(0xC000000Du);

namespace {
// One statistics reservation per process, matching upstream's process-wide name.
// State prevents MAP_FIXED from replacing arbitrary caller-provided addresses.
struct StatsState {
  void* base = nullptr;
  uint32_t current = 0;
  uint32_t maximum = 0;
  int fd = -1;
  bool linked = false;
};
StatsState stats;
std::mutex statsLock;

void statsName(char (&name)[32]) {
  snprintf(name, sizeof(name), "/fex-%d-stats", getpid());
}

NTSTATUS hardwareTSO(void* args) {
  if (!args) return STATUS_INVALID_PARAMETER;
  // Deliberately unsupported until signing/provisioning and restoration are
  // validated in the loader. Merely resolving the Darwin symbol is insufficient.
  return STATUS_NOT_SUPPORTED;
}

NTSTATUS unalignedAtomic(void* args) {
  return args ? STATUS_NOT_SUPPORTED : STATUS_INVALID_PARAMETER;
}

NTSTATUS advise(void* raw) {
  if (!raw) return STATUS_INVALID_PARAMETER;
  const auto& args = *static_cast<FEXUnixLib_Madvise*>(raw);
  if (!args.Addr || !args.Size) return STATUS_INVALID_PARAMETER;
  int native;
  // Input values belong to Linux, regardless of this host's constants. In
  // particular Linux MADV_DONTNEED's zero-fill semantics are not Darwin's.
  switch (args.Advise) {
    case 0: native = MADV_NORMAL; break;
    case 1: native = MADV_RANDOM; break;
    case 2: native = MADV_SEQUENTIAL; break;
    case 3: native = MADV_WILLNEED; break;
    default: return STATUS_NOT_SUPPORTED;
  }
  return madvise(const_cast<void*>(args.Addr), args.Size, native) == 0
    ? STATUS_SUCCESS : STATUS_INTERNAL_ERROR;
}

NTSTATUS nameVMA(void* args) {
  return args ? STATUS_NOT_SUPPORTED : STATUS_INVALID_PARAMETER;
}

NTSTATUS statsVMA(void* raw) {
  if (!raw) return STATUS_INVALID_PARAMETER;
  auto& args = *static_cast<FEXUnixLib_GetSHMStatsVMA*>(raw);
  if (!args.MapSize || args.MapSize > args.MaxSize) return STATUS_INVALID_PARAMETER;
  const long page = sysconf(_SC_PAGESIZE);
  if (page <= 0) return STATUS_INTERNAL_ERROR;
  if (args.MapSize % page || args.MaxSize % page) return STATUS_INVALID_PARAMETER;
  std::lock_guard guard(statsLock);
  if (args.SHMBase) {
    if (args.SHMBase != stats.base || !stats.linked || stats.fd < 0 ||
        args.MaxSize != stats.maximum || args.MapSize < stats.current)
      return STATUS_INVALID_PARAMETER;
    if (args.MapSize == stats.current) return STATUS_SUCCESS;
    // Darwin POSIX SHM cannot be resized after its initial ftruncate. The
    // object was sized to maximum once; only the readable/writable prefix grows.
    void* mapped = mmap(stats.base, args.MapSize, PROT_READ | PROT_WRITE,
                        MAP_SHARED | MAP_FIXED, stats.fd, 0);
    if (mapped == MAP_FAILED) return STATUS_INTERNAL_ERROR;
    stats.current = args.MapSize;
    return STATUS_SUCCESS;
  }
  if (stats.base || stats.fd >= 0 || stats.linked) return STATUS_INVALID_PARAMETER;
  char name[32];
  statsName(name);
  // Never truncate/unlink an existing object that this adapter did not create.
  int fd = shm_open(name, O_CREAT | O_EXCL | O_RDWR, 0600);
  if (fd < 0) return STATUS_INTERNAL_ERROR;
  if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || ftruncate(fd, args.MaxSize) < 0) {
    close(fd);
    shm_unlink(name);
    return STATUS_INTERNAL_ERROR;
  }
  void* base = mmap(nullptr, args.MaxSize, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
  if (base == MAP_FAILED) {
    close(fd);
    shm_unlink(name);
    return STATUS_INTERNAL_ERROR;
  }
  if (mmap(base, args.MapSize, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, fd, 0) == MAP_FAILED) {
    munmap(base, args.MaxSize);
    close(fd);
    shm_unlink(name);
    return STATUS_INTERNAL_ERROR;
  }
  stats = {base, args.MapSize, args.MaxSize, fd, true};
  args.SHMBase = base;
  return STATUS_SUCCESS;
}

NTSTATUS deleteStats(void*) {
  std::lock_guard guard(statsLock);
  if (!stats.linked) return STATUS_INVALID_PARAMETER;
  char name[32];
  statsName(name);
  if (shm_unlink(name) != 0) return STATUS_INTERNAL_ERROR;
  close(stats.fd);
  // The caller retains/unmaps the reservation, matching the upstream contract.
  stats = {};
  return STATUS_SUCCESS;
}

NTSTATUS mapFile(void* raw) {
  if (!raw) return STATUS_INVALID_PARAMETER;
  auto& args = *static_cast<FEXUnixLib_MapFile*>(raw);
  args.Result = nullptr;
  if (args.FD < 0) return STATUS_INVALID_PARAMETER;
  // Ownership of the duplicated descriptor transfers even on argument failure.
  struct stat info {};
  if (!args.MapSize || fstat(args.FD, &info) != 0 || !S_ISREG(info.st_mode) ||
      info.st_size < 0 || args.MapSize > static_cast<uint64_t>(info.st_size)) {
    close(args.FD);
    return STATUS_INVALID_PARAMETER;
  }
  void* mapped = mmap(nullptr, args.MapSize, PROT_READ, MAP_SHARED, args.FD, 0);
  close(args.FD);
  if (mapped == MAP_FAILED) return STATUS_INTERNAL_ERROR;
  args.Result = mapped;
  return STATUS_SUCCESS;
}
} // namespace

extern "C" const unixlib_entry_t __wine_unix_call_funcs[] = {
  hardwareTSO, unalignedAtomic, advise, nameVMA, statsVMA, deleteStats, mapFile,
};
static_assert(sizeof(__wine_unix_call_funcs) / sizeof(__wine_unix_call_funcs[0]) ==
              static_cast<uint32_t>(FEXUnixLibFunctions::MAX));
