# Módulos: cómo separar el fork en PRs pequeños

Todo el trabajo del fork vive en **una sola rama**, pero está dividido en
**módulos**. Cada módulo se puede sacar solo, sobre la MiaUI oficial, para
proponerlo como un PR aparte. Así, el equipo oficial puede aceptar, por ejemplo,
el HDMI sin tener que aceptar también el WiFi.

Hay dos piezas:

- [`fork/modules.json`](../fork/modules.json): la lista de módulos, de qué
  depende cada uno y qué archivos son solo suyos.
- [`fork/split.py`](../fork/split.py): la herramienta que revisa las marcas y
  arma una rama por módulo.

## Los módulos

| Módulo | Necesita | Qué es |
|---|---|---|
| `hdmi` | - | Salida HDMI: espejo de la pantalla en la TV, sonido por HDMI, interruptor |
| `usbhost` | - | Modo host USB: pendrives, Ethernet, MIDI/audio, Expulsar USB, USB Diag, interruptor |
| `pads` | `usbhost` | Mandos USB: jugadores 2-4, conexión en caliente, en los menús |
| `keyboard` | - | Teclado en pantalla compartido (`keyboard.c`), usado por Colecciones |
| `wifi` | `usbhost`, `keyboard` | WiFi USB: drivers, `wpa_supplicant`, elegir red en el menú rápido |
| `charger` | - | Parche de kernel 0027 (umbral del cargador) |
| `fork` | - | Documentos, paquetes de prueba y herramientas de este fork. **Nunca va en un PR.** |

`python3 fork/split.py list` muestra la misma tabla.

Si pides un módulo, sus dependencias se incluyen solas: `wifi` trae
también `usbhost` y `keyboard`.

## Cómo se marca el código

- Un **archivo nuevo** pertenece a un solo módulo. Se anota en
  `modules.json`, en la lista `files` de ese módulo.
- En un **archivo que también tiene la MiaUI oficial** (`quickmenu.c`,
  `api.c`, `README.md`…), cada cambio va entre marcas:

```c
// [mod usbhost]
    código que solo existe con el módulo usbhost
// [end]

// [mod usbhost|hdmi]        ← con cualquiera de los dos
    ...
// [end]

// [mod usbhost]
    versión nueva de una línea del original
// [else]
//~    la línea original, tal cual, comentada con //~
// [end]
```

- Las marcas se pueden **anidar**. Por ejemplo, la parte WiFi dentro de un
  bloque `usbhost`.
- `[mod !x]` significa «sin el módulo x».
- La forma del comentario depende del tipo de archivo:

| Tipo de archivo | Marca | Línea original (en `[else]`) |
|---|---|---|
| C | `// [mod x]` | `//~` |
| scripts, makefile, `.gitignore` | `# [mod x]` | `#~` |
| Markdown | `<!-- [mod x] -->` | `<!--~ … -->` |

Las marcas son comentarios, así que la rama de trabajo compila y funciona igual.

**La regla de oro:** si se quitan todos los módulos, cada archivo compartido
tiene que quedar **idéntico** al oficial. Si queda distinto, hay un cambio sin
marcar.

## Revisar las marcas

```bash
python3 fork/split.py check
```

Este comando avisa si:

- algún cambio quedó fuera de un bloque `[mod]`;
- un archivo de `modules.json` no existe;
- queda alguna marca suelta en el resultado.

Hay que correrlo cada vez que se toque un archivo compartido, y siempre antes de
juntar una versión nueva de MiaUI (ver [README](README.md)).

## Armar el PR de un módulo

```bash
git fetch upstream
python3 fork/split.py branch hdmi --name pr/hdmi --base upstream/main
```

Este comando:

1. crea la rama `pr/hdmi` a partir de la MiaUI oficial, en una carpeta aparte
   (un *worktree*);
2. copia ahí solo el módulo pedido y sus dependencias, ya sin marcas;
3. deja los cambios preparados para revisar y hacer commit.

Después:

1. Entra en la carpeta que indica el comando.
2. Compila y prueba.
3. Revisa el texto del `README.md`: cada módulo trae su parte, pero conviene
   leerlo de corrido.
4. Haz commit, sube la rama y abre el PR contra `miaui-cfw/MiaUI-GPU-RG35XX`.

Para ver el resultado sin crear una rama:

```bash
python3 fork/split.py export hdmi --out /tmp/solo-hdmi
```

Ese comando copia los archivos a una carpeta, para mirarlos o compararlos.

## Orden sugerido para proponerlos

1. **`charger`**: un solo parche, fácil de revisar.
2. **`hdmi`**: independiente de todo lo demás.
3. **`keyboard`**: pequeño. Además, Colecciones ya lo usa.
4. **`usbhost`**: la base de USB.
5. **`pads`**: sobre `usbhost`.
6. **`wifi`**: al final, porque es el más grande y necesita `usbhost` y `keyboard`.

Si un PR anterior ya fue aceptado, el siguiente se arma igual: la herramienta
compara con la MiaUI oficial de ese momento.

## Lo que se comprobó

Al preparar esto se armaron estas combinaciones sobre la MiaUI oficial:

- cada módulo por separado;
- `hdmi+usbhost`, `usbhost+wifi`, `hdmi+pads`, `keyboard+pads`, `usbhost+keyboard`;
- todos juntos.

En todas, el código C compila y las pruebas de `usbhostd` pasan.

Un detalle: `usbhostd.sh` es un solo archivo del módulo `usbhost` y lleva
dentro las partes de mandos y WiFi. Sin los drivers ni `wpa_supplicant`, esas
partes no hacen nada. Si el equipo oficial lo pide, se pueden separar con las
mismas marcas `# [mod pads]` / `# [mod wifi]`.
