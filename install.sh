#!/bin/sh
# JioRouter AX6000 (JIDU6401 / JIDU6J01) - OpenWrt 25.12+ Interactive Setup Installer
# Replicates the hardened, hardware-offloaded, memory-tuned & AdGuard/Tailscale/Omarchy stack safely.
# Zero personal credentials or hardcoded secrets included.

set -u

c_info()  { printf '\033[1;36m[INFO]\033[0m %s\n' "$*"; }
c_ok()    { printf '\033[1;32m[ OK ]\033[0m %s\n' "$*"; }
c_warn()  { printf '\033[1;33m[WARN]\033[0m %s\n' "$*"; }
c_err()   { printf '\033[1;31m[ERR ]\033[0m %s\n' "$*" >&2; }

ask_yn() {
  # $1 = prompt, $2 = default (y or n)
  local prompt="$1" def="$2" ans
  if [ "$def" = "y" ]; then
    printf '%s [Y/n]: ' "$prompt"
  else
    printf '%s [y/N]: ' "$prompt"
  fi
  read -r ans
  [ -z "$ans" ] && ans="$def"
  case "$ans" in
    y|Y|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

append_sysupgrade() {
  local path="$1"
  grep -qxF "$path" /etc/sysupgrade.conf 2>/dev/null || echo "$path" >> /etc/sysupgrade.conf
}

b64_encode_env() {
  # Expects AG_USER and AG_PASS in environment; outputs Base64(AG_USER:AG_PASS)
  ucode -e '
    const t="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    const s=getenv("AG_USER")+":"+getenv("AG_PASS");
    let o="";
    for (let i=0; i<length(s); i+=3) {
      let a=ord(s,i), b=i+1<length(s)?ord(s,i+1):0, c=i+2<length(s)?ord(s,i+2):0;
      let n=(a<<16)|(b<<8)|c;
      o+=substr(t,(n>>18)&63,1)+substr(t,(n>>12)&63,1);
      o+=(i+1<length(s)?substr(t,(n>>6)&63,1):"=");
      o+=(i+2<length(s)?substr(t,n&63,1):"=");
    }
    print(o);
  '
}

# ------------------------------------------------------------------------
# 0. Pre-flight Safety Checks
# ------------------------------------------------------------------------
[ "$(id -u)" -eq 0 ] || { c_err "Please run as root inside router SSH."; exit 1; }
command -v apk >/dev/null 2>&1 || { c_err "OpenWrt 25.12+ (apk) is required."; exit 1; }
command -v uci >/dev/null 2>&1 || { c_err "uci binary not found."; exit 1; }

BOARD="$(cat /tmp/sysinfo/board_name 2>/dev/null || echo unknown)"
FREE_MB="$(df -Pm /overlay 2>/dev/null | awk 'NR==2{print $4}')"
LAN_CIDR="$(uci -q get network.lan.ipaddr || echo 192.168.1.1)"
LAN_IP="${LAN_CIDR%%/*}"

printf '\n========================================================================\n'
printf ' JioRouter AX6000 (JIDU6401) - OpenWrt 25.12+ Guided Installer\n'
printf '========================================================================\n'
c_info "Board: $BOARD | LAN IP: $LAN_IP | Free /overlay: ${FREE_MB:-?} MB"

case "$BOARD" in
  *jidu6*|*ax6000*) : ;;
  *)
    c_warn "Detected board '$BOARD' does not look like a JioRouter AX6000 (JIDU6401/JIDU6J01)."
    ask_yn "LED sysfs paths & wireless tuning are built for JIDU6401. Continue anyway?" "n" || exit 1
    ;;
esac

if [ -n "${FREE_MB:-}" ] && [ "$FREE_MB" -lt 25 ]; then
  c_warn "Low /overlay space (${FREE_MB} MB). AdGuard + Tailscale + Omarchy need ~30 MB."
  ask_yn "Continue anyway?" "n" || exit 1
fi

if [ -s /etc/dropbear/authorized_keys ]; then
  c_warn "Existing SSH keys found in /etc/dropbear/authorized_keys:"
  cat /etc/dropbear/authorized_keys
  ask_yn "Do you recognize all keys above?" "y" || { c_err "Audit /etc/dropbear/authorized_keys before continuing."; exit 1; }
fi

# ------------------------------------------------------------------------
# 1. Interactive Feature Selection
# ------------------------------------------------------------------------
printf '\n--- Module Selection ---\n'
printf 'Wi-Fi Country Code [default IN]: '
read -r WIFI_COUNTRY
[ -z "$WIFI_COUNTRY" ] && WIFI_COUNTRY="IN"

DO_WIFI_TUNE=0
ask_yn "Apply stable Wi-Fi 6 tuning (Ch 1 HE20 20dBm, Ch 149 HE80 23dBm, psk2, ocv=0, disassoc_low_ack=0)?" "y" && DO_WIFI_TUNE=1

DO_IRQBALANCE=0
ask_yn "Install & enable irqbalance to spread Ethernet/Wi-Fi IRQs across all 4 cores?" "y" && DO_IRQBALANCE=1

WED_VAL="N"
ask_yn "Enable MediaTek WED Wi-Fi offload (wed_enable=Y)? (No/N recommended for 100-300 Mbps max stability)" "n" && WED_VAL="Y"

DO_ADGUARD=0
ask_yn "Install AdGuard Home (90 MiB cap) + Port 53 Hijack + Two-Strike Watchdog?" "y" && DO_ADGUARD=1

DO_DENY_DOT=0
if [ "$DO_ADGUARD" -eq 1 ]; then
  ask_yn "Also block DNS-over-TLS (port 853) on the LAN? Stops strict Private DNS bypassing AdGuard, but BREAKS Fire TV sticks (\"No internet\")." "n" && DO_DENY_DOT=1
fi

DO_TAILSCALE=0
ask_yn "Install Tailscale VPN + luci-app-tailscale-community + 50 MiB memory cap?" "y" && DO_TAILSCALE=1

DO_OMARCHY=0
ask_yn "Install OPTIONAL Omarchy Theme + Dock + Quick Panel? (cosmetic; skip for minimal builds)" "y" && DO_OMARCHY=1

DO_USB_STORAGE=0
ask_yn "Install USB 2.0 Storage drivers + ksmbd SMB Share + miniDLNA media server?" "n" && DO_USB_STORAGE=1

DO_USB_TETHER=0
ask_yn "Configure Android/Samsung USB Tethering backup WAN (wan_usb, metric 20, mtu 1400)?" "n" && DO_USB_TETHER=1

DO_GUEST=0
GUEST_PASS=""
if ask_yn "Configure Isolated Guest Wi-Fi (192.168.10.0/24, OpenWrt Guest, QR + Quick Panel toggle)?" "n"; then
  DO_GUEST=1
  while :; do
    printf 'Enter throwaway Guest Wi-Fi password (>= 8 chars): '
    read -r GUEST_PASS
    if [ "${#GUEST_PASS}" -ge 8 ]; then
      break
    fi
    c_warn "Password must be at least 8 characters."
  done
fi

DO_MTD_BACKUP=0
if [ -r /dev/mtd2ro ] && [ ! -f /tmp/Factory_mtd2.bin ]; then
  ask_yn "Dump Factory EEPROM (/dev/mtd2ro) to /tmp/Factory_mtd2.bin for safekeeping?" "y" && DO_MTD_BACKUP=1
fi

# ------------------------------------------------------------------------
# 2. EEPROM Backup & Custom Status LED (net-led)
# ------------------------------------------------------------------------
if [ "$DO_MTD_BACKUP" -eq 1 ]; then
  c_info "Dumping Factory EEPROM (/dev/mtd2ro) -> /tmp/Factory_mtd2.bin ..."
  dd if=/dev/mtd2ro of=/tmp/Factory_mtd2.bin 2>/dev/null && c_ok "Saved /tmp/Factory_mtd2.bin (copy it off /tmp to your PC)." || c_warn "Could not dump /dev/mtd2ro."
fi

c_info "Installing Custom Green / Yellow / Red Status LED (/usr/bin/net-led.sh)..."
cat << 'EOF' > /usr/bin/net-led.sh
#!/bin/sh
RED="/sys/class/leds/red:status"
GREEN="/sys/class/leds/green:status"
BLUE="/sys/class/leds/blue:status"

set_led() {
  echo none > "$1/trigger" 2>/dev/null
  if [ "$2" = "on" ]; then
    cat "$1/max_brightness" > "$1/brightness"
  else
    echo 0 > "$1/brightness"
  fi
}

set_led "$BLUE" off
state=""
fails=0

while true; do
  if ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1 || ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; then
    fails=0
    if [ "$state" != "green" ]; then
      set_led "$RED" off
      set_led "$GREEN" on
      state="green"
    fi
  else
    fails=$((fails + 1))
    if ip route 2>/dev/null | grep -q '^default'; then
      if [ "$state" != "yellow" ]; then
        if [ -z "$state" ] || [ "$fails" -ge 2 ]; then
          set_led "$RED" on
          set_led "$GREEN" on
          state="yellow"
        fi
      fi
    else
      if [ "$state" != "red" ]; then
        set_led "$GREEN" off
        set_led "$RED" on
        state="red"
      fi
    fi
  fi
  sleep 5
done
EOF
chmod +x /usr/bin/net-led.sh

cat << 'EOF' > /etc/init.d/net-led
#!/bin/sh /etc/rc.common
START=99
USE_PROCD=1

start_service() {
  procd_open_instance
  procd_set_param command /usr/bin/net-led.sh
  procd_set_param respawn
  procd_close_instance
}
EOF
chmod +x /etc/init.d/net-led
/etc/init.d/net-led enable >/dev/null 2>&1
/etc/init.d/net-led restart >/dev/null 2>&1
append_sysupgrade "/usr/bin/net-led.sh"
append_sysupgrade "/etc/init.d/net-led"
c_ok "Custom net-led service active."

# ------------------------------------------------------------------------
# 3. Hardware Offloading, WED, Packet Steering, Wi-Fi 6 & Kernel Tuning
# ------------------------------------------------------------------------
c_info "Configuring HWNAT (PPE), WED=$WED_VAL, Packet Steering, Cloudflare WAN DNS & Sysctl..."
uci set firewall.@defaults[0].flow_offloading='1'
uci set firewall.@defaults[0].flow_offloading_hw='1'
uci commit firewall

if grep -q "wed_enable=" /etc/modules.conf 2>/dev/null; then
  sed -i "s/wed_enable=.*/wed_enable=$WED_VAL/" /etc/modules.conf
else
  echo "options mt7915e wed_enable=$WED_VAL" >> /etc/modules.conf
fi

uci set network.globals.packet_steering='1'
if uci -q get network.wan >/dev/null; then
  uci set network.wan.peerdns='0'
  uci -q delete network.wan.dns
  uci add_list network.wan.dns='1.1.1.1'
  uci add_list network.wan.dns='1.0.0.1'
fi
if uci -q get network.wan6 >/dev/null; then
  uci set network.wan6.peerdns='0'
  uci -q delete network.wan6.dns
  uci add_list network.wan6.dns='2606:4700:4700::1111'
  uci add_list network.wan6.dns='2606:4700:4700::1001'
fi
uci commit network

if [ "$DO_WIFI_TUNE" -eq 1 ]; then
  if uci -q get wireless.radio0 >/dev/null; then
    uci set wireless.radio0.country="$WIFI_COUNTRY"
    uci set wireless.radio0.channel='1'
    uci set wireless.radio0.htmode='HE20'
    uci set wireless.radio0.txpower='20'
  fi
  if uci -q get wireless.default_radio0 >/dev/null; then
    uci set wireless.default_radio0.encryption='psk2'
    uci set wireless.default_radio0.ocv='0'
    uci set wireless.default_radio0.disassoc_low_ack='0'
  fi
  if uci -q get wireless.radio1 >/dev/null; then
    uci set wireless.radio1.country="$WIFI_COUNTRY"
    uci set wireless.radio1.channel='149'
    uci set wireless.radio1.htmode='HE80'
    uci set wireless.radio1.txpower='23'
  fi
  if uci -q get wireless.default_radio1 >/dev/null; then
    uci set wireless.default_radio1.encryption='psk2'
    uci set wireless.default_radio1.ocv='0'
    uci set wireless.default_radio1.disassoc_low_ack='0'
  fi
  uci commit wireless
fi

grep -q "vm.min_free_kbytes=16384" /etc/sysctl.conf 2>/dev/null || cat << 'EOF' >> /etc/sysctl.conf
vm.min_free_kbytes=16384
net.netfilter.nf_conntrack_udp_timeout=120
net.netfilter.nf_conntrack_udp_timeout_stream=180
EOF
sysctl -p >/dev/null 2>&1
/etc/init.d/network reload >/dev/null 2>&1
wifi reload >/dev/null 2>&1
c_ok "Core offloading, kernel tuning & Wi-Fi applied."

APK_UPDATED=0
ensure_apk_update() {
  if [ "$APK_UPDATED" -eq 0 ]; then
    c_info "Updating apk package index..."
    apk update || { c_err "apk update failed (check internet connection)."; exit 1; }
    APK_UPDATED=1
  fi
}

if [ "$DO_IRQBALANCE" -eq 1 ]; then
  ensure_apk_update
  c_info "Installing and enabling irqbalance + LuCI view..."
  apk add irqbalance luci-app-irqbalance || c_warn "irqbalance install skipped."
  if uci -q get irqbalance.irqbalance >/dev/null; then
    uci set irqbalance.irqbalance.enabled='1'
    uci commit irqbalance
    /etc/init.d/irqbalance enable >/dev/null 2>&1
    /etc/init.d/irqbalance restart >/dev/null 2>&1
    c_ok "irqbalance active across CPU cores."
  fi
fi

# ------------------------------------------------------------------------
# 4. AdGuard Home + API Auto-Config + Hijack + Watchdog
# ------------------------------------------------------------------------
AG_AUTH_OK=0
if [ "$DO_ADGUARD" -eq 1 ]; then
  ensure_apk_update
  c_info "Installing AdGuard Home (90 MiB Go cap) and moving dnsmasq to port 54..."
  apk add adguardhome || { c_err "Failed to install adguardhome."; exit 1; }

  uci set dhcp.@dnsmasq[0].port='54'
  uci set dhcp.@dnsmasq[0].cachesize='0'
  # dnsmasq off :53 stops advertising itself as the DHCPv4 DNS server, leaving
  # IPv4-only clients (e.g. managed work laptops) with NO DNS -> GlobalProtect
  # hangs on "Finding the best available gateway". Advertise the router explicitly.
  uci -q del_list dhcp.lan.dhcp_option="6,$LAN_IP"
  uci add_list dhcp.lan.dhcp_option="6,$LAN_IP"
  uci commit dhcp
  /etc/init.d/dnsmasq restart >/dev/null 2>&1

  uci set adguardhome.config.memlimit='94371840'
  uci commit adguardhome
  /etc/init.d/adguardhome enable >/dev/null 2>&1
  /etc/init.d/adguardhome restart >/dev/null 2>&1
  sleep 3

  # Check if already configured on :8080 or needs :3000 initial wizard
  AG_READY=0
  for _try in 1 2 3; do
    if uclient-fetch -T 2 -O /dev/null "http://127.0.0.1:8080/control/status" 2>&1 | grep -qE "HTTP error 401|HTTP/1|200"; then
      AG_READY=1
      break
    fi
    sleep 1
  done

  if [ "$AG_READY" -eq 0 ]; then
    printf '\n------------------------------------------------------------------------\n'
    c_warn "AdGuard Home needs its 1-minute initial setup wizard:"
    printf '  1. Open http://%s:3000 in your browser\n' "$LAN_IP"
    printf '  2. Admin Web Interface: All interfaces, Port 8080\n'
    printf '  3. DNS Server:          All interfaces, Port 53\n'
    printf '  4. Create your AdGuard Home admin username and password, then click Finish.\n'
    printf '------------------------------------------------------------------------\n'
  fi

  while :; do
    printf 'Enter your AdGuard Home admin username (or "skip" to configure DNS manually later): '
    read -r AG_USER
    [ "$AG_USER" = "skip" ] && break
    printf 'Enter your AdGuard Home admin password: '
    read -r AG_PASS
    export AG_USER AG_PASS
    AG_B64="$(b64_encode_env)"
    unset AG_USER AG_PASS

    if uclient-fetch -q -T 3 --header="Authorization: Basic $AG_B64" -O - "http://127.0.0.1:8080/control/status" 2>/dev/null | grep -q "protection_enabled"; then
      mkdir -p /etc/adguardhome
      printf "AG_B64='%s'\n" "$AG_B64" > /etc/adguardhome/rpcd.auth
      chmod 600 /etc/adguardhome/rpcd.auth
      # Intentionally NOT added to /etc/sysupgrade.conf so Base64 credentials stay out of cloud backups
      AG_AUTH_OK=1
      c_ok "Authenticated with AdGuard Home (:8080) and stored base64 auth header locally (chmod 600)."
      break
    else
      c_warn "Could not authenticate at http://127.0.0.1:8080/control/status (finish :3000 wizard or check credentials)."
    fi
  done

  if [ "$AG_AUTH_OK" -eq 1 ]; then
    c_info "Configuring AdGuard Home DNS, DoH upstreams, DNSSEC, 4 MB cache, logs & blocklists via API..."
    uclient-fetch -q -T 5 --header="Authorization: Basic $AG_B64" --header='Content-Type: application/json' \
      --post-data='{"upstream_mode":"parallel","upstream_dns":["[/lan/]127.0.0.1:54","1.1.1.1","https://dns.cloudflare.com/dns-query","https://dns.quad9.net/dns-query"],"bootstrap_dns":["1.1.1.1","9.9.9.9"],"use_private_ptr_resolvers":true,"local_ptr_upstreams":["127.0.0.1:54"],"ratelimit":0,"dnssec_enabled":true,"cache_size":4194304,"cache_optimistic":false}' \
      -O /dev/null "http://127.0.0.1:8080/control/dns_config" 2>/dev/null

    # Detect querylog & stats interval units dynamically (ms vs hours)
    QL_JSON="$(uclient-fetch -q -T 3 --header="Authorization: Basic $AG_B64" -O - "http://127.0.0.1:8080/control/querylog/config" 2>/dev/null)"
    QL_IV="$(printf '%s' "$QL_JSON" | jsonfilter -e '@.interval' 2>/dev/null)"
    if [ -n "$QL_IV" ] && [ "$QL_IV" -ge 86400000 ] 2>/dev/null; then QL_TARGET=86400000; else QL_TARGET=24; fi
    uclient-fetch -q -T 4 --method=PUT --header="Authorization: Basic $AG_B64" --header='Content-Type: application/json' \
      --body-data="{\"enabled\":true,\"anonymize_client_ip\":false,\"interval\":$QL_TARGET}" \
      -O /dev/null "http://127.0.0.1:8080/control/querylog/config/update" 2>/dev/null

    ST_JSON="$(uclient-fetch -q -T 3 --header="Authorization: Basic $AG_B64" -O - "http://127.0.0.1:8080/control/stats/config" 2>/dev/null)"
    ST_IV="$(printf '%s' "$ST_JSON" | jsonfilter -e '@.interval' 2>/dev/null)"
    if [ -n "$ST_IV" ] && [ "$ST_IV" -ge 86400000 ] 2>/dev/null; then ST_TARGET=604800000; else ST_TARGET=168; fi
    uclient-fetch -q -T 4 --method=PUT --header="Authorization: Basic $AG_B64" --header='Content-Type: application/json' \
      --body-data="{\"enabled\":true,\"interval\":$ST_TARGET,\"ignored\":[]}" \
      -O /dev/null "http://127.0.0.1:8080/control/stats/config/update" 2>/dev/null

    FLT_CUR="$(uclient-fetch -q -T 4 --header="Authorization: Basic $AG_B64" -O - "http://127.0.0.1:8080/control/filtering/status" 2>/dev/null)"
    if ! printf '%s' "$FLT_CUR" | grep -q "big.oisd.nl"; then
      uclient-fetch -q -T 10 --header="Authorization: Basic $AG_B64" --header='Content-Type: application/json' \
        --post-data='{"name":"OISD Big","url":"https://big.oisd.nl","whitelist":false}' \
        -O /dev/null "http://127.0.0.1:8080/control/filtering/add_url" 2>/dev/null
    fi
    if ! printf '%s' "$FLT_CUR" | grep -q "popupads.txt"; then
      uclient-fetch -q -T 10 --header="Authorization: Basic $AG_B64" --header='Content-Type: application/json' \
        --post-data='{"name":"HaGeZi Pop-Up Ads","url":"https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/popupads.txt","whitelist":false}' \
        -O /dev/null "http://127.0.0.1:8080/control/filtering/add_url" 2>/dev/null
    fi
    c_ok "AdGuard Home API configuration pushed."
  fi

  c_info "Applying Port 53 Hijack (Intercept-DNS) and Port 853 DoT rule (Deny-DoT, enabled=$DO_DENY_DOT)..."
  uci -q del firewall.dns_int
  uci set firewall.dns_int="redirect"
  uci set firewall.dns_int.name="Intercept-DNS"
  uci set firewall.dns_int.family="any"
  uci set firewall.dns_int.proto="tcp udp"
  uci set firewall.dns_int.src="lan"
  uci set firewall.dns_int.src_dport="53"
  uci set firewall.dns_int.target="DNAT"

  uci -q del firewall.dot_fwd
  uci set firewall.dot_fwd="rule"
  uci set firewall.dot_fwd.name="Deny-DoT"
  uci set firewall.dot_fwd.proto="tcp udp"
  uci set firewall.dot_fwd.src="lan"
  uci set firewall.dot_fwd.dest="wan"
  uci set firewall.dot_fwd.dest_port="853"
  uci set firewall.dot_fwd.target="REJECT"
  # Rule is always created so it can be toggled later in LuCI (Network -> Firewall -> Traffic Rules)
  uci set firewall.dot_fwd.enabled="$DO_DENY_DOT"
  uci commit firewall
  service firewall restart >/dev/null 2>&1

  c_info "Installing Two-Strike Automatic DNS Failover Watchdog..."
  cat << 'EOF' > /usr/bin/dns-watchdog.sh
#!/bin/sh
# Wait 30s after boot so AdGuard finishes loading filter lists
sleep 30

while true; do
  if [ "$(uci -q get dhcp.@dnsmasq[0].port)" = "54" ] && ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1; then
    if ! nslookup one.one.one.one 127.0.0.1 >/dev/null 2>&1 && sleep 5 && ! nslookup one.one.one.one 127.0.0.1 >/dev/null 2>&1; then
      logger -t dns-watchdog "AdGuard DNS unresponsive, attempting restart..."
      /etc/init.d/adguardhome restart
      sleep 8
      if ! nslookup one.one.one.one 127.0.0.1 >/dev/null 2>&1; then
        logger -t dns-watchdog "AdGuard still failed; failing over dnsmasq to port 53"
        /etc/init.d/adguardhome stop
        uci set dhcp.@dnsmasq[0].port='53'
        uci commit dhcp
        /etc/init.d/dnsmasq restart
      fi
    fi
  fi
  sleep 15
done
EOF
  chmod +x /usr/bin/dns-watchdog.sh

  cat << 'EOF' > /etc/init.d/dns-watchdog
#!/bin/sh /etc/rc.common
START=99
USE_PROCD=1

start_service() {
  procd_open_instance
  procd_set_param command /usr/bin/dns-watchdog.sh
  procd_set_param respawn
  procd_close_instance
}
EOF
  chmod +x /etc/init.d/dns-watchdog
  /etc/init.d/dns-watchdog enable >/dev/null 2>&1
  /etc/init.d/dns-watchdog restart >/dev/null 2>&1
  append_sysupgrade "/usr/bin/dns-watchdog.sh"
  append_sysupgrade "/etc/init.d/dns-watchdog"
  c_ok "DNS firewall rules & Two-Strike Watchdog active."
fi

# ------------------------------------------------------------------------
# 5. Tailscale VPN + luci-app-tailscale-community + 50 MiB Cap
# ------------------------------------------------------------------------
if [ "$DO_TAILSCALE" -eq 1 ]; then
  ensure_apk_update
  c_info "Installing tailscale + luci-app-tailscale-community..."
  apk add tailscale luci-app-tailscale-community || { c_err "Failed to install tailscale packages."; exit 1; }

  if ! grep -q "GOMEMLIMIT=50MiB" /etc/init.d/tailscale 2>/dev/null; then
    awk '/TS_DEBUG_FIREWALL_MODE/{print; print "  procd_append_param env GOMEMLIMIT=50MiB"; next}1' /etc/init.d/tailscale > /tmp/ts.tmp && \
      mv /tmp/ts.tmp /etc/init.d/tailscale && chmod +x /etc/init.d/tailscale
  fi

  cat << 'EOF' > /etc/rc.local
if [ -f /etc/init.d/tailscale ] && ! grep -q "GOMEMLIMIT=50MiB" /etc/init.d/tailscale; then
  awk '/TS_DEBUG_FIREWALL_MODE/{print; print "  procd_append_param env GOMEMLIMIT=50MiB"; next}1' /etc/init.d/tailscale > /tmp/ts.tmp && mv /tmp/ts.tmp /etc/init.d/tailscale && chmod +x /etc/init.d/tailscale && /etc/init.d/tailscale restart
fi
exit 0
EOF

  /etc/init.d/tailscale enable >/dev/null 2>&1
  /etc/init.d/tailscale restart >/dev/null 2>&1

  uci -q del firewall.tailscale
  uci set firewall.tailscale="zone"
  uci set firewall.tailscale.name="tailscale"
  uci set firewall.tailscale.device="tailscale0"
  uci set firewall.tailscale.input="ACCEPT"
  uci set firewall.tailscale.output="ACCEPT"
  uci set firewall.tailscale.forward="ACCEPT"
  uci set firewall.tailscale.masq="1"

  if ! uci show firewall 2>/dev/null | grep -q "src='tailscale'.*dest='wan'"; then
    uci add firewall forwarding >/dev/null
    uci set firewall.@forwarding[-1].src="tailscale"
    uci set firewall.@forwarding[-1].dest="wan"
  fi
  if ! uci show firewall 2>/dev/null | grep -q "src='tailscale'.*dest='lan'"; then
    uci add firewall forwarding >/dev/null
    uci set firewall.@forwarding[-1].src="tailscale"
    uci set firewall.@forwarding[-1].dest="lan"
  fi
  uci commit firewall
  service firewall restart >/dev/null 2>&1

  i=0
  while [ "$i" -lt 5 ] && [ ! -S /var/run/tailscale/tailscaled.sock ]; do
    sleep 1
    i=$((i + 1))
  done
  if [ "$(tailscale status --json 2>/dev/null | jsonfilter -e '@.BackendState' 2>/dev/null)" != "Running" ]; then
    c_info "Starting Tailscale login (open URL below if prompted, or approve in Tailscale Admin)..."
    tailscale up --accept-dns=false --advertise-exit-node --advertise-routes=192.168.1.0/24 </dev/null &
    sleep 4
  else
    tailscale set --accept-dns=false >/dev/null 2>&1 || true
  fi
  c_ok "Tailscale + LuCI Services -> Tailscale configured."
fi

# ------------------------------------------------------------------------
# 6. Omarchy Frontend Theme + Custom Dock + Quick Panel RPCDs
# ------------------------------------------------------------------------
if [ "$DO_OMARCHY" -eq 1 ]; then
  c_info "Installing frontend-only Omarchy LuCI theme (~7.8 MB, pinned commit 7c90580)..."
  OM_SHA="7c90580340f3fce71394eb377cdd9f85717bae9f"
  OM_URL="https://github.com/Kickskii/luci-theme-omarchy-personal/archive/${OM_SHA}.tar.gz"
  if [ ! -f /tmp/omarchy.tar.gz ]; then
    uclient-fetch -q -T 30 -O /tmp/omarchy.tar.gz "$OM_URL" 2>/dev/null || \
      c_warn "Could not download $OM_URL (no internet? Skipping theme files)."
  fi

  if [ -s /tmp/omarchy.tar.gz ]; then
    rm -rf /tmp/omarchy_src && mkdir -p /tmp/omarchy_src
    tar -xzf /tmp/omarchy.tar.gz -C /tmp/omarchy_src
    SRC="/tmp/omarchy_src/luci-theme-omarchy-personal-${OM_SHA}"
    [ -d "$SRC" ] || SRC="$(find /tmp/omarchy_src -maxdepth 1 -type d -name 'luci-theme-omarchy-personal-*' | head -n 1)"

    cp -a "$SRC/htdocs/luci-static/." /www/luci-static/
    mkdir -p /usr/share/ucode/luci/template/themes
    cp -a "$SRC/ucode/template/themes/." /usr/share/ucode/luci/template/themes/
    cp -a "$SRC/root/etc/uci-defaults/30_luci-theme-omarchy" /etc/uci-defaults/30_luci-theme-omarchy

    for d in /www/luci-static /usr/share/ucode/luci/template/themes; do
      for f in "$d"/omarchy-*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        [ ! -L "$f" ] && rm -rf "$f" && ln -s omarchy "$f"
      done
    done

    sed -i "s|:3000/|:8080/|g; s|(:3000)|(:8080)|g" /www/luci-static/resources/omarchy-dock.js
    awk '
/^const DOCK_SPEC = \[/ {
  print "const DOCK_SPEC = ["
  print "\t{ id: '\''overview'\'', label: '\''Overview'\'', icon: '\''home'\'', path: '\''admin/status/overview'\'' },"
  print "\t{ id: '\''wireless'\'', label: '\''Wi-Fi 6'\'', icon: '\''wifi'\'', path: '\''admin/network/wireless'\'' },"
  print "\t{ id: '\''firewall'\'', label: '\''Firewall'\'', icon: '\''health'\'', path: '\''admin/network/firewall'\'' },"
  print "\t{ id: '\''logs'\'', label: '\''System Log'\'', icon: '\''speed'\'', path: '\''admin/status/logs'\'' },"
  print "\t{ id: '\''upgrade'\'', label: '\''Sysupgrade'\'', icon: '\''tailscale'\'', path: '\''admin/system/attendedsysupgrade'\'' },"
  print "\t{ id: '\''adguard'\'', label: '\''AdGuard :8080'\'', icon: '\''adguard'\'', external: '\''http://'\'' + location.hostname + '\'':8080/'\'' },"
  skip=1; next
}
skip && /\{ sep: true \},/ { skip=0; print; next }
!skip { print }
' /www/luci-static/resources/omarchy-dock.js > /tmp/dock.tmp && mv /tmp/dock.tmp /www/luci-static/resources/omarchy-dock.js

    if ! grep -q "if (spec.external)" /www/luci-static/resources/omarchy-dock.js; then
      awk '
/if \(this\.activeWin && !this\.backdrop\.hidden && this\.activeWin\.dockId === spec\.id\)/ {
  print "\t\tif (spec.external) { window.open(spec.external, '\''_blank'\'', '\''noopener'\''); return; }"
}
{ print }
' /www/luci-static/resources/omarchy-dock.js > /tmp/dock.tmp && mv /tmp/dock.tmp /www/luci-static/resources/omarchy-dock.js
    fi

    chmod 755 /etc/uci-defaults/30_luci-theme-omarchy
    sh /etc/uci-defaults/30_luci-theme-omarchy >/dev/null 2>&1
    uci set luci.main.mediaurlbase='/luci-static/omarchy'
    uci commit luci

    F_CLK="/www/luci-static/resources/omarchy-clock.js"
    if [ -f "$F_CLK" ] && grep -q "nowRouter" "$F_CLK"; then
      [ -f "$F_CLK.bak" ] || cp -a "$F_CLK" "$F_CLK.bak"
      cat << 'EOF' > /tmp/clock_head.js
'use strict';
'require baseclass';
'require rpc';

const callMounts = rpc.declare({
  object: 'luci',
  method: 'getMountPoints',
  expect: { result: [] }
});

function fmtSz(b, dec) {
  if (b == null || b < 0) return '0M';
  const g = 1073741824, m = 1048576;
  if (b >= g) return (b / g).toFixed(dec ? 1 : 0) + 'G';
  return Math.round(b / m) + 'M';
}

const NOTES_KEY = 'omarchy.clock.notes';
const MONTHS = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December'
];
const DAYS = [
  'Sunday', 'Monday', 'Tuesday', 'Wednesday',
  'Thursday', 'Friday', 'Saturday'
];
const WD = [ 'SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT' ];

function isoWeek(y, m, d) {
  const dt = new Date(Date.UTC(y, m, d));
  const day = dt.getUTCDay() || 7;
  dt.setUTCDate(dt.getUTCDate() + 4 - day);
  const ys = new Date(Date.UTC(dt.getUTCFullYear(), 0, 1));
  return Math.ceil((((dt - ys) / 86400000) + 1) / 7);
}

function p2(n) {
  return String(n).padStart(2, '0');
}

function getNotes() {
  try { return JSON.parse(localStorage.getItem(NOTES_KEY)) || {}; }
  catch (e) { return {}; }
}

function saveNotes(obj) {
  try { localStorage.setItem(NOTES_KEY, JSON.stringify(obj)); }
  catch (e) {}
}

return baseclass.extend({
  mount(clockEl, menu) {
    if (!clockEl || this.pop)
      return;

    this.clockEl = clockEl;
    this.menu = menu;
    this.open = false;
    this.offsetMonths = 0;
    this.selectedKey = null;

    clockEl.setAttribute('role', 'button');
    clockEl.setAttribute('tabindex', '0');
    clockEl.setAttribute('aria-expanded', 'false');
    clockEl.title = 'Open Clock & Calendar';

    clockEl.addEventListener('click', L.bind(function(ev) {
      ev.stopPropagation();
      this.toggle();
    }, this));

    clockEl.addEventListener('keydown', L.bind(function(ev) {
      if (ev.key === 'Enter' || ev.key === ' ') {
        ev.preventDefault();
        this.toggle();
      }
    }, this));

    this.pop = E('div', {
      'id': 'o-clock-pop',
      'role': 'dialog',
      'aria-label': 'Clock & Calendar',
      'hidden': ''
    });
    document.body.appendChild(this.pop);

    document.addEventListener('mousedown', L.bind(function(ev) {
      if (this.open && !this.pop.contains(ev.target) &&
          !this.clockEl.contains(ev.target))
        this.close();
    }, this));

    document.addEventListener('keydown', L.bind(function(ev) {
      if (ev.key === 'Escape' && this.open)
        this.close();
    }, this));

    if (document.documentElement.hasAttribute('data-o-desktop'))
      this.mountHud();
  },

  mountHud() {
    if (this.hudEl) return;
    this.hudHm = E('span', { 'class': 'o-hd-hm' }, [ '--:--' ]);
    this.hudSec = E('span', { 'class': 'o-hd-s' }, [ '--' ]);
    this.hudDate = E('span', {}, [ '----.--.--' ]);
    this.hudUp = E('span', {}, [ 'UP --' ]);
    this.hudBars = {};
    this._mtick = 0;
    this._mounts = null;
    const barDefs = [
      [ 'cpu', 'CPU', 'cpu' ],
      [ 'ram', 'MEM', 'ram' ],
      [ 'flash', 'FLASH', 'disk' ],
      [ 'hdd', 'HDD', 'disk' ]
    ];
    const bars = barDefs.map(L.bind(function(b) {
      const val = E('span', { 'class': 'o-hd-bval' }, [ '--' ]);
      const fill = E('i', { 'style': 'width:0%' });
      this.hudBars[b[0]] = { val: val, fill: fill };
      return E('div', { 'class': 'o-hd-brow', 'data-k': b[2] }, [
        E('div', { 'class': 'o-hd-btop' }, [
          E('span', {}, [ b[1] ]), val
        ]),
        E('div', { 'class': 'o-hd-track' }, [ fill ])
      ]);
    }, this));

    this.hudEl = E('aside', {
      'id': 'o-desk-hud',
      'aria-label': 'System Clock & Resources'
    }, [
      E('div', { 'class': 'o-hd-top' }, [
        E('span', { 'class': 'o-hd-tag' }, [ '>_ OPENWRT' ]),
        E('span', { 'class': 'o-hd-tz' }, [ '[ LOCAL TIME ]' ])
      ]),
      E('div', {
        'class': 'o-hd-clock',
        'title': 'Click for Calendar',
        'click': L.bind(function(ev) {
          ev.stopPropagation();
          this.toggle();
        }, this)
      }, [
        this.hudHm,
        E('div', { 'class': 'o-hd-secbox' }, [
          E('span', { 'class': 'o-hd-seclbl' }, [ 'SEC' ]),
          this.hudSec
        ])
      ]),
      E('div', { 'class': 'o-hd-meta' }, [
        this.hudDate, this.hudUp
      ]),
      E('div', { 'class': 'o-hd-bars' }, bars)
    ]);

    document.body.appendChild(this.hudEl);
    this.tickHud();
    window.setInterval(L.bind(this.tickHud, this), 1000);
  },

  pollMounts() {
    if (this._mpending) return;
    this._mpending = true;
    callMounts().then(L.bind(function(res) {
      this._mpending = false;
      if (Array.isArray(res)) {
        this._mounts = res;
        this.updateHud();
      }
    }, this), L.bind(function() {
      this._mpending = false;
    }, this));
  },

  tickHud() {
    if (!this.hudEl) return;
    const n = this.nowRouter();
    this.hudHm.textContent = p2(n.h) + ':' + p2(n.min);
    this.hudSec.textContent = p2(n.s);
    this.hudDate.textContent = n.y + '.' + p2(n.m + 1) + '.' + p2(n.d);
    const dayShort = DAYS[n.w].slice(0, 3).toUpperCase();
    this.hudUp.textContent = dayShort +
      (n.up ? (' · UP ' + this.menu.span(n.up)) : '');
    if (this._mtick % 5 === 0)
      this.pollMounts();
    this._mtick++;
    this.updateHud();
  },

  updateHud() {
    const info = this.menu && this.menu.info;
    if (!this.hudEl || !info) return;

    if (Array.isArray(info.load)) {
      const l1 = info.load[0] / 65535;
      const cpct = Math.min(100, Math.max(1, Math.round(l1 / 4 * 100)));
      this.hudBars.cpu.fill.style.width = cpct + '%';
      this.hudBars.cpu.val.textContent = cpct + '% · ' + l1.toFixed(2);
      this.hudBars.cpu.val.title = 'Load: ' + info.load.map(
        function(n) { return (n / 65535).toFixed(2); }
      ).join(' ');
    }
    if (L.isObject(info.memory) && info.memory.total) {
      const m = info.memory;
      const mul = (m.total < 2097152) ? 1024 : 1;
      const tot = m.total * mul;
      const av = ((m.available != null) ?
        m.available : ((m.free || 0) + (m.buffered || 0))) * mul;
      const us = Math.max(0, tot - av);
      const mpct = Math.min(100, Math.round(100 * us / tot));
      this.hudBars.ram.fill.style.width = mpct + '%';
      this.hudBars.ram.val.textContent =
        fmtSz(tot) + ' · U:' + fmtSz(us) +
        ' F:' + fmtSz(av) + ' (' + mpct + '%)';
    }
    const ms = Array.isArray(this._mounts) ? this._mounts : [];
    const ov = ms.find(function(x) { return x.mount === '/overlay'; });
    if (ov && ov.size) {
      const av = (ov.avail != null) ? ov.avail : (ov.free || 0);
      const us = Math.max(0, ov.size - av);
      const pct = Math.min(100, Math.round(100 * us / ov.size));
      this.hudBars.flash.fill.style.width = pct + '%';
      this.hudBars.flash.val.textContent =
        fmtSz(ov.size) + ' · U:' + fmtSz(us) +
        ' F:' + fmtSz(av) + ' (' + pct + '%)';
    }
    const hdd = ms.find(function(x) { return x.mount === '/mnt/sda1'; });
    if (hdd && hdd.size) {
      const av = (hdd.avail != null) ? hdd.avail : (hdd.free || 0);
      const us = Math.max(0, hdd.size - av);
      const pct = Math.min(100, Math.round(100 * us / hdd.size));
      this.hudBars.hdd.fill.style.width = pct + '%';
      this.hudBars.hdd.val.textContent =
        fmtSz(hdd.size, 1) + ' · U:' + fmtSz(us, 1) +
        ' F:' + fmtSz(av, 1) + ' (' + pct + '%)';
    } else if (this._mounts) {
      this.hudBars.hdd.fill.style.width = '0%';
      this.hudBars.hdd.val.textContent = 'UNMOUNTED';
    }
  },
EOF
      awk '/^[ \t]*nowRouter\(\)/{f=1} f' "$F_CLK.bak" >> /tmp/clock_head.js
      mv /tmp/clock_head.js "$F_CLK"
    fi

    rm -rf /tmp/omarchy_src /tmp/omarchy.tar.gz
    c_ok "Omarchy theme, dock & real-time resource HUD installed."
  fi

  mkdir -p /usr/libexec/rpcd /usr/share/rpcd/acl.d

  if [ "$DO_TAILSCALE" -eq 1 ] || [ -x /usr/sbin/tailscale ]; then
    c_info "Wiring Omarchy Tailscale RPCD handler..."
    cat << 'EOF' > /usr/libexec/rpcd/omarchy-tailscale
#!/bin/sh
. /usr/share/libubox/jshn.sh
case "$1" in
  list) echo '{"status":{},"toggle":{"enable":true},"exitnode":{"advertise":true}}' ;;
  call)
    read -r INPUT
    case "$2" in
      status)
        json_init
        if pidof tailscaled >/dev/null 2>&1; then
          TSJ="$(tailscale status --json 2>/dev/null)"
          BACKEND="$(printf '%s' "$TSJ" | jsonfilter -e '@.BackendState' 2>/dev/null)"
          [ -z "$BACKEND" ] && BACKEND="Starting"
          IP="$(printf '%s' "$TSJ" | jsonfilter -e '@.Self.TailscaleIPs[0]' 2>/dev/null)"
          HOST="$(printf '%s' "$TSJ" | jsonfilter -e '@.Self.HostName' 2>/dev/null)"
          AUTH_URL="$(printf '%s' "$TSJ" | jsonfilter -e '@.AuthURL' 2>/dev/null)"
          if tailscale debug prefs 2>/dev/null | jsonfilter -e '@.AdvertiseRoutes[*]' 2>/dev/null | grep -qE '^0\.0\.0\.0/0$|^::/0$'; then
            EXIT_NODE=1
          else
            EXIT_NODE=0
          fi
          [ "$BACKEND" = "Running" ] && RUNNING=1 || RUNNING=0
          json_add_string "state" "$BACKEND"
          json_add_boolean "running" "$RUNNING"
          json_add_string "ip" "${IP:-}"
          json_add_string "hostname" "${HOST:-}"
          json_add_boolean "exit_node" "$EXIT_NODE"
          json_add_string "auth_url" "${AUTH_URL:-}"
        else
          json_add_string "state" "Stopped"
          json_add_boolean "running" 0
          json_add_string "ip" ""
          json_add_string "hostname" ""
          json_add_boolean "exit_node" 0
          json_add_string "auth_url" ""
        fi
        json_dump ;;
      toggle)
        EN="$(printf '%s' "$INPUT" | jsonfilter -e '@.enable' 2>/dev/null)"
        if [ "$EN" = "1" ] || [ "$EN" = "true" ]; then
          mkdir -p /etc/tailscale
          /etc/init.d/tailscale enable >/dev/null 2>&1
          /etc/init.d/tailscale start >/dev/null 2>&1
          i=0; while [ "$i" -lt 4 ] && [ ! -S /var/run/tailscale/tailscaled.sock ]; do sleep 1; i=$((i + 1)); done
          tailscale up --accept-dns=false </dev/null >/dev/null 2>&1 &
          sleep 1
        else
          tailscale down </dev/null >/dev/null 2>&1
          /etc/init.d/tailscale stop >/dev/null 2>&1
        fi
        echo '{"ok":true}' ;;
      exitnode)
        ADV="$(printf '%s' "$INPUT" | jsonfilter -e '@.advertise' 2>/dev/null)"
        if [ "$ADV" = "1" ] || [ "$ADV" = "true" ]; then
          tailscale set --advertise-exit-node=true </dev/null >/dev/null 2>&1
        else
          tailscale set --advertise-exit-node=false </dev/null >/dev/null 2>&1
        fi
        echo '{"ok":true}' ;;
    esac ;;
esac
EOF
    chmod 755 /usr/libexec/rpcd/omarchy-tailscale
    cat << 'EOF' > /usr/share/rpcd/acl.d/luci-omarchy-tailscale.json
{"luci-omarchy-tailscale":{"description":"Allow Omarchy UI to control Tailscale","read":{"ubus":{"omarchy-tailscale":["status"]}},"write":{"ubus":{"omarchy-tailscale":["toggle","exitnode"]}}}}
EOF
    append_sysupgrade "/usr/libexec/rpcd/omarchy-tailscale"
    append_sysupgrade "/usr/share/rpcd/acl.d/luci-omarchy-tailscale.json"
  fi

  if [ -f /etc/adguardhome/rpcd.auth ] || [ -x /usr/bin/AdGuardHome ]; then
    c_info "Wiring Omarchy AdGuard Home RPCD handler..."
    cat << 'EOF' > /usr/libexec/rpcd/omarchy-adguard
#!/bin/sh
. /usr/share/libubox/jshn.sh
[ -f /etc/adguardhome/rpcd.auth ] && . /etc/adguardhome/rpcd.auth

ag_get() {
  if [ -n "${AG_B64:-}" ]; then
    uclient-fetch -q -T 3 --header="Authorization: Basic $AG_B64" -O - "http://127.0.0.1:8080$1" 2>/dev/null
  else
    uclient-fetch -q -T 3 --user="${AG_USER:-}" --password="${AG_PASS:-}" -O - "http://127.0.0.1:8080$1" 2>/dev/null
  fi
}

ag_post() {
  if [ -n "${AG_B64:-}" ]; then
    uclient-fetch -q -T 3 --header="Authorization: Basic $AG_B64" \
      --header='Content-Type: application/json' --post-data="$2" -O - "http://127.0.0.1:8080$1" 2>/dev/null
  else
    uclient-fetch -q -T 3 --user="${AG_USER:-}" --password="${AG_PASS:-}" \
      --header='Content-Type: application/json' --post-data="$2" -O - "http://127.0.0.1:8080$1" 2>/dev/null
  fi
}

read_status() {
  if ! pidof AdGuardHome >/dev/null 2>&1; then RUN=0; PROT=0; return; fi
  P_RAW="$(ag_get /control/status | jsonfilter -e '@.protection_enabled' 2>/dev/null)"
  case "$P_RAW" in
    1|true) RUN=1; PROT=1 ;;
    0|false) RUN=1; PROT=0 ;;
    *) RUN=0; PROT=0 ;;
  esac
}

dump_status() {
  json_init
  json_add_boolean "running" "$RUN"
  json_add_boolean "protection" "$PROT"
  json_dump
}

case "$1" in
  list) echo '{"status":{},"toggle":{"enable":true}}' ;;
  call)
    read -r INPUT
    case "$2" in
      status) read_status; dump_status ;;
      toggle)
        EN="$(printf '%s' "$INPUT" | jsonfilter -e '@.enable' 2>/dev/null)"
        if [ "$EN" = "1" ] || [ "$EN" = "true" ]; then WANT_BOOL="true"; WANT_INT=1; else WANT_BOOL="false"; WANT_INT=0; fi
        ag_post /control/protection "{\"enabled\":$WANT_BOOL}" >/dev/null
        read_status
        if [ "$RUN" -eq 1 ] && [ "$PROT" -ne "$WANT_INT" ]; then
          ag_post /control/dns_config "{\"protection_enabled\":$WANT_BOOL}" >/dev/null
          read_status
        fi
        dump_status ;;
    esac ;;
esac
EOF
    chmod 755 /usr/libexec/rpcd/omarchy-adguard
    cat << 'EOF' > /usr/share/rpcd/acl.d/luci-omarchy-adguard.json
{"luci-omarchy-adguard":{"description":"Allow Omarchy UI to toggle AdGuard Home","read":{"ubus":{"omarchy-adguard":["status"]}},"write":{"ubus":{"omarchy-adguard":["toggle"]}}}}
EOF
    append_sysupgrade "/usr/libexec/rpcd/omarchy-adguard"
    append_sysupgrade "/usr/share/rpcd/acl.d/luci-omarchy-adguard.json"
  fi
fi

# ------------------------------------------------------------------------
# 7. Isolated Guest Wi-Fi (192.168.10.0/24) + 99-guest-fw4 + RPCD
# ------------------------------------------------------------------------
if [ "$DO_GUEST" -eq 1 ]; then
  c_info "Configuring Isolated Guest Wi-Fi (192.168.10.0/24, OpenWrt Guest)..."
  uci -q del network.br_guest
  uci set network.br_guest='device'
  uci set network.br_guest.type='bridge'
  uci set network.br_guest.name='br-guest'
  uci set network.br_guest.bridge_empty='1'

  uci -q del network.guest
  uci set network.guest='interface'
  uci set network.guest.proto='static'
  uci set network.guest.device='br-guest'
  uci set network.guest.ipaddr='192.168.10.1'
  uci set network.guest.netmask='255.255.255.0'
  uci commit network

  uci -q del dhcp.guest
  uci set dhcp.guest='dhcp'
  uci set dhcp.guest.interface='guest'
  uci set dhcp.guest.start='100'
  uci set dhcp.guest.limit='100'
  uci set dhcp.guest.leasetime='4h'
  uci set dhcp.guest.ra='disabled'
  uci set dhcp.guest.dhcpv6='disabled'
  uci add_list dhcp.guest.dhcp_option="6,$LAN_IP"
  uci commit dhcp

  uci -q del firewall.guest_zone
  uci set firewall.guest_zone='zone'
  uci set firewall.guest_zone.name='guest'
  uci add_list firewall.guest_zone.network='guest'
  uci set firewall.guest_zone.input='REJECT'
  uci set firewall.guest_zone.output='ACCEPT'
  uci set firewall.guest_zone.forward='REJECT'

  uci -q del firewall.guest_wan
  uci set firewall.guest_wan='forwarding'
  uci set firewall.guest_wan.src='guest'
  uci set firewall.guest_wan.dest='wan'

  uci -q del firewall.guest_dhcp
  uci set firewall.guest_dhcp='rule'
  uci set firewall.guest_dhcp.name='Allow-Guest-DHCP'
  uci set firewall.guest_dhcp.src='guest'
  uci set firewall.guest_dhcp.proto='udp'
  uci set firewall.guest_dhcp.dest_port='67'
  uci set firewall.guest_dhcp.target='ACCEPT'

  uci -q del firewall.guest_dns
  uci set firewall.guest_dns='rule'
  uci set firewall.guest_dns.name='Allow-Guest-DNS'
  uci set firewall.guest_dns.src='guest'
  uci set firewall.guest_dns.proto='tcp udp'
  uci set firewall.guest_dns.dest_port='53'
  uci set firewall.guest_dns.target='ACCEPT'

  uci -q del firewall.guest_dns_int
  uci set firewall.guest_dns_int='redirect'
  uci set firewall.guest_dns_int.name='Intercept-Guest-DNS'
  uci set firewall.guest_dns_int.family='any'
  uci set firewall.guest_dns_int.proto='tcp udp'
  uci set firewall.guest_dns_int.src='guest'
  uci set firewall.guest_dns_int.src_dport='53'
  uci set firewall.guest_dns_int.dest='lan'
  uci set firewall.guest_dns_int.dest_ip="$LAN_IP"
  uci set firewall.guest_dns_int.dest_port='53'
  uci set firewall.guest_dns_int.target='DNAT'

  uci -q del firewall.guest_dot
  uci set firewall.guest_dot='rule'
  uci set firewall.guest_dot.name='Deny-Guest-DoT'
  uci set firewall.guest_dot.src='guest'
  uci set firewall.guest_dot.dest='wan'
  uci set firewall.guest_dot.proto='tcp udp'
  uci set firewall.guest_dot.dest_port='853'
  uci set firewall.guest_dot.target='REJECT'
  uci commit firewall

  uci -q del wireless.guest_radio0
  uci set wireless.guest_radio0='wifi-iface'
  uci set wireless.guest_radio0.device='radio0'
  uci set wireless.guest_radio0.network='guest'
  uci set wireless.guest_radio0.mode='ap'
  uci set wireless.guest_radio0.ssid='OpenWrt Guest'
  uci set wireless.guest_radio0.encryption='psk2'
  uci set wireless.guest_radio0.key="$GUEST_PASS"
  uci set wireless.guest_radio0.isolate='1'
  uci set wireless.guest_radio0.disabled='0'
  uci commit wireless

  /etc/init.d/network reload >/dev/null 2>&1
  /etc/init.d/dnsmasq restart >/dev/null 2>&1
  service firewall restart >/dev/null 2>&1
  wifi reload >/dev/null 2>&1

  cat << 'EOF' > /etc/hotplug.d/net/99-guest-fw4
[ "$ACTION" = "add" ] && [ "$INTERFACE" = "phy0-ap1" ] && (sleep 2; /etc/init.d/firewall reload) >/dev/null 2>&1 &
EOF
  chmod 644 /etc/hotplug.d/net/99-guest-fw4
  append_sysupgrade "/etc/hotplug.d/net/99-guest-fw4"

  mkdir -p /usr/libexec/rpcd /usr/share/rpcd/acl.d
  cat << 'EOF' > /usr/libexec/rpcd/guestwifi
#!/bin/sh
st(){ [ "$(uci -q get wireless.guest_radio0.disabled)" = "0" ] && echo '{"on":true}' || echo '{"on":false}'; }
case "$1" in
  list) echo '{"status":{},"power":{"on":true}}' ;;
  call)
    if [ "$2" = "status" ]; then st
    elif [ "$2" = "power" ]; then
      read -r inp
      if printf '%s' "$inp" | grep -Eq '"on":[[:space:]]*(true|1)'; then
        uci set wireless.guest_radio0.disabled='0'
      else
        uci set wireless.guest_radio0.disabled='1'
      fi
      uci commit wireless
      wifi reload >/dev/null 2>&1
      st
    fi ;;
esac
EOF
  chmod 755 /usr/libexec/rpcd/guestwifi
  cat << 'EOF' > /usr/share/rpcd/acl.d/luci-guestwifi.json
{"luci-guestwifi":{"description":"Allow toggling isolated Guest Wi-Fi from Omarchy Quick Panel","read":{"ubus":{"guestwifi":["status"]}},"write":{"ubus":{"guestwifi":["power"]}}}}
EOF
  append_sysupgrade "/usr/libexec/rpcd/guestwifi"
  append_sysupgrade "/usr/share/rpcd/acl.d/luci-guestwifi.json"
  c_ok "Isolated Guest Wi-Fi & guestwifi RPCD configured."
fi

# ------------------------------------------------------------------------
# 7b. Optional USB 2.0 Storage, ksmbd Share & miniDLNA
# ------------------------------------------------------------------------
if [ "$DO_USB_STORAGE" -eq 1 ]; then
  ensure_apk_update
  c_info "Installing USB storage, NTFS/exFAT/ext4, ksmbd & miniDLNA..."
  apk add kmod-usb-storage kmod-usb-storage-uas block-mount \
    kmod-fs-ntfs3 kmod-fs-exfat kmod-fs-ext4 usbutils \
    ksmbd-server luci-app-ksmbd minidlna luci-app-minidlna || \
    c_warn "One or more USB storage packages failed."
  mkdir -p /mnt/sda1
  if uci -q get ksmbd.@globals[0] >/dev/null; then
    uci set ksmbd.@globals[0].interface='lan'
    uci commit ksmbd
  fi
  if uci -q get minidlna.@minidlna[0] >/dev/null; then
    uci set minidlna.@minidlna[0].interface='br-lan'
    uci set minidlna.@minidlna[0].friendly_name='OpenWrt Media'
    uci set minidlna.@minidlna[0].inotify='1'
    uci commit minidlna
  fi
  /etc/init.d/fstab enable >/dev/null 2>&1
  c_ok "USB storage, ksmbd & miniDLNA packages installed."
fi

# ------------------------------------------------------------------------
# 7c. Optional Android/Samsung USB Tethering Backup WAN (wan_usb)
# ------------------------------------------------------------------------
if [ "$DO_USB_TETHER" -eq 1 ]; then
  ensure_apk_update
  c_info "Installing USB tethering drivers (CDC-NCM + RNDIS + CDC-Ether)..."
  apk add kmod-usb-net kmod-usb-net-cdc-ncm kmod-usb-net-rndis \
    kmod-usb-net-cdc-ether usbutils || \
    c_warn "One or more USB tethering drivers failed."
  uci set network.wan_usb='interface'
  uci set network.wan_usb.proto='dhcp'
  uci set network.wan_usb.device='usb0'
  uci set network.wan_usb.metric='20'
  uci set network.wan_usb.mtu='1400'
  uci commit network
  for z in $(uci show firewall | sed -n "s/\.name='wan'$//p"); do
    uci -q del_list "$z.network=wan_usb"
    uci add_list "$z.network=wan_usb"
    uci set "$z.mtu_fix=1"
  done
  uci commit firewall
  /etc/init.d/network reload >/dev/null 2>&1
  /etc/init.d/firewall reload >/dev/null 2>&1
  c_ok "Backup wan_usb (usb0, metric 20, mtu 1400) configured."
  c_info "Note: metric 20 fails over automatically only if the fiber WAN link drops; unplug fiber WAN cable (or add mwan3) if ISP drops while link stays up."
fi

# ------------------------------------------------------------------------
# 8. Final Cache Refresh & Reboot Prompt
# ------------------------------------------------------------------------
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache
/etc/init.d/rpcd restart >/dev/null 2>&1
/etc/init.d/uhttpd restart >/dev/null 2>&1

printf '\n========================================================================\n'
c_ok "Setup complete!"
printf '  - LuCI Web UI:     http://%s\n' "$LAN_IP"
[ "$DO_ADGUARD" -eq 1 ] && printf '  - AdGuard Home UI: http://%s:8080\n' "$LAN_IP"
[ "$DO_USB_STORAGE" -eq 1 ] && printf '  - USB Drive next:  plug drive -> block info -> LuCI System -> Mount Points + ksmbd.adduser -a smbuser\n'
[ -f /tmp/Factory_mtd2.bin ] && printf '  - Copy /tmp/Factory_mtd2.bin to your PC, then run: rm /tmp/Factory_mtd2.bin\n'
if [ "$DO_OMARCHY" -eq 1 ]; then
  printf '  - Revert theme:    uci set luci.main.mediaurlbase=/luci-static/bootstrap && uci commit luci && rm -rf /tmp/luci-* && /etc/init.d/uhttpd restart\n'
fi
printf '========================================================================\n'

if ask_yn "Reboot router now so offload & sysctl settings take full effect?" "y"; then
  c_info "Rebooting..."
  reboot
fi
