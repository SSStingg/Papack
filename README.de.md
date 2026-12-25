<p align="center"><img src="icon1024.png" width="128" alt="Papack"></p>

# Papack

[English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Français](README.fr.md) | [Español](README.es.md) | [हिन्दी](README.hi.md) | [العربية](README.ar.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português](README.pt.md) | [Nederlands](README.nl.md) | [Русский](README.ru.md)

**Verschieben Sie Ihre Mac-Apps und deren Daten auf ein externes Laufwerk und räumen Sie den Müll weg. Kostenlos und Open Source.**

Papack ist eine native macOS-App (SwiftUI) zum Verschieben von App-Daten und zum Aufräumen:

- **Apps verschieben** — verschieben Sie eine App auf ein externes Laufwerk (USB-SSD oder NAS); ein Symlink bleibt an ihrem Platz, sodass sie wie gewohnt weiter funktioniert. Holen Sie sie jederzeit zurück; bei einem Fehler wird die gesamte Gruppe zurückgesetzt.
- **Daten verschieben** — verschieben Sie App-Daten als eine Gruppe (Container, Application Support, Caches, Protokolle, WebKit, HTTP-Speicher, gespeicherter Fensterzustand; Preferences bleiben an ihrem Platz). App und Daten müssen auf demselben Laufwerk liegen. Sandbox-Container behalten ihr lokales Gerüst, nur der Inhalt wird nach außen verlinkt.
- **Waisen-Erkennung** — übrig gebliebene Daten, deren App verschwunden ist, werden anhand von Container-Metadaten, Platzhalter-Paketen und einer vollständigen Laufwerksprüfung (App-Ordner, LaunchServices, Spotlight) erkannt, mit ihrem echten (lokalisierten) Namen angezeigt und als verwaiste Daten markiert.
- **Aufräumen mit einem Klick** — Caches, Protokolle, temporäre Dateien, Installationsprogramme, alte Versionen, Papierkorb, Build-Artefakte und mehr, nach Kategorien mit Begründung aufgelistet. Bestätigte Waisen sind standardmäßig angehakt; alles, was Anmeldedaten, Cookies oder Chatdaten enthalten könnte, wird niemals für Sie angehakt. Konten, Anmeldungen und Chatverläufe werden niemals aufgelistet. Das Aufräumen löscht nach einer zweiten Bestätigung endgültig und zeigt dann an, wie viel Speicher freigegeben wurde.
- **WeChat- / QQ-Bereinigung** — eigene Seiten bereinigen Chat-Medien und Caches nach Alter; Chat-Datenbanken, Anmeldung und Konfiguration werden niemals angefasst. Elemente wandern in den Papierkorb.
- **Update-Behandlung & Zustandsprüfung** — wenn ein Update eine verschobene App erneut auf dem internen Laufwerk installiert, führt Papack sie wieder auf das externe Laufwerk zusammen (die neuere Datei gewinnt, nichts wird endgültig gelöscht). Defekte Links werden repariert; laufende Apps werden niemals für Sie geschlossen.
- **NAS-Schutz** — App-Bundles, die nicht von SMB/NAS ausgeführt werden können (Electron, Hardened Runtime, Intel, Erweiterungen, …), werden vor dem Verschieben mit Angabe des Grundes blockiert. Daten können trotzdem auf ein NAS.
- **Updates in der App** — prüft beim Start GitHub Releases; ein Klick lädt das DMG herunter, ersetzt die App und startet sie neu.
- **Mehrsprachig** — die Oberfläche ist in 14 Sprachen verfügbar, folgt standardmäßig der Systemsprache und kann in der Seitenleiste umgeschaltet werden; die WeChat-/QQ-Bereinigung wird nur in der vereinfachten und der traditionellen chinesischen Oberfläche angezeigt.

## Bildschirmfotos

![Apps verschieben](docs/screenshots/app-migration.png)

![Daten verschieben](docs/screenshots/data-migration.png)

![Verschieben bestätigen](docs/screenshots/migrate-confirm.png)

![Aufräumen mit einem Klick](docs/screenshots/cleanup.png)

![Aufräumliste](docs/screenshots/cleanup-list.png)

![WeChat-Bereinigung](docs/screenshots/wechat-clean.png)

![QQ-Bereinigung](docs/screenshots/qq-clean.png)

Erfordert macOS 14 oder neuer. Für vollständige Scans ist Festplattenvollzugriff erforderlich (einmalig zu gewähren).

## Download

Holen Sie sich das DMG von [Releases](https://github.com/SSStingg/Papack/releases/latest) und ziehen Sie es in den Ordner Programme.

## Erstellen

```sh
./build.sh   # erstellen und in /Applications/Papack.app installieren
```

## Änderungsverlauf

- **v1.0.3** — Follow-up audit fixes: unreadable container subfolders are never treated as empty shells, empty-journal rollback no longer relinks local data away, system paths under /private are protected, and Dock repair backup works on first use.
- **v1.0.2** — Sicherheitsverbesserungen nach vollständigem Code-Audit: Installer und unfertige Downloads standardmäßig nicht ausgewählt, leere Container nur manuell, zentrale Home-Ordner vor Löschung geschützt, Group-Container-Einstellungen bleiben intern, vermutete Zuordnungen nur per Opt-in, plus 19 weitere Fixes. Mit echten App-Migrationen hin und zurück verifiziert.
- **v1.0.1** — Oberfläche in 14 Sprachen.
- **v1.0.0** — Erste Veröffentlichung.

## Lizenz

GPL-3.0. Copyright © SSStingg.
