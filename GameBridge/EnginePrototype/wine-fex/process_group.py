"""Run one command with bounded, whole-process-group cleanup."""

import os
import signal
import subprocess


def _kill_process_group(process):
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


def run_bounded(command, *, timeout, **kwargs):
    """Run without a shell; kill the complete child process group on interruption.

    The return value and ``check=True`` behavior match ``subprocess.run``. A
    timeout raises ``subprocess.TimeoutExpired`` after the process group has
    been killed and reaped. ``stdout`` and ``stderr`` may be open log files.
    """
    if kwargs.pop("shell", False):
        raise ValueError("run_bounded does not permit shell execution")
    if "start_new_session" in kwargs:
        raise ValueError("run_bounded owns start_new_session")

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

    process = subprocess.Popen(command, shell=False, start_new_session=True, **kwargs)
    try:
        stdout, stderr = process.communicate(input=input_data, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        _kill_process_group(process)
        stdout, stderr = process.communicate()
        error.output = stdout
        error.stderr = stderr
        raise
    except KeyboardInterrupt:
        _kill_process_group(process)
        process.communicate()
        raise

    completed = subprocess.CompletedProcess(command, process.returncode, stdout, stderr)
    if check:
        completed.check_returncode()
    return completed
