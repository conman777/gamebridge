"""Run one command with bounded, whole-process-group cleanup."""

import os
import signal
import subprocess
import threading
import time
from contextlib import nullcontext
from native_support import signal_handlers


def _kill_process_group(process, grace):
    # A repeated stop must not interrupt escalation and leave a helper behind.
    registration = (signal_handlers(lambda signum, frame: None)
                    if threading.current_thread() is threading.main_thread() else nullcontext())
    with registration:
        # An already-exited foreground server can still be an unreaped zombie.
        process.poll()
        try:
            os.killpg(process.pid, signal.SIGTERM)
        except ProcessLookupError:
            return
        # Give every group member the full window, including nested supervisors.
        if grace:
            time.sleep(grace)
        # Reap our own exited leader. A zombie-only group can yield EPERM when
        # signalled on macOS; reaping makes a disappeared group report ESRCH.
        process.poll()
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass


def _stop_and_collect(process, grace):
    registration = (signal_handlers(lambda signum, frame: None)
                    if threading.current_thread() is threading.main_thread() else nullcontext())
    with registration:
        _kill_process_group(process, grace)
        return process.communicate()


def run_bounded(command, *, timeout, termination_grace=1, **kwargs):
    """Run without a shell; kill the complete child process group on interruption.

    The return value and ``check=True`` behavior match ``subprocess.run``. A
    timeout raises ``subprocess.TimeoutExpired`` after the process group has
    been killed and reaped. ``stdout`` and ``stderr`` may be open log files.
    """
    if kwargs.pop("shell", False):
        raise ValueError("run_bounded does not permit shell execution")
    if "start_new_session" in kwargs:
        raise ValueError("run_bounded owns start_new_session")
    if not 0 <= termination_grace <= 30:
        raise ValueError("termination_grace must be between 0 and 30 seconds")

    check = kwargs.pop("check", False)
    input_data = kwargs.pop("input", None)
    capture_output = kwargs.pop("capture_output", False)
    if input_data is not None:
        if kwargs.get("stdin") is not None:
            raise ValueError("stdin and input arguments may not both be used")
        kwargs["stdin"] = subprocess.PIPE
    if capture_output:
        if kwargs.get("stdout") is not None or kwargs.get("stderr") is not None:
            raise ValueError("stdout and stderr may not be used with capture_output")
        kwargs["stdout"] = subprocess.PIPE
        kwargs["stderr"] = subprocess.PIPE

    process = None
    pending = []
    previous = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM)}
    def interrupted(signum, frame):
        if previous[signum] == signal.SIG_IGN:
            return
        if process is None:
            pending.append(signum)
            return
        handler = previous[signum]
        if callable(handler):
            handler(signum, frame)
        else:
            raise SystemExit(128 + signum)
    try:
        # A signal delivered while Popen returns must not orphan a process that
        # has been created but has not yet been assigned to our local variable.
        registration = (signal_handlers(interrupted)
                        if threading.current_thread() is threading.main_thread() else nullcontext())
        with registration:
            process = subprocess.Popen(command, shell=False, start_new_session=True, **kwargs)
            for signum in pending:
                interrupted(signum, None)
            stdout, stderr = process.communicate(input=input_data, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        if process is not None:
            stdout, stderr = _stop_and_collect(process, termination_grace)
            error.output = stdout
            error.stderr = stderr
        raise
    except BaseException:
        if process is not None:
            _stop_and_collect(process, termination_grace)
        raise

    completed = subprocess.CompletedProcess(command, process.returncode, stdout, stderr)
    if check:
        try:
            completed.check_returncode()
        except subprocess.CalledProcessError:
            # A failed build may exit while its compiler helpers are still alive.
            _kill_process_group(process, termination_grace)
            raise
    return completed
