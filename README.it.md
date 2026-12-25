<p align="center"><img src="icon1024.png" width="128" alt="Papack"></p>

# Papack

**[English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Français](README.fr.md) | [Español](README.es.md) | [हिन्दी](README.hi.md) | [العربية](README.ar.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português](README.pt.md) | [Nederlands](README.nl.md) | [Русский](README.ru.md)**

**Sposta le tue app Mac e i loro dati su un disco esterno e fai pulizia. Gratuito e open source.**

Papack è un'app macOS nativa (SwiftUI) per spostare i dati delle app e fare pulizia:

- **Spostamento app** — sposta un'app su un disco esterno (SSD USB o NAS); al suo posto resta un symlink, così continua a funzionare come sempre. Riportala indietro quando vuoi; in caso di errore l'intero gruppo viene ripristinato.
- **Spostamento dati** — sposta i dati di un'app come un unico gruppo (container, Application Support, cache, log, WebKit, storage HTTP, stato delle finestre salvato; le Preferences restano al loro posto). App e dati devono trovarsi sullo stesso disco. I container sandbox mantengono la struttura locale, viene collegato all'esterno solo il contenuto.
- **Riconoscimento orfani** — i dati residui la cui app non c'è più vengono identificati tramite metadati del container, pacchetti segnaposto e un controllo completo del disco (cartelle app, LaunchServices, Spotlight), mostrati con il loro nome reale (localizzato) e contrassegnati come dati orfani.
- **Pulizia in un clic** — cache, log, file temporanei, installer, vecchie versioni, cestino, artefatti di build e altro, elencati per categoria con le motivazioni. Gli orfani confermati sono selezionati per impostazione predefinita; ciò che può contenere accessi, cookie o dati di chat non viene mai selezionato per te. Account, accessi e cronologie chat non vengono mai elencati. La pulizia elimina definitivamente dopo una seconda conferma, poi mostra quanto spazio è stato liberato.
- **Pulizia WeChat / QQ** — pagine dedicate puliscono media delle chat e cache in base all'età; database delle chat, accesso e configurazione non vengono mai toccati. Gli elementi vanno nel Cestino.
- **Gestione aggiornamenti e controllo integrità** — se un aggiornamento reinstalla un'app spostata sul disco interno, Papack la riunisce sul disco esterno (vince il file più recente, nulla viene eliminato definitivamente). I link rotti vengono riparati; le app in esecuzione non vengono mai chiuse per te.
- **Protezione NAS** — i bundle app che non possono essere eseguiti da SMB/NAS (Electron, hardened runtime, Intel, estensioni, …) vengono bloccati prima dello spostamento, con la motivazione mostrata. I dati possono comunque andare su un NAS.
- **14 lingue** — interfaccia in 14 lingue, per impostazione predefinita segue la lingua di sistema; cambiala quando vuoi dalla barra laterale. Le pagine di pulizia WeChat / QQ sono visibili solo in cinese semplificato e tradizionale.
- **Aggiornamenti in-app** — controlla GitHub Releases all'avvio; un clic scarica il DMG, sostituisce l'app e la riavvia.

## Screenshot

![Spostamento app](docs/screenshots/app-migration.png)

![Spostamento dati](docs/screenshots/data-migration.png)

![Conferma spostamento](docs/screenshots/migrate-confirm.png)

![Pulizia in un clic](docs/screenshots/cleanup.png)

![Elenco pulizia](docs/screenshots/cleanup-list.png)

![Pulizia WeChat](docs/screenshots/wechat-clean.png)

![Pulizia QQ](docs/screenshots/qq-clean.png)

Richiede macOS 14+. Per scansioni complete è necessario Full Disk Access (concedilo una volta).

## Download

Scarica il DMG da [Releases](https://github.com/SSStingg/Papack/releases/latest) e trascinalo in Applications.

## Build

```sh
./build.sh   # build and install to /Applications/Papack.app
```

## Cronologia

- **v1.0.3** — Follow-up audit fixes: unreadable container subfolders are never treated as empty shells, empty-journal rollback no longer relinks local data away, system paths under /private are protected, and Dock repair backup works on first use.
- **v1.0.2** — Rafforzamento della sicurezza dopo un audit completo: installer e download incompleti deselezionati per impostazione predefinita, contenitori vuoti con conferma manuale, cartelle principali protette, impostazioni dei contenitori di gruppo sul disco interno, abbinamenti presunti opt-in e altre 19 correzioni. Verificato con migrazioni reali andata e ritorno.
- **v1.0.1** — Interfaccia in 14 lingue.
- **v1.0.0** — Prima versione.

## Licenza

GPL-3.0. Copyright © SSStingg.
