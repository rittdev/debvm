#!/bin/bash

curl -fsSLO https://rittdev.com/debvm/grub.cfg

URL="http://ftp.us.debian.org/debian/dists/stable/main/installer-arm64/current/images/netboot/mini.iso"

curl -fsSLO $URL

mkdir image

xorriso -osirrox on -indev mini.iso -extract / image

chmod -R +w image

cp grub.cfg image/boot/grub/

xorriso -as mkisofs \
  -r -V "DEBVMISO" \
  -o debvm.iso \
  -J -joliet-long \
  -eltorito-alt-boot \
  -e boot/grub/efi.img \
  -no-emul-boot -isohybrid-gpt-basdat \
  image

rm -rf image
rm mini.iso
