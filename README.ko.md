<p align="center"><img src="icon1024.png" width="128" alt="Papack"></p>

# Papack

[English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Français](README.fr.md) | [Español](README.es.md) | [हिन्दी](README.hi.md) | [العربية](README.ar.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português](README.pt.md) | [Nederlands](README.nl.md) | [Русский](README.ru.md)

**Mac 앱과 그 데이터를 외장 드라이브로 옮기고, 불필요한 파일을 정리하세요. 무료 오픈 소스입니다.**

Papack은 앱 데이터 이동과 정리를 위한 네이티브 macOS 앱(SwiftUI)입니다:

- **앱 이동** — 앱을 외장 드라이브(USB SSD 또는 NAS)로 옮깁니다. 원래 위치에는 심볼릭 링크가 남아 평소처럼 계속 사용할 수 있습니다. 언제든지 되돌릴 수 있으며, 어느 단계에서든 실패하면 전체 그룹이 롤백됩니다.
- **데이터 이동** — 앱 데이터를 한 그룹으로 옮깁니다(컨테이너, Application Support, 캐시, 로그, WebKit, HTTP 저장소, 저장된 창 상태. Preferences는 그대로 둡니다). 앱과 데이터는 같은 드라이브에 있어야 합니다. 샌드박스 컨테이너는 로컬 골격을 유지하고 내용만 링크됩니다.
- **고아 데이터 식별** — 앱이 사라진 잔여 데이터는 컨테이너 메타데이터, 플레이스홀더 패키지, 전체 디스크 검사(앱 폴더, LaunchServices, Spotlight)로 식별되며, 실제(현지화된) 이름으로 표시되고 고아 데이터로 표시됩니다.
- **원클릭 정리** — 캐시, 로그, 임시 파일, 설치 프로그램, 이전 버전, 휴지통, 빌드 산출물 등을 카테고리별로 이유와 함께 나열합니다. 확인된 고아 데이터는 기본으로 선택됩니다. 로그인 정보, 쿠키, 채팅 데이터가 들어 있을 수 있는 항목은 절대 자동으로 선택되지 않습니다. 계정, 로그인, 채팅 기록은 목록에 오르지 않습니다. 정리는 두 번째 확인 후 영구 삭제되며, 확보된 용량을 보여줍니다.
- **WeChat / QQ 정리** — 전용 페이지에서 기간별로 채팅 미디어와 캐시를 정리합니다. 채팅 데이터베이스, 로그인, 설정은 절대 건드리지 않습니다. 항목은 휴지통으로 이동합니다.
- **업데이트 처리 및 상태 점검** — 업데이트로 이동한 앱이 내장 디스크에 다시 설치되면, Papack이 외장 드라이브로 다시 병합합니다(더 새로운 파일이 우선하며, 영구 삭제되는 것은 없습니다). 끊어진 링크는 복구되고, 실행 중인 앱은 임의로 닫히지 않습니다.
- **NAS 보호** — SMB/NAS에서 실행할 수 없는 앱 번들(Electron, Hardened Runtime, Intel, 확장 프로그램 등)은 이동 전에 이유와 함께 차단됩니다. 데이터는 NAS로 옮길 수 있습니다.
- **앱 내 업데이트** — 실행 시 GitHub Releases를 확인합니다. 한 번의 클릭으로 DMG를 다운로드하고, 앱을 교체한 뒤 다시 시작합니다.
- **다국어 지원** — 인터페이스는 14개 언어를 지원하며, 기본값은 시스템 언어를 따르고, 사이드바에서 전환할 수 있습니다. WeChat/QQ 정리는 간체 중국어와 번체 중국어 인터페이스에서만 표시됩니다.

## 스크린샷

![앱 이동](docs/screenshots/app-migration.png)

![데이터 이동](docs/screenshots/data-migration.png)

![이동 확인](docs/screenshots/migrate-confirm.png)

![원클릭 정리](docs/screenshots/cleanup.png)

![정리 목록](docs/screenshots/cleanup-list.png)

![WeChat 정리](docs/screenshots/wechat-clean.png)

![QQ 정리](docs/screenshots/qq-clean.png)

macOS 14 이상이 필요합니다. 전체 검사를 하려면 전체 디스크 접근 권한이 필요합니다(한 번만 허용하면 됩니다).

## 다운로드

[Releases](https://github.com/SSStingg/Papack/releases/latest)에서 DMG를 받아 응용 프로그램 폴더로 드래그하세요.

## 빌드

```sh
./build.sh   # 빌드하여 /Applications/Papack.app에 설치
```

## 변경 기록

- **v1.0.3** — Follow-up audit fixes: unreadable container subfolders are never treated as empty shells, empty-journal rollback no longer relinks local data away, system paths under /private are protected, and Dock repair backup works on first use.
- **v1.0.2** — 전체 코드 감사 기반 안전 강화: 설치 파일과 미완료 다운로드는 기본 선택 해제, 빈 컨테이너는 수동 확인, 주요 홈 폴더 삭제 보호, 그룹 컨테이너 설정은 내장 디스크에 유지, 추측 페어링은 선택 사항, 그 외 19개 수정. 실제 앱 마이그레이션 왕복으로 검증.
- **v1.0.1** — 14개 언어 UI.
- **v1.0.0** — 첫 릴리스.

## 라이선스

GPL-3.0. Copyright © SSStingg.
