#!/usr/bin/env python3
"""
Windows 版 (ryuya0124/systeminformer) と macOS 版 (ryuya0124/systeminformer-macos) の
機能差・既定設定ズレ・UIカラーズレ・22言語辞書ズレを自動検知するパリティ検証スクリプト。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path


def canonical_json_hash(data: dict) -> str:
    """キー順序に依存しない正規化 JSON の SHA-256 ハッシュを返す。"""
    encoded = json.dumps(data, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


def load_json(path: Path) -> dict:
    """UTF-8 JSON ファイルを読み込む。"""
    return json.loads(path.read_text(encoding="utf-8"))


def check_windows_implementation(repo: Path, manifest: dict) -> list[str]:
    """Windows リポジトリ内の実ソース・既定値・22言語カタログを契約と照合する。"""
    errors: list[str] = []

    for row_key in ("topRow", "bottomRow"):
        for tab in manifest["tabs"][row_key]:
            anchor = repo / tab["windowsAnchor"]
            if not anchor.is_file():
                errors.append(f"[Windows] タブ '{tab['id']}' の実装ファイルが見つかりません: {tab['windowsAnchor']}")

    settings_path = repo / "SystemInformer/settings.c"
    header_path = repo / "SystemInformer/include/phsettings.h"
    if not settings_path.is_file() or not header_path.is_file():
        errors.append("[Windows] SystemInformer/settings.c または include/phsettings.h が見つかりません")
    else:
        header_text = header_path.read_text(encoding="utf-8", errors="replace")
        settings_text = settings_path.read_text(encoding="utf-8", errors="replace")
        macro_map = {
            m.group(2): m.group(1)
            for m in re.finditer(r'#define\s+(SETTING_[A-Z0-9_]+)\s+L"([^"]+)"', header_text)
        }
        for key, expected in manifest["defaults"].items():
            macro = macro_map.get(key)
            if not macro:
                errors.append(f"[Windows] phsettings.h に設定キー '{key}' のマクロ定義が見つかりません")
                continue
            pattern = rf'PhpAddIntegerSetting\(\s*{re.escape(macro)}\s*,\s*L"{expected}"\s*\)'
            if not re.search(pattern, settings_text):
                errors.append(f"[Windows] 既定設定 {key}={expected} ({macro}) が SystemInformer/settings.c と一致しません")

    locales_dir = repo / "localization/locales"
    for lang in manifest["localization"]["languages"]:
        locale_file = locales_dir / f"{lang}.json"
        if not locale_file.is_file():
            errors.append(f"[Windows] 言語ファイルが不足しています: localization/locales/{lang}.json")

    return errors


def check_macos_implementation(repo: Path, manifest: dict) -> list[str]:
    """macOS リポジトリ内の実ソース・既定値・カラー定数・22言語カタログを契約と照合する。"""
    errors: list[str] = []

    for row_key in ("topRow", "bottomRow"):
        for tab in manifest["tabs"][row_key]:
            anchor = repo / tab["macosAnchor"]
            if not anchor.is_file():
                errors.append(f"[macOS] タブ '{tab['id']}' の実装ファイルが見つかりません: {tab['macosAnchor']}")

    settings_path = repo / "Sources/SystemInformerApp/Core/AppSettings.swift"
    if not settings_path.is_file():
        errors.append("[macOS] Sources/SystemInformerApp/Core/AppSettings.swift が見つかりません")
    else:
        settings_text = settings_path.read_text(encoding="utf-8", errors="replace")
        for key, expected in manifest["defaults"].items():
            pattern = rf'static\s+let\s+default{re.escape(key)}\s*[:=].*\b{expected}\b'
            if not re.search(pattern, settings_text):
                errors.append(f"[macOS] 既定設定 default{key} = {expected} が AppSettings.swift に見つかりません")

    theme_path = repo / "Sources/SystemInformerApp/UI/Theme/ThemePalette.swift"
    if not theme_path.is_file():
        errors.append("[macOS] Sources/SystemInformerApp/UI/Theme/ThemePalette.swift が見つかりません")
    else:
        theme_text = theme_path.read_text(encoding="utf-8", errors="replace").upper()
        for mode in ("dark", "light"):
            for color_name, hex_value in manifest["themePalette"][mode].items():
                raw_hex = hex_value.lstrip("#").upper()
                if f"0X{raw_hex}" not in theme_text and f"#{raw_hex}" not in theme_text:
                    errors.append(f"[macOS] テーマ色 {mode}.{color_name} ({hex_value}) が ThemePalette.swift に反映されていません")

    locales_dir = repo / "Resources/Localization"
    for lang in manifest["localization"]["languages"]:
        locale_file = locales_dir / f"{lang}.json"
        if not locale_file.is_file():
            errors.append(f"[macOS] 言語ファイルが不足しています: Resources/Localization/{lang}.json")

    helper_anchor = repo / "Sources/SystemInformerHelper/HelperMain.swift"
    if not helper_anchor.is_file():
        errors.append("[macOS] SMAppService 特権ヘルパー (Sources/SystemInformerHelper/HelperMain.swift) が見つかりません")

    return errors


def compare_with_peer(local_manifest: dict, peer_path: Path | None, peer_url: str | None, strict_peer: bool) -> list[str]:
    """相手リポジトリの feature-parity.json と契約一致を検証する。"""
    errors: list[str] = []
    peer_manifest: dict | None = None
    source_desc = ""

    if peer_path and peer_path.is_file():
        peer_manifest = load_json(peer_path)
        source_desc = str(peer_path)
    elif peer_url:
        try:
            req = urllib.request.Request(peer_url, headers={"User-Agent": "SystemInformer-ParityCheck/1.0"})
            with urllib.request.urlopen(req, timeout=10) as resp:
                peer_manifest = json.loads(resp.read().decode("utf-8"))
                source_desc = peer_url
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
            if strict_peer:
                errors.append(f"[Peer] 相手リポジトリの契約取得に失敗しました ({peer_url}): {exc}")
            else:
                print(f"[WARN] 相手リポジトリの契約を取得できなかったためローカル検査のみ実施: {exc}")
            return errors

    if peer_manifest is None:
        return errors

    local_hash = canonical_json_hash(local_manifest)
    peer_hash = canonical_json_hash(peer_manifest)
    if local_hash != peer_hash:
        errors.append(
            f"[Peer] feature-parity.json が相手リポジトリ ({source_desc}) と不一致です "
            f"(local={local_hash[:12]}, peer={peer_hash[:12]})"
        )
        for key in sorted(set(local_manifest.keys()) | set(peer_manifest.keys())):
            if local_manifest.get(key) != peer_manifest.get(key):
                errors.append(f"  - 差分セクション: '{key}'")
    else:
        print(f"[OK] 相手リポジトリ ({source_desc}) と機能契約が完全一致しています ({local_hash[:12]})")

    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description="Windows/macOS 間の自動機能パリティ検証")
    parser.add_argument("--platform", choices=("windows", "macos"), required=True)
    parser.add_argument("--repo", type=Path, default=Path("."))
    parser.add_argument("--peer-manifest", type=Path, default=None)
    parser.add_argument("--peer-url", type=str, default=None)
    parser.add_argument("--strict-peer", action="store_true")
    args = parser.parse_args()

    repo = args.repo.resolve()
    manifest_path = repo / "parity/feature-parity.json"
    if not manifest_path.is_file():
        print(f"[ERROR] 契約ファイルが見つかりません: {manifest_path}", file=sys.stderr)
        return 1

    manifest = load_json(manifest_path)

    if args.platform == "windows":
        errors = check_windows_implementation(repo, manifest)
        default_peer = repo.parent / "systeminformer-macos/parity/feature-parity.json"
    else:
        errors = check_macos_implementation(repo, manifest)
        default_peer = repo.parent / "systeminformer/parity/feature-parity.json"

    peer_path = args.peer_manifest if args.peer_manifest is not None else default_peer
    errors.extend(compare_with_peer(manifest, peer_path, args.peer_url, args.strict_peer))

    if errors:
        print("パリティ検証エラー:", file=sys.stderr)
        for err in errors:
            print(f"  * {err}", file=sys.stderr)
        return 1

    print(f"[PASS] {args.platform} パリティ検証に合格しました (tabs=9, defaults={len(manifest['defaults'])}, languages={len(manifest['localization']['languages'])})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
