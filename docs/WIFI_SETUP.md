# OpenGame OS - WiFi Setup Guide

OpenGame OS includes comprehensive WiFi support with gaming-optimized configurations. This guide covers setup, troubleshooting, and optimization.

## 🚀 Quick Setup

### Method 1: Using the Launcher (Recommended)
1. Boot into OpenGame OS
2. Press **B** button or **Tab** to open Settings
3. Navigate to **Network Settings**
4. Select your WiFi network
5. Enter password if required
6. Connection will be saved automatically

### Method 2: Command Line
```bash
# Scan for networks
nmcli dev wifi list

# Connect to a network
nmcli dev wifi connect "YourNetworkName" password "YourPassword"

# Check connection status
nmcli con show --active
```

## 📡 Supported Hardware

OpenGame OS includes firmware for all major WiFi chipsets:

### Intel WiFi (Most Common)
- **iwlwifi driver** - All modern Intel cards
- **Supported series**: AX200, AX201, AC9560, AC9260, AC8265, AC7265, etc.
- **Performance**: Excellent, low latency
- **Gaming rating**: ⭐⭐⭐⭐⭐

### Realtek WiFi
- **rtl8xxxu/rtw88/rtw89 drivers**
- **Common models**: RTL8821CE, RTL8822CE, RTL8852AE
- **USB dongles**: RTL8188EU, RTL8192EU, RTL8812AU
- **Gaming rating**: ⭐⭐⭐⭐

### Broadcom WiFi
- **brcmfmac driver** (open source)
- **Common in**: MacBooks, some laptops
- **Models**: BCM4360, BCM4352, BCM43602
- **Gaming rating**: ⭐⭐⭐⭐

### Atheros/Qualcomm WiFi
- **ath9k/ath10k/ath11k drivers**
- **Common models**: QCA6174, QCA9377, AR9485
- **Gaming rating**: ⭐⭐⭐⭐

### MediaTek WiFi
- **mt76 driver**
- **Models**: MT7921, MT7922, MT7615
- **Gaming rating**: ⭐⭐⭐

## ⚡ Gaming Optimizations

OpenGame OS automatically applies these optimizations:

### 1. Power Management Disabled
```bash
# Automatically applied - prevents latency spikes
iw dev wlan0 set power_save off
```

### 2. Low-Latency Queue Discipline
```bash
# Applied via NetworkManager dispatcher
tc qdisc replace dev wlan0 root fq_codel target 5ms
```

### 3. WMM (WiFi Multimedia) Enabled
- Game traffic gets priority over web browsing
- Voice/video calls get highest priority
- Background downloads get lowest priority

### 4. Optimized Buffer Sizes
- Increased network buffers for better throughput
- Reduced interrupt coalescing for lower latency

## 🔧 Manual Optimizations

### For Competitive Gaming
```bash
# Check current power save status
iw dev wlan0 get power_save

# Disable power save (if not already done)
sudo iw dev wlan0 set power_save off

# Check WiFi channel utilization
sudo iw dev wlan0 scan | grep -E "freq|signal"

# Force 5GHz band (less congested)
nmcli con modify "YourNetwork" 802-11-wireless.band a
```

### Router Settings for Gaming
1. **Use 5GHz band** when possible (less congested)
2. **Enable WMM/QoS** on your router
3. **Use channel width 80MHz** for better throughput
4. **Avoid channels 1, 6, 11** on 2.4GHz (use auto)
5. **Enable WPA3** or WPA2-AES (avoid WEP/TKIP)

## 🛠️ Troubleshooting

### WiFi Not Detected
```bash
# Check if WiFi hardware is detected
lspci | grep -i wireless
lsusb | grep -i wireless

# Check if driver is loaded
lsmod | grep -E "iwlwifi|rtw|brcm|ath"

# Check if interface exists
ip link show | grep wl
```

### Connection Issues
```bash
# Run comprehensive diagnostics
sudo /usr/local/bin/wifi-diagnostics.sh

# Check NetworkManager status
systemctl status NetworkManager

# Restart NetworkManager
sudo systemctl restart NetworkManager

# Check for firmware errors
dmesg | grep -i firmware
```

### Poor Performance
```bash
# Check signal strength
iwconfig wlan0

# Check for interference
sudo iw dev wlan0 scan | grep -E "freq|signal" | sort -n

# Test latency to router
ping -c 10 192.168.1.1

# Test internet speed
curl -s https://raw.githubusercontent.com/sivel/speedtest-cli/master/speedtest.py | python3
```

## 📊 Performance Expectations

### Latency Targets (to router)
- **Excellent**: < 2ms
- **Good**: 2-5ms  
- **Acceptable**: 5-10ms
- **Poor**: > 10ms

### Throughput Expectations
| WiFi Standard | Max Speed | Real-world Gaming |
|---------------|-----------|-------------------|
| 802.11n (2.4GHz) | 150 Mbps | 50-80 Mbps |
| 802.11n (5GHz) | 300 Mbps | 100-200 Mbps |
| 802.11ac | 1.3 Gbps | 300-600 Mbps |
| 802.11ax (WiFi 6) | 9.6 Gbps | 500-1000 Mbps |

## 🔍 Advanced Diagnostics

### Check WiFi Card Capabilities
```bash
# Show supported features
iw phy phy0 info

# Show current connection details
iw dev wlan0 link

# Show station statistics
iw dev wlan0 station dump
```

### Monitor Real-time Performance
```bash
# Watch signal strength
watch -n 1 'iwconfig wlan0 | grep -E "Signal|Bit Rate"'

# Monitor network traffic
sudo iftop -i wlan0

# Check for packet loss
mtr google.com
```

## 🚨 Common Issues & Solutions

### Issue: "No WiFi Networks Found"
**Solution:**
```bash
# Enable WiFi radio
nmcli radio wifi on

# Restart WiFi interface
sudo ip link set wlan0 down
sudo ip link set wlan0 up

# Reload driver
sudo modprobe -r iwlwifi && sudo modprobe iwlwifi
```

### Issue: "Authentication Failed"
**Solution:**
```bash
# Delete old connection
nmcli con delete "NetworkName"

# Reconnect with correct password
nmcli dev wifi connect "NetworkName" password "CorrectPassword"
```

### Issue: "Connected but No Internet"
**Solution:**
```bash
# Check DNS
nslookup google.com

# Flush DNS cache
sudo systemd-resolve --flush-caches

# Check routing
ip route show
```

### Issue: "High Latency/Lag"
**Solution:**
```bash
# Verify power save is off
iw dev wlan0 get power_save

# Check for interference
sudo iw dev wlan0 scan | grep -c "BSS"

# Switch to 5GHz if available
nmcli con modify "YourNetwork" 802-11-wireless.band a
```

## 📱 Hotspot Mode

Create a WiFi hotspot for other devices:

```bash
# Create hotspot
nmcli dev wifi hotspot ifname wlan0 ssid "OpenGameOS" password "gaming123"

# Check hotspot status
nmcli con show --active

# Stop hotspot
nmcli con down Hotspot
```

## 🔐 Security Best Practices

1. **Use WPA3** when available (best security)
2. **Use WPA2-AES** as fallback (avoid TKIP)
3. **Never use WEP** (easily cracked)
4. **Use strong passwords** (12+ characters)
5. **Disable WPS** on your router
6. **Enable MAC filtering** for extra security
7. **Use guest networks** for IoT devices

## 📈 Performance Monitoring

### Built-in Tools
- **Launcher Network Screen** - Real-time status
- **MangoHud Overlay** - Network usage in games
- **System Monitor** - Detailed statistics

### Command Line Monitoring
```bash
# Real-time bandwidth usage
nload wlan0

# Network statistics
ss -tuln

# Connection quality over time
ping -i 0.2 8.8.8.8 | ts '[%H:%M:%S]'
```

## 🎮 Gaming-Specific Tips

### For Different Game Types

**FPS Games (CS:GO, Valorant)**
- Prioritize low latency over bandwidth
- Use 5GHz band
- Position close to router
- Consider wired connection for tournaments

**MMORPGs (WoW, FF14)**
- Stable connection more important than speed
- 2.4GHz acceptable if stable
- Monitor for disconnections

**Battle Royale (Fortnite, PUBG)**
- Need both low latency and good bandwidth
- 5GHz recommended
- Avoid peak usage hours

**Streaming Games (Stadia, GeForce Now)**
- High bandwidth requirement (25+ Mbps)
- Consistent connection critical
- Wired strongly recommended

## 🆘 Getting Help

If you're still having issues:

1. **Run diagnostics**: `sudo wifi-diagnostics.sh`
2. **Check logs**: `journalctl -u NetworkManager -f`
3. **Test with live USB** to rule out hardware issues
4. **Check router firmware** updates
5. **Contact support** with diagnostic output

## 📚 Additional Resources

- [NetworkManager Documentation](https://networkmanager.dev/)
- [Linux Wireless Wiki](https://wireless.wiki.kernel.org/)
- [OpenGame OS Community Forum](https://github.com/opengame-os/opengame-os/discussions)
- [Gaming Router Setup Guide](docs/ROUTER_GAMING_SETUP.md)