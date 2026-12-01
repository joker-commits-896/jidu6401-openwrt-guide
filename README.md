# JioRouter AX6000 (JIDU6401 / JIDU6J01) — OpenWrt 25.12+ Setup Guide

A hardened, hardware-offloaded, and memory-tuned OpenWrt setup guide for **JioRouter AX6000 (`jiorouter,ax6000-jidu6j01` / MediaTek Filogic 830 `MT7986A`)**, complete with an illustrated 13-page PDF manual and sanitized copy-paste commands.

![Cover](cover.jpg)

## What's Inside This Repo

| File | Description |
| :--- | :--- |
| [`JIDU6401_OpenWrt_Setup_Guide.pdf`](JIDU6401_OpenWrt_Setup_Guide.pdf) | 13-page illustrated field manual with architecture, LED state, and DNS failover diagrams |
| [`setup_commands.txt`](setup_commands.txt) | Sanitized, plain-text copy-paste commands (zero PDF formatting/ligature issues) |
| [`guide.html`](guide.html) | Printable HTML + inline SVG source for the PDF guide |
| [`cover.jpg`](cover.jpg) | Cover illustration |

---

## Highlights & Verified Results

- **Security & Backups:** SSH/startup audit, root password hardening, `mtd2` (`Factory` EEPROM) backup, and `/etc/rc.local` self-healing memory check.
- **Custom Status LED (`net-led`):**
  - **Green:** Internet reachable (`1.1.1.1` / `8.8.8.8`)
  - **Yellow:** WAN gateway active, upstream internet down
  - **Red:** WAN link unplugged / no gateway
- **Hardware Acceleration & Kernel Tuning:**
  - `fw4` Hardware Flow Offloading (`flow_offloading_hw='1'`) + MediaTek WED (`mt7915e wed_enable=Y`)
  - Balanced `packet_steering='1'` (avoids WED IRQ contention)
  - 5 GHz Ch `149` (`HE80`, `30 dBm`) & 2.4 GHz Ch `1` (`HE20`, `sae-mixed`, `ocv='0'`)
  - `vm.min_free_kbytes=16384` (16 MB DMA RAM reserve) + tightened UDP conntrack timeouts (`30s` / `60s`)
  - **Observed:** `114 Mbps` on a 100 Mbps fiber plan · **Waveform Bufferbloat Grade A (LAN) / A+ (Wi-Fi)** without SQM
- **Network-Wide Ad Blocking & Failover:**
  - **AdGuard Home** (`90 MiB` Go memory cap, `4 MB` cache, `DNSSEC: ON`, `OISD Big` + `HaGeZi Pop-Up Ads`, `24h` logs)
  - `fw4` Port `53` DNS Hijack + Port `853` DoT Block (catches hardcoded `8.8.8.8` and Android Private DNS)
  - **Two-Strike `dns-watchdog`:** Tests `127.0.0.1:53` twice (5s apart) while WAN is up; restarts AdGuard or fails over `dnsmasq` back to port `53` so household internet never drops
  - **Observed:** `95%` DNS adblock test score (pair with Firefox + uBlock Origin or Brave for cosmetic/same-domain ads)
- **Remote VPN & 5G Ad-Blocking (`Tailscale`):**
  - Works seamlessly behind ISP **IPv4 CGNAT** + IPv6 (`GOMEMLIMIT=50MiB` persisted via `/etc/rc.local`)
  - Exit Node + `192.168.1.0/24` subnet + AdGuard DNS on 5G (`~328 MB` RAM available out of 512 MB)
- **Zero-Reinstall Upgrades:** Uses OpenWrt **Attended Sysupgrade** (`owut check && owut upgrade` or LuCI **System → Attended Sysupgrade**) to keep `adguardhome`, `tailscale`, and scripts intact across firmware updates.

---

## Notes Before Running

1. **Country Code:** Commands set `country='IN'` and 5 GHz Channel `149` (`HE80`). Change `'IN'` (and channel if needed) if you are outside India.
2. **AdGuard Firewall Order:** Complete the AdGuard setup wizard at `http://192.168.1.1:3000` (Port `8080` Web UI, Port `53` DNS) **before** applying the `Intercept-DNS` firewall rules in Section D Step 3.
3. **DNS Watchdog Recovery:** Check `logread | grep dns-watchdog` occasionally. If failover ever triggers, restore AdGuard with:
   ```sh
   uci set dhcp.@dnsmasq[0].port='54' && uci commit dhcp && /etc/init.d/dnsmasq restart && /etc/init.d/adguardhome start
   ```
