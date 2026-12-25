<p align="center"><img src="icon1024.png" width="128" alt="Papack"></p>

# Papack

[English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Français](README.fr.md) | [Español](README.es.md) | [हिन्दी](README.hi.md) | [العربية](README.ar.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português](README.pt.md) | [Nederlands](README.nl.md) | [Русский](README.ru.md)

**把 Mac 應用程式和它們的資料搬到外接硬碟，並清理垃圾。免費且開源。**

Papack 是一款原生的 macOS 應用程式（SwiftUI），用於應用程式資料搬移與清理：

- **應用程式搬移** — 把應用程式搬到外接硬碟（USB SSD 或 NAS），原位置留下符號連結，照常使用。隨時可以搬回來；任何一步失敗，整組都會回滾。
- **資料搬移** — 把應用程式資料整組搬移（容器、Application Support、快取、記錄檔、WebKit、HTTP 儲存空間、已儲存的視窗狀態；Preferences 留在原處）。應用程式和資料必須在同一顆硬碟上。沙盒容器保留本機骨架，只有內容被連結出去。
- **孤兒辨識** — 應用程式已消失的殘留資料，會透過容器中繼資料、佔位套件和全碟檢查（應用程式資料夾、LaunchServices、Spotlight）來辨識，顯示其真實（在地化）名稱，並標記為孤兒資料。
- **一鍵清理** — 快取、記錄檔、暫存檔、安裝程式、舊版本、垃圾桶、建置產物等，按類別列出並附上原因。已確認的孤兒預設勾選；任何可能包含登入資訊、Cookie 或聊天資料的項目，絕不會替你勾選。帳號、登入和聊天記錄永遠不會被列出。清理會在二次確認後永久刪除，然後顯示釋放了多少空間。
- **微信 / QQ 專清** — 專屬頁面按時間清理聊天媒體和快取；聊天資料庫、登入和設定永遠不會被動到。項目會移入垃圾桶。
- **更新處理與健康檢查** — 如果更新把已搬移的應用程式重新安裝到內建硬碟，Papack 會把它合併回外接硬碟（較新的檔案優先，什麼都不會被永久刪除）。損壞的連結會被修復；正在執行的應用程式絕不會替你關閉。
- **NAS 防護** — 無法從 SMB/NAS 執行的應用程式套件（Electron、強化執行階段、Intel、擴充功能等）會在搬移前被攔截，並顯示原因。資料仍然可以搬到 NAS。
- **應用程式內更新** — 啟動時檢查 GitHub Releases；一鍵下載 DMG、替換應用程式並重新啟動。
- **多語言** — 介面支援 14 種語言，預設跟隨系統，可在側邊欄切換；微信/QQ 專清僅在簡體中文和繁體中文介面下顯示。

## 截圖

![應用程式搬移](docs/screenshots/app-migration.png)

![資料搬移](docs/screenshots/data-migration.png)

![確認搬移](docs/screenshots/migrate-confirm.png)

![一鍵清理](docs/screenshots/cleanup.png)

![清理清單](docs/screenshots/cleanup-list.png)

![微信專清](docs/screenshots/wechat-clean.png)

![QQ 專清](docs/screenshots/qq-clean.png)

需要 macOS 14 或更新版本。完整掃描需要「完整取用磁碟」（授權一次即可）。

## 下載

從 [Releases](https://github.com/SSStingg/Papack/releases/latest) 取得 DMG，拖進「應用程式」資料夾即可。

## 建置

```sh
./build.sh   # 建置並安裝到 /Applications/Papack.app
```

## 版本紀錄

- **v1.0.3** — 後續審查修復：不可讀容器子目錄不再判空殼、空日誌回滾不再反向遷出、/private 系統路徑受保護、Dock 修復備份首次可用。
- **v1.0.2** — 全面程式碼審查後的安全強化：安裝包與未下載完殘留預設不勾、空容器需手動確認、六個主資料夾禁止誤刪、Group 設定留在本機、推測配對改為手動勾選，另有 19 項修復。已用真實應用遷移往返實測。
- **v1.0.1** — 14 種語言介面。
- **v1.0.0** — 首個版本。

## 授權

GPL-3.0。Copyright © SSStingg。
