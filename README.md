# JioRouter AX6000 (JIDU6401 / JIDU6J01) — OpenWrt 25.12+ Setup Guide

A hardened, hardware-offloaded, and memory-tuned OpenWrt setup guide for **JioRouter AX6000 (`jiorouter,ax6000-jidu6j01` / MediaTek Filogic 830 `MT7986A`)**, complete with an illustrated 23-page PDF manual and sanitized copy-paste commands.

![Cover](cover.jpg)

## What's Inside This Repo

| File | Description |
| :--- | :--- |
| [`install.sh`](install.sh) | Standalone BusyBox `sh` guided installer for any `JIDU6401` / `JIDU6J01` on OpenWrt 25.12+ (handles HWNAT/WED choice, `irqbalance`, `net-led`, AdGuard API auto-config, Tailscale `--accept-dns=false` + LuCI UI, optional Omarchy + live HUD + Quick Panel RPCDs, Guest Wi-Fi, USB 2.0 storage/tethering) |
| [`JIDU6401_OpenWrt_Setup_Guide.pdf`](JIDU6401_OpenWrt_Setup_Guide.pdf) | 23-page illustrated field manual with architecture, LED state, DNS failover diagrams, USB 2.0/NAS/DLNA/tethering, and live Omarchy UI screenshot |
| [`setup_commands.txt`](setup_commands.txt) | Sanitized, plain-text copy-paste commands (zero PDF formatting/ligature issues) |
| [`omarchy_dashboard_clean.png`](omarchy_dashboard_clean.png) | Sanitized live screenshot of the frontend-only Omarchy (Everforest) UI on the JIDU6401 |
| [`guide.html`](guide.html) | Printable HTML + inline SVG source for the PDF guide |
| [`cover.jpg`](cover.jpg) | Cover illustration |

---

## Quick Start (Run `install.sh` from Windows, macOS or Linux)

Run these from a PC on the router's LAN. Windows 10/11 has `ssh`/`scp` built in (PowerShell). You'll be asked for the router's root password.

1. **Back up first** (factory EEPROM + current config):
   ```sh
   ssh root@192.168.1.1 "dd if=/dev/mtd2ro of=/tmp/Factory_mtd2.bin && sysupgrade -b /tmp/config_backup.tar.gz"
   scp -O root@192.168.1.1:/tmp/Factory_mtd2.bin root@192.168.1.1:/tmp/config_backup.tar.gz .
   ssh root@192.168.1.1 "rm /tmp/Factory_mtd2.bin /tmp/config_backup.tar.gz"
   ```
   Keep both files somewhere safe off the router. `Factory_mtd2.bin` holds the Wi-Fi calibration data and can't be regenerated.
2. **Upload and run the installer.** It asks questions, so `-t` is required:
   ```sh
   scp -O install.sh root@192.168.1.1:/tmp/install.sh
   ssh -t root@192.168.1.1 "sh /tmp/install.sh"
   ```
3. **Reconnect your devices' Wi-Fi** afterwards, so they pick up the new DHCP DNS setting.

---

## Highlights & Verified Results

- **Security & Backups:** SSH/startup audit, root password hardening, `mtd2` (`Factory` EEPROM) backup, and `/etc/rc.local` self-healing memory check.
- **Custom Status LED (`net-led`):**
  - **Green:** Internet reachable (`1.1.1.1` / `8.8.8.8`)
  - **Yellow:** WAN gateway active, upstream internet down
  - **Red:** WAN link unplugged / no gateway
- **Hardware Acceleration & Wireless Stability:**
  - `fw4` Hardware Flow Offloading (`flow_offloading_hw='1'`) on PPE (`wed_enable=N` default for stability & AQL Wi-Fi fairness on OpenWrt 25.12.6; `wed_enable=Y` optional)
  - Balanced `packet_steering='1'` + `irqbalance` across all 4 Cortex-A53 cores
  - 5 GHz Ch `149` (`HE80`, `23 dBm`) & 2.4 GHz Ch `1` (`HE20`, `20 dBm`), `psk2` (`WPA2-AES CCMP`), `ocv='0'`, `disassoc_low_ack='0'` on both bands (stops Windows/Android WPA3 `sae-mixed` transition drops & `30 dBm` link asymmetry)
  - `vm.min_free_kbytes=16384` (16 MB DMA RAM reserve) + `120s` / `180s` UDP conntrack timeouts (prevents IPSec / Palo Alto GlobalProtect VPN stalls)
  - **Observed:** `114 Mbps` on a 100 Mbps fiber plan (`1d 4h+` verified continuous uptime, `0` drops; multi-week soak ongoing) · **Waveform Bufferbloat Grade A (LAN) / A+ (Wi-Fi)** without SQM · **Clean `12V 2A+` PSU required** (`ramoops` is active; empty `/sys/fs/pstore/` after sudden resets indicates a sagging 12V power adapter or WED/WDT lockup)
- **Network-Wide Ad Blocking & Failover:**
  - **AdGuard Home** (`90 MiB` Go memory cap, `4 MB` cache, `DNSSEC: ON`, `OISD Big` + `HaGeZi Pop-Up Ads`, `24h` logs)
  - `fw4` Port `53` DNS Hijack (catches hardcoded `8.8.8.8`) + **optional** Port `853` DoT Block (stops strict Android Private DNS bypassing AdGuard). `install.sh` asks about the DoT block and defaults to **No**, because it makes Fire TV sticks report "No internet" (it blocks their DoT connectivity check). The rule is still created, so you can toggle it later with `uci set firewall.dot_fwd.enabled='1'` or `'0'`.
  - **LAN DHCP advertises `6,192.168.1.1`:** with dnsmasq moved to `:54` it no longer hands out a DNS server over DHCPv4. IPv4-only clients (managed work laptops) would get **no DNS** and GlobalProtect hangs on *"Finding the best available gateway"* while working on a phone hotspot. Setting this DHCP option fixes it.
  - **Two-Strike `dns-watchdog`:** Waits `30s` on boot for blocklist loading, then tests `127.0.0.1:53` twice (5s apart) while WAN is up; restarts AdGuard (+`8s` grace) or fails over `dnsmasq` back to port `53` so household internet never drops
  - **Observed:** `95%` DNS adblock test score (pair with Firefox + uBlock Origin or Brave for cosmetic/same-domain ads)
- **Remote VPN & 5G Ad-Blocking (`Tailscale` + LuCI UI):**
  - Installs `tailscale` + `luci-app-tailscale-community` (`/admin/services/tailscale` → **Services → Tailscale**), runs with **`--accept-dns=false`** (prevents `100.100.100.100` from looping router DNS or breaking `apk`/`wget` with `Operation not permitted` when Tailscale Global DNS points back to the router), and injects `procd_append_param env GOMEMLIMIT=50MiB` after `TS_DEBUG_FIREWALL_MODE` (persisted via `/etc/rc.local`).
  - Works seamlessly behind ISP **IPv4 CGNAT** + IPv6 (`Exit Node` + `192.168.1.0/24` subnet + AdGuard DNS on 5G, keeping `~328 MB` RAM available out of 512 MB).
- **Optional LuCI Ricing ([`luci-theme-omarchy-personal`](https://github.com/Kickskii/luci-theme-omarchy-personal)):**
  - *Purely cosmetic (`~7.8 MB` flash, `0 MB` idle RAM) — skip for minimum-maintenance builds, or revert to stock Bootstrap anytime in 1 command.*
  - **Why we did NOT run the repo's `install.sh` / `--all` / `--packages` / `--doh`:**
    - `--doh` reworks the DNS stack (`dnsmasq :53` → `AdGuard :5353` → `https-dns-proxy`), breaking our `AdGuard :53` + `dnsmasq :54` + `dns-watchdog` failover architecture.
    - `--packages` installs `sqm-scripts`, `miniupnpd-nftables`, `usteer`, and `kmod-tcp-bbr`, conflicting with MediaTek HWNAT offloading (already hitting `114 Mbps` and Bufferbloat `A / A+`).
    - Plain `install.sh` also adds extra `setup/apps/` cron scripts and copies templates to `/usr/share/ucode/template/`, whereas OpenWrt 25.12.6 on this board uses `/usr/share/ucode/luci/template/themes/`.
  - Instead, `setup_commands.txt` (Section H) extracts **only the frontend theme** (pinned to commit `7c90580`), preserves Linux symlinks, customizes `omarchy-dock.js` (`Overview`, `Wi-Fi 6`, `Firewall`, `System Log`, `Attended Sysupgrade`, `AdGuard :8080`), and `Section K3` optionally upgrades `omarchy-clock.js` to display live **Total · Used · Free** for `MEM`, `FLASH` (`/overlay`), and `HDD` (`/mnt/sda1`).
  - **Cron-Free Omarchy Quick Panel & Popover RPCDs (Section J):** Optional space-indented `/usr/libexec/rpcd/` handlers (`guestwifi`, `omarchy-tailscale` with `--accept-dns=false`, `omarchy-adguard` with local-only `chmod 600` base64 auth in `/etc/adguardhome/rpcd.auth`, intentionally omitted from `/etc/sysupgrade.conf` cloud backups) enable all 4 Quick Panel tiles (`Wi-Fi`, `Guest Wi-Fi`, `Tailscale`, `AdGuard Home`), the top-bar Tailscale popover (`Exit Node` + `Tailscale Settings →`), and safe upgrade persistence.
- **Optional USB 2.0 Storage (`ksmbd` + `miniDLNA`) & Android USB Tethering (Section K):**
  - `JIDU6401` (`jidu6j01`) has a factory **USB 2.0** port (`~25–35 MB/s` SMB; `JIDU6101` is unpopulated). Supports `ntfs3` (`umask=000`) / `exfat` / `ext4` auto-mount via UUID, password-protected LAN-only SMB (`ksmbd-server` — note `ksmbd.adduser` is inside `ksmbd-server`, no `ksmbd-utils` on OpenWrt 25.12), `minidlna` (`br-lan`, port `8200`) for DLNA players like Resonāda / VLC, and optional Android/Samsung USB tethering backup WAN (`cdc-ncm` + `rndis` + `cdc-ether`, `wan_usb`, `metric='20'`, `mtu='1400'`, `mtu_fix='1'`; switches over automatically only if the physical fiber link drops — unplug the fiber WAN cable or add `mwan3` if ISP drops upstream while link stays up). *Never place swap on a USB HDD.*
- **Optional Isolated Guest Wi-Fi (`192.168.10.0/24`) + QR + Omarchy Toggle:**
  - Separate `br-guest` subnet (`192.168.10.0/24`, IPv6 disabled, `isolate='1'`) with `guest → wan` firewall only—blocks `192.168.1.0/24` LAN devices, LuCI, AdGuard UI, and SSH while routing guest DNS (`dhcp_option='6,192.168.1.1'` + `Intercept-Guest-DNS` to `192.168.1.1:53`) through AdGuard for live Query Log tracking + ad-blocking, plus DoT `:853` block.
  - Uses its own separate `OpenWrt Guest` passphrase + QR code sharing (never exposes your main Wi-Fi password), `/etc/hotplug.d/net/99-guest-fw4` to keep `phy0-ap1` inside `fw4` `flowtable ft` across toggles/reboots, and an optional cron-free `/usr/libexec/rpcd/guestwifi` handler so Omarchy's Quick Panel toggles it ON/OFF in 1 click.
- **Zero-Reinstall Upgrades:** Uses OpenWrt **Attended Sysupgrade** (`owut check && owut upgrade` or LuCI **System → Attended Sysupgrade**) to keep `adguardhome`, `tailscale`, and scripts intact across firmware updates.

---

## Notes Before Running

1. **Country Code:** Commands set `country='IN'` and 5 GHz Channel `149` (`HE80`). Change `'IN'` (and channel if needed) if you are outside India.
2. **AdGuard Firewall Order & Operations:** Complete the AdGuard setup wizard at `http://192.168.1.1:3000` (Port `8080` Web UI, Port `53` DNS) **before** applying the `Intercept-DNS` firewall rules in Section D Step 3. **Never stop AdGuard manually** while `Intercept-DNS` is active (DNS would go nowhere)—use Quick Panel **Pause** or Query Log **Unblock** instead.
3. **DNS Watchdog Recovery:** Check `logread | grep dns-watchdog` occasionally. If failover ever triggers, restore AdGuard with:
   ```sh
   uci set dhcp.@dnsmasq[0].port='54' && uci commit dhcp && /etc/init.d/dnsmasq restart && /etc/init.d/adguardhome start
   ```
4. **Upgrading an existing install (before this fix):** if a work VPN only connects on a hotspot, add the missing DHCP DNS option, then reconnect the laptop's Wi-Fi:
   ```sh
   uci add_list dhcp.lan.dhcp_option='6,192.168.1.1' && uci commit dhcp && /etc/init.d/dnsmasq restart
   ```
