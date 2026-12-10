#!/usr/bin/env bash
# Build a custom Debian arm64 netboot mini.iso with a preseed file embedded
# in the installer initrd (as /preseed.cfg), so no network fetch of the
# preseed is needed at boot.
#
# Usage:
#   PRESEED_URL=https://example.com/preseed.txt ./scripts/build-debian-arm64-iso.sh
#   PRESEED_FILE=./my-preseed.cfg ./scripts/build-debian-arm64-iso.sh   # local file instead
# Needs:   bash, curl, xorriso, cpio, gzip, sha256sum, sed, grep
# Output:  $OUT_DIR/<iso name> and $OUT_DIR/<iso name>.sha256
set -euo pipefail

PRESEED_URL="${PRESEED_URL:-https://rittdev.com/debvm/psdeb-stable.txt}"
PRESEED_FILE="${PRESEED_FILE:-}"   # if set, used instead of downloading PRESEED_URL
DEBIAN_SUITE="${DEBIAN_SUITE:-stable}"
DEBIAN_MIRROR="${DEBIAN_MIRROR:-https://deb.debian.org/debian}"
KERNEL_ARGS="${KERNEL_ARGS:-auto=true priority=critical console=ttyAMA0,115200 console=tty0}"
WORK_DIR="${WORK_DIR:-work}"
OUT_DIR="${OUT_DIR:-out}"

IMAGES_URL="${DEBIAN_MIRROR}/dists/${DEBIAN_SUITE}/main/installer-arm64/current/images"

log()  { echo "==> $*"; }
fail() { echo "ERROR: $*" >&2; exit 1; }

for tool in curl xorriso cpio gzip sha256sum sed grep awk; do
  command -v "$tool" >/dev/null || fail "missing required tool: $tool"
done

# Resolve a local preseed path before we cd into the work dir
if [ -n "$PRESEED_FILE" ]; then
  [ -f "$PRESEED_FILE" ] || fail "PRESEED_FILE not found: $PRESEED_FILE"
  PRESEED_FILE="$(cd "$(dirname "$PRESEED_FILE")" && pwd)/$(basename "$PRESEED_FILE")"
fi

rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR" "$OUT_DIR"
WORK_DIR="$(cd "$WORK_DIR" && pwd)"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
cd "$WORK_DIR"

# --- Determine the current stable release (used for naming only) -------------
log "Determining current ${DEBIAN_SUITE} release"
curl -fsSL "${DEBIAN_MIRROR}/dists/${DEBIAN_SUITE}/Release" -o Release
DEBIAN_VERSION="$(awk '/^Version:/ {print $2}' Release)"
DEBIAN_CODENAME="$(awk '/^Codename:/ {print $2}' Release)"
[ -n "$DEBIAN_VERSION" ] && [ -n "$DEBIAN_CODENAME" ] || fail "could not parse Release file"
log "Debian ${DEBIAN_VERSION} (${DEBIAN_CODENAME})"

# --- Get the preseed file ----------------------------------------------------
mkdir -p preseed
if [ -n "$PRESEED_FILE" ]; then
  log "Using local preseed: $PRESEED_FILE"
  cp "$PRESEED_FILE" preseed/preseed.cfg
else
  log "Downloading preseed: $PRESEED_URL"
  curl -fsSL "$PRESEED_URL" -o preseed/preseed.cfg || fail "could not download preseed"
fi
[ -s preseed/preseed.cfg ] || fail "preseed file is empty"
PRESEED_MARKER="$(grep -vE '^[[:space:]]*$' preseed/preseed.cfg | head -n1)"
log "Preseed is $(wc -l < preseed/preseed.cfg) lines, sha256 $(sha256sum preseed/preseed.cfg | cut -d' ' -f1)"

# --- Download and verify mini.iso --------------------------------------------
log "Downloading mini.iso and SHA256SUMS"
mkdir -p netboot
curl -fsSL "${IMAGES_URL}/SHA256SUMS" -o SHA256SUMS
curl -fsSL "${IMAGES_URL}/netboot/mini.iso" -o netboot/mini.iso
grep ' \./netboot/mini\.iso$' SHA256SUMS | sha256sum -c - \
  || fail "checksum mismatch for mini.iso"

# --- Extract ISO contents ----------------------------------------------------
log "Extracting ISO"
mkdir iso
xorriso -osirrox on -indev netboot/mini.iso -extract / iso
chmod -R u+w iso

log "File tree"
(cd iso && find . -type f | sort)

log "All grub.cfg files"
find iso -name 'grub.cfg' -exec sh -c 'echo "=== $1 ==="; cat "$1"' _ {} \;

# --- Find boot configs with linux/linuxefi lines -----------------------------
grep -rIlE '^[[:space:]]*(linux|linuxefi)[[:space:]]' iso > candidates.txt || true
log "Files with linux lines"
cat candidates.txt
[ -s candidates.txt ] || fail "no boot config with linux lines found; see file tree above"

# --- Patch kernel command lines (no url=; the preseed lives in the initrd) ---
: > patched.txt
while read -r f; do
  # Drop 'quiet' so boot messages are visible
  sed -i -E '/^[[:space:]]*(linux|linuxefi)[[:space:]]/ s/[[:space:]]quiet([[:space:]]|$)/ /g' "$f"
  # Append our args after the kernel path
  sed -i -E "s#^([[:space:]]*linux(efi)?[[:space:]]+[^[:space:]]+)#\1 ${KERNEL_ARGS}#" "$f"
  echo "${f#iso}" >> patched.txt
  log "Patched: $f"
  cat "$f"
done < candidates.txt

while read -r f; do
  grep -qE '^[[:space:]]*(linux|linuxefi)[[:space:]].*auto=true priority=critical' "iso$f" \
    || fail "kernel line patch did not apply to $f"
done < patched.txt

# --- Embed the preseed in every initrd the boot configs reference ------------
# Build a small gzip'd cpio archive holding /preseed.cfg. The kernel unpacks
# concatenated initramfs archives in order, so appending it to initrd.gz works.
(cd preseed && echo preseed.cfg | cpio -H newc -o --quiet | gzip -9 > ../preseed.cpio.gz)

# Initrd paths come from the 'initrd' lines of the boot configs
: > initrds.txt
while read -r f; do
  awk '/^[[:space:]]*initrd[[:space:]]/ {print $2}' "iso$f"
done < patched.txt | sort -u > initrds.txt

log "Initrds referenced by boot configs"
cat initrds.txt
[ -s initrds.txt ] || fail "no initrd lines found in boot configs"

: > patched_initrds.txt
while read -r rel; do
  [ -f "iso$rel" ] || fail "initrd referenced but not found in ISO: $rel"
  gzip -t "iso$rel" || fail "initrd is not gzip-compressed (unsupported): $rel"
  cat "iso$rel" preseed.cpio.gz > initrd.new
  mv initrd.new "iso$rel"
  echo "$rel" >> patched_initrds.txt
  log "Embedded preseed in $rel"
done < initrds.txt

# --- Rebuild the ISO, replaying the original boot setup ----------------------
OUT_ISO="debian-${DEBIAN_VERSION}-${DEBIAN_CODENAME}-arm64-netboot-preseed.iso"
log "Building ${OUT_ISO}"

args=()
while read -r f; do
  args+=(-map "iso$f" "$f")
done < <(cat patched.txt patched_initrds.txt)

xorriso \
  -indev netboot/mini.iso \
  -outdev "${OUT_DIR}/${OUT_ISO}" \
  "${args[@]}" \
  -boot_image any replay \
  -commit

# --- Verify ------------------------------------------------------------------
log "Boot records, original"
xorriso -indev netboot/mini.iso -report_el_torito plain 2>/dev/null || true
log "Boot records, custom"
xorriso -indev "${OUT_DIR}/${OUT_ISO}" -report_el_torito plain 2>/dev/null || true

mkdir check
while read -r f; do
  xorriso -osirrox on -indev "${OUT_DIR}/${OUT_ISO}" -extract "$f" "check/$(echo "$f" | tr / _)"
  grep -qE 'auto=true priority=critical' "check/$(echo "$f" | tr / _)" \
    || fail "output ISO is missing kernel args in $f"
done < patched.txt

while read -r f; do
  out="check/$(echo "$f" | tr / _)"
  xorriso -osirrox on -indev "${OUT_DIR}/${OUT_ISO}" -extract "$f" "$out"

  # Decompress to a file rather than piping into grep -q: with pipefail,
  # grep exiting early makes gzip die with SIGPIPE and fails the pipeline.
  gzip -dc "$out" > "${out}.cpio"
  grep -aqF "preseed.cfg" "${out}.cpio" || fail "preseed.cfg not found in $f"
  grep -aqF -- "$PRESEED_MARKER" "${out}.cpio" || fail "preseed contents not found in $f"
  log "Verified preseed in output ISO: $f"
done < patched_initrds.txt

(cd "$OUT_DIR" && sha256sum "$OUT_ISO" | tee "${OUT_ISO}.sha256")

log "Done: ${OUT_DIR}/${OUT_ISO}"
