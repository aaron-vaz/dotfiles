#!/bin/sh

# On Arch the zed package from pacman (arch/arch_packages) is used, and this
# script installs only where zed is missing (macOS and other distros). The
# official script installs the app and links the zed CLI into ~/.local/bin
# on both macOS and Linux. Zed updates itself after that.
if ! command -v zed > /dev/null 2>&1 && [ ! -x ~/.local/bin/zed ]
then
  curl -fsSL https://zed.dev/install.sh | sh
fi
