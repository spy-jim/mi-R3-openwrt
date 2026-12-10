#!/usr/bin/env bash
set -euo pipefail

# 1. Enable CONFIG_MTD_NAND_MT7620=y in the mt7620 kernel config
for cfg in target/linux/ramips/mt7620/config-*; do
  if ! grep -q "CONFIG_MTD_NAND_MT7620" "$cfg"; then
    echo "CONFIG_MTD_NAND_MT7620=y" >> "$cfg"
  fi
done

# 2. Append Device/xiaomi_miwifi-r3 to target/linux/ramips/image/mt7620.mk
cat << 'MK' >> target/linux/ramips/image/mt7620.mk

define Device/xiaomi_miwifi-r3
  SOC := mt7620a
  BLOCKSIZE := 128k
  PAGESIZE := 2048
  KERNEL_SIZE := 4096k
  IMAGE_SIZE := 32768k
  UBINIZE_OPTS := -E 5
  IMAGES += kernel1.bin rootfs0.bin breed-factory.bin factory.bin
  IMAGE/kernel1.bin := append-kernel | check-size $$$$(KERNEL_SIZE)
  IMAGE/rootfs0.bin := append-ubi | check-size
  IMAGE/sysupgrade.bin := sysupgrade-tar | append-metadata
  IMAGE/factory.bin := append-kernel | pad-to $$(KERNEL_SIZE) | append-ubi | check-size
  IMAGE/breed-factory.bin := append-kernel | pad-to $$(KERNEL_SIZE) | \
			     append-kernel | pad-to $$(KERNEL_SIZE) | \
			     append-ubi | check-size
  DEVICE_VENDOR := Xiaomi
  DEVICE_MODEL := Mi Router R3
  DEVICE_PACKAGES := kmod-mt76x2 kmod-usb2 kmod-usb-ohci uboot-envtools
endef
TARGET_DEVICES += xiaomi_miwifi-r3
MK

# 3. Inject platform.sh and 02_network entries safely via Python
python3 - << 'PY'
# --- Patch platform.sh ---
plat_path = "target/linux/ramips/mt7620/base-files/lib/upgrade/platform.sh"
with open(plat_path, "r") as f:
    plat = f.read()

mir3_upgrade = """\txiaomi,miwifi-r3)
\t\t# this make it compatible with breed
\t\tdd if=/dev/mtd0 bs=64 count=1 2>/dev/null | grep -qi breed && CI_KERNPART_EXT="kernel_stock"
\t\tdd if=/dev/mtd7 bs=64 count=1 2>/dev/null | grep -o MIPS.*Linux | grep -qi X-WRT && CI_KERNPART_EXT="kernel_stock"
\t\tdd if=/dev/mtd7 bs=64 count=1 2>/dev/null | grep -o MIPS.*Linux | grep -qi NATCAP && CI_KERNPART_EXT="kernel0_rsvd"
\t\tdd if=/dev/mtd0 2>/dev/null | grep -qi pb-boot && CI_KERNPART_EXT="kernel_stock"
\t\tnand_do_upgrade "$1"
\t\t;;
\t*)"""

assert "\t*)" in plat, "Could not find default case in platform.sh"
plat = plat.replace("\t*)", mir3_upgrade, 1)
with open(plat_path, "w") as f:
    f.write(plat)

# --- Patch 02_network ---
net_path = "target/linux/ramips/mt7620/base-files/etc/board.d/02_network"
with open(net_path, "r") as f:
    net = f.read()

# Switch port mapping (inserted right before ramips_setup_macs)
mir3_switch = """\txiaomi,miwifi-r3)
\t\tucidef_add_switch "switch0" \\
\t\t\t"1:lan" "4:lan" "0:wan" "6@eth0"
\t\t;;
\tesac
}

ramips_setup_macs()"""

assert "\tesac\n}\n\nramips_setup_macs()" in net, "Could not find switch esac block in 02_network"
net = net.replace("\tesac\n}\n\nramips_setup_macs()", mir3_switch, 1)

# MAC address mapping (inserted at the end of the ramips_setup_macs case block)
mir3_mac = """\txiaomi,miwifi-r3)
\t\twan_mac=$(mtd_get_mac_binary factory 0x28)
\t\tlan_mac=$(macaddr_setbit_la "$wan_mac")
\t\t;;
\tesac

\t[ -n "$lan_mac" ]"""

assert "\tesac\n\n\t[ -n \"$lan_mac\" ]" in net, "Could not find MAC esac block in 02_network"
net = net.replace("\tesac\n\n\t[ -n \"$lan_mac\" ]", mir3_mac, 1)

with open(net_path, "w") as f:
    f.write(net)
PY
