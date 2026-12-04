#!/bin/ash

export PATH=/bin:/sbin:/usr/bin:/usr/sbin

mkdir -p /new_root /sys /proc
mount -t devtmpfs none /dev

umount /misc


# >>> rescate: if the boot partition (FAT, writable from Windows) has a
# "rescate" folder, put its files back on the system partition before booting,
# then rename it to "rescate-hecho". Without that folder it does nothing.
rescate() {
	B=/bootp; mkdir -p $B /fixroot
	mount -t vfat -o rw /dev/mmcblk0p1 $B || return
	R=$B/rescate
	if [ -d $R ]; then
		L=$B/rescate-resultado.txt
		echo "rescate: start" > $L
		if mount -t ext4 -o rw,noatime /dev/mmcblk0p2 /fixroot; then
			put() { # put <file in rescate> <path in system> <mode> <owner>
				if [ -f "$R/$1" ] && cp "$R/$1" "/fixroot$2.rescate" && chown $4 "/fixroot$2.rescate" && chmod $3 "/fixroot$2.rescate" && mv "/fixroot$2.rescate" "/fixroot$2"; then
					echo "ok $2" >> $L
				else
					echo "FAIL $2" >> $L; rm -f "/fixroot$2.rescate"
				fi
			}
			put minui.elf      /opt/minui/bin/minui.elf   777 1000:100
			put minarch.elf    /opt/minui/bin/minarch.elf 777 1000:100
			put version.txt    /opt/minui/version.txt     666 1000:100
			put usbnet.sh      /usr/sbin/usbnet.sh        755 0:0
			put wpa_supplicant /usr/sbin/wpa_supplicant   755 0:0
			put wpa_cli        /usr/sbin/wpa_cli          755 0:0
			rm -f /fixroot/etc/init.d/S09usbhost /fixroot/usr/sbin/usbhostd.sh && echo "ok removed usbhostd" >> $L
			umount /fixroot
		else
			echo "FAIL mount system partition" >> $L
		fi
		if ! fgrep -q FAIL $L; then
			mv $R $B/rescate-hecho
		fi
		echo "rescate: end" >> $L
	fi
	umount $B
}
rescate
# <<< rescate

mount -t ext4 -o ro,noatime,nodiratime,errors=continue /dev/mmcblk0p2 /new_root

# switch_root vacía el ramdisk de la RAM antes de ejecutar el sistema - pero no inicia...
#mount --move /dev /new_root/dev
#mount --move /sys /new_root/sys
#mount --move /proc /new_root/proc
#exec busybox switch_root /new_root /bin/sh -c "source /etc/profile; exec /etc/init.d/rcS"

mount -o bind /dev /new_root/dev
mount -o bind /sys /new_root/sys
mount -o bind /proc /new_root/proc
exec busybox chroot /new_root /bin/sh -c "source /etc/profile; exec /etc/init.d/rcS"

