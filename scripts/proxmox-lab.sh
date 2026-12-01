#!/usr/bin/env bash
set -euo pipefail

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

[[ $# -eq 1 && ( $1 == setup || $1 == teardown ) ]] ||
  fail "Usage: bash $0 setup|teardown"

node=proxmox01
bridge=vmbr20
pool=kali-purple-lab
label='Kali Purple lab (proxmox-lab.sh)'
network="/nodes/$node/network"

[[ $EUID -eq 0 && $(hostname -s) == "$node" ]] ||
  fail "Run as root on $node."
[[ ! -e /etc/network/interfaces.new ]] ||
  fail 'Review the existing pending network changes before continuing.'

bridge_json=$(pvesh get "$network" --output-format json)
pool_json=$(pvesh get /pools --output-format json)
bridge_owner=$(jq -r --arg name "$bridge" '.[] | select(.iface == $name) | (.comments // "") | sub("\\n+$"; "")' <<<"$bridge_json")
pool_owner=$(jq -r --arg name "$pool" '.[] | select(.poolid == $name) | .comment // ""' <<<"$pool_json")
bridge_exists=$(jq --arg name "$bridge" 'any(.[]; .iface == $name)' <<<"$bridge_json")
pool_exists=$(jq --arg name "$pool" 'any(.[]; .poolid == $name)' <<<"$pool_json")

[[ $bridge_exists == false || $bridge_owner == "$label" ]] ||
  fail "$bridge already exists without this script's ownership marker."
[[ $pool_exists == false || $pool_owner == "$label" ]] ||
  fail "$pool already exists without this script's ownership marker."

if [[ $1 == setup ]]; then
  if [[ $bridge_exists == false ]]; then
    pvesh create "$network" --iface "$bridge" --type bridge --autostart 1 --comments "$label"
  fi
  if [[ $pool_exists == false ]]; then
    pvesh create /pools --poolid "$pool" --comment "$label"
  fi
else
  if [[ $pool_exists == true ]]; then
    members=$(pvesh get "/pools/$pool" --output-format json)
    jq -e '(.members | type) == "array" and (.members | length) == 0' <<<"$members" >/dev/null ||
      fail "$pool is not empty. Remove the lab VMs through Terraform first."
  fi
  if [[ $bridge_exists == true ]]; then
    shopt -s nullglob
    configs=(/etc/pve/nodes/"$node"/qemu-server/*.conf /etc/pve/nodes/"$node"/lxc/*.conf)
    if (( ${#configs[@]} )); then
      set +e
      grep -El "bridge=$bridge([,[:space:]]|$)" "${configs[@]}"
      grep_status=$?
      set -e
      [[ $grep_status == 1 ]] || fail "A guest references $bridge or the guest config check failed."
    fi
    pvesh delete "$network/$bridge"
  fi
  if [[ $pool_exists == true ]]; then
    pvesh delete "/pools/$pool"
  fi
fi

if [[ -e /etc/network/interfaces.new ]]; then
  printf 'Review %s → System → Network in Proxmox, then click Apply Configuration.\n' "$node"
fi
