cat <<'EOF' > /usrdata/dnsmasq_watchdog.sh
#!/bin/sh

XML_CFG="/etc/data/mobileap_cfg.xml"
CUSTOM_CONF="/usrdata/dnsmasq.bridge0.conf"
LEASE_FILE="/var/run/data/dnsmasq.leases"
PID_FILE="/var/run/data/dnsmasq.pid"
DNSMASQ_BIN="/usr/bin/dnsmasq"
IFACE="bridge0"
MAX_FAIL=3
FAIL_COUNT=0

get_xml_val() {
    tag="$1"
    sed -n "s:.*<${tag}>\([^<]*\)</${tag}>.*:\1:p" "$XML_CFG" | head -n 1
}

build_dnsmasq_conf() {
    AP_IP=$(get_xml_val "APIPAddr")
    NETMASK=$(get_xml_val "SubNetMask")
    START_IP=$(get_xml_val "StartIP")
    END_IP=$(get_xml_val "EndIP")
    LEASE=$(get_xml_val "LeaseTime")
    PRI_DNS=$(get_xml_val "IPv4PrimaryAddress")
    SIP_CFG=$(get_xml_val "DefaultSIPServerConfig")

    if [ -z "$PRI_DNS" ] || [ "$PRI_DNS" = "0.0.0.0" ]; then
        DNS_IP="$AP_IP"
    else
        DNS_IP="$PRI_DNS"
    fi

    cat <<CONF_EOF > "$CUSTOM_CONF"
conf-file=/etc/data/dnsmasq.conf
dhcp-leasefile=${LEASE_FILE}
addn-hosts=/etc/data/hosts
pid-file=${PID_FILE}
interface=${IFACE}
dhcp-script=/bin/dnsmasq_script.sh
dhcp-range=${IFACE},${START_IP},${END_IP},${NETMASK},${LEASE}
dhcp-option-force=6,${DNS_IP}
dhcp-option-force=26,1500
CONF_EOF

    [ -n "$SIP_CFG" ] && echo "dhcp-option-force=120,${SIP_CFG}" >> "$CUSTOM_CONF"
}

is_dhcp_port_alive() {
    grep -qE '^[ ]*[0-9]+: [0-9A-Fa-f]+:0043 ' /proc/net/udp
}

is_client_alive() {
    [ ! -s "$LEASE_FILE" ] && return 0

    CLIENT_IPS=$(grep -v '^duid' "$LEASE_FILE" | cut -d' ' -f3 | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$')
    [ -z "$CLIENT_IPS" ] && return 0

    for ip in $CLIENT_IPS; do
        if ip neigh show dev "$IFACE" | grep -Fw "$ip" | grep -qE "REACHABLE|STALE|DELAY"; then
            return 0
        fi
        if ping -c 1 -W 2 "$ip" >/dev/null 2>&1; then
            return 0
        fi
    done

    return 1
}

restart_dnsmasq_safe() {
    build_dnsmasq_conf
    if [ -f "$CUSTOM_CONF" ]; then
        logger -t watchdog "Merestart dnsmasq dari $CUSTOM_CONF (port 67 atau client tidak merespon)"

        [ -f "$PID_FILE" ] && kill "$(cat "$PID_FILE")" 2>/dev/null
        killall dnsmasq 2>/dev/null
        sleep 1

        if pgrep -x dnsmasq >/dev/null 2>&1; then
            killall -9 dnsmasq 2>/dev/null
            sleep 1
        fi

        "$DNSMASQ_BIN" --conf-file="$CUSTOM_CONF" --user=radio --group=radio
    fi
}

if ! is_dhcp_port_alive; then
    restart_dnsmasq_safe
    exit 0
fi

while [ "$FAIL_COUNT" -lt "$MAX_FAIL" ]; do
    if is_client_alive; then
        exit 0
    fi

    FAIL_COUNT=$((FAIL_COUNT + 1))
    sleep 5
done

restart_dnsmasq_safe
EOF
chmod +x /usrdata/dnsmasq_watchdog.sh

cat <<'EOF' > /etc/systemd/system/dnsmasq-watchdog.service
[Unit]
Description=Watchdog dnsmasq bridge0 (port 67 & client)
After=network.target

[Service]
Type=oneshot
ExecStart=/bin/sh /usrdata/dnsmasq_watchdog.sh
EOF

cat <<'EOF' > /etc/systemd/system/dnsmasq-watchdog.timer
[Unit]
Description=Run dnsmasq-watchdog every 2 minutes

[Timer]
OnBootSec=1min
OnUnitActiveSec=2min
AccuracySec=10s

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now dnsmasq-watchdog.timer
systemctl list-timers dnsmasq-watchdog.timer
