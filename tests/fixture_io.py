"""Wait for a bounded fixture status line on Windows and Unix pipes."""
import queue
import threading


def read_status(proc, timeout=5):
    result = queue.Queue(maxsize=1)

    def read():
        result.put(proc.stdout.readline(4096))

    reader = threading.Thread(target=read, daemon=True)
    reader.start()
    try:
        line = result.get(timeout=timeout)
    except queue.Empty:
        proc.kill()
        reader.join(timeout=2)
        raise TimeoutError("fixture did not report status") from None
    if not line:
        raise RuntimeError("fixture exited before reporting status")
    return line.rstrip(b"\r\n")
