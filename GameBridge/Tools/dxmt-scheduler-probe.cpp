// Exercise the actual DXMT scheduler with dependency work and a latency-sensitive
// timer thread. Account-free Wine fixture only; no game/API hooks or network I/O.
#include "dxmt_tasks.hpp"
#include <array>
#include <cstdio>
#include <cstdlib>
#include <set>
#include <vector>

struct State {
  std::atomic<unsigned> completed{0}, active{0}, peak{0}, bad_priority{0};
  dxmt::mutex lock;
  std::set<DWORD> worker_ids;
  int expected_priority;
};

struct Job {
  State *state = nullptr;
  Job *dependency = nullptr;
  std::atomic<bool> done{false};
  unsigned iterations = 0;
  unsigned seed = 0;
  uint64_t result = 0;
};

static uint64_t work(unsigned iterations, uint64_t value) {
  for (unsigned i = 0; i < iterations; ++i) {
    value ^= value << 13;
    value ^= value >> 7;
    value ^= value << 17;
  }
  return value;
}

namespace dxmt {
template <> struct task_trait<Job *> {
  Job *run_task(Job *job) {
    if (job->dependency && !job->dependency->done.load(std::memory_order_acquire))
      return job->dependency;
    auto &s = *job->state;
    if (GetThreadPriority(GetCurrentThread()) != s.expected_priority)
      ++s.bad_priority;
    {
      std::lock_guard<dxmt::mutex> lock(s.lock);
      s.worker_ids.insert(GetCurrentThreadId());
    }
    unsigned active = ++s.active;
    unsigned peak = s.peak.load();
    while (active > peak && !s.peak.compare_exchange_weak(peak, active)) {}
    job->result = work(job->iterations, job->seed);
    --s.active;
    return job;
  }
  bool get_done(Job *job) { return job->done.load(std::memory_order_acquire); }
  void set_done(Job *job) {
    job->done.store(true, std::memory_order_release);
    ++job->state->completed;
  }
};
}

int main(int argc, char **argv) {
  if (argc != 4) return 2;
  char *end;
  long limit = strtol(argv[1], &end, 10);
  if (*end || limit < 0 || limit > 128) return 2;
  long priority = strtol(argv[2], &end, 10);
  if (*end || (priority != 0 && priority != 1 && priority != 2 && priority != 15)) return 2;
  long iterations = strtol(argv[3], &end, 10);
  if (*end || iterations < 1 || iterations > 100000000) return 2;
  LARGE_INTEGER frequency, started, finished;
  QueryPerformanceFrequency(&frequency);
  auto milliseconds = [&](LONGLONG delta) { return delta * 1000.0 / frequency.QuadPart; };
  State state;
  state.expected_priority = priority;
  constexpr unsigned count = 256;
  std::array<Job, count> jobs;
  std::vector<double> wake_gaps;
  std::atomic<bool> timer_started{false};
  std::atomic<unsigned> timer_errors{0};
  std::atomic<bool> cancel_timer{false};
  dxmt::thread timer_thread([&] {
    if (!SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST)) {
      ++timer_errors;
      timer_started.store(true);
      return;
    }
    HANDLE timer = CreateWaitableTimerW(nullptr, FALSE, nullptr);
    LARGE_INTEGER due;
    due.QuadPart = -160000;
    if (!timer || !SetWaitableTimer(timer, &due, 16, nullptr, nullptr, FALSE)) {
      ++timer_errors;
      if (timer) CloseHandle(timer);
      timer_started.store(true);
      return;
    }
    LARGE_INTEGER last, now;
    QueryPerformanceCounter(&last);
    timer_started.store(true);
    for (unsigned i = 0; i < 240 && !cancel_timer.load(); ++i) {
      if (WaitForSingleObject(timer, 250) != WAIT_OBJECT_0) { ++timer_errors; break; }
      QueryPerformanceCounter(&now);
      wake_gaps.push_back(milliseconds(now.QuadPart-last.QuadPart));
      last = now;
    }
    CancelWaitableTimer(timer);
    CloseHandle(timer);
  });
  while (!timer_started.load()) Sleep(1);
  QueryPerformanceCounter(&started);
  bool deadline_exceeded = false;
  {
    dxmt::task_scheduler<Job *> scheduler({static_cast<uint32_t>(limit), static_cast<int>(priority)});
    // Submit dependants first, then their prerequisites, so continuation scheduling
    // is exercised even with a single worker. Work outputs remain deterministic.
    for (unsigned i = 0; i < count; ++i) {
      jobs[i].state = &state;
      jobs[i].seed = i + 1;
      jobs[i].iterations = iterations;
      if (i < count / 2) jobs[i].dependency = &jobs[i + count / 2];
    }
    for (unsigned i = 0; i < count; ++i) {
      scheduler.submit(&jobs[i]);
      if (i >= count / 2) Sleep(1); // Give busy workers time to trigger pool growth.
    }
    const ULONGLONG deadline = GetTickCount64() + 20000;
    while (state.completed.load() != count) {
      if (GetTickCount64() >= deadline) { deadline_exceeded = true; break; }
      Sleep(1);
    }
    QueryPerformanceCounter(&finished);
  }
  cancel_timer.store(true);
  timer_thread.join();
  unsigned bad_output = 0;
  for (const auto &job : jobs)
    if (!job.done.load() || job.result != work(job.iterations, job.seed)) ++bad_output;
  std::sort(wake_gaps.begin(), wake_gaps.end());
  double p99 = wake_gaps.empty() ? 0 : wake_gaps[std::min(wake_gaps.size()-1, size_t(wake_gaps.size()*0.99))];
  double max = wake_gaps.empty() ? 0 : wake_gaps.back();
  unsigned over32 = std::count_if(wake_gaps.begin(), wake_gaps.end(), [](double x) { return x > 32; });
  bool pass = state.completed == count && !bad_output && !state.bad_priority && !timer_errors && !deadline_exceeded
              && (limit == 0 || state.worker_ids.size() <= static_cast<size_t>(limit));
  printf("{\"pass\":%s,\"requested_workers\":%ld,\"worker_priority\":%ld,\"iterations_per_job\":%ld,"
         "\"jobs_completed\":%u,\"worker_count\":%zu,\"peak_active\":%u,\"bad_output\":%u,"
         "\"bad_priority\":%u,\"work_wall_ms\":%.3f,\"wake_samples\":%zu,"
         "\"wake_gap_p99_ms\":%.3f,\"wake_gap_max_ms\":%.3f,\"wake_gaps_over32ms\":%u,"
         "\"timer_errors\":%u,\"deadline_exceeded\":%s}\n",
         pass ? "true" : "false", limit, priority, iterations, state.completed.load(), state.worker_ids.size(),
         state.peak.load(), bad_output, state.bad_priority.load(), milliseconds(finished.QuadPart-started.QuadPart),
         wake_gaps.size(), p99, max, over32, timer_errors.load(), deadline_exceeded ? "true" : "false");
  return pass ? 0 : 1;
}
