<p align="center"><img src="icon1024.png" width="128" alt="Papack"></p>

# Papack

[English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Français](README.fr.md) | [Español](README.es.md) | [हिन्दी](README.hi.md) | [العربية](README.ar.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português](README.pt.md) | [Nederlands](README.nl.md) | [Русский](README.ru.md)

**Mueve tus aplicaciones de Mac y sus datos a un disco externo, y limpia la basura. Gratis y de código abierto.**

Papack es una aplicación nativa de macOS (SwiftUI) para mover datos de aplicaciones y hacer limpieza:

- **Mover aplicaciones** — mueve una aplicación a un disco externo (SSD USB o NAS); en su lugar queda un enlace simbólico, así que sigue funcionando como siempre. Vuelve a traerla cuando quieras; si algo falla, todo el grupo se revierte.
- **Mover datos** — mueve los datos de una aplicación como un solo grupo (contenedores, Application Support, cachés, registros, WebKit, almacenamiento HTTP, estado de ventanas guardado; Preferences se queda donde está). La aplicación y los datos deben estar en el mismo disco. Los contenedores sandbox conservan su estructura local, solo se enlaza el contenido hacia fuera.
- **Reconocimiento de huérfanos** — los datos residuales cuya aplicación ya no existe se identifican mediante los metadatos del contenedor, paquetes de marcador de posición y una comprobación completa del disco (carpetas de aplicaciones, LaunchServices, Spotlight), se muestran con su nombre real (localizado) y se marcan como datos huérfanos.
- **Limpieza con un clic** — cachés, registros, archivos temporales, instaladores, versiones antiguas, papelera, artefactos de compilación y más, listados por categoría con sus motivos. Los huérfanos confirmados vienen marcados por defecto; todo lo que pueda contener inicios de sesión, cookies o datos de chat nunca se marca por ti. Las cuentas, inicios de sesión y registros de chat nunca aparecen en la lista. La limpieza elimina de forma permanente tras una segunda confirmación y luego muestra cuánto espacio se liberó.
- **Limpieza de WeChat / QQ** — páginas dedicadas limpian los archivos multimedia de chat y las cachés según su antigüedad; las bases de datos de chat, el inicio de sesión y la configuración nunca se tocan. Los elementos van a la Papelera.
- **Gestión de actualizaciones y revisión de estado** — si una actualización reinstala una aplicación movida en el disco interno, Papack la vuelve a fusionar en el disco externo (gana el archivo más reciente, nada se elimina de forma permanente). Los enlaces rotos se reparan; las aplicaciones en ejecución nunca se cierran por ti.
- **Protección NAS** — los paquetes de aplicaciones que no pueden ejecutarse desde SMB/NAS (Electron, hardened runtime, Intel, extensiones, …) se bloquean antes de moverlos, mostrando el motivo. Los datos sí pueden ir a un NAS.
- **Actualizaciones dentro de la aplicación** — comprueba GitHub Releases al iniciar; con un clic descarga el DMG, reemplaza la aplicación y la reinicia.
- **Multilingüe** — la interfaz está disponible en 14 idiomas, sigue el idioma del sistema por defecto y se puede cambiar desde la barra lateral; la limpieza de WeChat/QQ solo se muestra en las interfaces en chino simplificado y chino tradicional.

## Capturas de pantalla

![Mover aplicaciones](docs/screenshots/app-migration.png)

![Mover datos](docs/screenshots/data-migration.png)

![Confirmar traslado](docs/screenshots/migrate-confirm.png)

![Limpieza con un clic](docs/screenshots/cleanup.png)

![Lista de limpieza](docs/screenshots/cleanup-list.png)

![Limpieza de WeChat](docs/screenshots/wechat-clean.png)

![Limpieza de QQ](docs/screenshots/qq-clean.png)

Requiere macOS 14 o posterior. Se necesita Acceso total al disco para análisis completos (se concede una sola vez).

## Descarga

Consigue el DMG desde [Releases](https://github.com/SSStingg/Papack/releases/latest) y arrástralo a Aplicaciones.

## Compilación

```sh
./build.sh   # compilar e instalar en /Applications/Papack.app
```

## Historial

- **v1.0.3** — Follow-up audit fixes: unreadable container subfolders are never treated as empty shells, empty-journal rollback no longer relinks local data away, system paths under /private are protected, and Dock repair backup works on first use.
- **v1.0.2** — Refuerzo de seguridad tras una auditoría completa: instaladores y descargas sin terminar desmarcados por defecto, contenedores vacíos con confirmación manual, carpetas principales protegidas, ajustes de contenedores de grupo en el disco interno, emparejamientos supuestos opcionales y 19 correcciones más. Verificado con migraciones reales de ida y vuelta.
- **v1.0.1** — Interfaz en 14 idiomas.
- **v1.0.0** — Primera versión.

## Licencia

GPL-3.0. Copyright © SSStingg.
