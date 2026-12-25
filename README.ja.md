<p align="center"><img src="icon1024.png" width="128" alt="Papack"></p>

# Papack

[English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Français](README.fr.md) | [Español](README.es.md) | [हिन्दी](README.hi.md) | [العربية](README.ar.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português](README.pt.md) | [Nederlands](README.nl.md) | [Русский](README.ru.md)

**Mac のアプリとそのデータを外付けドライブに移し、不要なファイルを片付けます。無料でオープンソース。**

Papack は、アプリデータの移動とクリーンアップのためのネイティブ macOS アプリ（SwiftUI）です：

- **アプリの移動** — アプリを外付けドライブ（USB SSD または NAS）に移動します。元の場所にはシンボリックリンクが残るため、いつもどおり使えます。いつでも戻すことができ、どこかで失敗した場合はグループ全体がロールバックされます。
- **データの移動** — アプリデータをまとめて移動します（コンテナ、Application Support、キャッシュ、ログ、WebKit、HTTP ストレージ、保存されたウインドウ状態。Preferences はそのまま残ります）。アプリとデータは同じドライブ上にある必要があります。サンドボックスコンテナはローカルの骨格を残し、中身だけがリンクされます。
- **孤立データの識別** — アプリが消えた残存データは、コンテナのメタデータ、プレースホルダパッケージ、全ディスクチェック（アプリフォルダ、LaunchServices、Spotlight）によって識別され、実際の（ローカライズされた）名前で表示され、孤立データとしてマークされます。
- **ワンクリッククリーンアップ** — キャッシュ、ログ、一時ファイル、インストーラ、旧バージョン、ゴミ箱、ビルド生成物などを、カテゴリ別に理由付きで一覧表示します。確認済みの孤立データはデフォルトでチェックされます。ログイン情報、Cookie、チャットデータを含む可能性のあるものは、決して自動でチェックされません。アカウント、ログイン、チャット履歴が一覧に載ることはありません。クリーンアップは再確認後に完全に削除し、解放された容量を表示します。
- **WeChat / QQ クリーンアップ** — 専用ページで、期間を指定してチャットメディアとキャッシュを削除します。チャットデータベース、ログイン、設定には一切触れません。項目はゴミ箱に移動します。
- **アップデート処理とヘルスチェック** — アップデートで移動済みアプリが内蔵ディスクに再インストールされた場合、Papack はそれを外付けドライブに統合します（新しいファイルが優先され、完全に削除されるものはありません）。壊れたリンクは修復され、実行中のアプリが勝手に閉じられることはありません。
- **NAS ガード** — SMB/NAS から実行できないアプリバンドル（Electron、Hardened Runtime、Intel、拡張機能など）は、移動前に理由を表示してブロックされます。データは NAS に移動できます。
- **アプリ内アップデート** — 起動時に GitHub Releases を確認します。ワンクリックで DMG をダウンロードし、アプリを置き換えて再起動します。
- **多言語対応** — インターフェイスは 14 言語に対応し、デフォルトではシステム言語に従い、サイドバーで切り替えられます。WeChat/QQ クリーンアップは、簡体字中国語と繁体字中国語のインターフェイスでのみ表示されます。

## スクリーンショット

![アプリの移動](docs/screenshots/app-migration.png)

![データの移動](docs/screenshots/data-migration.png)

![移動の確認](docs/screenshots/migrate-confirm.png)

![ワンクリッククリーンアップ](docs/screenshots/cleanup.png)

![クリーンアップ一覧](docs/screenshots/cleanup-list.png)

![WeChat クリーンアップ](docs/screenshots/wechat-clean.png)

![QQ クリーンアップ](docs/screenshots/qq-clean.png)

macOS 14 以降が必要です。完全なスキャンにはフルディスクアクセスが必要です（一度許可すれば十分です）。

## ダウンロード

[Releases](https://github.com/SSStingg/Papack/releases/latest) から DMG を取得し、アプリケーション フォルダにドラッグしてください。

## ビルド

```sh
./build.sh   # ビルドして /Applications/Papack.app にインストール
```

## 変更履歴

- **v1.0.3** — Follow-up audit fixes: unreadable container subfolders are never treated as empty shells, empty-journal rollback no longer relinks local data away, system paths under /private are protected, and Dock repair backup works on first use.
- **v1.0.2** — コード監査に基づく安全性強化：インストーラと未完了ダウンロードは既定で未選択、空コンテナは手動確認、主要ホームフォルダを削除から保護、グループコンテナの設定は内蔵ディスクに保持、推測ペアリングはオプトイン、その他19件の修正。実アプリの移行往復で検証済み。
- **v1.0.1** — 14言語UI。
- **v1.0.0** — 初回リリース。

## ライセンス

GPL-3.0。Copyright © SSStingg。
