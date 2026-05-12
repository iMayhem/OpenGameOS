#!/usr/bin/env bash
# OpenGame OS WiFi Diagnostics Tool
# Provides comprehensive WiFi troubleshooting and information

set -euo pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

info() { echo -e "${CYAN}[INFO]${RESET} $*"; }
success() { echo -e "${GREEN}[OK]${RESET} $*"; }
warn() { echo -e "${YELLOW}[WARN]${RESET} $*"; }
error() { echo -e "${RED}[ERROR]${RESET} $*"; }
header() { echo -e "\n${BOLD}${BLUE}=== $* ===${RESET}"; }

# Check if running as root
if [[ $EUID -eq 0 ]]; then
    warn "Running as root - some tests may not reflect user experience"
fi

header "OpenGame OS WiFi Diagnostics"

# 1. Hardware Detection
header "WiFi Hardware Detection"

if command -v lspci &>/dev/null; then
    echo "PCI WiFi devices:"
    lspci | grep -i "wireless\|wifi\|802.11" || echo "  No PCI WiFi devices found"
fi

if command -v lsusb &>/dev/null; then
    echo -e "\nUSB WiFi devices:"
    lsusb | grep -i "wireless\|wifi\|802.11" || echo "  No USB WiFi devices found"
fi

echo -e "\nNetwork interfaces:"
ip link show | grep -E "wl|ww" || echo "  No wireless interfaces found"

# 2. Driver and Firmware Status
header "Driver and Firmware Status"

for iface in $(ls /sys/class/net/ | grep -E "wl|ww" || true); do
    echo "Interface: $iface"
    
    # Driver info
    if [[ -L "/sys/class/net/$iface/device/driver" ]]; then
        driver=$(basename "$(readlink "/sys/class/net/$iface/device/driver")")
        echo "  Driver: $driver"
    fi
    
    # Firmware info
    dmesg | grep -i "$iface\|$driver" | tail -3 | sed 's/^/  /'
    
    # Interface status
    if ip link show "$iface" | grep -q "UP"; then
        success "  Interface is UP"
    else
        warn "  Interface is DOWN"
    fi
    
    echo
done

# 3. NetworkManager Status
header "NetworkManager Status"

if systemctl is-active NetworkManager &>/dev/null; then
    success "NetworkManager is running"
    
    echo -e "\nActive connections:"
    nmcli con show --active 2>/dev/null || warn "Failed to get active connections"
    
    echo -e "\nWiFi status:"
    nmcli radio wifi 2>/dev/null || warn "Failed to get WiFi radio status"
    
    echo -e "\nAvailable networks (last scan):"
    nmcli dev wifi list 2>/dev/null | head -10 || warn "Failed to list WiFi networks"
    
else
    error "NetworkManager is not running"
    echo "Try: sudo systemctl start NetworkManager"
fi

# 4. wpa_supplicant Status
header "wpa_supplicant Status"

if pgrep wpa_supplicant &>/dev/null; then
    success "wpa_supplicant is running"
    
    # Show wpa_supplicant processes
    echo -e "\nwpa_supplicant processes:"
    ps aux | grep wpa_supplicant | grep -v grep | sed 's/^/  /'
else
    info "wpa_supplicant is not running (normal with NetworkManager)"
fi

# 5. Firmware Files
header "Firmware Status"

firmware_dirs=("/lib/firmware" "/usr/lib/firmware")
common_firmware=(
    "iwlwifi-*"
    "brcm/*"
    "ath*/*"
    "rtl*/*"
    "libertas/*"
)

for dir in "${firmware_dirs[@]}"; do
    if [[ -d "$dir" ]]; then
        echo "Firmware directory: $dir"
        for pattern in "${common_firmware[@]}"; do
            files=$(find "$dir" -name "$pattern" 2>/dev/null | wc -l)
            if [[ $files -gt 0 ]]; then
                echo "  $pattern: $files files"
            fi
        done
        echo
    fi
done

# 6. Power Management
header "Power Management"

for iface in $(ls /sys/class/net/ | grep -E "wl|ww" || true); do
    echo "Interface: $iface"
    
    # Check power save mode
    if command -v iw &>/dev/null; then
        power_save=$(iw dev "$iface" get power_save 2>/dev/null || echo "unknown")
        echo "  Power save: $power_save"
        
        if [[ "$power_save" == *"on"* ]]; then
            warn "  Power saving is enabled - may cause latency issues"
            echo "  Disable with: sudo iw dev $iface set power_save off"
        fi
    fi
    
    # Check if interface supports power management
    if [[ -f "/sys/class/net/$iface/device/power/control" ]]; then
        pm_control=$(cat "/sys/class/net/$iface/device/power/control" 2>/dev/null || echo "unknown")
        echo "  Device power control: $pm_control"
    fi
    
    echo
done

# 7. Signal Quality and Connection Info
header "Current Connection Info"

for iface in $(ls /sys/class/net/ | grep -E "wl|ww" || true); do
    if ip link show "$iface" | grep -q "UP"; then
        echo "Interface: $iface"
        
        # Get connection info with iw
        if command -v iw &>/dev/null; then
            iw dev "$iface" link 2>/dev/null | sed 's/^/  /' || echo "  Not connected"
            
            # Station info
            iw dev "$iface" station dump 2>/dev/null | head -20 | sed 's/^/  /' || true
        fi
        
        # Get IP info
        ip addr show "$iface" | grep "inet " | sed 's/^/  /' || echo "  No IP address"
        
        echo
    fi
done

# 8. DNS and Connectivity
header "DNS and Connectivity"

echo "DNS servers:"
if command -v systemd-resolve &>/dev/null; then
    systemd-resolve --status | grep "DNS Servers" | sed 's/^/  /' || echo "  systemd-resolved not available"
elif [[ -f /etc/resolv.conf ]]; then
    grep nameserver /etc/resolv.conf | sed 's/^/  /' || echo "  No nameservers in /etc/resolv.conf"
fi

echo -e "\nConnectivity test:"
if ping -c 1 -W 3 8.8.8.8 &>/dev/null; then
    success "Internet connectivity: OK"
else
    error "Internet connectivity: FAILED"
fi

if ping -c 1 -W 3 google.com &>/dev/null; then
    success "DNS resolution: OK"
else
    warn "DNS resolution: FAILED"
fi

# 9. Common Issues and Solutions
header "Common Issues and Solutions"

echo "If WiFi is not working, try these steps:"
echo
echo "1. Check if WiFi is enabled:"
echo "   nmcli radio wifi on"
echo
echo "2. Restart NetworkManager:"
echo "   sudo systemctl restart NetworkManager"
echo
echo "3. Reload WiFi driver (replace 'iwlwifi' with your driver):"
echo "   sudo modprobe -r iwlwifi && sudo modprobe iwlwifi"
echo
echo "4. Check for firmware issues in dmesg:"
echo "   dmesg | grep -i firmware"
echo
echo "5. Disable power saving for gaming:"
echo "   sudo iw dev wlan0 set power_save off"
echo
echo "6. Reset network configuration:"
echo "   sudo nmcli con delete id 'network-name'"
echo "   sudo nmcli dev wifi connect 'network-name' password 'password'"

# 10. Gaming-Specific Recommendations
header "Gaming Optimizations"

echo "For optimal gaming performance:"
echo
echo "• Disable WiFi power saving (already configured in OpenGame OS)"
echo "• Use 5GHz band when available (less congested)"
echo "• Position close to router (< 30 feet for 5GHz)"
echo "• Use WPA3 or WPA2-AES (avoid WEP/TKIP)"
echo "• Enable WMM (WiFi Multimedia) on router"
echo "• Consider wired connection for competitive gaming"

header "Diagnostics Complete"
echo "Save this output and share with support if needed."