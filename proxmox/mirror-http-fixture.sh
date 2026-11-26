#!/usr/bin/env bash
set -euo pipefail

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

[[ $# == 7 && ( $1 == enable || $1 == disable || $1 == status ) ]] ||
  fail "Usage: bash $0 enable|disable|status FIREWALL_ID EMINENCE_ID SOURCE_BRIDGE CAPTURE_BRIDGE CLIENT_IP SOC_IP"
[[ $EUID == 0 ]] || fail "Run as root on the Proxmox node hosting both VMs."

operation=$1
source_vm=$2
capture_vm=$3
source_bridge=$4
capture_bridge=$5
client_ip=$6
soc_ip=$7
[[ $source_vm =~ ^[1-9][0-9]{2,8}$ && $capture_vm =~ ^[1-9][0-9]{2,8}$ && $source_vm != "$capture_vm" ]] ||
  fail "Use the distinct Proxmox VM IDs for the firewall and capture guest."
[[ $source_bridge =~ ^vmbr[0-9]+$ && $capture_bridge =~ ^vmbr[0-9]+$ && $source_bridge != "$capture_bridge" ]] ||
  fail "Use distinct Linux telemetry and capture bridges."
python3 -c '
import ipaddress, sys
ips = [ipaddress.IPv4Address(ip) for ip in sys.argv[1:]]
assert ips[0] != ips[1] and all(not ip.is_multicast and not ip.is_unspecified for ip in ips)
' "$client_ip" "$soc_ip" || fail "Supply the distinct client and SOC telemetry IPv4 addresses."

source_tap="tap${source_vm}i0"
capture_tap="tap${capture_vm}i1"
priority=30030
state="/run/kali-purple-http-mirror-$source_tap"
expected="$source_tap $capture_tap $source_bridge $capture_bridge $client_ip $soc_ip"
exec 9>"$state.lock"
flock -x 9

[[ -L /sys/class/net/$source_tap/master && -L /sys/class/net/$capture_tap/master ]] ||
  fail "Both VMs must be running with directly bridged tap interfaces."
[[ $(basename "$(readlink -f "/sys/class/net/$source_tap/master")") == "$source_bridge" &&
   $(basename "$(readlink -f "/sys/class/net/$capture_tap/master")") == "$capture_bridge" ]] ||
  fail "The tap devices do not belong to the expected isolated bridges."
if [[ -f $state && $(<"$state") != "$expected" ]]; then
  fail "The recorded mirror has different endpoints. Use its original settings to remove it."
fi

has_filter() {
  local filters
  filters=$(tc filter show dev "$source_tap" "$1")
  [[ $filters =~ (^|[[:space:]])pref[[:space:]]$priority([[:space:]]|$) ]]
}

show_filters() {
  tc -s filter show dev "$source_tap" ingress pref "$priority"
  tc -s filter show dev "$source_tap" egress pref "$priority"
}

if [[ $operation == status ]]; then
  [[ -f $state ]] && has_filter ingress && has_filter egress ||
    fail "The fixture mirror is inactive. Enable it after the two VMs are running."
  show_filters
  exit
fi

if [[ $operation == disable ]]; then
  [[ -f $state ]] || exit 0
  for direction in ingress egress; do
    if has_filter "$direction"; then
      tc filter del dev "$source_tap" "$direction" protocol ip pref "$priority"
    fi
  done
  rm -f -- "$state"
  exit
fi

shopt -s nullglob
capture_ports=(/sys/class/net/"$capture_bridge"/brif/*)
[[ ${#capture_ports[@]} == 1 && ${capture_ports[0]##*/} == "$capture_tap" ]] ||
  fail "Only the Eminence tap may be attached to the capture bridge."
for bridge in "$source_bridge" "$capture_bridge"; do
  [[ -z $(ip -o address show dev "$bridge" scope global) ]] ||
    fail "$bridge has a routable host address."
  for port in /sys/class/net/"$bridge"/brif/*; do
    [[ ! -e /sys/class/net/${port##*/}/device ]] ||
      fail "$bridge has a hardware uplink."
  done
done

if [[ -f $state ]] && has_filter ingress && has_filter egress; then
  show_filters
  exit
fi
if has_filter ingress || has_filter egress; then
  fail "The filter priority is already occupied. Inspect it before enabling the mirror."
fi
if ! tc qdisc show dev "$source_tap" | grep -q '^qdisc clsact '; then
  tc qdisc add dev "$source_tap" clsact
fi

# Ingress on the firewall tap is traffic from OPNsense back to Heliotrope.
tc filter add dev "$source_tap" ingress protocol ip pref "$priority" flower \
  skip_hw ip_proto tcp src_ip "$soc_ip" dst_ip "$client_ip" src_port 18080 \
  action mirred egress mirror dev "$capture_tap"
if ! tc filter add dev "$source_tap" egress protocol ip pref "$priority" flower \
  skip_hw ip_proto tcp src_ip "$client_ip" dst_ip "$soc_ip" dst_port 18080 \
  action mirred egress mirror dev "$capture_tap"; then
  tc filter del dev "$source_tap" ingress protocol ip pref "$priority"
  fail "Could not add the request mirror. The response filter was removed."
fi
printf '%s\n' "$expected" > "$state"
show_filters
