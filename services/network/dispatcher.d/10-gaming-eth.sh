#!/usr/bin/env bash
# NetworkManager dispatcher script for Ethernet gaming optimizations
# File: /etc/NetworkManager/dispatcher.d/10-gaming-eth.sh

INTERFACE="$1"
ACTION="$2"

# Only process Ethernet interfaces
if [[ ! "$INTERFACE" =~ ^(eth|enp|eno|ens) ]]; then
    exit 0
fi

case "$ACTION" in
    up)
        # Ethernet interface came up - apply gaming optimizations
        
        # 1. Disable Energy Efficient Ethernet (EEE) - causes microsecond delays
        if command -v ethtool &>/dev/null; then
            ethtool --set-eee "$INTERFACE" eee off 2>/dev/null || true
        fi
        
        # 2. Optimize ring buffer sizes
        if command -v ethtool &>/dev/null; then
            # Increase RX ring buffer to reduce packet drops
            ethtool -G "$INTERFACE" rx 4096 2>/dev/null || true
            ethtool -G "$INTERFACE" tx 4096 2>/dev/null || true
        fi
        
        # 3. Enable hardware offloading features
        if command -v ethtool &>/dev/null; then
            ethtool -K "$INTERFACE" gro on 2>/dev/null || true
            ethtool -K "$INTERFACE" gso on 2>/dev/null || true
            ethtool -K "$INTERFACE" tso on 2>/dev/null || true
            ethtool -K "$INTERFACE" rx-checksumming on 2>/dev/null || true
            ethtool -K "$INTERFACE" tx-checksumming on 2>/dev/null || true
        fi
        
        # 4. Set optimal queue discipline
        if command -v tc &>/dev/null; then
            # Use fq for better fairness and lower latency
            tc qdisc replace dev "$INTERFACE" root fq 2>/dev/null || true
        fi
        
        # 5. Increase TX queue length for better throughput
        if command -v ip &>/dev/null; then
            ip link set dev "$INTERFACE" txqueuelen 10000 2>/dev/null || true
        fi
        
        # 6. Set interrupt coalescing for lower latency
        if command -v ethtool &>/dev/null; then
            # Reduce interrupt coalescing delay
            ethtool -C "$INTERFACE" rx-usecs 1 2>/dev/null || true
            ethtool -C "$INTERFACE" tx-usecs 1 2>/dev/null || true
        fi
        
        logger -t "opengame-eth" "Applied gaming optimizations to $INTERFACE"
        ;;
        
    down)
        logger -t "opengame-eth" "Ethernet interface $INTERFACE went down"
        ;;
esac

exit 0