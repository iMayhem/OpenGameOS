#!/usr/bin/env bash
# NetworkManager dispatcher script for WiFi gaming optimizations
# File: /etc/NetworkManager/dispatcher.d/20-gaming-wifi.sh

# This script runs when WiFi interfaces come up/down
# It applies gaming-specific optimizations to reduce latency

INTERFACE="$1"
ACTION="$2"

# Only process WiFi interfaces
if [[ ! "$INTERFACE" =~ ^wl ]]; then
    exit 0
fi

case "$ACTION" in
    up)
        # WiFi interface came up - apply gaming optimizations
        
        # 1. Disable power saving (critical for low latency)
        if command -v iw &>/dev/null; then
            iw dev "$INTERFACE" set power_save off 2>/dev/null || true
        fi
        
        # 2. Set optimal queue discipline for gaming traffic
        if command -v tc &>/dev/null; then
            # Use fq_codel with gaming-friendly parameters
            tc qdisc replace dev "$INTERFACE" root fq_codel \
                limit 1000 \
                flows 1024 \
                target 5ms \
                interval 100ms \
                quantum 1514 \
                ecn 2>/dev/null || true
        fi
        
        # 3. Optimize network buffer sizes
        echo 'net.core.rmem_default = 262144' > /proc/sys/net/core/rmem_default 2>/dev/null || true
        echo 'net.core.rmem_max = 16777216' > /proc/sys/net/core/rmem_max 2>/dev/null || true
        echo 'net.core.wmem_default = 262144' > /proc/sys/net/core/wmem_default 2>/dev/null || true
        echo 'net.core.wmem_max = 16777216' > /proc/sys/net/core/wmem_max 2>/dev/null || true
        
        # 4. Enable WiFi Multimedia (WMM) if supported
        if [[ -d "/sys/class/net/$INTERFACE/queues" ]]; then
            # Set up traffic classes for game packets
            for queue in /sys/class/net/"$INTERFACE"/queues/tx-*; do
                if [[ -f "$queue/xps_cpus" ]]; then
                    # Bind queues to CPU cores for better performance
                    echo "f" > "$queue/xps_cpus" 2>/dev/null || true
                fi
            done
        fi
        
        # 5. Log the optimization
        logger -t "opengame-wifi" "Applied gaming optimizations to $INTERFACE"
        ;;
        
    down)
        # WiFi interface went down - cleanup if needed
        logger -t "opengame-wifi" "WiFi interface $INTERFACE went down"
        ;;
esac

exit 0