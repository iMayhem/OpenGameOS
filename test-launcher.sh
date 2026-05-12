#!/usr/bin/env bash
# Test the OpenGame OS launcher in development mode
set -euo pipefail

echo "🎮 Testing OpenGame OS Launcher"

# Check if we're in the right directory
if [[ ! -f "shell/launcher/main.py" ]]; then
  echo "❌ Error: Run this script from the OpenGame OS root directory"
  exit 1
fi

cd shell/launcher

# Check Python version
PYTHON_VERSION=$(python3 --version 2>&1 | cut -d' ' -f2)
echo "🐍 Python version: $PYTHON_VERSION"

# Create virtual environment if it doesn't exist
if [[ ! -d ".venv" ]]; then
  echo "📦 Creating Python virtual environment..."
  python3 -m venv .venv
fi

# Activate virtual environment
source .venv/bin/activate

# Install/upgrade dependencies
echo "📥 Installing Python dependencies..."
pip install --upgrade pip
pip install -r requirements.txt

# Check if all dependencies are available
echo "🔍 Checking dependencies..."
python3 -c "
import pygame
import psutil
import PIL
import requests
print('✅ All dependencies available')
"

# Create test game directory
mkdir -p ~/.opengameos/games
if [[ ! -f ~/.opengameos/games/test.json ]]; then
  cat > ~/.opengameos/games/test.json <<'EOF'
{
  "id": "test_game",
  "name": "Test Game (xeyes)",
  "launch_cmd": ["xeyes"],
  "compat": "native",
  "description": "Simple test game using xeyes",
  "tags": ["test"]
}
EOF
  echo "📝 Created test game entry"
fi

echo ""
echo "🚀 Starting launcher..."
echo "   Press F11 for fullscreen"
echo "   Press ESC to quit"
echo "   Use arrow keys to navigate"
echo "   Press Tab to access Network Settings"
echo ""

# Test network connectivity
if ping -c 1 -W 2 8.8.8.8 &>/dev/null; then
  echo "✅ Network connectivity: OK"
else
  echo "⚠️  Network connectivity: Limited (WiFi setup available in launcher)"
fi

echo ""

# Run the launcher
python3 main.py