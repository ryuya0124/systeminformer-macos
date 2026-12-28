#!/usr/bin/env python3
"""
Windows 版リポジトリの 22 言語ローカライズカタログ (localization/locales/*.json) を
macOS 版の Resources/Localization/*.json へ自動同期するツール。
"""

from __future__ import annotations

import argparse
import json
import sys
import urllib.request
from pathlib import Path

RAW_BASE = "https://raw.githubusercontent.com/ryuya0124/systeminformer/codex/group-sorted-processes/localization/locales"


def sync_from_local(src_dir: Path, dst_dir: Path, languages: list[str]) -> int:
    """ローカル並列チェックアウトから 22 言語ファイルを同期する。"""
    dst_dir.mkdir(parents=True, exist_ok=True)
    updated = 0
    for lang in languages:
        src = src_dir / f"{lang}.json"
        if not src.is_file():
            raise FileNotFoundError(f"ソース言語ファイルが見つかりません: {src}")
        dst = dst_dir / f"{lang}.json"
        content = src.read_bytes()
        if not dst.is_file() or dst.read_bytes() != content:
            dst.write_bytes(content)
            updated += 1
    return updated


def sync_from_remote(dst_dir: Path, languages: list[str]) -> int:
    """GitHub Raw から 22 言語ファイルを同期する。"""
    dst_dir.mkdir(parents=True, exist_ok=True)
    updated = 0
    for lang in languages:
        url = f"{RAW_BASE}/{lang}.json"
        req = urllib.request.Request(url, headers={"User-Agent": "SystemInformer-MacOS-LocaleSync/1.0"})
        with urllib.request.urlopen(req, timeout=15) as resp:
            content = resp.read()
        # JSON 妥当性検証
        json.loads(content.decode("utf-8"))
        dst = dst_dir / f"{lang}.json"
        if not dst.is_file() or dst.read_bytes() != content:
            dst.write_bytes(content)
            updated += 1
    return updated


def main() -> int:
    parser = argparse.ArgumentParser(description="Windows 版の 22 言語辞書を macOS 版へ同期")
    parser.add_argument("--repo", type=Path, default=Path("."))
    parser.add_argument("--windows-repo", type=Path, default=None)
    parser.add_argument("--remote", action="store_true")
    args = parser.parse_args()

    repo = args.repo.resolve()
    manifest = json.loads((repo / "parity/feature-parity.json").read_text(encoding="utf-8"))
    languages = manifest["localization"]["languages"]
    dst_dir = repo / "Resources/Localization"

    win_repo = args.windows_repo or (repo.parent / "systeminformer")
    local_src = win_repo / "localization/locales"

    if not args.remote and local_src.is_dir():
        updated = sync_from_local(local_src, dst_dir, languages)
        print(f"[OK] ローカル ({local_src}) から 22 言語を同期しました (更新: {updated} 件)")
    else:
        updated = sync_from_remote(dst_dir, languages)
        print(f"[OK] リモート ({RAW_BASE}) から 22 言語を同期しました (更新: {updated} 件)")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
