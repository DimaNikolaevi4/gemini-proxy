"""Фоновый супервизор локального шлюза GigaChat (gpt2giga).

Запускается при входе в Windows без окна: в HKCU\\...\\Run прописан
pythonw.exe с этим файлом (pythonw не создаёт консоль).

Что делает:
  1. Раз в INTERVAL секунд проверяет http://127.0.0.1:8090/v1/models.
  2. Если прокси не отвечает — поднимает его скрытым дочерним процессом
     (pythonw run.py в этой же папке, где лежит .env).
  3. Раз в неделю пересобирает бандл доверенных CA из хранилища Windows
     (антивирус + корневой сертификат Минцифры), иначе TLS к GigaChat рвётся.
  4. Пишет только в supervisor.log — ни токенов, ни тел запросов.

Запуск вручную (для проверки):  python supervisor.py --once
"""
from __future__ import annotations

import os
import socket
import subprocess
import sys
import time
import urllib.request
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
PYTHONW = HERE / ".venv" / "Scripts" / "pythonw.exe"
ENTRY = HERE / "run.py"
ENV_FILE = HERE / ".env"
SUPERVISOR_LOG = HERE / "supervisor.log"
PROXY_OUT = HERE / "proxy.out.log"
PROXY_ERR = HERE / "proxy.err.log"

PORT = 8090
API_KEY = "gpt2giga-SAmB_NagFMVa819KVwH0-S6Mm5rwYjfabraN9bW_Kfg"
HEALTH_URL = f"http://127.0.0.1:{PORT}/v1/models"

CA_BUNDLE = HERE.parent / "certs" / "windows_ca_bundle.pem"
CA_KEEP_DAYS = 7

# 300 секунд в обычной жизни; можно ускорить для теста через переменную окружения
INTERVAL = int(os.environ.get("GIGACHAT_SUPERVISOR_INTERVAL", "300"))
STARTUP_WAIT = 120  # сколько ждать готовности после запуска

CREATE_NO_WINDOW = 0x08000000


def log(message: str) -> None:
    line = f"{datetime.now():%Y-%m-%d %H:%M:%S}  {message}"
    try:
        if SUPERVISOR_LOG.exists() and SUPERVISOR_LOG.stat().st_size > 1_000_000:
            SUPERVISOR_LOG.unlink()
        with SUPERVISOR_LOG.open("a", encoding="utf-8") as fh:
            fh.write(line + "\n")
    except OSError:
        pass


def rotate(path: Path, limit: int = 5_000_000) -> None:
    try:
        if path.exists() and path.stat().st_size > limit:
            path.unlink()
    except OSError:
        pass


def healthy() -> bool:
    request = urllib.request.Request(HEALTH_URL, headers={"Authorization": f"Bearer {API_KEY}"})
    try:
        with urllib.request.urlopen(request, timeout=6) as response:
            return response.status == 200
    except Exception:
        return False


def listening_pids(port: int) -> set[int]:
    """PID-ы процессов, слушающих порт (через netstat, без внешних библиотек)."""
    pids: set[int] = set()
    try:
        raw = subprocess.run(
            ["netstat", "-ano", "-p", "TCP"],
            capture_output=True,
            creationflags=CREATE_NO_WINDOW,
            timeout=20,
        ).stdout
    except Exception:
        return pids
    for encoding in ("oem", "cp866", "utf-8"):
        try:
            text = raw.decode(encoding)
            break
        except (LookupError, UnicodeDecodeError):
            text = raw.decode("utf-8", errors="replace")
    else:
        text = raw.decode("utf-8", errors="replace")

    for line in text.splitlines():
        parts = line.split()
        if len(parts) < 5 or parts[0].upper() != "TCP":
            continue
        local, state, pid = parts[1], parts[3].upper(), parts[4]
        if state != "LISTENING" or not local.endswith(f":{port}"):
            continue
        if pid.isdigit() and int(pid) != os.getpid():
            pids.add(int(pid))
    return pids


def kill_stale() -> None:
    for pid in listening_pids(PORT):
        log(f"порт {PORT} занят процессом {pid}, но API не отвечает — снимаю")
        try:
            subprocess.run(
                ["taskkill", "/PID", str(pid), "/F"],
                capture_output=True,
                creationflags=CREATE_NO_WINDOW,
                timeout=20,
            )
        except Exception as exc:
            log(f"не удалось снять процесс {pid}: {exc}")
    time.sleep(2)


def refresh_ca_bundle(force: bool = False) -> None:
    fresh = CA_BUNDLE.exists() and (
        (datetime.now() - datetime.fromtimestamp(CA_BUNDLE.stat().st_mtime)).days < CA_KEEP_DAYS
    )
    if fresh and not force:
        return
    try:
        sys.path.insert(0, str(HERE))
        import build_ca_bundle

        count, path = build_ca_bundle.build()
        log(f"обновлён бандл CA: {path.name} ({count} системных корней)")
    except Exception as exc:
        log(f"не удалось обновить бандл CA: {exc}")


def proxy_env() -> dict[str, str]:
    env = os.environ.copy()
    # Окружение важнее .env: старые значения от экспериментов (setx) иначе перебьют настройки.
    env["GIGACHAT_BASE_URL"] = "https://api.giga.chat/v1"
    env["GIGACHAT_CA_BUNDLE_FILE"] = str(CA_BUNDLE)
    env["GIGACHAT_VERIFY_SSL_CERTS"] = "True"
    env["PYTHONUTF8"] = "1"
    return env


def start_proxy() -> bool:
    if not PYTHONW.exists():
        log(f"ОШИБКА: не найден pythonw: {PYTHONW}")
        return False
    if not ENTRY.exists():
        log(f"ОШИБКА: не найден run.py: {ENTRY}")
        return False

    rotate(PROXY_OUT)
    rotate(PROXY_ERR)
    log("запускаю gpt2giga")
    try:
        with PROXY_OUT.open("ab") as out, PROXY_ERR.open("ab") as err:
            subprocess.Popen(
                [str(PYTHONW), str(ENTRY)],
                cwd=str(HERE),
                env=proxy_env(),
                creationflags=CREATE_NO_WINDOW,
                stdout=out,
                stderr=err,
            )
    except Exception as exc:
        log(f"ОШИБКА запуска: {exc}")
        return False

    deadline = time.time() + STARTUP_WAIT
    while time.time() < deadline:
        if healthy():
            log("прокси поднялся и отвечает")
            return True
        time.sleep(3)
    log("прокси не ответил за отведённое время — попробую на следующем цикле")
    return False


def single_instance() -> bool:
    """Не даёт запустить второй супервизор (держит локальный порт)."""
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        sock.bind(("127.0.0.1", 8099))
        sock.listen(1)
    except OSError:
        return False
    globals()["_lock_socket"] = sock  # держим до конца процесса
    return True


def main() -> None:
    once = "--once" in sys.argv
    if not single_instance():
        return

    log("супервизор запущен")
    refresh_ca_bundle()

    while True:
        if not healthy():
            kill_stale()
            start_proxy()
        if once:
            return
        time.sleep(INTERVAL)


if __name__ == "__main__":
    main()
