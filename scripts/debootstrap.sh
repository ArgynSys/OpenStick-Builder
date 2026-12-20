#!/bin/sh -e

CHROOT=${CHROOT=$(pwd)/rootfs}
RELEASE=${RELEASE=bookworm}
HOST_NAME=${HOST_NAME=openstick}

rm -rf ${CHROOT}

debootstrap --foreign --arch arm64 \
    --keyring /usr/share/keyrings/debian-archive-keyring.gpg ${RELEASE} ${CHROOT}

cp $(which qemu-aarch64-static) ${CHROOT}/usr/bin

chroot ${CHROOT} qemu-aarch64-static /bin/bash /debootstrap/debootstrap --second-stage

cat << EOF > ${CHROOT}/etc/apt/sources.list
deb http://deb.debian.org/debian ${RELEASE} main contrib non-free-firmware
deb http://deb.debian.org/debian-security/ ${RELEASE}-security main contrib non-free-firmware
deb http://deb.debian.org/debian ${RELEASE}-updates main contrib non-free-firmware
EOF

mount -t proc proc ${CHROOT}/proc/
mount -t sysfs sys ${CHROOT}/sys/
mount -o bind /dev/ ${CHROOT}/dev/
mount -o bind /dev/pts/ ${CHROOT}/dev/pts/
mount -o bind /run ${CHROOT}/run/

# chroot setup
cp configs/install_dnsproxy.sh ${CHROOT}
cp scripts/setup.sh ${CHROOT}
chroot ${CHROOT} qemu-aarch64-static /bin/sh -c /setup.sh

# cleanup
for a in proc sys dev/pts dev run; do
    umount ${CHROOT}/${a}
done;

rm ${CHROOT}/install_dnsproxy.sh
rm -f ${CHROOT}/setup.sh
echo -n > ${CHROOT}/root/.bash_history

echo ${HOST_NAME} > ${CHROOT}/etc/hostname
sed -i "/localhost/ s/$/ ${HOST_NAME}/" ${CHROOT}/etc/hosts

# setup dnsmasq
cp -a configs/dhcp.conf ${CHROOT}/etc/dnsmasq.d/dhcp.conf

cat <<EOF > ${CHROOT}/etc/resolv.conf
search lan
nameserver 127.0.0.1
options edns0 trust-ad
EOF

cat <<EOF >> ${CHROOT}/etc/hosts

192.168.100.1	${HOST_NAME}
EOF

# add rc-local
cp -a configs/rc.local ${CHROOT}/etc/rc.local
chmod +x ${CHROOT}/etc/rc.local

# add interfaces (ifupdown2)
cp -a configs/interfaces ${CHROOT}/etc/network/

# add MSM8916 USB gadget
cp -a configs/msm8916-usb-gadget.sh ${CHROOT}/usr/sbin/
cp configs/msm8916-usb-gadget.conf ${CHROOT}/etc/

# setup systemd services
cp -a configs/system/* ${CHROOT}/etc/systemd/system

cp -a scripts/msm-firmware-loader.sh ${CHROOT}/usr/sbin

# setup NetworkManager
cp configs/*.nmconnection ${CHROOT}/etc/NetworkManager/system-connections
chmod 0600 ${CHROOT}/etc/NetworkManager/system-connections/*
cp configs/99-custom.conf ${CHROOT}/etc/NetworkManager/conf.d/

# install the pinned postmarketOS kernel and verify it before extraction.
KERNEL_URL=${KERNEL_URL:-https://mirror.postmarketos.org/postmarketos/v26.06/aarch64/linux-postmarketos-qcom-msm8916-6.12.1-r5.apk}
KERNEL_SHA256=${KERNEL_SHA256:-0dba1a1da6c271d335ce0790fcc9503e4bff164ea5601e75da6337600174b5c8}
KERNEL_APK=${KERNEL_APK:-}
if [ -z "${KERNEL_APK}" ]; then
    KERNEL_APK="$(pwd)/build/kernel.apk"
    mkdir -p build
    wget -q -O "${KERNEL_APK}" "${KERNEL_URL}"
fi
printf '%s  %s\n' "${KERNEL_SHA256}" "${KERNEL_APK}" | sha256sum -c -
tar xkzf "${KERNEL_APK}" -C "${CHROOT}" --exclude=.PKGINFO --exclude=.SIGN* 2>/dev/null

# The package ships empty module indexes; regenerate them for the installed kernel.
KVER=$(ls "${CHROOT}/lib/modules" | head -n 1)
if [ -z "${KVER}" ]; then
    echo "debootstrap: no kernel modules found in ${CHROOT}/lib/modules" >&2
    exit 1
fi
chroot "${CHROOT}" qemu-aarch64-static /sbin/depmod -a "${KVER}"
if [ ! -s "${CHROOT}/lib/modules/${KVER}/modules.alias" ]; then
    echo "debootstrap: modules.alias for ${KVER} is empty after depmod" >&2
    exit 1
fi

mkdir -p ${CHROOT}/boot/extlinux
cp configs/extlinux.conf ${CHROOT}/boot/extlinux

# copy custom dtb's
cp dtbs/* ${CHROOT}/boot/dtbs/qcom/

# create missing directory
mkdir -p ${CHROOT}/lib/firmware/msm-firmware-loader

# update fstab
echo "PARTUUID=80780b1d-0fe1-27d3-23e4-9244e62f8c46\t/boot\text2\tdefaults\t0 2" > ${CHROOT}/etc/fstab

# backup rootfs
tar cpzf rootfs.tgz --exclude="usr/bin/qemu-aarch64-static" -C rootfs .

cat <<EOF > ${CHROOT}/etc/resolv.conf
nameserver 1.1.1.1
EOF
