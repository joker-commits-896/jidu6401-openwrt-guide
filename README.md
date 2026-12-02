# JioRouter AX6000 (JIDU6401 / JIDU6J01) — OpenWrt 25.12+ Setup Guide

A hardened, hardware-offloaded, and memory-tuned OpenWrt setup guide for **JioRouter AX6000 (`jiorouter,ax6000-jidu6j01` / MediaTek Filogic 830 `MT7986A`)**, complete with an illustrated 20-page PDF manual and sanitized copy-paste commands.

![Cover](cover.jpg)

## What's Inside This Repo

| File | Description |
| :--- | :--- |
| [`Install_JIDU6401.bat`](Install_JIDU6401.bat) + [`install.ps1`](install.ps1) | Windows 1-click launcher (auto-backups `Factory_mtd2.bin` + config to Desktop, uploads & runs `install.sh` over SSH) |
| [`install.sh`](install.sh) | Standalone BusyBox `sh` guided installer for any `JIDU6401` / `JIDU6J01` on OpenWrt 25.12+ (handles HWNAT/WED choice, `net-led`, AdGuard API auto-config, Tailscale + LuCI UI, Omarchy + Quick Panel RPCDs, Guest Wi-Fi) |
| [`JIDU6401_OpenWrt_Setup_Guide.pdf`](JIDU6401_OpenWrt_Setup_Guide.pdf) | 20-page illustrated field manual with architecture, LED state, DNS failover diagrams, and live Omarchy UI screenshot |
| [`setup_commands.txt`](setup_commands.txt) | Sanitized, plain-text copy-paste commands (zero PDF formatting/ligature issues) |
| [`omarchy_dashboard_clean.png`](omarchy_dashboard_clean.png) | Sanitized live screenshot of the frontend-only Omarchy (Everforest) UI on the JIDU6401 |
| [`guide.html`](guide.html) | Printable HTML + inline SVG source for the PDF guide |
| [`cover.jpg`](cover.jpg) | Cover illustration |

---

## Highlights & Verified Results

- **Security & Backups:** SSH/startup audit, root password hardening, `mtd2` (`Factory` EEPROM) backup, and `/etc/rc.local` self-healing memory check.
- **Custom Status LED (`net-led`):**
  - **Green:** Internet reachable (`1.1.1.1` / `8.8.8.8`)
  - **Yellow:** WAN gateway active, upstream internet down
  - **Red:** WAN link unplugged / no gateway
- **Hardware Acceleration & Wireless Stability:**
  - `fw4` Hardware Flow Offloading (`flow_offloading_hw='1'`) on PPE (`wed_enable=N` default for rock-solid zero-reboot stability on OpenWrt 25.12.6; `wed_enable=Y` optional for higher-speed offload testing)
  - Balanced `packet_steering='1'` across CPU cores
  - 5 GHz Ch `149` (`HE80`, `23 dBm`) & 2.4 GHz Ch `1` (`HE20`, `20 dBm`), `psk2` (`WPA2-AES CCMP`), `ocv='0'`, `disassoc_low_ack='0'` on both bands (stops Windows/Android WPA3 `sae-mixed` transition drops & `30 dBm` link asymmetry)
  - `vm.min_free_kbytes=16384` (16 MB DMA RAM reserve) + `120s` / `180s` UDP conntrack timeouts (prevents IPSec / Palo Alto GlobalProtect VPN stalls)
  - **Observed:** `114 Mbps` on a 100 Mbps fiber plan · **Waveform Bufferbloat Grade A (LAN) / A+ (Wi-Fi)** without SQM · **Clean `12V 2A+` PSU required** (`ramoops` is active; empty `/sys/fs/pstore/` after sudden resets indicates a sagging 12V power adapter or WED/WDT lockup)
- **Network-Wide Ad Blocking & Failover:**
  - **AdGuard Home** (`90 MiB` Go memory cap, `4 MB` cache, `DNSSEC: ON`, `OISD Big` + `HaGeZi Pop-Up Ads`, `24h` logs)
  - `fw4` Port `53` DNS Hijack + Port `853` DoT Block (catches hardcoded `8.8.8.8` and Android Private DNS)
  - **Two-Strike `dns-watchdog`:** Waits `30s` on boot for blocklist loading, then tests `127.0.0.1:53` twice (5s apart) while WAN is up; restarts AdGuard (+`8s` grace) or fails over `dnsmasq` back to port `53` so household internet never drops
  - **Observed:** `95%` DNS adblock test score (pair with Firefox + uBlock Origin or Brave for cosmetic/same-domain ads)
- **Remote VPN & 5G Ad-Blocking (`Tailscale` + LuCI UI):**
  - Installs `tailscale` + `luci-app-tailscale-community` (`/admin/services/tailscale` → **Services → Tailscale**) and injects `procd_append_param env GOMEMLIMIT=50MiB` after `TS_DEBUG_FIREWALL_MODE` (persisted via `/etc/rc.local`).
  - Works seamlessly behind ISP **IPv4 CGNAT** + IPv6 (`Exit Node` + `192.168.1.0/24` subnet + AdGuard DNS on 5G, keeping `~328 MB` RAM available out of 512 MB).
- **Optional LuCI Ricing ([`luci-theme-omarchy-personal`](https://github.com/Kickskii/luci-theme-omarchy-personal)):**
  - **Why we did NOT run the repo's `install.sh` / `--all` / `--packages` / `--doh`:**
    - `--doh` reworks the DNS stack (`dnsmasq :53` → `AdGuard :5353` → `https-dns-proxy`), breaking our `AdGuard :53` + `dnsmasq :54` + `dns-watchdog` failover architecture.
    - `--packages` installs `sqm-scripts`, `miniupnpd-nftables`, `usteer`, and `kmod-tcp-bbr`, conflicting with MediaTek HWNAT offloading (already hitting `114 Mbps` and Bufferbloat `A / A+`).
    - Plain `install.sh` also adds extra `setup/apps/` cron scripts and copies templates to `/usr/share/ucode/template/`, whereas OpenWrt 25.12.6 on this board uses `/usr/share/ucode/luci/template/themes/`.
  - Instead, `setup_commands.txt` (Section H) extracts **only the frontend theme** (`~7.8 MB` total, `0 MB` idle router RAM, pinned to commit `7c90580`), preserves Linux symlinks, customizes `omarchy-dock.js` for `Overview`, `Wi-Fi 6`, `Firewall`, `System Log`, `Attended Sysupgrade`, and `AdGuard :8080`, and provides a 1-line instant revert to Bootstrap.
  - **Cron-Free Omarchy Quick Panel & Popover RPCDs (Section J):** Optional space-indented `/usr/libexec/rpcd/` handlers (`guestwifi`, `omarchy-tailscale`, `omarchy-adguard` with local-only `chmod 600` base64 auth in `/etc/adguardhome/rpcd.auth`, intentionally omitted from `/etc/sysupgrade.conf` cloud backups) enable all 4 Quick Panel tiles (`Wi-Fi`, `Guest Wi-Fi`, `Tailscale`, `AdGuard Home`), the top-bar Tailscale popover (`Exit Node` + `Tailscale Settings →`), and safe upgrade persistence.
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
