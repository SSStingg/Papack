<p align="center"><img src="icon1024.png" width="128" alt="Papack"></p>

# Papack

**[English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Français](README.fr.md) | [Español](README.es.md) | [हिन्दी](README.hi.md) | [العربية](README.ar.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português](README.pt.md) | [Nederlands](README.nl.md) | [Русский](README.ru.md)**

**Mova seus apps do Mac e os dados deles para um disco externo e limpe o lixo. Grátis e de código aberto.**

O Papack é um app nativo de macOS (SwiftUI) para mover dados de apps e fazer limpeza:

- **Mover apps** — mova um app para um disco externo (SSD USB ou NAS); um symlink fica no lugar, então ele continua funcionando normalmente. Traga de volta quando quiser; qualquer falha reverte o grupo inteiro.
- **Mover dados** — mova os dados de um app como um único grupo (containers, Application Support, caches, logs, WebKit, armazenamento HTTP, estado de janela salvo; as Preferences ficam no lugar). App e dados precisam estar no mesmo disco. Containers sandbox mantêm a estrutura local; só o conteúdo é vinculado para fora.
- **Reconhecimento de órfãos** — dados restantes cujo app não existe mais são identificados por metadados do container, pacotes placeholder e uma verificação completa do disco (pastas de apps, LaunchServices, Spotlight), exibidos com o nome real (localizado) e marcados como dados órfãos.
- **Limpeza em um clique** — caches, logs, arquivos temporários, instaladores, versões antigas, lixeira, artefatos de build e muito mais, listados por categoria com os motivos. Órfãos confirmados já vêm marcados por padrão; qualquer item que possa conter logins, cookies ou dados de conversa nunca é marcado por você. Contas, logins e históricos de conversa nunca são listados. A limpeza apaga permanentemente após uma segunda confirmação e depois mostra quanto espaço foi liberado.
- **Limpeza do WeChat / QQ** — páginas dedicadas limpam mídias de conversa e caches por idade; bancos de dados de conversa, login e configuração nunca são tocados. Os itens vão para a Lixeira.
- **Atualizações e verificação de integridade** — se uma atualização reinstalar um app movido no disco interno, o Papack o mescla de volta para o disco externo (o arquivo mais recente vence, nada é apagado permanentemente). Links quebrados são reparados; apps em execução nunca são fechados por você.
- **Proteção para NAS** — bundles de apps que não conseguem rodar a partir de SMB/NAS (Electron, hardened runtime, Intel, extensões, …) são bloqueados antes da mudança, com o motivo exibido. Os dados ainda podem ir para um NAS.
- **14 idiomas** — interface em 14 idiomas, seguindo por padrão o idioma do sistema; troque quando quiser na barra lateral. As páginas de limpeza do WeChat / QQ só aparecem em chinês simplificado e tradicional.
- **Atualizações no app** — verifica o GitHub Releases ao abrir; um clique baixa o DMG, substitui o app e reinicia.

## Capturas de tela

![Mover apps](docs/screenshots/app-migration.png)

![Mover dados](docs/screenshots/data-migration.png)

![Confirmar mudança](docs/screenshots/migrate-confirm.png)

![Limpeza em um clique](docs/screenshots/cleanup.png)

![Lista de limpeza](docs/screenshots/cleanup-list.png)

![Limpeza do WeChat](docs/screenshots/wechat-clean.png)

![Limpeza do QQ](docs/screenshots/qq-clean.png)

Requer macOS 14+. O Full Disk Access é necessário para varreduras completas (conceda uma vez).

## Download

Baixe o DMG em [Releases](https://github.com/SSStingg/Papack/releases/latest) e arraste para Applications.

## Build

```sh
./build.sh   # build and install to /Applications/Papack.app
```

## Histórico

- **v1.0.3** — Follow-up audit fixes: unreadable container subfolders are never treated as empty shells, empty-journal rollback no longer relinks local data away, system paths under /private are protected, and Dock repair backup works on first use.
- **v1.0.2** — Reforço de segurança após auditoria completa: instaladores e downloads inacabados desmarcados por padrão, contêineres vazios com confirmação manual, pastas principais protegidas, configurações de contêineres de grupo no disco interno, pareamentos presumidos opcionais e mais 19 correções. Verificado com migrações reais de ida e volta.
- **v1.0.1** — Interface em 14 idiomas.
- **v1.0.0** — Primeira versão.

## Licença

GPL-3.0. Copyright © SSStingg.
