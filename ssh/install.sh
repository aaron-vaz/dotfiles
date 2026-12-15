#!/bin/sh
# Links ~/.ssh/config and, where the client supports it, pins GitHub to
# post-quantum key exchange.

command -v ssh >/dev/null 2>&1 || exit 0

mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"

say() { printf '\033[00;%sm──›\033[0m %s\n' "$1" "$2"; }

# Keep a hand-written config: it becomes config.local, which the linked config includes.
config="$HOME/.ssh/config"
if [ -f "$config" ] && [ ! -L "$config" ]; then
  if [ -e "$HOME/.ssh/config.local" ]; then
    mv "$config" "$config.bak.$(date +%s)"
    say 33 "moved the existing ~/.ssh/config aside to $config.bak.*"
  else
    mv "$config" "$HOME/.ssh/config.local"
    say 33 "moved the existing ~/.ssh/config to ~/.ssh/config.local"
  fi
fi
ln -sf "$DOTFILES/ssh/config.symlink" "$config"

# Post-quantum hybrids, most preferred first. Keep only those this ssh knows
# (mlkem768x25519-sha256 needs OpenSSH 9.9+).
supported=$(ssh -Q kex 2>/dev/null)
kex=""
for alg in mlkem768x25519-sha256 sntrup761x25519-sha512 sntrup761x25519-sha512@openssh.com; do
  if printf '%s\n' "$supported" | grep -qx "$alg"; then
    kex="${kex:+$kex,}$alg"
  fi
done

pq="$HOME/.ssh/kex-pq.conf"
if [ -n "$kex" ]; then
  printf '# Written by the dotfiles ssh module from ssh -Q kex. Run ./install --only ssh again after upgrading OpenSSH.\nKexAlgorithms %s\n' "$kex" > "$pq"
  say 32 "GitHub ssh uses post-quantum key exchange: $kex"
else
  rm -f "$pq"
  say 33 "this ssh has no post-quantum key exchange; GitHub uses the defaults"
fi
