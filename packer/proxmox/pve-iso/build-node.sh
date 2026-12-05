#!/usr/bin/env bash
#
# build-node.sh - Build one hypervisor's unattended Proxmox VE installer
#
# Runs INSIDE the pve-iso-builder container. The answer file is rendered from
# the Deevnet inventory by scripts/pve-node-answer and holds no secret.
#
# Usage: build-node.sh <source-iso> <answer.toml> <output-dir> [first-boot-script]
#
# Output (<output-dir>):
#   vmlinuz, initrd.img   prepare-iso's PXE pair; initrd.img alone does NOT
#                         hold the ISO
#   initrd-iso.img        initrd.img followed by a cpio archive holding the
#                         ISO as /proxmox.iso: the one initrd to PXE-boot.
#                         The kernel unpacks concatenated archives in turn;
#                         each must start aligned, so initrd.img is padded.
#                         Fedora's UEFI GRUB `initrd` has no `newc:` option
#                         to add the ISO as a second initrd (it reads the
#                         whole argument as a file name), so it is joined here
#   <name>.iso            the same installer as an ISO (USB fallback)
#   answer.toml           the answer it was built with, for the record

set -euo pipefail

[[ $# -ge 3 ]] || { echo "usage: $0 <source-iso> <answer.toml> <output-dir> [first-boot-script]" >&2; exit 2; }
SOURCE_ISO="$1"; ANSWER="$2"; OUT="$3"; FIRST_BOOT="${4:-}"

[[ -f "$SOURCE_ISO" ]] || { echo "source ISO not found: $SOURCE_ISO" >&2; exit 1; }
[[ -f "$ANSWER" ]] || { echo "answer file not found: $ANSWER" >&2; exit 1; }
mkdir -p "$OUT"

echo "[INFO] Validating answer file"
proxmox-auto-install-assistant validate-answer "$ANSWER"

FB_ARGS=()
if [[ -n "$FIRST_BOOT" ]]; then
    grep -q '^\[first-boot\]' "$ANSWER" || { echo "first-boot script given but the answer has no [first-boot]" >&2; exit 1; }
    FB_ARGS=(--on-first-boot "$FIRST_BOOT")
elif grep -q '^\[first-boot\]' "$ANSWER"; then
    echo "the answer enables [first-boot] but no script was given" >&2; exit 1
fi

echo "[INFO] Preparing installer (embedded answer, PXE files)"
proxmox-auto-install-assistant prepare-iso \
    --fetch-from iso \
    --answer-file "$ANSWER" \
    "${FB_ARGS[@]}" \
    --pxe \
    --tmp "$OUT" \
    --output "$OUT" \
    "$SOURCE_ISO"

echo "[INFO] Joining the ISO to the initrd as /proxmox.iso (initrd-iso.img)"
ISO=$(find "$OUT" -maxdepth 1 -name '*.iso' -printf '%f\n')
[[ $(wc -l <<<"$ISO") -eq 1 && -n "$ISO" ]] || { echo "expected exactly one ISO in $OUT" >&2; exit 1; }
STAGE=$(mktemp -d "$OUT/.cpio.XXXX")
ln "$OUT/$ISO" "$STAGE/proxmox.iso"
( cd "$STAGE" && echo proxmox.iso | cpio --quiet -o -H newc ) > "$STAGE/iso.cpio"
# Each archive the kernel unpacks must start 4-byte aligned, or it stops with
# "invalid magic" and the ISO never appears (PVE 9.2-1's initrd.img is an odd
# length). Pad with zeros, which the kernel skips, to a 512-byte boundary.
cp "$OUT/initrd.img" "$OUT/initrd-iso.img"
truncate -s %512 "$OUT/initrd-iso.img"
cat "$STAGE/iso.cpio" >> "$OUT/initrd-iso.img"
rm -rf "$STAGE"

cp "$ANSWER" "$OUT/answer.toml"
echo "[INFO] Done:"
ls -la "$OUT"
