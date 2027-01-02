<p align="center">
    <h1 align="center">System Informer for macOS</h1>
    <h5 align="center">Windows 版 System Informer と完全同一の UI・機能をネイティブ Swift / AppKit で再現した超軽量 macOS システムモニター</h5>
    <h6 align="center">
        Windows 版: <a href="https://github.com/ryuya0124/systeminformer">ryuya0124/systeminformer</a> ・
        Original: <a href="https://github.com/winsiderss/systeminformer">winsiderss/systeminformer</a> /
        <a href="https://github.com/AoSankaku/systeminformer">AoSankaku/systeminformer</a>
    </h6>
</p>

<p align="center">
  <a href="https://github.com/ryuya0124/systeminformer-macos/stargazers"><img alt="GitHub stars" src="https://img.shields.io/github/stars/ryuya0124/systeminformer-macos?style=flat-square&amp;color=e0a500"></a>
  <a href="https://github.com/ryuya0124/systeminformer-macos/releases"><img alt="GitHub release downloads" src="https://img.shields.io/github/downloads/ryuya0124/systeminformer-macos/total?style=flat-square&amp;color=007ec6"></a>
  <a href="https://github.com/ryuya0124/systeminformer-macos/releases/latest"><img alt="GitHub release" src="https://img.shields.io/github/v/release/ryuya0124/systeminformer-macos?style=flat-square&amp;color=2da44e"></a>
</p>

## 兄弟リポジトリ（Windows / macOS 相互リンク & 自動パリティ管理）

| プラットフォーム | リポジトリ | 実装技術 |
|---|---|---|
| **Windows 版** | [ryuya0124/systeminformer](https://github.com/ryuya0124/systeminformer) | C / C++ / Win32 / NT Native API |
| **macOS 版（本リポジトリ）** | [ryuya0124/systeminformer-macos](https://github.com/ryuya0124/systeminformer-macos) | Swift 6 / AppKit / Mach・`libproc`・IOKit・`SMAppService` |

### 機能差を自動防止する仕組み（Cross-Platform Parity）
両リポジトリは同一の機械可読契約ファイル [`parity/feature-parity.json`](parity/feature-parity.json) と検証ツール [`tools/parity/check_parity.py`](tools/parity/check_parity.py)、および GitHub Actions（`.github/workflows/parity-check.yml`）を共有しています。

- **全 9 タブ構成**・**既定設定 5 項目**・**ダーク/ライト全 19 色 HEX**・**22 言語カタログ**・**パフォーマンス画面の並び順/挙動**を両リポジトリの実ソースコードと自動照合します。
- Push / PR 時および毎日定時（JST 09:00）に相手リポジトリの契約ファイルとハッシュ照合を行い、片方だけに機能追加・配色変更・設定既定値変更が入った場合は CI が自動で差分を検知します。
- 22 言語の翻訳辞書は [`tools/parity/sync_localization.py`](tools/parity/sync_localization.py) で Windows 版からワンコマンド同期できます。

```bash
# パリティ検証（ローカル・CI共通）
python3 tools/parity/check_parity.py --platform macos --repo .

# Windows 版から 22 言語カタログを自動同期
python3 tools/parity/sync_localization.py --repo .
```

## 主な機能（Windows 版と UI・機能完全同一）

- **完全同一の漆黒ダーク UI & 2 段タブ構成**:
  - システム自動追従ダークモード（`ThemeMode=0`, `EnableThemeSupport=1`）、タスクマネージャー風青カテゴリヘッダー（`TaskManagerColors=1`）。
  - 上段タブ: `スタートアップ アプリ` / `デバイス`
  - 下段タブ: `プロセス` / `サービス` / `ネットワーク` / `ディスク` / `ファイアウォール` / `アプリ履歴` / `SSD 書き込み`
  - プロセス一覧の **2 段ライブ合計ヘッダー**、リアルタイム検索（`⌘K`、`Aa` / `.*` トグル）、右クリック操作・ダブルクリックでのプロセス詳細プロパティ（一般・スレッド・オープンファイル・ソケット）。
- **タスクマネージャー準拠の 2 ペインパフォーマンス画面（`⌘I`）**:
  - 左サイドバー順: `CPU → メモリ → ディスク 0..N → ネットワーク → GPU 0`（合算セクションは既定非表示・右クリックで即時表示切替可能）。
  - CPU/GPU（青）・メモリ（紫）・ディスク（緑）・ネットワーク（暖色アンバー）のタスクマネージャー配色＋アクセント色グリッド。
  - Apple Silicon GPU（`AGXAccelerator`）の **2×2 グラフ**（Device・Renderer・Tiler・GPU メモリ）およびプロセス別 GPU クライアント計測。
  - ウィンドウ移動／リサイズ中のグラフ描画一時停止とバックグラウンド完全分離による超低負荷動作（実機アイドル時全体 CPU 約 0.04%）。
- **SSD 日別書き込み量モニター（`SSD 書き込み` タブ）**:
  - プロセス別・ディスク別の日別書き込み量を集計。
  - メモリ上集計＋**30 分間隔（および終了時）のみの append-only TSV 追記**で SSD 寿命を保護。
  - NVMe SMART / 累積カウンタによるアプリ停止中のオフライン書き込み差分補完に対応。
- **`SMAppService` 特権ヘルパーデーモン（`SystemInformerHelper`）**:
  - 通常権限のまま全 9 タブが即座に動作しつつ、設定画面から `SMAppService` 特権ヘルパーを有効化すると root プロセス操作・詳細調査・`launchd` システムデーモン制御・`pf` ファイアウォール監視までシームレスにフル監視できます。
- **メニューバー常駐（`HideOnClose`、既定 OFF） & 全 22 言語対応**:
  - 設定から 1 クリックでメニューバー常駐を ON/OFF 可能。
  - Windows 版と同じ 22 言語カタログ（3,315 メッセージ）を内蔵し、設定画面からリアルタイムに言語切替できます。

## 動作要件・ビルド方法

- macOS 14.0 以降（Apple Silicon / Intel）
- Xcode 16 / 27 以降（`SystemInformer.xcodeproj` をそのまま Xcode で開いてビルド・実行できます）

```bash
# Xcode プロジェクトを再生成する場合（任意・XcodeGen 使用）
xcodegen generate

# コマンドラインから Release ビルド
xcodebuild -project SystemInformer.xcodeproj -scheme SystemInformer -configuration Release build
```

## クレジット・ライセンス

- 本プロジェクトは [Winsider Seminars & Solutions, Inc.](https://github.com/winsiderss/systeminformer) の **System Informer** および [AoSankaku/systeminformer](https://github.com/AoSankaku/systeminformer) の UI 設計・多言語カタログをベースとした非公式の macOS ネイティブポートです。
- ライセンスは [LICENSE.txt](LICENSE.txt) を参照してください。

## 開発を応援する

このプロジェクトが役に立ったら、[GitHub Sponsors](https://github.com/sponsors/ryuya0124) で開発を応援していただけるとうれしいです。

[![開発を応援する](https://img.shields.io/badge/Sponsor-EA4AAA?style=for-the-badge&logo=githubsponsors&logoColor=white)](https://github.com/sponsors/ryuya0124)
