<p align="center"><img src="icon1024.png" width="128" alt="Papack"></p>

# Papack

[English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Français](README.fr.md) | [Español](README.es.md) | [हिन्दी](README.hi.md) | [العربية](README.ar.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português](README.pt.md) | [Nederlands](README.nl.md) | [Русский](README.ru.md)

**Déplacez vos applications Mac et leurs données vers un disque externe, et faites le ménage. Gratuit et open source.**

Papack est une application macOS native (SwiftUI) pour déplacer les données des applications et faire du nettoyage :

- **Déplacement d'applications** — déplacez une application vers un disque externe (SSD USB ou NAS) ; un lien symbolique reste en place, elle continue donc de fonctionner comme d'habitude. Remettez-la en place à tout moment ; en cas d'échec, tout le groupe est restauré.
- **Déplacement de données** — déplacez les données d'une application en un seul groupe (conteneurs, Application Support, caches, journaux, WebKit, stockage HTTP, état des fenêtres enregistré ; les Preferences restent en place). L'application et ses données doivent se trouver sur le même disque. Les conteneurs sandbox conservent leur squelette local, seul leur contenu est lié vers l'extérieur.
- **Reconnaissance des orphelins** — les données restantes dont l'application a disparu sont identifiées grâce aux métadonnées du conteneur, aux paquets fictifs et à une vérification complète du disque (dossiers d'applications, LaunchServices, Spotlight), affichées sous leur vrai nom (localisé) et marquées comme données orphelines.
- **Nettoyage en un clic** — caches, journaux, fichiers temporaires, programmes d'installation, anciennes versions, corbeille, artefacts de compilation et plus encore, listés par catégorie avec les raisons. Les orphelins confirmés sont cochés par défaut ; tout ce qui peut contenir des identifiants, des cookies ou des données de discussion n'est jamais coché pour vous. Les comptes, identifiants et historiques de discussion ne sont jamais listés. Le nettoyage supprime définitivement après une seconde confirmation, puis indique l'espace libéré.
- **Nettoyage WeChat / QQ** — des pages dédiées nettoient les médias de discussion et les caches selon leur ancienneté ; les bases de données de discussion, les identifiants et la configuration ne sont jamais touchés. Les éléments vont à la corbeille.
- **Gestion des mises à jour et contrôle de santé** — si une mise à jour réinstalle une application déplacée sur le disque interne, Papack la fusionne à nouveau vers le disque externe (le fichier le plus récent l'emporte, rien n'est supprimé définitivement). Les liens cassés sont réparés ; les applications en cours d'exécution ne sont jamais fermées pour vous.
- **Protection NAS** — les paquets d'applications qui ne peuvent pas s'exécuter depuis SMB/NAS (Electron, hardened runtime, Intel, extensions, …) sont bloqués avant le déplacement, avec la raison affichée. Les données peuvent toujours aller sur un NAS.
- **Mises à jour dans l'application** — vérifie GitHub Releases au lancement ; un clic télécharge le DMG, remplace l'application et redémarre.
- **Multilingue** — l'interface est disponible en 14 langues, suit la langue du système par défaut et peut être changée depuis la barre latérale ; le nettoyage WeChat/QQ ne s'affiche que dans les interfaces en chinois simplifié et en chinois traditionnel.

## Captures d'écran

![Déplacement d'applications](docs/screenshots/app-migration.png)

![Déplacement de données](docs/screenshots/data-migration.png)

![Confirmer le déplacement](docs/screenshots/migrate-confirm.png)

![Nettoyage en un clic](docs/screenshots/cleanup.png)

![Liste de nettoyage](docs/screenshots/cleanup-list.png)

![Nettoyage WeChat](docs/screenshots/wechat-clean.png)

![Nettoyage QQ](docs/screenshots/qq-clean.png)

Nécessite macOS 14 ou ultérieur. L'accès complet au disque est nécessaire pour des analyses complètes (à accorder une seule fois).

## Téléchargement

Récupérez le DMG depuis [Releases](https://github.com/SSStingg/Papack/releases/latest) et glissez-le dans Applications.

## Compilation

```sh
./build.sh   # compiler et installer dans /Applications/Papack.app
```

## Historique

- **v1.0.3** — Follow-up audit fixes: unreadable container subfolders are never treated as empty shells, empty-journal rollback no longer relinks local data away, system paths under /private are protected, and Dock repair backup works on first use.
- **v1.0.2** — Renforcement de la sécurité après audit complet : installeurs et téléchargements inachevés décochés par défaut, conteneurs vides à confirmer manuellement, dossiers principaux protégés, réglages des conteneurs de groupe conservés sur le disque interne, appariements supposés en opt-in, plus 19 correctifs. Vérifié par des migrations réelles aller-retour.
- **v1.0.1** — Interface en 14 langues.
- **v1.0.0** — Première version.

## Licence

GPL-3.0. Copyright © SSStingg.
