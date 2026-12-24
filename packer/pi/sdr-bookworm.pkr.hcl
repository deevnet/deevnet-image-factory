packer {
  # ARM plugin provided by mkaczanowski/packer-builder-arm container
  # No required_plugins needed when using Docker-based build
}

# Path to the SSH pubkey that Makefile downloads from artifacts.mobile.deevnet.net.
# This must exist BEFORE packer starts (because the 'file' provisioner is prepared up-front).
variable "ssh_pubkey_local_path" {
  type    = string
  default = "/build/build/keys/a_autoprov_rsa.pub"
}

# The work-session key's authorized_keys line (ADR-0060 §2), also fetched by
# the Makefile from the artifact server. Empty when none is published.
variable "session_key_local_path" {
  type    = string
  default = "/build/build/keys/deevnet_session.authorized_keys"
}

# Image name (without extension) - passed from Makefile for dynamic naming
variable "image_name" {
  type    = string
  default = "raspios-bookworm-autoprov"
}

source "arm" "raspios_bookworm_autoprov" {
  # Base image in zip archive (archiver supports zip, not standalone gz/xz)
  file_urls             = ["file:///build/packer/pi/raspios-bookworm-base.zip"]
  file_target_extension = "zip"
  file_checksum_type    = "none"

  image_build_method = "reuse"
  image_path         = "${var.image_name}.img"
  image_size         = "8G"
  image_type         = "dos"

  # Boot + root layout (must match actual Raspberry Pi OS partition table)
  image_partitions {
    name         = "boot"
    type         = "c"
    start_sector = "16384"
    filesystem   = "vfat"
    size         = "512M"
    mountpoint   = "/boot"
  }
  image_partitions {
    name         = "root"
    type         = "83"
    start_sector = "1064960"
    filesystem   = "ext4"
    size         = "0"
    mountpoint   = "/"
  }

  # Required for 64-bit ARM usermode emulation inside the chroot
  qemu_binary_source_path      = "/usr/bin/qemu-aarch64-static"
  qemu_binary_destination_path = "/usr/bin/qemu-aarch64-static"

  image_chroot_env = [
    "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  ]
}

build {
  name    = var.image_name
  sources = ["source.arm.raspios_bookworm_autoprov"]

  # --- Copy pubkey (downloaded by Makefile from artifacts) into the image ---
  provisioner "file" {
    source      = var.ssh_pubkey_local_path
    destination = "/tmp/a_autoprov_rsa.pub"
  }

  provisioner "file" {
    source      = var.session_key_local_path
    destination = "/tmp/deevnet_session.authorized_keys"
  }

  # --- Provision autoprov user (no network needed inside chroot) ---
  provisioner "shell" {
    inline = [
      "set -e",
      "if ! id a_autoprov >/dev/null 2>&1; then useradd -m -s /bin/bash -G sudo,audio,video,adm,dialout,plugdev,gpio,i2c,spi a_autoprov; fi",
      "mkdir -p /home/a_autoprov/.ssh",
      "cat /tmp/a_autoprov_rsa.pub > /home/a_autoprov/.ssh/authorized_keys",
      "cat /tmp/deevnet_session.authorized_keys >> /home/a_autoprov/.ssh/authorized_keys",
      "rm -f /tmp/deevnet_session.authorized_keys",
      "chown -R a_autoprov:a_autoprov /home/a_autoprov/.ssh",
      "chmod 700 /home/a_autoprov/.ssh",
      "chmod 600 /home/a_autoprov/.ssh/authorized_keys",
      "echo 'a_autoprov ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/010_a_autoprov-nopasswd",
      "chmod 440 /etc/sudoers.d/010_a_autoprov-nopasswd",
      "apt-get -o Acquire::http::Dl-Limit=1500 update",
      "apt-get -o Acquire::http::Dl-Limit=1500 install -y python3 python3-apt"
    ]
  }

  # --- SDR provisioning (converted from ansible-local) ---
  provisioner "shell" {
    inline = [
      "set -e",
      "echo 'Creating packer-provisioned marker file...'",
      "cat > /etc/packer-provisioned << 'MARKER'",
      "Image: pi-sdr-bookworm",
      "Build Date: $(date -Iseconds)",
      "MARKER",
      "chmod 644 /etc/packer-provisioned",
      "echo 'SDR provisioning complete'"
    ]
  }

  post-processor "manifest" {
    output = "${var.image_name}-manifest.json"
  }
}
