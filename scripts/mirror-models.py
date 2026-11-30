#!/usr/bin/env python3
"""Зеркало моделей mVoice: копия нужных файлов с Hugging Face с теми же путями.

Запускается на сервере (Contabo, <server>):
    python3 -I mirror-models.py /var/www/mvoice/models

Раскладка (base = https://maxkegfire.com/mvoice/models):
    <base>/<repo>/resolve/<ревизия>/<файл>                       — сами файлы
    <base>/api/models/<repo>/tree/<ревизия>[/<папка>]/index.json — список папки, как у HF
    .../index.recursive.json                                — то же с ?recursive=1
nginx отдаёт index.json или index.recursive.json по адресу tree/main/... (docs/MODEL_SOURCES.md).

Файлы берутся с ревизии, закреплённой в манифесте приложения (ModelIntegrityManifest.swift,
скрипт model-manifest.py), а лежат под `main`: приложение сверяет их с тем же манифестом.
Скопируй манифест рядом со скриптом (или передай путь вторым аргументом).
Каждый файл сверяется по размеру, файлы LFS — ещё и по sha256 из Hugging Face.
Повторный запуск докачивает только новое или изменённое. Бесплатно: только скачивание с HF.
"""

import hashlib
import json
import os
import re
import sys
import urllib.request

HF = "https://huggingface.co"

# Что держим на зеркале: репозиторий → префиксы путей. Верхнеуровневые .json/.txt, README,
# LICENSE и NOTICE берутся всегда (FluidAudio качает верхние .json/.txt, лицензии — для атрибуции).
MIRROR = {
    # Parakeet TDT v3 — модель по умолчанию (~483 MB).
    "FluidInference/parakeet-tdt-0.6b-v3-coreml": [
        "Preprocessor.mlmodelc/", "Encoder.mlmodelc/", "Decoder.mlmodelc/", "JointDecision.mlmodelc/",
    ],
    # Словарь: подсказки слов к Parakeet (~105 MB).
    "FluidInference/parakeet-ctc-110m-coreml": [
        "MelSpectrogram.mlmodelc/", "AudioEncoder.mlmodelc/", "CtcHead.mlmodelc/",
    ],
    # VAD для обучения словаря (~5 MB).
    "FluidInference/silero-vad-coreml": [".mlmodelc/"],
    # Whisper Large v3 Turbo — вторая модель mVoice (~886 MB).
    "handy-computer/whisper-large-v3-turbo-gguf": ["whisper-large-v3-turbo-Q8_0.gguf"],
}

ALWAYS = ("README.md", "LICENSE", "NOTICE")


def get_json(url):
    with urllib.request.urlopen(url, timeout=60) as response:
        return json.load(response)


def wanted(path, prefixes):
    top = "/" not in path
    if top and (path.endswith(".json") or path.endswith(".txt") or path in ALWAYS):
        return True
    for prefix in prefixes:
        if prefix.startswith("."):  # суффикс папки, например ".mlmodelc/"
            first = path.split("/")[0] + "/"
            if first.endswith(prefix):
                return True
        elif path.startswith(prefix) or path == prefix.rstrip("/"):
            return True
    return False


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def fetch(repo, revision, entry, target):
    expected_size = entry.get("size")
    expected_sha = (entry.get("lfs") or {}).get("oid")
    if os.path.exists(target) and os.path.getsize(target) == expected_size:
        if not expected_sha or sha256(target) == expected_sha:
            return False
    os.makedirs(os.path.dirname(target), exist_ok=True)
    partial = target + ".partial"
    url = f"{HF}/{repo}/resolve/{revision}/{urllib.request.quote(entry['path'])}"
    with urllib.request.urlopen(url, timeout=120) as response, open(partial, "wb") as out:
        while True:
            chunk = response.read(1 << 20)
            if not chunk:
                break
            out.write(chunk)
    if os.path.getsize(partial) != expected_size:
        raise RuntimeError(f"{repo}/{entry['path']}: размер {os.path.getsize(partial)} ≠ {expected_size}")
    if expected_sha and sha256(partial) != expected_sha:
        raise RuntimeError(f"{repo}/{entry['path']}: sha256 не совпал")
    os.replace(partial, target)
    return True


def write_json(path, value):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp", "w") as handle:
        json.dump(value, handle, separators=(",", ":"))
    os.replace(path + ".tmp", path)


def pinned_revisions(path):
    text = open(path, encoding="utf-8").read()
    return dict(re.findall(r'"([^"]+)": Manifest\(\s*revision: "([0-9a-f]{40})"', text))


def mirror_repo(root, repo, prefixes, source=None, revision="main", stored="main"):
    source = source or repo
    tree = get_json(f"{HF}/api/models/{source}/tree/{revision}?recursive=1")
    files = [e for e in tree if e["type"] == "file" and wanted(e["path"], prefixes)]
    if not files:
        raise RuntimeError(f"{repo}: ничего не выбрано — проверь префиксы")
    keep_dirs = set()
    for entry in files:
        parts = entry["path"].split("/")[:-1]
        for i in range(1, len(parts) + 1):
            keep_dirs.add("/".join(parts[:i]))
    entries = files + [e for e in tree if e["type"] == "directory" and e["path"] in keep_dirs]
    slim = [{k: e[k] for k in ("type", "oid", "size", "path", "lfs") if k in e} for e in entries]

    downloaded = 0
    for entry in files:
        if fetch(source, revision, entry, os.path.join(root, repo, "resolve", stored, entry["path"])):
            downloaded += 1

    api = os.path.join(root, "api", "models", repo, "tree", stored)
    for folder in [""] + sorted(keep_dirs):
        prefix = folder + "/" if folder else ""
        direct = [e for e in slim if e["path"].startswith(prefix) and "/" not in e["path"][len(prefix):]]
        nested = [e for e in slim if e["path"].startswith(prefix)]
        write_json(os.path.join(api, folder, "index.json"), direct)
        write_json(os.path.join(api, folder, "index.recursive.json"), nested)
    total = sum(e.get("size", 0) for e in files)
    print(f"{repo}: {len(files)} файлов, {total / 1e6:.0f} MB, скачано заново {downloaded}")


def main():
    if len(sys.argv) not in (2, 3):
        sys.exit("usage: mirror-models.py <папка зеркала> [ModelIntegrityManifest.swift]")
    root = os.path.abspath(sys.argv[1])
    manifest = sys.argv[2] if len(sys.argv) == 3 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "ModelIntegrityManifest.swift")
    revisions = pinned_revisions(manifest)
    for repo, prefixes in MIRROR.items():
        if repo not in revisions:
            sys.exit(f"{repo}: нет ревизии в {manifest}")
        mirror_repo(root, repo, prefixes, revision=revisions[repo])


if __name__ == "__main__":
    main()
