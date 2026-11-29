import contextlib
import fcntl
import json
import signal
import sys
import threading

import inbox


@contextlib.contextmanager
def native_socket():
    inbox.ensure_runtime_dir()
    with inbox.SOCKET.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        inbox.SOCKET.unlink(missing_ok=True)
        with inbox.LocalSocket(str(inbox.SOCKET), inbox.HookConnection) as server:
            server.queue = inbox.Queue()
            server.demo = False
            server.wait = inbox.WAIT
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                yield server.queue
            finally:
                server.shutdown()
                inbox.SOCKET.unlink(missing_ok=True)


def run():
    write_lock = threading.Lock()

    def emit(payload):
        line = json.dumps(payload, ensure_ascii=False) + "\n"
        with write_lock:
            try:
                sys.stdout.write(line)
                sys.stdout.flush()
            except BrokenPipeError:
                pass

    def handle_sigterm(_signum, _frame):
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, handle_sigterm)

    with native_socket() as queue:
        def push_state():
            emit({
                "type": "state",
                "cards": queue.cards(),
                "history": queue.history_items(),
            })

        queue.add_listener(push_state)
        emit({
            "type": "ready",
            "cards": queue.cards(),
            "history": queue.history_items(),
        })

        for line in sys.stdin:
            text = line.strip()
            if not text:
                continue
            try:
                msg = json.loads(text)
            except ValueError:
                continue
            if not isinstance(msg, dict):
                continue

            cmd = msg.get("cmd")
            action = msg.get("action") or msg.get("choice")
            if cmd == "set_config":
                queue.set_config(
                    auto_allow_readonly=msg.get("auto_allow_readonly"),
                    custom_danger_keywords=msg.get("custom_danger_keywords"),
                )
                continue
            if cmd == "clear_history":
                queue.clear_history()
                continue
            if action in ("allow", "allow_always", "deny", "pass") and isinstance(msg.get("id"), str):
                reason = msg.get("reason") if isinstance(msg.get("reason"), str) else ""
                answers = msg.get("answers") if isinstance(msg.get("answers"), dict) else None
                accepted = queue.decide(msg["id"], action, reason=reason, answers=answers)
                emit({
                    "type": "result",
                    "accepted": accepted,
                    "action": action,
                    "cards": queue.cards(),
                    "history": queue.history_items(),
                })
                continue
            emit({
                "type": "state",
                "cards": queue.cards(),
                "history": queue.history_items(),
            })


if __name__ == "__main__":
    try:
        run()
    except BlockingIOError:
        print(
            json.dumps(
                {"type": "error", "error": "已有另一个 Zhun 服务正在运行，请先关闭旧实例后重试。"},
                ensure_ascii=False,
            ),
            flush=True,
        )
    except RuntimeError as exc:
        print(
            json.dumps({"type": "error", "error": str(exc)}, ensure_ascii=False),
            flush=True,
        )
