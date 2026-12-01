# Kali Purple on Proxmox

Deploy a two-VM security operations lab on one Proxmox node. Terraform clones and networks the VMs. Ansible configures Elasticsearch, Kibana, and Filebeat. A verification playbook sends two benign client messages and checks that Elastic Security raises exactly one alert.

The two roles come from the Kali Purple SOC-In-A-Box design. This release uses Debian 12 AMD64 cloud guests with the three Elastic packages pinned to 9.5.6. [Upstream Kali Purple wiki](https://gitlab.com/kalilinux/kali-purple/documentation/-/wikis/home), [project architecture](doc/soc-architecture.png), [Elastic support matrix](https://www.elastic.co/support/matrix)

| VM | Components | Network access |
| --- | --- | --- |
| `kali-purple` | Elasticsearch, Kibana, and the lab detection | Management SSH and Kibana. Receives Filebeat events on the lab link. |
| `kali-heliotrope` | Filebeat, shipping journal messages tagged `kali-purple-lab` | Management SSH and package access. Sends events over the lab link. |

## Prerequisites

- A Proxmox node with a trusted API certificate, a VM datastore, and a dedicated lab pool. The default guests need a combined 5 vCPUs, 9 GiB RAM, and 96 GiB of virtual disks. Leave headroom for the host and storage.
- A Debian 12 AMD64 Cloud-Init template on the target node and datastore, with Python 3, an SSH server, and the QEMU guest agent installed. Use SeaBIOS, a `serial0` console, a `scsi0` root disk, and an `ide2` Cloud-Init drive. The template root disk must fit the smaller VM disk size. Verify the base image signature and checksum and record the digest and template name. If you boot a VM to prepare the template, run `sudo cloud-init clean --logs --machine-id` inside it and power it off before converting it to a template. This gives each DHCP clone its own machine identity. [Cloud-Init clean](https://cloudinit.readthedocs.io/en/latest/reference/cli.html#clean), [Debian cloud images](https://cloud.debian.org/images/cloud/bookworm/latest/), [Proxmox Cloud-Init guide](https://github.com/proxmox/pve-docs/blob/master/qm-cloud-init.adoc)
- A management bridge reachable from the controller and an isolated lab bridge with no physical uplink or gateway. Reserve the VM IDs and static addresses. Both lab addresses belong to the same subnet, separate from management. The guests need management-side DNS and package access to Debian mirrors and `artifacts.elastic.co`.
- Management access from the controller to both guests on TCP 22 and from the workstation to Kibana on the SOC management address at TCP 5601. Allow client access to Elasticsearch on the SOC lab address at TCP 9200. Both VM NICs use Proxmox firewall hooks. Enable and configure the relevant Proxmox rules and keep management services private.
- A controller with Terraform 1.7 or later in the 1.x series, Python 3.12 or later, and an SSH key. Trust the Proxmox host CA on the controller and confirm new SSH host keys through the Proxmox console before connecting.

Create a privilege-separated API token. Scope the underlying Proxmox account and the token to the source template, lab pool, datastore, node, and bridges needed for cloning, VM configuration, and power operations. Check the exact privileges against your Proxmox version. The global provider precheck is disabled so Proxmox enforces the scoped ACLs at each API operation. [Telmate token guidance](https://github.com/Telmate/terraform-provider-proxmox/blob/v3.0.2-rc10/docs/index.md#creating-the-proxmox-user-and-role-for-terraform), [Proxmox permissions](https://pve.proxmox.com/pve-docs/chapter-pveum.html)

## Deploy

Run these commands from the repository root in Bash. Edit the copied variables file for your HTTPS Proxmox API URL, node, pool, template, storage, bridges, VM IDs, addresses, and public key.

```bash
umask 077
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
export PM_API_TOKEN_ID='terraform@pve!kali-purple'
read -r -s -p 'Proxmox API token secret: ' PM_API_TOKEN_SECRET
export PM_API_TOKEN_SECRET
printf '\n'
```

Review the saved plan before applying it. It should create two lab VMs with the expected names, IDs, and networks. Keep the plan and state private.

```bash
terraform -chdir=terraform init -lockfile=readonly
terraform -chdir=terraform plan -out=lab.tfplan
terraform -chdir=terraform apply lab.tfplan
mkdir -p ansible/.local
terraform -chdir=terraform output -json ansible_inventory > ansible/.local/inventory.json
```

Connect to each guest over SSH once. Verify the host key fingerprint against the Proxmox console before accepting it into your controller's `known_hosts`. The Cloud-Init user needs SSH key login and sudo. Use `--private-key` for Ansible if the public key configured in Terraform does not match a key loaded in your SSH agent.

```bash
python3.12 -m venv ansible/.local/venv
source ansible/.local/venv/bin/activate
python -m pip install -r ansible/requirements.txt
ansible-galaxy collection install -r ansible/requirements.yml
ansible-playbook -i ansible/.local/inventory.json ansible/site.yml
```

Ansible creates a private lab CA and service credentials under `ansible/.local`. Trust `ansible/.local/pki/ca.crt` in your lab browser and open `https://<soc-management-ip>:5601`. For initial administration, sign in as `elastic` with the generated password from `ansible/.local/secrets/elastic`. Filebeat writes with a separate Elasticsearch user scoped to lab events. `lab_log_retention_days` defaults to seven days for raw events. The Elastic Security alert indices follow Elastic's own policies.

## Verify the deployment

The verification playbook writes a control message and a positive message with a unique run ID. It waits for both events to be indexed and confirms that the rule produces one alert for the positive message and zero for the control.

```bash
ansible-playbook -i ansible/.local/inventory.json ansible/verify.yml
```

In Kibana, look for the run ID in **Discover → Kali Purple lab logs** and for the positive alert in **Security → Alerts**. To check repeatability, run `terraform plan` again and rerun `ansible/site.yml`. Expect a no-op plan and no Ansible configuration changes on unchanged guests.

| Symptom | Check |
| --- | --- |
| Clone or readback fails | Check the Proxmox task log, reserved IDs and names, template drive, datastore, and token ACLs. |
| SSH or package installation fails | Check Cloud-Init completion, NIC assignments, management routing and DNS, SSH host key, and package access. |
| Client events are missing | On Heliotrope, check `journalctl -t kali-purple-lab`, `systemctl status filebeat`, and `sudo filebeat test output`. Confirm reachability to the SOC lab address. |
| Events arrive but the alert is missing | Check the `Kali Purple lab fixture` rule and its execution history in Kibana. Confirm both guests have synchronized clocks. |

## Recover or remove the lab

Back up the Terraform state and `ansible/.local` credentials and PKI to protected storage. For an interrupted deployment, run `terraform plan` to reconcile existing resources, export the inventory again, then rerun the Ansible playbook. Use Elasticsearch snapshots if you need to preserve indexed events when replacing the SOC VM. [Elasticsearch snapshot and restore](https://www.elastic.co/docs/deploy-manage/tools/snapshot-and-restore)

To remove the deployed VMs, review a destroy plan. It should list only the VMs managed by this deployment. The pool, bridges, datastore, and template are pre-existing Proxmox resources.

```bash
terraform -chdir=terraform plan -destroy -out=lab-destroy.tfplan
terraform -chdir=terraform apply lab-destroy.tfplan
```

## Add the OPNsense gateway

The optional routed lab adds Byzantium as an OPNsense VM. Heliotrope and the SOC retain their management interfaces for SSH and updates. Their telemetry interfaces connect to separate Proxmox bridges with no physical uplinks or host IP addresses. Byzantium connects only to these two bridges.

Upload an [official OPNsense AMD64 DVD image](https://docs.opnsense.org/manual/install.html#download-and-verification) to a Proxmox ISO datastore after verifying the image. Allocate a VM ID and a second isolated bridge. Put the following example in an ignored `terraform/routed.tfvars` file and substitute your own isolated addresses and identifiers. The example assumes the client already uses `198.51.100.12/24` on the original telemetry bridge.

```hcl
soc_lab_cidr = "203.0.113.11/24"
opnsense = {
  vm_id       = 6103
  iso         = "local:iso/OPNsense-dvd-amd64.iso"
  soc_bridge  = "vmbr21"
  client_cidr = "198.51.100.1/24"
  soc_cidr    = "203.0.113.1/24"
}
```

Review the plan with `terraform -chdir=terraform plan -var-file=routed.tfvars -out=routed.tfplan` before applying. For a new lab, expect two Debian clones and the firewall VM. Export the inventory with the same command as the base lab.

1. Install OPNsense from the Proxmox VGA console and set a new administrator password. Assign LAN to `vtnet0` (client) and WAN to `vtnet1` (SOC). Use the respective addresses shown by `terraform -chdir=terraform output -json opnsense_console`. Set static IPv4 on both sides with no default gateway, no IPv6, and no DHCP server. Disable private-network and bogon blocking on the isolated SOC-side interface. Use disabled outbound NAT so the SOC and Suricata see the real client address.
2. From the client-side interface, permit TCP from the client telemetry IP to the SOC telemetry IP on ports `9200` (Filebeat) and `18080` (temporary HTTP fixture). Replace the default general LAN allow rules with the two narrow rules. Manage the firewall through its client-side web interface or the Proxmox console. If needed, use an SSH local forward via Heliotrope to reach the firewall's HTTPS interface from the controller.
3. Run the base `ansible/site.yml` after verifying the guest SSH host keys. The playbook configures the Debian guests' static telemetry routes and the Filebeat TLS receiver on the Heliotrope telemetry address, port `6514`. Import `ansible/.local/pki/ca.crt` as a trusted CA in OPNsense and import `opnsense-syslog.crt` and `opnsense-syslog.key` from that directory as the OPNsense client certificate. Keep the private key on the controller and the lab firewall.
4. Add [the lab rule](opnsense/kali-purple-fixture.rules) under `/usr/local/etc/suricata/rules/` on OPNsense, then enable Suricata in IDS mode on the client-side interface only. Enable EVE syslog output and configure an RFC 5424 TLS IPv4 remote logging destination for application `suricata` at level `info`. Use the Heliotrope telemetry IP and port `6514` and select the imported client certificate. Apply the changes. [OPNsense IDS settings](https://docs.opnsense.org/manual/ips.html) · [OPNsense remote logging settings](https://docs.opnsense.org/manual/settingsmenu.html#logging)
5. Run `ansible/verify.yml` for the original journal fixture, then `ansible/verify-opnsense.yml` with the same inventory and SSH arguments. The second playbook starts a temporary HTTP listener on the SOC telemetry IP, sends the control and positive requests from Heliotrope, and checks for exactly one Suricata alert for the positive connection and none for the control. In Kibana Discover, use **Kali Purple lab logs** and filter by `event.dataset: kali_purple_lab.suricata` and `suricata.alert.signature_id: 9900101`.

## Add Malcolm on Kali Eminence

The optional Eminence VM runs Malcolm 26.10.0 on Debian 12 with 8 vCPUs, 32 GiB RAM, and a 160 GiB disk. Use a third isolated Linux bridge with no host address, physical uplink, or other guest ports. The management NIC uses DHCP. The capture NIC has no address. [Malcolm system requirements](https://malcolm.fyi/docs/system-requirements.html)

```hcl
# terraform/eminence.tfvars
eminence = {
  vm_id          = 6104
  capture_bridge = "vmbr22"
}
```

Review a plan with `terraform -chdir=terraform plan -var-file=routed.tfvars -var-file=eminence.tfvars -out=eminence.tfplan`. An existing routed lab should gain only one VM. After applying the reviewed plan, get the NIC assignments with `terraform -chdir=terraform output -json eminence_capture`. Match the guest-agent interface MACs with `net0` and `net1` on Proxmox. Verify the guest SSH key and add the management IPv4 address and capture-interface name to a local inventory.

```yaml
# ansible/.local/eminence.yml (example inventory)
eminence:
  hosts:
    kali-eminence:
      ansible_host: 192.0.2.14
      ansible_user: ansible
      malcolm_capture_interface: ens19
      malcolm_fixture_client_ip: 198.51.100.12
      malcolm_fixture_soc_ip: 203.0.113.11
```

1. Run `ansible/eminence.yml` with the Eminence inventory and verified SSH settings. It starts Malcolm with live capture disabled. Open an SSH local forward from `127.0.0.1:8444` on the controller to `127.0.0.1:443` on Eminence. Open `https://127.0.0.1:8444/arkime/sessions` after trusting `ansible/.local/pki/ca.crt`. Sign in as `labadmin` with the password from `ansible/.local/secrets/malcolm`.
2. Run `ansible/capture-http-fixture.yml` with the routed Debian guest inventory. It exercises the existing Kibana fixture and saves the two HTTP conversations to `ansible/.local/v03-import.pcap`. Copy it to Malcolm's `/opt/kali-purple-malcolm/pcap/upload` directory using SSH, or upload it using Malcolm's browser UI. [Malcolm PCAP processing](https://malcolm.fyi/docs/contributing-pcap.html)
3. From the controller, verify the imported conversations using the run ID printed by the playbook.

   ```bash
   python3 malcolm/verify-http.py RUN_ID \
     --ca ansible/.local/pki/ca.crt --password-file ansible/.local/secrets/malcolm
   ```

4. On the Proxmox node, run the mirror script using the respective firewall and Eminence VM IDs, the client-side telemetry bridge, the capture bridge, and the two telemetry IPs. Use `status` to read packet counters and `disable` to remove the lab filters. Run `enable` again if either VM restarts and recreates its tap interfaces.

   ```bash
   bash proxmox/mirror-http-fixture.sh enable 6103 6104 vmbr20 vmbr22 198.51.100.12 203.0.113.11
   ```

5. Rerun `ansible/eminence.yml` with `-e '{"malcolm_live_capture":true}'`. Run `ansible/verify-opnsense.yml` without the PCAP export and check its new run ID with the Arkime verifier. This checks that the HTTP requests were captured from the mirror while the OPNsense Suricata alert still arrives in Kibana.

On an idle segment, tcpdump closes its timed capture file when the next matching packet arrives. If the first live run has no searchable sessions after the one-minute rotation interval, run the routed fixture again to close that file, then verify the first run ID.

Capture is limited to those two IPs and TCP port 18080. Malcolm rotates raw files every minute or at 16 MiB, manages the oldest PCAP files when free disk space falls below 30 GiB, and retains Arkime session indices for seven days. [Malcolm retention settings](https://malcolm.fyi/docs/malcolm-config.html#managing-disk-usage)

## Add OpenCTI and Greenbone on Kali Violet

OpenCTI and Greenbone are independent options. Each clones the Debian template and uses DHCP for management. OpenCTI needs 8 vCPUs, 24 GiB RAM, and a 120 GiB disk. Greenbone needs 4 vCPUs, 8 GiB RAM, and an 80 GiB disk. Greenbone also needs a distinct IPv4 address on a directly attached isolated bridge such as Heliotrope's telemetry bridge. The controller needs SSH access to both management addresses. The guests need HTTPS access to the Docker repositories and their respective container registries.

Save either or both options in an ignored `terraform/violet.tfvars`. Replace the VM IDs, bridge, and discovery address with reservations for your lab.

```hcl
opencti = { vm_id = 6105 }

greenbone = {
  vm_id            = 6106
  discovery_bridge = "vmbr20"
  discovery_cidr   = "198.51.100.13/24"
}
```

Include the variable files for any previously deployed options when you plan. Confirm the plan adds only the selected Violet VMs before applying it.

```bash
terraform -chdir=terraform plan -var-file=routed.tfvars -var-file=eminence.tfvars \
  -var-file=violet.tfvars -out=violet.tfplan
terraform -chdir=terraform apply violet.tfplan
terraform -chdir=terraform output -json violet_guests
```

Get each management lease from the Proxmox console or guest agent and confirm each SSH host key there before accepting it. If multiple guests receive the same lease, check the template's machine identity. On an affected Debian guest using systemd-networkd, find the active `.network` file with `networkctl status eth0`. Set `ClientIdentifier=mac` under `[DHCPv4]` in a drop-in under `/etc/systemd/network/<name>.network.d/`, then run `networkctl reload` and `networkctl reconfigure eth0` from the guest console. Verify the new lease and key before connecting.

Put the selected guests in a private `ansible/.local/violet.yml` inventory. The Greenbone target is a single lab peer on the same isolated segment. Its Docker bridge firewall allows ICMP echo traffic to that peer and confines other container traffic to the guest's Docker network.

```yaml
opencti:
  hosts:
    kali-violet-opencti:
      ansible_host: 192.0.2.15
      ansible_user: ansible
greenbone:
  hosts:
    kali-violet-greenbone:
      ansible_host: 192.0.2.16
      ansible_user: ansible
      greenbone_discovery_address: 198.51.100.13
      greenbone_discovery_target: 198.51.100.12
```

Run the corresponding `ansible/opencti.yml` or `ansible/greenbone.yml` with that inventory and verified SSH settings. Ansible checks guest capacity and stores generated credentials under `ansible/.local/secrets`. First startup includes container image downloads and, for Greenbone, feed initialization. [OpenCTI deployment](https://docs.opencti.io/latest/deployment/installation/), [Greenbone Community Containers](https://greenbone.github.io/docs/latest/22.4/container/)

### Verify OpenCTI

Forward controller port 8480 to `127.0.0.1:8080` on the OpenCTI guest using SSH. Open `http://127.0.0.1:8480` and sign in as `admin@violet.invalid` with `admin_password` from the private `opencti.json` credentials file. The verifier imports three synthetic STIX objects and checks that the indicator and its relationship are searchable. Run it through the same forward with the version-matched SDK.

```bash
python -m pip install pycti==7.261127.0
python opencti/verify-fixture.py --credentials ansible/.local/secrets/opencti.json
```

### Verify Greenbone

Forward controller port 8443 to `127.0.0.1:443` on the Greenbone guest using SSH and open `https://localhost:8443`. The Community stack creates a self-signed TLS certificate for `localhost`. Verify its fingerprint against the guest console before trusting it. Sign in as `admin` with the generated password in `ansible/.local/secrets/greenbone`.

Greenbone can serve the login page while the manager imports the feed. On a fresh install, the manager can spend an extended period building its SCAP database before the bundled scan profiles appear. [Greenbone feed initialization](https://greenbone.github.io/docs/latest/22.4/container/workflows.html)

Once the feed has initialized, create a single-host target with the inventory's `greenbone_discovery_target` address and set its alive test to **ICMP Ping**. Create a task using **Host Discovery**, run it once, and open the resulting report. Confirm the report lists the intended lab host and record the report ID. Record the manager and scanner versions with `docker compose exec -T gvmd gvmd --version` and `docker compose exec -T ospd-openvas ospd-openvas --version` in `/opt/kali-violet-greenbone` on the guest.

Rerun the deployment playbooks and check Terraform for drift with the same variable files. Rerun the routed HTTP fixture and Malcolm live capture verification to check the existing telemetry path.
