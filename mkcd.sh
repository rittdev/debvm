#!/bin/bash

function make_cd {
# params: version architecture

curl -O https://rittdev.com/debvm/grub.cfg

URL="http://ftp.us.debian.org/debian/dists/stable/main/installer-arm64/current/images/netboot/mini.iso"

curl -O $URL

mkdir image

xorriso -osirrox on -indev netboot/mini.iso -extract / image

chmod -R +w image

cp grub.cfg image/boot/grub/

xorriso -as mkisofs \
  -r -V "DebVMIso" \
  -o debvm.iso \
  -J -joliet-long -cache-inodes \
  -eltorito-alt-boot \
  -e boot/grub/efi.img \
  -no-emul-boot -isohybrid-gpt-basdat \
  image

rm -rf image
rm mini.iso
}

make_cd

