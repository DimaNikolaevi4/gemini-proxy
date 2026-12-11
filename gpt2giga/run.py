r"""Точка входа для фонового запуска gpt2giga через pythonw.exe (без окна консоли).

Запускается из watchdog.ps1 с рабочей папкой E:/github/opencode-setup/gpt2giga,
чтобы gpt2giga подхватил .env из этой же папки.
"""
from gpt2giga import run

if __name__ == "__main__":
    run()
