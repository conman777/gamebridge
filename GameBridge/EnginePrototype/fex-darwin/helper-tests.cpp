// SPDX-License-Identifier: MIT
#include "FEXUnixLib.h"
#include <cerrno>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <initializer_list>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

using NTSTATUS = int32_t;
using unixlib_entry_t = NTSTATUS (*)(void*);
extern "C" const unixlib_entry_t __wine_unix_call_funcs[];
constexpr NTSTATUS OK = 0;
constexpr NTSTATUS UNSUPPORTED = static_cast<int32_t>(0xC00000BBu);
constexpr NTSTATUS INVALID = static_cast<int32_t>(0xC000000Du);
constexpr NTSTATUS ERROR = static_cast<int32_t>(0xC00000E5u);
int checks = 0;
#define CHECK(expr) do { ++checks; if (!(expr)) { \
  fprintf(stderr, "FAIL line %d: %s (errno %d)\n", __LINE__, #expr, errno); exit(1); } } while (0)
NTSTATUS call(FEXUnixLibFunctions fn, void* args = nullptr) {
  return __wine_unix_call_funcs[static_cast<uint32_t>(fn)](args);
}
int descriptorCount() {
  int result = 0;
  for (int fd = 0; fd < 4096; ++fd) if (fcntl(fd, F_GETFD) >= 0) ++result;
  return result;
}
vm_prot_t protection(void* target) {
  mach_vm_address_t address = reinterpret_cast<mach_vm_address_t>(target);
  mach_vm_size_t size = 0;
  vm_region_basic_info_data_64_t info {};
  mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
  mach_port_t object = MACH_PORT_NULL;
  auto result = mach_vm_region(mach_task_self(), &address, &size, VM_REGION_BASIC_INFO_64,
      reinterpret_cast<vm_region_info_t>(&info), &count, &object);
  if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
  CHECK(result == KERN_SUCCESS);
  CHECK(address <= reinterpret_cast<mach_vm_address_t>(target));
  return info.protection;
}

int main() {
  static_assert(offsetof(FEXUnixLib_MapFile, MapSize) == 8);
  static_assert(offsetof(FEXUnixLib_MapFile, Result) == 16);
  static_assert(sizeof(void*) == 8);
  const uint32_t page = static_cast<uint32_t>(sysconf(_SC_PAGESIZE));
  CHECK(page > 0 && page <= 65536);
  const int descriptorsBefore = descriptorCount();

  FEXUnixLib_SetHardwareTSOControlArgs tso {true};
  CHECK(call(FEXUnixLibFunctions::SetHardwareTSOControl, &tso) == UNSUPPORTED);
  tso.Enable = false;
  CHECK(call(FEXUnixLibFunctions::SetHardwareTSOControl, &tso) == UNSUPPORTED);
  FEXUnixLib_SetKernelUnalignedAtomicControl atomic {FEX_UNALIGN_ATOMIC_EMULATE};
  CHECK(call(FEXUnixLibFunctions::SetKernelUnalignedAtomicControl, &atomic) == UNSUPPORTED);
  FEXUnixLib_SetVMAName nameArgs {nullptr, page, "test"};
  CHECK(call(FEXUnixLibFunctions::SetVMAName, &nameArgs) == UNSUPPORTED);
  for (uint32_t i = 0; i < static_cast<uint32_t>(FEXUnixLibFunctions::MAX); ++i)
    CHECK(call(static_cast<FEXUnixLibFunctions>(i)) == INVALID);

  char path[] = "/private/tmp/gamebridge-fex-map-XXXXXX";
  int original = mkstemp(path);
  CHECK(original >= 0);
  CHECK(unlink(path) == 0);
  CHECK(ftruncate(original, page) == 0);
  const char contents[] = "GameBridge Darwin helper lifecycle";
  CHECK(pwrite(original, contents, sizeof(contents), 0) == sizeof(contents));
  int transferred = dup(original);
  CHECK(transferred >= 0);
  FEXUnixLib_MapFile map {transferred, page, reinterpret_cast<void*>(1)};
  CHECK(call(FEXUnixLibFunctions::MapFile, &map) == OK);
  CHECK(map.Result != nullptr && memcmp(map.Result, contents, sizeof(contents)) == 0);
  CHECK(fcntl(transferred, F_GETFD) == -1 && errno == EBADF);
  CHECK(fcntl(original, F_GETFD) >= 0);
  CHECK(protection(map.Result) == VM_PROT_READ);
  for (int advice = 0; advice <= 3; ++advice) {
    FEXUnixLib_Madvise args {map.Result, page, advice, 0};
    CHECK(call(FEXUnixLibFunctions::Madvise, &args) == OK);
  }
  FEXUnixLib_Madvise advice {map.Result, page, 4, 0};
  CHECK(call(FEXUnixLibFunctions::Madvise, &advice) == UNSUPPORTED);
  advice.Advise = 999;
  CHECK(call(FEXUnixLibFunctions::Madvise, &advice) == UNSUPPORTED);
  advice = {static_cast<char*>(map.Result) + 1, page, 0, 0};
  CHECK(call(FEXUnixLibFunctions::Madvise, &advice) == ERROR);
  CHECK(munmap(map.Result, page) == 0);
  for (uint64_t invalidSize : {uint64_t(0), uint64_t(page) + 1}) {
    transferred = dup(original);
    map = {transferred, invalidSize, reinterpret_cast<void*>(1)};
    CHECK(call(FEXUnixLibFunctions::MapFile, &map) == INVALID);
    CHECK(map.Result == nullptr);
    CHECK(fcntl(transferred, F_GETFD) == -1 && errno == EBADF);
  }
  map = {-1, page, reinterpret_cast<void*>(1)};
  CHECK(call(FEXUnixLibFunctions::MapFile, &map) == INVALID && !map.Result);
  int pipes[2];
  CHECK(pipe(pipes) == 0);
  map = {pipes[0], 1, nullptr};
  CHECK(call(FEXUnixLibFunctions::MapFile, &map) == INVALID && !map.Result);
  CHECK(fcntl(pipes[0], F_GETFD) == -1 && errno == EBADF);
  close(pipes[1]);
  close(original);

  char shmName[32];
  snprintf(shmName, sizeof(shmName), "/fex-%d-stats", getpid());
  // Ensure O_EXCL failure leaves the pre-existing object and its data intact.
  int existing = shm_open(shmName, O_CREAT | O_EXCL | O_RDWR, 0600);
  CHECK(existing >= 0);
  CHECK(ftruncate(existing, page) == 0);
  // Confirm the host limitation that motivates maximum-size backing allocation.
  CHECK(ftruncate(existing, page * 2) == -1 && errno == EINVAL);
  void* existingMap = mmap(nullptr, page, PROT_READ | PROT_WRITE, MAP_SHARED, existing, 0);
  CHECK(existingMap != MAP_FAILED);
  *static_cast<uint32_t*>(existingMap) = 0x51525354;
  FEXUnixLib_GetSHMStatsVMA stats {nullptr, page, page * 4};
  CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &stats) == ERROR && !stats.SHMBase);
  CHECK(call(FEXUnixLibFunctions::DeleteSHMStatsFile) == INVALID);
  CHECK(*static_cast<uint32_t*>(existingMap) == 0x51525354);
  CHECK(shm_unlink(shmName) == 0);
  munmap(existingMap, page);
  close(existing);

  for (int cycle = 0; cycle < 12; ++cycle) {
    stats = {nullptr, 0, page * 4};
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &stats) == INVALID);
    stats = {nullptr, page * 5, page * 4};
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &stats) == INVALID);
    stats = {nullptr, page - 1, page * 4};
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &stats) == INVALID);
    stats = {nullptr, page, page * 4 + 1};
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &stats) == INVALID);
    stats = {nullptr, page, page * 4};
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &stats) == OK);
    auto* base = static_cast<char*>(stats.SHMBase);
    CHECK(protection(base) == (VM_PROT_READ | VM_PROT_WRITE));
    CHECK(protection(base + page) == VM_PROT_NONE);
    *reinterpret_cast<uint32_t*>(base) = 0x12345678;
    int peer = shm_open(shmName, O_RDWR, 0);
    CHECK(peer >= 0);
    struct stat info {};
    CHECK(fstat(peer, &info) == 0 && info.st_size == page * 4);
    CHECK((info.st_mode & 0777) == 0600);
    void* peerMap = mmap(nullptr, page * 4, PROT_READ | PROT_WRITE, MAP_SHARED, peer, 0);
    CHECK(peerMap != MAP_FAILED);
    CHECK(*static_cast<uint32_t*>(peerMap) == 0x12345678);
    FEXUnixLib_GetSHMStatsVMA duplicate {nullptr, page, page * 4};
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &duplicate) == INVALID);
    FEXUnixLib_GetSHMStatsVMA foreign {base + page, page * 2, page * 4};
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &foreign) == INVALID);
    foreign = {base, page * 2, page * 3};
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &foreign) == INVALID);
    stats.MapSize = page * 2;
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &stats) == OK);
    CHECK(stats.SHMBase == base && *reinterpret_cast<uint32_t*>(base) == 0x12345678);
    CHECK(protection(base + page) == (VM_PROT_READ | VM_PROT_WRITE));
    CHECK(protection(base + page * 2) == VM_PROT_NONE);
    base[page] = 73;
    CHECK(static_cast<char*>(peerMap)[page] == 73);
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &stats) == OK);
    stats.MapSize = page * 2 + 1;
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &stats) == INVALID);
    stats.MapSize = page;
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &stats) == INVALID);
    stats.MapSize = page * 5;
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &stats) == INVALID);
    CHECK(call(FEXUnixLibFunctions::DeleteSHMStatsFile) == OK);
    CHECK(shm_open(shmName, O_RDONLY, 0) == -1 && errno == ENOENT);
    CHECK(base[page] == 73); // unlink does not unmap the caller's reservation
    stats.MapSize = page * 2;
    CHECK(call(FEXUnixLibFunctions::GetSHMStatsVMA, &stats) == INVALID);
    CHECK(call(FEXUnixLibFunctions::DeleteSHMStatsFile) == INVALID);
    CHECK(munmap(base, page * 4) == 0);
    CHECK(munmap(peerMap, page * 4) == 0);
    close(peer);
  }
  CHECK(descriptorCount() == descriptorsBefore);
  printf("{\"result\":\"passed\",\"checks\":%d,\"architecture\":\"arm64\",\"page_size\":%u,"
         "\"statistics_lifecycles\":12,\"tso_enabled\":false,\"fex_integrated\":false,"
         "\"wine_or_game_launched\":false}\n", checks, page);
}
