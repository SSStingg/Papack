<p align="center"><img src="icon1024.png" width="128" alt="Papack"></p>

# Papack

**[English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Français](README.fr.md) | [Español](README.es.md) | [हिन्दी](README.hi.md) | [العربية](README.ar.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português](README.pt.md) | [Nederlands](README.nl.md) | [Русский](README.ru.md)**

**macOS 应用数据搬家与清理：把应用和数据迁到外置硬盘，一键清理垃圾。免费、开源。**

Papack 是原生 macOS 应用（SwiftUI），解决内置盘不够用的问题：

- **应用迁移**：把应用迁到外置硬盘（USB 固态或 NAS），原位置留符号链接照常使用；可迁回，任一项失败整组回滚。
- **数据迁移**：数据整组迁移（沙盒容器、Application Support、缓存、日志、WebKit、网站存储、窗口状态；设置 Preferences 不动）。应用与数据必须在同一块硬盘。沙盒容器保留本机骨架，只链接内容。
- **孤儿识别**：本体已删的残留数据，靠容器元数据、占位包与全盘核对（应用目录、LaunchServices、Spotlight）识别，显示真实中文名并标「孤儿数据·本体已删」，确证孤儿默认勾选可闭眼删。
- **一键清理**：缓存、日志、临时文件、安装包、旧版本、废纸篓、构建产物等分类列清单并写明理由。可能含登录、Cookie、聊天数据的整项默认不勾；账号、登录、聊天记录绝不列。二次确认后彻底删除，清完显示释放了多少。
- **微信 / QQ 专清**：按时间清聊天媒体与缓存；聊天数据库、登录、配置绝不碰；移入废纸篓可恢复。
- **更新处理与健康检查**：已迁移应用被更新装回内置盘变双份时，自动合并迁回外置盘（同名选较新、不永久删除）；断链自动修复；运行中的应用绝不擅自关闭。
- **NAS 拦截**：在 SMB/NAS 上跑不了的本体（Electron、强化运行时、Intel、扩展类等）迁移前提前拦截并说明原因；数据仍可迁 NAS。
- **14 种语言**：英文、简体中文、繁体中文、日语、韩语、法语、西班牙语、印地语、阿拉伯语（RTL）、德语、意大利语、葡萄牙语、荷兰语、俄语。默认跟随系统语言，侧栏可随时切换；微信 / QQ 专清只在简繁中文下显示。
- **在线升级**：启动检测 GitHub Release，有更新点一下下载 DMG 替换重启。

## 界面

![应用迁移](docs/screenshots/app-migration.png)

![数据迁移](docs/screenshots/data-migration.png)

![确认迁移](docs/screenshots/migrate-confirm.png)

![一键清理](docs/screenshots/cleanup.png)

![清理清单](docs/screenshots/cleanup-list.png)

![微信专清](docs/screenshots/wechat-clean.png)

![QQ专清](docs/screenshots/qq-clean.png)

需要 macOS 14+。完整扫描需要「完全磁盘访问」权限（授权一次）。

## 下载

到 [Releases](https://github.com/SSStingg/Papack/releases/latest) 下载 DMG，拖进「应用程序」即可。

## 构建

```sh
./build.sh   # 编译并安装到 /Applications/Papack.app
```

## 版本记录

- **v1.0.3** — 后续审查修复：不可读容器子目录不再判空壳、空日志回滚不再反向迁出、/private 系统路径受保护、Dock 修复备份首次可用。
- **v1.0.2** — 全面代码审查后的安全加固：安装包与未下载完残留默认不勾、空容器需手动确认、六个主文件夹禁止误删、Group 设置留在本机、推测配对改为手动勾选，另有 19 项修复。已用真实应用迁移往返实测。
- **v1.0.1** — 14 种语言界面。
- **v1.0.0** — 首个版本。

## 协议

GPL-3.0。Copyright © SSStingg。


