"""Add private server settings to a local, unsigned Jarvis device archive before signing."""

import argparse
import getpass
import plistlib
import shutil
import sys
from pathlib import Path
from urllib.parse import urlsplit
from zipfile import BadZipFile, ZIP_DEFLATED, ZipFile

APP = "Jarvis Watch App.app"
CONFIG = f"{APP}/JarvisPrivate.plist"


def validate_settings(base_url: str, token: str) -> None:
    try:
        url = urlsplit(base_url)
        valid = url.scheme == "https" and url.hostname and url.port != 0
    except ValueError:
        valid = False
    if (
        not valid
        or any(c.isspace() or not c.isprintable() for c in base_url)
        or any(c in base_url for c in ("?", "#", "\\"))
        or url.username is not None
        or url.password is not None
        or url.path.rstrip("/").rsplit("/", 1)[-1] in {"voice", "health"}
    ):
        raise ValueError("Нужен базовый HTTPS-адрес сервера без логина, запроса и имени маршрута.")
    if len(token) < 32 or any(not "!" <= c <= "~" for c in token):
        raise ValueError("Токен должен содержать не менее 32 печатных символов ASCII без пробелов.")


def check_bundle(archive: ZipFile) -> None:
    names = archive.namelist()
    if f"{APP}/Info.plist" not in names:
        raise ValueError("Нужен внутренний ZIP с Jarvis Watch App.app из артефакта GitHub.")
    info = plistlib.loads(archive.read(f"{APP}/Info.plist"))
    if not isinstance(info, dict) or (
        info.get("CFBundleSupportedPlatforms") != ["WatchOS"] or not info.get("WKWatchOnly")
    ):
        raise ValueError("Нужна сборка Jarvis для физических Apple Watch.")
    for name in names:
        parts = name.casefold().split("/")
        if "_codesignature" in parts or "embedded.mobileprovision" in parts:
            raise ValueError("Архив уже содержит подпись или профиль. Возьмите исходный unsigned ZIP.")
        if name.casefold() == CONFIG.casefold():
            raise ValueError("Архив уже содержит личные настройки.")


def configure(source: Path, destination: Path, base_url: str, token: str) -> None:
    validate_settings(base_url, token)
    payload = plistlib.dumps({"baseURL": base_url, "token": token}, fmt=plistlib.FMT_BINARY)
    with source.open("rb") as original:
        with ZipFile(original) as archive:
            check_bundle(archive)
        original.seek(0)
        # Append a resource to a copy: existing binaries, Unix modes and symlinks stay intact.
        output = destination.open("x+b")
        try:
            with output:
                shutil.copyfileobj(original, output)
                with ZipFile(output, "a") as personalized:
                    personalized.writestr(CONFIG, payload, compress_type=ZIP_DEFLATED)
        except BaseException:
            destination.unlink(missing_ok=True)
            raise


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("unsigned_zip", type=Path)
    parser.add_argument("new_private_zip", type=Path)
    args = parser.parse_args()
    if args.new_private_zip.exists():
        parser.exit(2, "Выходной файл уже существует. Укажите новое имя.\n")
    if not sys.stdin.isatty():
        parser.exit(2, "Для скрытого ввода запустите программу в интерактивном терминале.\n")
    try:
        base_url = getpass.getpass("Базовый HTTPS-адрес сервера (ввод скрыт): ")
        token = getpass.getpass("API_TOKEN (ввод скрыт): ")
        configure(args.unsigned_zip, args.new_private_zip, base_url, token)
    except (KeyboardInterrupt, EOFError):
        parser.exit(1, "\nОперация отменена.\n")
    except ValueError as error:
        parser.exit(1, f"{error}\n")
    except (BadZipFile, plistlib.InvalidFileException, OSError):
        parser.exit(1, "Проверьте ZIP-архив и доступ к выходному файлу.\n")
    print("Создан локальный архив с личными параметрами для последующей подписи.")


if __name__ == "__main__":
    main()
