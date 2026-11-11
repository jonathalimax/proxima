#!/bin/zsh
# Turns off the macOS web/secure-web/SOCKS/auto-config proxy on every network service.
# Use when the network breaks after quitting Proxyman/Proxima (system proxy left pointing at a dead port).
networksetup -listallnetworkservices | tail -n +2 | sed 's/^\*//' | while read -r s; do
  sudo networksetup -setwebproxystate "$s" off
  sudo networksetup -setsecurewebproxystate "$s" off
  sudo networksetup -setsocksfirewallproxystate "$s" off
  sudo networksetup -setautoproxystate "$s" off
done
echo "System proxy is off."
