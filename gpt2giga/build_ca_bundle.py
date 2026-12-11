"""Собирает PEM-бандл доверенных CA для HTTPS-запросов к GigaChat.

Зачем: на этой машине часть TLS-соединений проходит через антивирус
(перевыпуск сертификатов локальным корнем) и через российский корневой
сертификат Минцифры. Стандартный certifi не знает ни тот, ни другой,
поэтому проверка падает с `self-signed certificate in certificate chain`.

Скрипт берёт корневые сертификаты из хранилища Windows (ROOT) и добавляет
российский бандл из certs/russian_ca_bundle.pem. Результат:
certs/windows_ca_bundle.pem

Запуск: python build_ca_bundle.py
"""
from __future__ import annotations

import base64
import pathlib
import ssl

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent
RUSSIAN = ROOT / "certs" / "russian_ca_bundle.pem"
OUTPUT = ROOT / "certs" / "windows_ca_bundle.pem"


def der_to_pem(der: bytes) -> str:
    b64 = base64.encodebytes(der).decode("ascii").replace("\n", "")
    lines = [b64[i : i + 64] for i in range(0, len(b64), 64)]
    return "-----BEGIN CERTIFICATE-----\n" + "\n".join(lines) + "\n-----END CERTIFICATE-----\n"


def build() -> tuple[int, pathlib.Path]:
    """Пересобирает бандл. Возвращает (кол-во системных корней, путь)."""
    blocks: list[str] = []
    seen: set[bytes] = set()

    for der, cert_type, _trust in ssl.enum_certificates("ROOT"):
        if cert_type not in ("x509", "x509_asn") or der in seen:
            continue
        seen.add(der)
        blocks.append(der_to_pem(der))

    system_count = len(blocks)

    if RUSSIAN.exists():
        blocks.append(RUSSIAN.read_text(encoding="utf-8"))

    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT.write_text("\n".join(blocks), encoding="utf-8")
    return system_count, OUTPUT


if __name__ == "__main__":
    count, path = build()
    print(f"system roots: {count}")
    print(f"written: {path} ({path.stat().st_size} bytes)")
