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
#   vmlinuz, initrd.img   PXE boot pair; the prepared ISO is embedded in the
#                         initrd, so the installer needs nothing else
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

cp "$ANSWER" "$OUT/answer.toml"
echo "[INFO] Done:"
ls -la "$OUT"
