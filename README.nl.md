<p align="center"><img src="icon1024.png" width="128" alt="Papack"></p>

# Papack

**[English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Français](README.fr.md) | [Español](README.es.md) | [हिन्दी](README.hi.md) | [العربية](README.ar.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português](README.pt.md) | [Nederlands](README.nl.md) | [Русский](README.ru.md)**

**Verplaats je Mac-apps en hun gegevens naar een externe schijf en ruim de rommel op. Gratis en open source.**

Papack is een native macOS-app (SwiftUI) voor het verplaatsen en opruimen van appgegevens:

- **Apps verplaatsen** — verplaats een app naar een externe schijf (USB-SSD of NAS); er blijft een symlink achter, zodat de app gewoon blijft werken. Verplaats hem op elk moment terug; bij elke fout wordt de hele groep teruggedraaid.
- **Gegevens verplaatsen** — verplaats appgegevens als één groep (containers, Application Support, caches, logs, WebKit, HTTP-opslag, bewaarde vensterstatus; Preferences blijven staan). App en gegevens moeten op dezelfde schijf staan. Sandboxcontainers behouden hun lokale skelet, alleen de inhoud wordt naar buiten gelinkt.
- **Weesherkenning** — achtergebleven gegevens waarvan de app verdwenen is, worden herkend aan containermetadata, placeholderpakketten en een volledige schijfcontrole (appmappen, LaunchServices, Spotlight), getoond met hun echte (gelokaliseerde) naam en gemarkeerd als weesgegevens.
- **Opruimen met één klik** — caches, logs, tijdelijke bestanden, installers, oude versies, prullenbak, buildartefacten en meer, per categorie vermeld met redenen. Bevestigde wezen zijn standaard aangevinkt; alles wat mogelijk inloggegevens, cookies of chatgegevens bevat, wordt nooit voor je aangevinkt. Account-, inlog- en chatgeschiedenissen worden nooit vermeld. Opruimen verwijdert definitief na een tweede bevestiging en toont daarna hoeveel ruimte is vrijgemaakt.
- **WeChat- / QQ-opruiming** — speciale pagina's ruimen chatmedia en caches op naar leeftijd; chatdatabases, inloggegevens en configuratie worden nooit aangeraakt. Items gaan naar de Prullenbak.
- **Updateafhandeling en gezondheidscontrole** — als een update een verplaatste app opnieuw op de interne schijf installeert, voegt Papack hem weer samen naar de externe schijf (het nieuwste bestand wint, niets wordt definitief verwijderd). Kapotte links worden hersteld; actieve apps worden nooit voor je gesloten.
- **NAS-bewaking** — appbundles die niet vanaf SMB/NAS kunnen draaien (Electron, hardened runtime, Intel, extensies, …) worden vóór het verplaatsen geblokkeerd, met vermelding van de reden. Gegevens kunnen wel naar een NAS.
- **14 talen** — interface in 14 talen, volgt standaard je systeemtaal; wissel op elk moment in de zijbalk. De opruimpagina's voor WeChat / QQ worden alleen in vereenvoudigd en traditioneel Chinees getoond.
- **Updates in de app** — controleert bij het starten op GitHub Releases; één klik downloadt de DMG, vervangt de app en start opnieuw.

## Schermafbeeldingen

![Apps verplaatsen](docs/screenshots/app-migration.png)

![Gegevens verplaatsen](docs/screenshots/data-migration.png)

![Verplaatsing bevestigen](docs/screenshots/migrate-confirm.png)

![Opruimen met één klik](docs/screenshots/cleanup.png)

![Opruimlijst](docs/screenshots/cleanup-list.png)

![WeChat-opruiming](docs/screenshots/wechat-clean.png)

![QQ-opruiming](docs/screenshots/qq-clean.png)

Vereist macOS 14+. Full Disk Access is nodig voor volledige scans (eenmalig toestaan).

## Downloaden

Haal de DMG op bij [Releases](https://github.com/SSStingg/Papack/releases/latest) en sleep hem naar Applications.

## Bouwen

```sh
./build.sh   # build and install to /Applications/Papack.app
```

## Wijzigingen

- **v1.0.3** — Follow-up audit fixes: unreadable container subfolders are never treated as empty shells, empty-journal rollback no longer relinks local data away, system paths under /private are protected, and Dock repair backup works on first use.
- **v1.0.2** — Beveiligingsverbeteringen na volledige code-audit: installers en onvoltooide downloads standaard niet aangevinkt, lege containers alleen handmatig, belangrijke thuismappen beschermd tegen verwijderen, groepscontainerinstellingen blijven intern, vermoede koppelingen opt-in, plus 19 andere fixes. Geverifieerd met echte app-migraties heen en terug.
- **v1.0.1** — Interface in 14 talen.
- **v1.0.0** — Eerste release.

## Licentie

GPL-3.0. Copyright © SSStingg.
