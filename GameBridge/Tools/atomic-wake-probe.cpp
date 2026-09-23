// Compare the renderer toolchain's atomic wait with process-local address wakes.
// No Steam, game, graphics, network or persistent state is accessed.
#include "util_atomic_wait.hpp"
#include "util_cpu_fence.hpp"
#include <algorithm>
#include <array>
#include <cstdio>
#include <cstring>
#include <thread>
#include <vector>

static LONGLONG ticks() { LARGE_INTEGER t; QueryPerformanceCounter(&t); return t.QuadPart; }

template <bool Native>
static bool run(unsigned delay, unsigned waiters, unsigned repetitions, double scale) {
  std::vector<double> samples;
  unsigned errors = 0;
  for (unsigned repeat = 0; repeat < repetitions; ++repeat) {
    std::atomic<uint64_t> value{0};
    std::atomic<unsigned> ready{0};
    std::array<LONGLONG, 4> received{};
    std::vector<std::thread> threads;
    uint64_t payload = 0;
    for (unsigned i = 0; i < waiters; ++i) threads.emplace_back([&, i] {
      ready.fetch_add(1);
      if constexpr (Native) dxmt::atomic_wait(value, uint64_t(0), std::memory_order_acquire);
      else value.wait(0, std::memory_order_acquire);
      received[i] = ticks();
      if (value.load(std::memory_order_acquire) != 1 || payload != 0x123456789abcdef0ull)
        received[i] = 0;
    });
    while (ready.load() != waiters) SwitchToThread();
    Sleep(delay);
    // A notification with an unchanged value must not allow the wait to return.
    if constexpr (Native) dxmt::atomic_notify_all(value); else value.notify_all();
    Sleep(1);
    payload = 0x123456789abcdef0ull;
    const auto sent = ticks();
    value.store(1, std::memory_order_release);
    if constexpr (Native) {
      if (waiters == 1) dxmt::atomic_notify_one(value); else dxmt::atomic_notify_all(value);
    } else {
      if (waiters == 1) value.notify_one(); else value.notify_all();
    }
    for (auto &t : threads) t.join();
    for (unsigned i = 0; i < waiters; ++i) {
      if (received[i] < sent) ++errors;
      else samples.push_back((received[i] - sent) * scale);
    }
  }
  if (samples.empty()) return false;
  std::sort(samples.begin(), samples.end());
  printf("{\"kind\":\"wake\",\"mode\":\"%s\",\"delay_ms\":%u,\"waiters\":%u,\"n\":%zu,\"errors\":%u,\"p50_ms\":%.6f,\"p99_ms\":%.6f,\"max_ms\":%.6f}\n",
         Native ? "address" : "standard", delay, waiters, samples.size(), errors,
         samples[samples.size()/2], samples[(samples.size()-1)*99/100], samples.back());
  return errors == 0;
}

template <typename T>
static bool handoff() {
  std::atomic<T> flag{0};
  uint64_t payload = 0;
  unsigned errors = 0;
  constexpr unsigned count = 4096;
  std::thread consumer([&] {
    for (unsigned i = 1; i <= count; ++i) {
      dxmt::atomic_wait(flag, T(0), std::memory_order_acquire);
      if (payload != i) ++errors;
      flag.store(T(0), std::memory_order_release);
      dxmt::atomic_notify_one(flag);
    }
  });
  for (unsigned i = 1; i <= count; ++i) {
    dxmt::atomic_wait(flag, T(1), std::memory_order_acquire);
    payload = i;
    flag.store(T(1), std::memory_order_release);
    dxmt::atomic_notify_one(flag);
  }
  consumer.join();
  printf("{\"kind\":\"handoff\",\"bytes\":%zu,\"rounds\":%u,\"errors\":%u}\n", sizeof(T), count, errors);
  return !errors;
}

static bool fence_check() {
  dxmt::CpuFence fence;
  std::array<bool, 4> passed{};
  std::vector<std::thread> waiters;
  for (unsigned i = 0; i < passed.size(); ++i) waiters.emplace_back([&, i] {
    fence.wait((i + 1) * 1000);
    passed[i] = fence.signaledValue() >= (i + 1) * 1000;
  });
  for (unsigned i = 1; i <= 4000; ++i) {
    fence.signal(i);
    fence.signal(i - 1); // Out-of-order/duplicate completion must not regress the fence.
  }
  for (auto &t : waiters) t.join();
  const bool pass = std::all_of(passed.begin(), passed.end(), [](bool x) { return x; }) && fence.signaledValue() == 4000;
  printf("{\"kind\":\"cpu_fence\",\"signals\":8000,\"waiters\":4,\"pass\":%s}\n", pass ? "true" : "false");
  return pass;
}

int main(int argc, char **argv) {
  if (argc == 2 && !strcmp(argv[1], "--correctness")) {
    bool pass = handoff<bool>() & handoff<uint16_t>() & handoff<uint32_t>() & handoff<uint64_t>();
    pass &= fence_check();
    printf("{\"pass\":%s}\n", pass ? "true" : "false");
    return pass ? 0 : 1;
  }
  if (argc != 1) return 2;
  LARGE_INTEGER frequency; QueryPerformanceFrequency(&frequency);
  const double scale = 1000.0 / frequency.QuadPart;
  bool pass = true;
  // Include short rendering waits and longer pipeline-compilation/idle waits.
  for (unsigned delay : {2u, 16u, 50u, 100u, 160u}) {
    pass &= run<false>(delay, 1, 12, scale);
    pass &= run<true>(delay, 1, 12, scale);
  }
  pass &= run<false>(50, 4, 12, scale);
  pass &= run<true>(50, 4, 12, scale);
  std::atomic<bool> already_ready{true};
  dxmt::atomic_wait(already_ready, false, std::memory_order_acquire);
  printf("{\"pass\":%s}\n", pass ? "true" : "false");
  return pass ? 0 : 1;
}
