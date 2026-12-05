# Proxmox VE Bare Metal Installation

Builds customized ISOs for installing **Proxmox VE** (the hypervisor) on bare metal hardware. These ISOs include embedded or HTTP-fetched answer files for fully automated, unattended installation.

## Per-node installer from inventory

**`make proxmox-pve-node NODE=<host>` builds one hypervisor's unattended installer with every
value taken from the Deevnet inventory.** `scripts/pve-node-answer` renders the answer file (PVE 9
kebab-case format), and the container validates it and runs `prepare-iso --pxe`:

| Answer | From inventory |
|---|---|
| `fqdn` | `<host>.<deevnet_substrate>.<deevnet_root_domain>` |
| Network: static, on the wired NIC | `env.interfaces.eth0` and its segment's VLAN; NIC picked by `filter.ID_NET_NAME_MAC` from `infrastructure.interfaces.eth0.mac` |
| Install disk | `proxmox_install_disk_serial` (udev `ID_SERIAL`; on NVMe it ends in `_1`) |
| LVM sizes, GiB | `proxmox_install_lvm`: `swapsize`, `maxroot`, `maxvz`, `minfree` |
| Root SSH key | `deevnet_autoprov_ssh_key` |

**The installer holds no secret.** Root's password is locked (`!`) until `deevnet.builder` sets it
from the node's vault after install, and `mailto` is `root@localhost`, because
`proxmox_node_notify` routes the node's mail. **The node powers off when the install finishes**
(`reboot-mode = "power-off"`): its boot order is network first, so it must not boot the installer
again before its PXE entry is disarmed.

Output in `packer/proxmox/pve-iso/nodes/<host>/` (git-ignored):

| File | Use |
|---|---|
| `vmlinuz`, `initrd.img` | The installer's kernel and initrd |
| `initrd-iso.img` | **What PXE boots:** `initrd.img` zero-padded to a 512-byte boundary, followed by a cpio (`newc`) archive holding the node ISO as `/proxmox.iso` |
| `proxmox-ve_<ver>-auto-from-iso.iso` | The node ISO (answer embedded); write it to USB as a fallback |
| `answer.toml` | The answer it was built with |

**PXE boots `vmlinuz` and `initrd-iso.img`** with
`ramdisk_size=16777216 rw quiet splash=silent proxmox-start-auto-installer`. Since PVE 9,
`prepare-iso --pxe` no longer puts the ISO inside the initrd: the installer looks for it as
`/proxmox.iso` in the initramfs. The usual way to supply it, a second initrd named with GRUB's
`newc:` prefix, does not work from the Builder: Fedora's UEFI GRUB has no `newc:`. So the build
joins it onto the initrd itself. **The padding matters:** without it the kernel stops unpacking at
the join ("invalid magic") and the installer reports that it cannot find the ISO.

What the node needs to boot it:
- **About 7 GB of RAM.** The ISO is unpacked into RAM (`ramdisk_size`). Tested in QEMU on the
  Builder: 5 GB filled the root filesystem, 7 GB installed.
- **A cold start.** GRUB needs one contiguous block of about 1.8 GB for the initrd. After repeated
  warm restarts the firmware's memory map can be too fragmented and GRUB fails with "couldn't
  allocate initrd" until the node is powered off and started again.
- **HTTP, not TFTP**, for the 1.7 GB initrd: the Builder's GRUB loads it from `(http,<builder>)`.

`deevnet.builder`'s `make hypervisor-install NODE=<host> CONFIRM=<host>` runs this build, publishes
the pair, arms the node's per-MAC GRUB entry, wakes the node and disarms the entry once the node has
the whole initrd.

`FIRST_BOOT=<script>` embeds a first-boot hook and enables it in the answer. The container runs with
`--security-opt label=disable`, so it reads the repository without relabelling it for SELinux.

## Prerequisites

1. Build the container with Proxmox tooling (one-time):
   ```bash
   make proxmox-pve-iso-container
   ```

2. Generate a root password hash:
   ```bash
   PW_HASH=$(openssl passwd -6 'yourpassword')
   ```

## Build Targets

| Target | Description |
|--------|-------------|
| `proxmox-pve-iso-zfs` | ISO with embedded ZFS answer file |
| `proxmox-pve-iso-ext4` | ISO with embedded ext4+LVM answer file |
| `proxmox-pve-iso-http` | ISO for HTTP answer fetch (PXE-compatible) |
| `proxmox-pve-pxe` | Extract kernel/initrd for PXE boot |

## Examples

**ZFS with DHCP (most common):**
```bash
make proxmox-pve-iso-zfs \
    PVE_HOSTNAME=pve01.example.com \
    PVE_ROOT_PASSWORD_HASH="$PW_HASH"
```

**ext4+LVM:**
```bash
make proxmox-pve-iso-ext4 \
    PVE_HOSTNAME=pve02.example.com \
    PVE_ROOT_PASSWORD_HASH="$PW_HASH"
```

**HTTP-fetch for PXE boot:**
```bash
make proxmox-pve-iso-http \
    PVE_ANSWER_URL=http://artifacts.example.com/answers/default.toml
```

## Build Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `PVE_ISO_VERSION` | `9.2-1` | Proxmox VE version |
| `PVE_HOSTNAME` | `pve.local` | Target FQDN |
| `PVE_TIMEZONE` | `America/New_York` | Timezone |
| `PVE_COUNTRY` | `us` | Country code |
| `PVE_KEYBOARD` | `en-us` | Keyboard layout |
| `PVE_EMAIL` | `root@localhost` | Admin email |
| `PVE_ROOT_PASSWORD_HASH` | (required) | Root password hash |
| `PVE_ANSWER_URL` | (for http mode) | Answer file URL |
| `PVE_DISK_SERIAL` | (none) | udev `ID_SERIAL` of the install disk: for SATA, the `/dev/disk/by-id/ata-…` name without `ata-` (model plus serial), not `lsblk`'s short serial. Set it on any node with a data disk: unpinned, the installer takes the first disk it finds. |

## Output

ISOs are created in `packer/proxmox/pve-iso/output/`:
- `proxmox-ve-9.2-1-autoprov-zfs.iso`
- `proxmox-ve-9.2-1-autoprov-ext4.iso`
- `proxmox-ve-9.2-1-autoprov-http.iso`

## PXE Boot

For network installation:

```bash
make proxmox-pve-pxe
```

Outputs to `packer/proxmox/pve-iso/pxe/`:

| File | Description |
|------|-------------|
| `linux26` | Proxmox kernel |
| `initrd` | Initial ramdisk (~1.6GB) |
| `ipxe-proxmox.ipxe` | iPXE boot script |

Upload these to your artifact server. The iPXE script boots via HTTP (required due to initrd size).

## How It Works

1. Container runs `proxmox-auto-install-assistant` (Debian-only tool)
2. Answer file template is rendered with your variables
3. Answer file is validated
4. ISO is prepared with embedded or HTTP-fetch configuration
5. Boot the ISO - installation proceeds unattended

## Related Files

- `packer/proxmox/pve-iso/` - ISO builder scripts and templates
