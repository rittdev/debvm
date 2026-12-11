#!/bin/bash

URL="http://ftp.us.debian.org/debian/dists/stable/main/installer-arm64/current/images/netboot/mini.iso"

echo "Downloading mini.iso"

curl -fsSLO $URL

echo "Expanding mini.iso"

mkdir image

xorriso -osirrox on -indev mini.iso -extract / image

echo "Downloading Updated grub.cfg"

curl -fsSLO https://rittdev.com/debvm/grub.cfg

echo "Patching Image"

chmod -R +w image

cp grub.cfg image/boot/grub/

echo "Packaging patched iso"

xorriso -as mkisofs \
  -r -V "DEBVMISO" \
  -o debvm-arm64.iso \
  -J -joliet-long \
  -eltorito-alt-boot \
  -e boot/grub/efi.img \
  -no-emul-boot -isohybrid-gpt-basdat \
  image

echo "Cleaning up"

rm -rf image
rm mini.iso
