# Guía paso a paso: probar el modo host USB en la consola

Todo lo de esta guía está en la rama `claude/optimistic-keller-gccpvo` (PR #1). Nada se ha probado todavía en la consola: el objetivo de esta sesión es instalarlo, probarlo por partes y traer el informe de **USB Diag**.

---

## 0. Qué necesitas

**Hardware**
- Adaptador **OTG USB-C (macho) → USB-A (hembra)**.
- Ideal: un **hub USB con fuente propia**, para conectar varias cosas a la vez. La consola no carga mientras está en modo host: carga la batería antes.
- Lo que quieras probar:
  - un pendrive en **FAT32**;
  - un mando USB con cable;
  - un receptor 2.4 GHz (8BitDo o clon de Xbox 360);
  - un adaptador Ethernet USB;
  - un dongle WiFi (ideal **RTL8188EUS**: TP-Link TL-WN725N v2/v3 o los "nano" genéricos);
  - un teclado MIDI USB.

**PC**
- Tu entorno de compilación de siempre (el contenedor del toolchain RG35XX).
- `adb`.
- La partición `/userdata` (Tools, Profile, informes) es **ext4**: Windows no la lee con un lector de tarjetas. Todo se copia y se saca por `adb push` / `adb pull`.

**Algo clave antes de empezar:** el puerto USB-C es uno solo.
- En modo **ADB** (o Red) la consola es *dispositivo*: así copias archivos desde el PC.
- En **"Sólo carga" (off)** es *host*: ahí se conectan los mandos, pendrives, etc.

Por eso el ciclo es: copiar por ADB → pasar a "Sólo carga" → conectar el OTG y probar.

---

## 0b. Base: la consola con MiaUI v3.0.0

La rama ya incluye **MiaUI v3.0.0** (miaui-cfw, 6 de diciembre de 2026) y la rama `hdmi`. Los binarios que compiles esperan la v3 en la consola: sus imágenes (`assets@2x.png`), y la profundidad de pantalla de 16 bits de los emuladores (`fbdepth`).

1. Si la consola tiene 2.x: actualízala **primero con el update oficial de la v3** (`MiaUI-Update_v2.x.x-v3.0.0.zip`, desde la página de releases de miaui-cfw). Copia su `Updater.pak` a `Tools` y lánzalo. No toca partidas, ROMs ni BIOS.
2. **Si ya tenías instalado `HDMI Update.pak`:** antes de actualizar a la v3, corre **HDMI Restore.pak**. El respaldo de HDMI guarda el `minarch.elf` original de la primera instalación (el de la 2.x). Si restauras ese respaldo después de pasar a la v3, quedaría un minarch viejo sobre la v3.
3. Comprueba que arranca bien con la v3 antes de seguir.

---

## 1. Traer la rama

```bash
git fetch origin claude/optimistic-keller-gccpvo
git checkout claude/optimistic-keller-gccpvo
```

(ya trae la v3 y la rama `hdmi` fusionadas).

Archivos que cambian en la consola:

| Archivo en el repo | Dónde va en la consola |
|---|---|
| `src/minui` → `minui.elf` (incluye `keyboard.c`, nuevo) | `/opt/minui/bin/minui.elf` |
| `src/minarch` → `minarch.elf` | `/opt/minui/bin/minarch.elf` |
| `skeleton/SYSTEM/usr/sbin/usbhostd.sh` | `/usr/sbin/usbhostd.sh` |
| `skeleton/SYSTEM/usr/sbin/usbnet.sh` | `/usr/sbin/usbnet.sh` |
| `skeleton/SYSTEM/usr/sbin/wpa_supplicant`, `wpa_cli` | `/usr/sbin/` |
| `skeleton/SYSTEM/etc/init.d/S09usbhost` | `/etc/init.d/S09usbhost` |
| `skeleton/ROMS/Tools/USB Diag.pak/` | carpeta `Tools` de la SD (junto a `Updater.pak`) |
| `src/libmsettings` → `libmsettings.so` (HDMI) | `/lib/libmsettings.so` |
| `skeleton/SYSTEM/usr/bin/hdmid.sh` (HDMI) | `/usr/bin/hdmid.sh` |
| `skeleton/SYSTEM/etc/init.d/S08hdmi` (HDMI) | `/etc/init.d/S08hdmi` |

---

## 2. Compilar

Igual que siempre, dentro del contenedor del toolchain:

```bash
cd src/minui && make PLATFORM=rg35xx
```

```bash
cd src/minarch && make PLATFORM=rg35xx
```

- `src/minui/makefile` ya incluye `keyboard.c`. Si usas otro makefile o script, agrégalo.
- `minarch` necesita `libretro-common` y `rcheevos`, como siempre (`make libretro-common rcheevos` la primera vez).

`libmsettings` (HDMI) se compila igual: `cd src/libmsettings && make`, o con `release/cross-build.sh msettings`.

**Sin el toolchain de buildroot:** `release/cross-build.sh` compila `minui`, `minarch` y `libmsettings` con el `gcc-arm-linux-gnueabihf` de Ubuntu contra las librerías de la imagen. `DEV` debe ser el rootfs (partición 2) **de la imagen v3.0.0** extraído, no el de la 2.1.0: los binarios enlazan con las librerías de la imagen que corre la consola. Luego `release/build-usb-update.sh` arma dos paks para el Updater: **"Actualizar MiaUI USB.pak"** (todo lo de esta rama, con HDMI si incluyes `libmsettings.so`) y **"Volver a MiaUI 3.0.0.pak"** (deja los archivos oficiales). Es una alternativa a la instalación por ADB del paso 3.

```bash
BASE=3.0.0 release/build-usb-update.sh release/out /ruta/al/rootfs-v3 release/paks
```

`wpa_supplicant` y `wpa_cli` ya vienen compilados en el repo: binarios estáticos ARMv7, compilados con `src/wifi/build-wpa_supplicant.sh`. No hay que compilarlos.

---

## 3. Instalar en la consola (por ADB)

1. En la consola: **Quick Menu → Red → ADB por USB**. Conecta el cable al PC.
2. Desde la raíz del repo:

```bash
adb shell mount -o remount,rw /
```

```bash
adb push src/minui/build/rg35xx/minui.elf /opt/minui/bin/minui.elf
```

```bash
adb push src/minarch/build/rg35xx/minarch.elf /opt/minui/bin/minarch.elf
```

```bash
adb push skeleton/SYSTEM/usr/sbin/usbhostd.sh skeleton/SYSTEM/usr/sbin/usbnet.sh skeleton/SYSTEM/usr/sbin/wpa_supplicant skeleton/SYSTEM/usr/sbin/wpa_cli /usr/sbin/
```

```bash
adb push skeleton/SYSTEM/etc/init.d/S09usbhost /etc/init.d/S09usbhost
```

```bash
adb shell chmod +x /opt/minui/bin/minui.elf /opt/minui/bin/minarch.elf /usr/sbin/usbhostd.sh /usr/sbin/usbnet.sh /usr/sbin/wpa_supplicant /usr/sbin/wpa_cli /etc/init.d/S09usbhost
```

```bash
adb shell sync
```

```bash
adb shell mount -o remount,ro /
```

3. Copia `USB Diag.pak` a `/userdata/Tools/` (junto a `Updater.pak`):

```bash
adb push "skeleton/ROMS/Tools/USB Diag.pak" /userdata/Tools/
```

```bash
adb shell chmod +x "/userdata/Tools/USB Diag.pak/launch.sh"
```

4. Arranca el daemon ahora, sin reiniciar (al reiniciar lo arranca `S09usbhost` solo):

```bash
adb shell /etc/init.d/S09usbhost start
```

Comprueba que corre. Con el puerto en ADB debe estar quieto, sin tocar nada:

```bash
adb shell "ps | grep usbhostd; cat /tmp/usbhostd.log"
```

**HDMI:** copia también lo de la rama `hdmi`, con el sistema todavía en `rw` (antes del `remount,ro`):

```bash
adb push src/libmsettings/libmsettings.so /lib/libmsettings.so
```

```bash
adb push skeleton/SYSTEM/usr/bin/hdmid.sh /usr/bin/hdmid.sh
```

```bash
adb push skeleton/SYSTEM/etc/init.d/S08hdmi /etc/init.d/S08hdmi
```

```bash
adb shell "chmod +x /usr/bin/hdmid.sh /etc/init.d/S08hdmi; /etc/init.d/S08hdmi restart"
```

O bien, en el PC, `src/hdmi-update/makepak.sh` (después de compilar minarch y libmsettings) arma `HDMI Update.pak` con el `minarch.elf` de esta rama, que ya trae USB y v3.

**Prueba HDMI con la v3:** la v3 pone la pantalla en 16 bits dentro de los juegos (antes 32). Comprueba que el espejo a la TV siga bien **dentro de un juego**, no solo en el menú, y que al salir del juego la TV no quede negra ni con colores raros. Si falla, prueba lanzar ese juego con `MIAUI_FB_DEPTH=32` para ver si es eso, y pásame `/tmp/hdmid.log`.

> Ojo: al reiniciar, el puerto arranca en **Sólo carga** (host), sin ADB. Para volver a usar ADB, actívalo de nuevo en el Quick Menu.

> Alternativa sin ADB: un `update_<crc32>.tar.gz` con esos archivos (rutas desde `/`) dentro de `Tools/Updater.pak`. El nombre debe llevar el CRC32 del archivo en hexadecimal.

---

## 4. Primer paso obligatorio: USB Diag

Es lo que más información me da, y responde las dudas de hardware:
- el GPIO de VBUS;
- si el puerto entrega corriente;
- si la imagen trae exFAT, `udhcpc`, `8188eu.ko` / `8723bu.ko`;
- la versión de SDL2.

1. **Quick Menu → Red → Sólo carga** (el puerto pasa a host).
2. Desconecta todo del puerto USB.
3. Abre **Tools → USB Diag**.
4. Cuando la pantalla lo pida, conecta **el OTG con un dispositivo simple** (primero un pendrive). Tienes 40 s.
5. Espera a que diga "Informe guardado".
6. Repite USB Diag con cada tipo de dispositivo que tengas: mando, receptor 2.4 GHz, dongle WiFi, Ethernet. Cada vez se sobrescribe `/userdata/usb-diag.txt`, así que **cópialo o renómbralo entre pruebas**:
   - en la consola, antes de la siguiente prueba: no hay forma sin ADB, así que lo más simple es pasar a ADB al final de cada prueba y hacer `adb pull /userdata/usb-diag.txt usb-diag-pendrive.txt`.

**Si nada aparece al conectar** ("devs:" vacío en la sección 7 del informe):
- prueba con el hub con fuente propia (puede que el puerto no entregue 5 V);
- desenchufa y vuelve a enchufar.

El informe lo dirá. **Ese informe es lo primero que necesito.**

---

## 5. Probar cada función

Para todo lo que sigue, el puerto va en **Sólo carga** y el log se ve en `/tmp/usbhostd.log`. Ese log está también en la sección 11 de USB Diag.

### 5.1 Pendrive
1. Conecta un pendrive FAT32.
2. Quick Menu → Red: abajo debe decir **"Pendrive: sda1 · /tmp/usb"**, y aparece la fila **Expulsar USB**.
3. Usa **Expulsar USB** → "Pendrive expulsado".
4. exFAT/NTFS: NTFS se monta solo lectura. exFAT solo funciona si el kernel lo trae (USB Diag, sección 4, `/proc/filesystems`).

### 5.2 Mando USB con cable
1. Entra a un juego con el mando ya conectado. El mando debe ser el **jugador 2** y la consola el jugador 1.
2. En el menú del juego: **Opciones → Generales → Mandos USB → Jugador 1**, para usar el mando como jugador 1 (para la TV).
3. El botón **Guide/Home** del mando abre el menú de minarch. Los botones del mando también manejan los menús.
4. **Drivers en la v3:** el kernel de la v3 trae los drivers de mandos USB como módulos aparte (`hid`, `usbhid`, `hid-generic`, `xpad`, `joydev`). `usbhostd` los carga al conectar el primer mando; en el log debe salir `insmod .../usbhid.ko` (o `xpad.ko` con un mando tipo Xbox). Si dice `usbhid.ko not found`, la imagen no trae esos módulos: compílalos (paso 6). USB Diag, sección 4c, lista cuáles están y cuáles se cargaron.
5. **Conexión en caliente:** desconecta y reconecta el mando *con el juego abierto*.
   - Si no vuelve a funcionar, el SDL2 de la imagen es anterior a 2.0.18 (no detecta mandos sin udev).
   - El log de minui/minarch dice `PAD: SDL x.y.z` al iniciar, y USB Diag lo muestra en la sección 4d. Pásame ese dato.
5. Si un botón está mal asignado: falta la línea del mando en `gamecontrollerdb.txt`. Va en `/userdata/` o en la raíz de la SD; las líneas salen del gamecontrollerdb de la comunidad.

### 5.3 Receptor 2.4 GHz (8BitDo, clones de Xbox 360)
1. Conecta el receptor y enciende el mando.
2. En el log:
   - `XInput pad: xpad has it`: un mando que el kernel ya conoce;
   - o `XInput pad unknown to xpad: adding its id`, y luego `... is not a pad: unbound`.
3. Pruébalo en un juego como en 5.2.
4. Si no funciona, pásame:

```bash
adb shell "cat /tmp/usbhostd.log; cat /proc/bus/input/devices"
```

### 5.4 Ethernet USB
1. Conecta el adaptador al hub y el cable al router.
2. En el log: `network interface eth0`, luego `udhcpc ...` y `dhcp eth0: bound <ip>`.
3. Quick Menu → Red: **"Ethernet: 192.168.x.x"**.
4. **Sin `udhcpc` en la consola** (USB Diag, sección 4b): usa IP fija en `/userdata/Profile/ethernet.conf`:

```sh
ETH_IP=192.168.1.50
ETH_GW=192.168.1.1
ETH_DNS="1.1.1.1"
```

### 5.5 WiFi USB
1. **¿Están los drivers?** USB Diag, sección 4c ("wifi .ko next to the system").
   - Si no aparecen `8188eu.ko` / `8723bu.ko`, ve al paso 6 para compilarlos.
   - Luego cópialos a `/userdata/Profile/modules/`.
2. Conecta el dongle. En el log:
   - `driver for it: .../8188eu.ko` y `insmod ...`;
   - `network interface wlan0`;
   - `WiFi, but no network set` (normal la primera vez).
3. **Quick Menu → Red → Red WiFi** (la fila solo aparece con el dongle conectado):
   - **A** busca redes (unos 5 s).
   - Elige la tuya y escribe la clave con el teclado en pantalla:
     - **X** cambia de página (abc / ABC / símbolos), **L1** alterna mayúsculas;
     - **B** borra, **START** u OK confirman.
   - "Conectando a …": la IP aparece en la página Red, abajo, como **"WiFi: 192.168.x.x"**.
4. Alternativa sin menú: crea `/userdata/Profile/wifi.conf` y reconecta el dongle.

```sh
WIFI_SSID='Mi red'
WIFI_PSK='mi clave'
```

   Escríbelo en el PC y súbelo con `adb push wifi.conf /userdata/Profile/wifi.conf`; los fines de línea de Windows ya no importan.
5. **Si no conecta**, pasa a ADB y saca el estado:

```bash
adb shell "cat /tmp/usbhostd.log; /usr/sbin/wpa_cli -p /tmp/wpa_supplicant -i wlan0 status"
```

### 5.6 Teclado MIDI / audio USB
1. Conecta el teclado MIDI. En el log:
   - `insmod ... snd-usb-audio.ko`;
   - o `snd-usb-audio.ko not found`: faltan los módulos de sonido, que también salen de la compilación del kernel (paso 6).
2. Con el módulo cargado deben aparecer `/dev/snd/midiC1D0` y la tarjeta 1 en `/proc/asound/cards`.

### 5.7 Varias cosas a la vez (hub)
Con hub con fuente propia, conecta pendrive + mando + Ethernet/WiFi. Todo debe aparecer en `/tmp/usbhost.state`:

```bash
adb shell cat /tmp/usbhost.state
```

Si algo se desconecta solo, el hub o el puerto no dan suficiente corriente. Anótalo.

### 5.8 Volver a ADB con cosas conectadas
Con un pendrive montado, cambia a **ADB** en el Quick Menu. `usbnet.sh` debe expulsarlo antes de cambiar de modo; el log dice `port in device mode ... unmounting`.

### 5.9 Revisar que no se rompió Colecciones
El teclado de Colecciones ahora es compartido (`keyboard.c`). Crea una colección nueva y comprueba:
- que la primera letra sale en mayúscula;
- que B borra y, con el texto vacío, vuelve atrás;
- que START la crea.

### 5.10 Interruptores: apagar USB host o HDMI
En **Quick Menu → Ajustes** hay dos filas nuevas, **Modo host USB** y **Salida HDMI** (cada una aparece solo si su servicio está instalado, y no en el Modo niños):
1. Apaga **Modo host USB** con un pendrive montado: debe expulsarse solo, y desaparecen "Red WiFi" y "Expulsar USB" de la página Red. Conecta un pendrive: no pasa nada (`/tmp/usbhostd.log` no crece).
2. Reinicia: sigue apagado (`/etc/init.d/S09usbhost start` dice `usbhostd: off`).
3. Enciéndelo: vuelve a funcionar al instante, sin reiniciar.
4. Con el cable HDMI puesto, apaga **Salida HDMI**: la TV se apaga y el sonido vuelve a la consola. En un juego, el sonido debe salir por la consola aunque el cable siga puesto.
5. Enciéndelo: la TV vuelve.

Si algo falla en las pruebas (por ejemplo HDMI con la v3), apaga esa función desde aquí y sigue probando lo demás. Se guarda como un archivo en la SD: `/userdata/Profile/usbhost-off` o `/userdata/Profile/hdmi-off`. Borrarlo desde el PC también la vuelve a encender.

---

## 6. Compilar los módulos del kernel (si la imagen no los trae)

Solo si USB Diag (sección 4c) muestra que faltan módulos: los de mandos (`hid.ko`, `usbhid.ko`, `hid-generic.ko`, `xpad.ko`, `joydev.ko`), los de WiFi (`8188eu.ko`, `8723bu.ko`, más `cfg80211.ko` y `mac80211.ko`) o los de `snd-usb-audio`. En el PC:

```bash
cd src/kernel-rg35xx && ./build.sh
```

- Necesita el tarball de **Linaro GCC 4.9.4** y Docker (ver `src/kernel-rg35xx/README.md`).
- Los `.ko` quedan en `build/out`:

```bash
find src/kernel-rg35xx/build/out -name '*.ko' | grep -E '/(hid|usbhid|hid-generic|xpad|joydev|ff-memless|8188eu|8723bu|cfg80211|mac80211|snd-[a-z-]*)\.ko$'
```

- Cópialos a `/userdata/Profile/modules/` en la SD. `usbhostd` los carga solo, por el ID del dispositivo.
- Según las notas de la v3, su kernel es el que se compila desde `src/kernel-rg35xx` (con `config/rg35xx.config`), así que sus módulos deberían encajar con el kernel de la consola. Si `insmod` dice `Invalid module format` o `Unknown symbol`, pásame `dmesg | tail`.
- `build.sh` aplica también el **parche 0027** (umbral del cargador de 4300 a 3800 mV), que no está en la v3 oficial. No cambia los módulos: solo importa si instalas el `uImage-rg35xx` resultante (ver `src/kernel-rg35xx/README.md`, con respaldo del kernel oficial).

---

## 7. Qué traerme

1. Los `usb-diag.txt` (uno por tipo de dispositivo).
2. Para cada prueba del punto 5: funcionó / no funcionó / qué pasó.
3. La versión de SDL2 (sección 4d de USB Diag) y si la conexión en caliente de mandos funcionó.
4. Marcas y modelos (o `vid:pid`, que salen en el log) de los mandos, el receptor, el dongle y el adaptador Ethernet.

Con eso ajusto lo que falle.

---

## Resumen de archivos de configuración (en la SD)

| Archivo | Para qué |
|---|---|
| `/userdata/Profile/wifi.conf` | Red WiFi (lo escribe el Quick Menu); `WIFI_COUNTRY`, IP fija opcional |
| `/userdata/Profile/wpa_supplicant.conf` | Opcional: varias redes / avanzado (solo si `wifi.conf` no tiene red) |
| `/userdata/Profile/ethernet.conf` | IP fija Ethernet; `ETH_SERVICES=1` activa el gestor web en la red |
| `/userdata/Profile/modules/` | Drivers `.ko` extra, cargados por ID |
| `/userdata/Profile/firmware/` | Firmware que pida algún driver |
| `/userdata/Profile/bin/` | Otro `wpa_supplicant`, si hiciera falta |
| `/userdata/gamecontrollerdb.txt` | Mapeos extra de mandos para SDL |
| `/tmp/usbhostd.log`, `/tmp/usbhost.state` | Log y estado de `usbhostd` (se borran al reiniciar) |
