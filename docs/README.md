# Documentación del fork (rfloresmolina)

Este repositorio es un fork de [miaui-cfw/MiaUI-GPU-RG35XX](https://github.com/miaui-cfw/MiaUI-GPU-RG35XX), la MiaUI oficial para la Anbernic RG35XX original. Va sobre **MiaUI v3.0.0** y le agrega dos cosas: **modo host USB** y **salida HDMI**.

## Qué agrega este fork

| Función | Qué hace | Archivos principales |
|---|---|---|
| **Pendrives** | Se montan solos en `/tmp/usb`; "Expulsar USB" en Quick Menu → Red | `usbhostd.sh` |
| **Mandos USB y receptores 2.4 GHz** | Jugadores 2-4 (o 1-3), conectables en caliente, manejan los menús | `usbhostd.sh`, `api.c`, `platform.c`, `minarch.c` |
| **Ethernet USB** | DHCP o IP fija (`ethernet.conf`) | `usbhostd.sh` |
| **WiFi USB** | RTL8188EUS / RTL8723BU; elegir red y clave desde Quick Menu → Red → Red WiFi | `usbhostd.sh`, `wpa_supplicant`, `quickmenu.c`, `keyboard.c` |
| **Teclados MIDI / audio USB** | Carga `snd-usb-audio` | `usbhostd.sh` |
| **HDMI** | Espejo de la pantalla en la TV y sonido por HDMI | `hdmid.sh`, `S08hdmi`, `msettings.c` |
| **USB Diag** | Informe de diagnóstico del puerto USB (`/userdata/usb-diag.txt`) | `Tools/USB Diag.pak` |
| **Parche del cargador** | Umbral 4300 → 3800 mV (kernel compilado) | `src/kernel-rg35xx/patches/0027-*` |
| **Teclado y mouse USB** | Menús con flechas/Enter/Esc y rueda/clics; en DOS y computadores, teclado completo y mouse directo al juego (F12 = menú) | `api.c`, `minarch.c` |
| **Y INFO y trucos** | Ficha del juego con Y (lee `Roms/<sistema>/.media/<juego>.txt`) y menú **Trucos** en el juego (archivos `.cht` en `/userdata/Cheats`). Tomado del [MiaUI RG35XX Unofficial Update Pack](https://github.com/v3n0m3n0/MiaUI-RG35XX-Unofficial-Update-Pack) v1.0.0 de Kamil Brokowski (@v3n0m3n0), **GPL-3.0** | `gameinfo.c`, `cheats.c`, `minui.c`, `minarch.c` |

**Elegir qué usar:** en **Quick Menu → Ajustes**, *Modo host USB* y *Salida HDMI* encienden o apagan cada función al instante, y la elección se mantiene al reiniciar (archivos `usbhost-off` / `hdmi-off` en `/userdata/Profile`). Apagado, su servicio no corre y sus opciones desaparecen del menú.

**Estado:** compila y pasa las pruebas automáticas, pero **todavía no se ha probado en la consola**.

## Guías

- [GUIA-USB-HOST-CONSOLA.md](GUIA-USB-HOST-CONSOLA.md): paso a paso para compilar, instalar y probar todo en la consola (USB y HDMI), y qué informes traer.
- [MODULOS.md](MODULOS.md): cómo está dividido el fork en módulos (`hdmi`, `usbhost`, `pads`, `keyboard`, `wifi`, `charger`) y cómo sacar cada uno como un PR aparte para la MiaUI oficial.

## Ramas

| Rama | Para qué |
|---|---|
| `main` | Copia exacta de la MiaUI oficial. **No hacer commits aquí.** |
| `claude/optimistic-keller-gccpvo` | Todo el trabajo del fork (USB, WiFi, HDMI). Es la que se compila e instala. PR #1. |

## Cuando salga una versión nueva de MiaUI (v4, etc.)

1. En GitHub: **Sync fork → Update branch** en `main` (o pedírselo a Claude).
2. Juntar `main` con la rama de trabajo y resolver conflictos:

   ```bash
   git checkout claude/optimistic-keller-gccpvo && git merge main
   ```

3. Compilar, probar e instalar sobre la consola ya actualizada a la versión nueva.

Los conflictos, si los hay, aparecen en los pocos archivos que el fork comparte con el oficial: `quickmenu.c`, `api.c`, `platform.c`, `minarch.c`, `msettings.c` y los textos (`i18n_strings.h`, `lang/es.h`). Lo demás está en archivos propios. Después de juntar, `python3 fork/split.py check` confirma que las marcas de módulos siguen en orden.

## Dónde está cada cosa

| Ruta | Contenido |
|---|---|
| `skeleton/SYSTEM/usr/sbin/usbhostd.sh` | Daemon del modo host USB |
| `skeleton/SYSTEM/usr/bin/hdmid.sh` | Daemon de HDMI |
| `skeleton/SYSTEM/etc/init.d/S08hdmi`, `S09usbhost` | Arranque de los dos daemons |
| `skeleton/ROMS/Tools/USB Diag.pak/` | Herramienta de diagnóstico |
| `src/minui/keyboard.c` | Teclado en pantalla (Colecciones y WiFi) |
| `src/usbhost/test-usbhostd.sh` | Pruebas de `usbhostd` (sin consola) |
| `src/wifi/build-wpa_supplicant.sh` | Cómo se compiló `wpa_supplicant` |
| `src/hdmi-update/` | Paquetes `HDMI Update.pak` / `HDMI Restore.pak` |
| `release/` | Compilación sin buildroot y paquetes para el Updater |
| `fork/` | Módulos: `modules.json` y `split.py` (ver [MODULOS.md](MODULOS.md)) |
