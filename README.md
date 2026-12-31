# Single-node Talos on ranzigerserver

Deploy one Talos Linux VM on the Debian/libvirt host `ranzigerserver` (`192.168.97.240`). The VM is both Kubernetes control plane and worker. Debian remains the hypervisor and retains its Wi-Fi connection; the Talos guest receives networking through libvirt's NAT-backed `default` network.

## Host prerequisites

The Debian hypervisor needs:

- KVM/libvirt system daemon, `virsh`, `virt-install`, `qemu-system-x86_64`, and `qemu-img`.
- `make`, `git`, `curl`, `sha256sum`, `tar`, `awk`, and `grep`.
- `talosctl` and `kubectl` on the PATH.
- A Talos 1.15.0 x86_64 ISO at `/home/max/metal-iso` by default.
- Access to `/dev/kvm`, system libvirt (`qemu:///system`), and `/var/lib/libvirt/images`.
- A working system clock. The server clock was behind the Talos certificates during initial testing; it has since been synchronized. Keep NTP enabled on the hypervisor.

The Makefile installs Helm v3.21.4 and Helmfile v1.9.0 into `~/.local/bin` if missing. It verifies both downloaded archives against the publisher-provided SHA-256 checksum files. Keep `~/.local/bin` on the login PATH for later commands.

The existing host had `talosctl` at `/home/linuxbrew/.linuxbrew/bin/talosctl`; SSH commands must add this directory to PATH if the non-interactive shell does not source Homebrew's setup:

```sh
export PATH="$HOME/.local/bin:/home/linuxbrew/.linuxbrew/bin:$PATH"
```

## VM configuration

- Domain: `control-plane-node-1`
- libvirt URI: `qemu:///system`
- Network: existing `default` NAT network (`192.168.122.0/24`)
- Resources: 4 vCPUs, 4096 MiB RAM, 40 GiB qcow2 disk
- Boot media: `/home/max/metal-iso`
- Installer image: Talos Image Factory metal installer v1.15.0
- VM DHCP address: discovered from the libvirt lease, currently `192.168.122.152`

The project repository at `/home/max/talos-k8s` uses its `configs/controlplane.yaml` for a single control-plane machine. Its control-plane taint is empty so workloads can run on this node. The configuration currently specifies the API/DNS name `ranzigerserver.lan`; for the NAT-only VM setup, the apply target substitutes the VM DHCP address for that hostname in the applied config. Make sure clients can resolve/reach the address (or configure a stable DHCP reservation/hostname) before using kubeconfig.

## Commands

Run on the hypervisor from the repository root:

```sh
make help
make install-tools
make setup-vm
make setup-k8s
make install-kubeconfig
make deploy
```

`make all` runs the complete first-time flow: install Helm/Helmfile if needed, delete and recreate the single VM and its disk, apply the Talos machine config, bootstrap etcd, check health, retrieve kubeconfig, and run Helmfile apply.

**Destructive:** `make all` deletes and recreates VM `control-plane-node-1` and its attached storage, then bootstraps a new etcd cluster. Only run it when the VM disk and cluster data may be discarded. `make destroy-vm` explicitly removes only that VM and its attached storage. `make createcontrolvm` creates the VM and fails if the domain already exists.

The current hypervisor VM also had the libvirt snapshot `pre-talos-ca-recovery`. `make destroy-vm` removes that named snapshot's metadata before undefining the domain and removing attached disk files. The ISO/CD-ROM is excluded. If you create a differently named snapshot, inspect/remove it before VM deletion.

For an existing initialized cluster, do not rerun `make all` because etcd bootstrap is one-time; use `make install-deps deploy` to install/check user-space dependencies, refresh kubeconfig, and reconcile Helm releases.

The helper targets `make getnodes`, `make getpods`, `make dashboard`, and `make services` query the running cluster/node. `make applyconfig` is only for initial Talos maintenance mode and uses insecure Talos API access.

## Bring-up findings and current status

- The SSH host is Debian 13 and is the hypervisor, not the Talos machine.
- System libvirt already had an old `control-plane-node-1` VM and disk. The `default` NAT network exists. The old guest was started and received `192.168.122.152`.
- The old guest listened on Talos API port 50000, but the saved client config initially failed TLS validation because the hypervisor clock was behind the guest certificates. The host clock has since been corrected. The old guest has since been shut off during the fresh-VM setup attempt.
- The previous `make destroyall` attempt did not delete resources. It failed because the Kubernetes API was unreachable.
- `make all` has not completed. The old guest has been shut off, and the fresh setup was blocked because libvirt would not undefine it while a disk snapshot existed. The Makefile now removes VM snapshot metadata before removing the attached disks.
- Helm v3.21.4 and Helmfile v1.9.0 were downloaded and checksum-verified on the hypervisor. The latest `make all` attempt stopped before VM deletion and Talos bootstrap because of the snapshot error.

## Manual checks

```sh
virsh -c qemu:///system list --all
virsh -c qemu:///system net-list --all
virsh -c qemu:///system domifaddr control-plane-node-1 --source lease
make -n all
```

Check TLS/API access before applying config/bootstrap:

```sh
export PATH="$HOME/.local/bin:/home/linuxbrew/.linuxbrew/bin:$PATH"
export TALOSCONFIG="$PWD/configs/talosconfig"
talosctl --nodes <VM-IP> get version --endpoints <VM-IP>
talosctl --nodes <VM-IP> get members --endpoints <VM-IP>
```

For future deployments, consider setting a static DHCP lease or updating client DNS and the API certificate SAN to a stable name/IP. The old `my-talos-net.xml` describes a separate `10.0.0.0/24` network; the current Makefile uses libvirt's existing `default` network instead.
