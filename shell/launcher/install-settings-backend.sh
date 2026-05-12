#!/bin/bash
# OpenGame OS - Settings Backend Installation Script
# Installs and enables the settings backend service

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVICE_FILE="$SCRIPT_DIR/../../services/systemd/ogos-settings-backend.service"
BACKEND_SCRIPT="$SCRIPT_DIR/core/settings_backend.py"

echo "═══════════════════════════════════════════════════════════"
echo "  OpenGame OS - Settings Backend Installation"
echo "═══════════════════════════════════════════════════════════"
echo

# Check if files exist
if [ ! -f "$SERVICE_FILE" ]; then
    echo "❌ Error: Service file not found: $SERVICE_FILE"
    exit 1
fi

if [ ! -f "$BACKEND_SCRIPT" ]; then
    echo "❌ Error: Backend script not found: $BACKEND_SCRIPT"
    exit 1
fi

echo "✓ Found service file: $SERVICE_FILE"
echo "✓ Found backend script: $BACKEND_SCRIPT"
echo

# Create user systemd directory if it doesn't exist
USER_SYSTEMD_DIR="$HOME/.config/systemd/user"
mkdir -p "$USER_SYSTEMD_DIR"

# Copy service file
echo "📦 Installing service file..."
cp "$SERVICE_FILE" "$USER_SYSTEMD_DIR/"
echo "✓ Service file installed to $USER_SYSTEMD_DIR"
echo

# Make backend script executable
chmod +x "$BACKEND_SCRIPT"
echo "✓ Backend script is executable"
echo

# Reload systemd
echo "🔄 Reloading systemd..."
systemctl --user daemon-reload
echo "✓ Systemd reloaded"
echo

# Enable service
echo "🚀 Enabling settings backend service..."
systemctl --user enable ogos-settings-backend.service
echo "✓ Service enabled (will start on login)"
echo

# Start service
echo "▶️  Starting settings backend service..."
systemctl --user start ogos-settings-backend.service
echo "✓ Service started"
echo

# Check status
echo "📊 Service status:"
systemctl --user status ogos-settings-backend.service --no-pager || true
echo

# Show logs location
echo "═══════════════════════════════════════════════════════════"
echo "✅ Installation complete!"
echo
echo "The settings backend service is now running and will:"
echo "  • Monitor ~/.opengameos/settings.json for changes"
echo "  • Apply settings to your system automatically"
echo "  • Start automatically on login"
echo
echo "📝 View logs:"
echo "  journalctl --user -u ogos-settings-backend.service -f"
echo "  tail -f ~/.opengameos/settings_backend.log"
echo
echo "🔧 Manage service:"
echo "  systemctl --user status ogos-settings-backend.service"
echo "  systemctl --user stop ogos-settings-backend.service"
echo "  systemctl --user restart ogos-settings-backend.service"
echo "═══════════════════════════════════════════════════════════"
