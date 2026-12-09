#!/usr/bin/env python3
"""Проверка GigaChat API: OAuth, список моделей, пробный ответ.

Зачем отдельный скрипт: Windows и Node не доверяют русскому корневому
сертификату Сбера, поэтому curl.exe и Node падают на TLS. Python с явно
подключённым бандлом `certs/russian_ca_bundle.pem` проходит.

Примеры:
    py check_gigachat.py
    py check_gigachat.py --chat "Привет" --model GigaChat-3-Ultra
    py check_gigachat.py --secrets E:\\github\\secrets\\gigachat.txt

Ключи не печатаются: выводятся только статусы, модели и длина токена.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid

ROOT = pathlib.Path(__file__).resolve().parent
DEFAULT_CA = ROOT / "certs" / "russian_ca_bundle.pem"
DEFAULT_LOCAL = ROOT / "local" / "gigachat.env"

OAUTH_URL = "https://ngw.devices.sberbank.ru:9443/api/v2/oauth"
API_BASE = "https://api.giga.chat/v1"


def parse_secrets(path: pathlib.Path) -> dict:
    """Читает файл секретов вида «Client ID -- … / Authorization Key -- …»."""
    text = path.read_text(encoding="utf-8", errors="replace")
    out = {}
    m = re.search(r"Client ID\s*-+\s*(\S+)", text)
    if m:
        out["client_id"] = m.group(1)
    m = re.search(r"Authorization Key[^\n]*?([A-Za-z0-9+/=]{40,})", text)
    if m:
        out["auth_key"] = m.group(1)
    m = re.search(r"Scope\s*-+\s*(\S+)", text)
    if m:
        out["scope"] = m.group(1)
    return out


def parse_env(path: pathlib.Path) -> dict:
    """Читает KEY=VALUE из local/gigachat.env (или любого .env)."""
    out = {}
    if not path.exists():
        return out
    for line in path.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if not s or s.startswith("#") or "=" not in s:
            continue
        k, v = s.split("=", 1)
        out[k.strip().lower()] = v.strip()
    return {
        "client_id": out.get("gigachat_client_id", ""),
        "auth_key": out.get("gigachat_auth_key", ""),
        "scope": out.get("gigachat_scope", ""),
        "base": out.get("gigachat_base", ""),
    }


def mask(value: str) -> str:
    if not value:
        return "<нет>"
    if len(value) <= 10:
        return value[:2] + "…"
    return f"{value[:6]}… (длина {len(value)})"


def make_context(ca_file: pathlib.Path) -> ssl.SSLContext:
    if not ca_file.exists():
        sys.exit(f"FAIL: не найден бандл сертификатов {ca_file}. Нужен certs/russian_ca_bundle.pem.")
    ctx = ssl.create_default_context(cafile=str(ca_file))
    try:
        ctx.load_default_certs()  # плюс системное хранилище, если оно есть
    except Exception:
        pass
    return ctx


def http(url: str, ctx: ssl.SSLContext, data: bytes | None = None, headers: dict | None = None, timeout: int = 60):
    req = urllib.request.Request(url, data=data, headers=headers or {})
    with urllib.request.urlopen(req, context=ctx, timeout=timeout) as resp:
        return json.load(resp)


def main() -> int:
    ap = argparse.ArgumentParser(description="Проверка GigaChat API")
    ap.add_argument("--secrets", default=str(pathlib.Path(r"E:\github\secrets\gigachat.txt")),
                    help="файл секретов GigaChat (по умолчанию E:\\github\\secrets\\gigachat.txt)")
    ap.add_argument("--ca", default=str(DEFAULT_CA), help="PEM-бандл корневых сертификатов")
    ap.add_argument("--chat", default=None, help="короткий пробный вопрос (например, pong)")
    ap.add_argument("--model", default="GigaChat-3-Ultra", help="модель для --chat")
    args = ap.parse_args()

    ctx = make_context(pathlib.Path(args.ca))

    creds = {}
    if pathlib.Path(args.secrets).exists():
        creds = parse_secrets(pathlib.Path(args.secrets))
    if not creds.get("auth_key"):
        creds = parse_env(DEFAULT_LOCAL)
    if not creds.get("auth_key"):
        print("FAIL: нет Authorization Key — проверьте файл секретов или local/gigachat.env")
        return 1

    scope = creds.get("scope") or "GIGACHAT_API_PERS"
    print(f"Client ID: {mask(creds.get('client_id', ''))}")
    print(f"Auth key:  {mask(creds['auth_key'])}")
    print(f"Scope:     {scope}")
    print()

    # 1. OAuth
    body = urllib.parse.urlencode({"scope": scope}).encode()
    try:
        tok = http(OAUTH_URL, ctx, data=body, headers={
            "Content-Type": "application/x-www-form-urlencoded",
            "Accept": "application/json",
            "RqUID": str(uuid.uuid4()),
            "Authorization": "Basic " + creds["auth_key"],
        })
    except urllib.error.HTTPError as e:
        print(f"FAIL OAuth: HTTP {e.code} {e.read()[:300].decode('utf-8', 'replace')}")
        return 1
    except Exception as e:  # noqa: BLE001 — нужен любой текст ошибки TLS/сети
        print(f"FAIL OAuth: {type(e).__name__}: {e}")
        return 1

    token = tok.get("access_token", "")
    print(f"OAuth:     OK, токен {len(token)} символов, expires_at {tok.get('expires_at')}")

    # 2. Модели
    base = creds.get("base") or API_BASE
    try:
        models = http(base + "/models", ctx, headers={
            "Accept": "application/json",
            "Authorization": "Bearer " + token,
        })
        ids = [m.get("id") for m in models.get("data", [])]
        print(f"Модели:    {len(ids)}")
        for mid in ids:
            print(f"           - {mid}")
    except Exception as e:  # noqa: BLE001
        print(f"FAIL модели: {type(e).__name__}: {e}")
        return 1

    # 3. Пробный ответ (необязательно)
    if args.chat:
        payload = json.dumps({
            "model": args.model,
            "messages": [{"role": "user", "content": args.chat}],
            "max_tokens": 100,
        }).encode()
        try:
            ans = http(base + "/chat/completions", ctx, data=payload, headers={
                "Content-Type": "application/json",
                "Accept": "application/json",
                "Authorization": "Bearer " + token,
            })
            text = ans["choices"][0]["message"].get("content", "")
            usage = ans.get("usage", {})
            print(f"Ответ {args.model}: {text!r}")
            print(f"Токены: {usage.get('prompt_tokens')} + {usage.get('completion_tokens')}")
        except Exception as e:  # noqa: BLE001
            print(f"FAIL чат: {type(e).__name__}: {e}")
            return 1

    print("\nRESULT: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
