#!/bin/sh
# Cross-builds minui.elf and minarch.elf with Ubuntu's gcc-arm-linux-gnueabihf, linking against
# the libraries of the official MiaUI image the console runs (3.0.0 now; its rootfs extracted to DEV) instead of
# the buildroot SDK. Build against the same image you install on: minui/minarch link to its libraries.
# H: SDL2 2.28.4 / SDL2_image / SDL2_ttf, Khronos EGL+GLES and zlib headers. libm comes from DEV so that
# fmod binds to GLIBC_2.4 (the device has glibc 2.37). Usage: DEV=... H=... OUT=... cross-build.sh [minui|minarch|msettings|all]
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
DEV=${DEV:?rootfs of the MiaUI image}
H=${H:?headers}
OUT=${OUT:-$REPO/release/out}; mkdir -p $OUT
CC=arm-linux-gnueabihf-gcc
ARCH="-U_TIME_BITS -marm -mcpu=cortex-a9 -mfpu=neon-fp16 -mfloat-abi=hard"
INC="-I$REPO/src/common -I$REPO/src/platform -I$REPO/src/libmsettings -I$H/SDL2 -I$H -DEGL_NO_X11 -DMESA_EGL_NO_X11_HEADERS"
LIB="-L$DEV/usr/lib -L$DEV/lib -Wl,-rpath-link,$DEV/usr/lib -Wl,-rpath-link,$DEV/lib -Wl,--allow-shlib-undefined -Wl,--no-as-needed -no-pie -fno-pie -fno-stack-protector -U_FORTIFY_SOURCE -s"
LIBS="-lmsettings -lSDL2 -lSDL2_image -lSDL2_ttf -lEGL -lGLESv2 -lGLESv1_CM -lGLES_CM -lPVROGL_MESA -lpthread $DEV/lib/libm.so.6 -lm -lz"
what=${1:-all}
if [ $what = all -o $what = minui ]; then
cd $REPO/src/minui
$CC minui.c nekobit.c nekobit_ui.c quickmenu.c collections.c keyboard.c gameinfo.c ../common/utils.c ../common/api.c ../common/i18n.c ../platform/platform.c \
  -o $OUT/minui.elf $ARCH -fomit-frame-pointer -I. $INC -DPLATFORM=\"rg35xx\" -DUSE_SDL2 -std=gnu99 -Os $LIB -ldl $LIBS
fi
if [ $what = all -o $what = msettings ]; then
# HDMI: GetHDMI() reads the cable switch (hdmid.sh does the rest)
cd $REPO/src/libmsettings
$CC -shared -fpic msettings.c -o $OUT/libmsettings.so $ARCH -Os -Wall -I. -ldl -lrt -s
fi
if [ $what = all -o $what = minarch ]; then
cd $REPO/src/minarch
SRC=$(make -s -p PLATFORM=rg35xx CROSS_COMPILE=x PREFIX=/x -n 2>/dev/null | sed -n 's/^SOURCE := //p;s/^SOURCE = //p' | head -1)
RC=$(sed -n '/^RC_SOURCE = /,/^$/p' makefile | grep -o '\$(RC_SRC)/[^ ]*' | sed 's#\$(RC_SRC)#rcheevos/src/src#')
$CC minarch.c ra_offline.c chd_reader.c cheats.c ../common/utils.c ../common/api.c ../common/i18n.c ../common/profile.c ../platform/platform.c $RC libchdr/unity.c libchdr/src/libchdr_codec_avhuff.c \
  -o $OUT/minarch.elf $ARCH -fomit-frame-pointer -DGL_VERTEX_SHADER -DSTBI_FAILURE_USERMSG -I. -I./libretro-common/include $INC \
  -Ircheevos/src/include -Ircheevos/src/src -Ircheevos/src/src/libretro -Ilibchdr/include -Ilibchdr -Ilibchdr/deps/lzma-26.02/include -Ilibchdr/deps/miniz-3.1.2 -Ilibchdr/deps/zstd-1.5.7 \
  -DPLATFORM=\"rg35xx\" -DUSE_SDL2 -Ofast -std=gnu99 -DRC_DISABLE_LUA -DRC_HASH_NO_ENCRYPTED -DRA_HAS_CHD -DBUILD_DATE=\"$(date +%Y.%m.%d)\" -DBUILD_HASH=\"$(git -C $REPO rev-parse --short HEAD)-usb\" -DLOWRAM_TARGET=1 -flto=4 -Wno-free-nonheap-object \
  $LIB -ldl $LIBS
fi
ls -la $OUT
