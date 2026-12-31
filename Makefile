
# https://docs.siderolabs.com/talos/v1.14/platform-specific-installations/virtualized-platforms/kvm#ipv4-only
# https://kubernetes.io/docs/tutorials/kubernetes-basics/

export TALOSCONFIG := $(CURDIR)/configs/talosconfig
export PATH := /home/linuxbrew/.linuxbrew/bin:$(HOME)/.local/bin:$(PATH)
export NODE = $(shell virsh -c qemu:///system domifaddr control-plane-node-1 --source lease 2>/dev/null | awk '$$1 ~ /^vnet/ {sub("/.*", "", $$4); print $$4}')
export CP_IP = $(NODE)
export NODE_IP = $(NODE)
export KUBECONFIG := $(CURDIR)/configs/kubeconfig
export HELMFILE := helmfile
export TALOS_ISO ?= $(HOME)/metal-iso
export VM_NAME := control-plane-node-1
export VM_DISK := /var/lib/libvirt/images/$(VM_NAME).qcow2
export TALOS_NET := default
export VM_RAM_MB ?= 4096
export VM_VCPUS ?= 4
export VM_SNAPSHOT ?= pre-talos-ca-recovery
export HELM_VERSION ?= v3.21.4
export HELMFILE_VERSION ?= v1.9.0
export BIN_DIR := $(HOME)/.local/bin

.DEFAULT_GOAL := help
.PHONY: all help install-deps install-tools install-helm install-helmfile check-prereqs check-deps setup-vm setup-k8s deploy bootstrap health install-kubeconfig createnet createcontrolvm startvms applyconfig wait-node wait-talos wait-maintenance destroyall destroy-vm
.NOTPARALLEL:

# Full first-time flow. Creates a fresh Talos VM and bootstraps it.
all: install-tools check-prereqs setup-vm wait-maintenance applyconfig wait-talos bootstrap health install-kubeconfig deploy

help:
	@echo "Targets: setup-vm, setup-k8s, install-deps, deploy, all"
	@echo "make all: replaces the single Talos VM/disk, bootstraps, then deploys charts."
	@echo "For an existing VM/cluster, run 'make install-deps deploy'."

setup-vm: createnet destroy-vm createcontrolvm startvms wait-node

createnet:
	@if ! virsh -c qemu:///system net-info $(TALOS_NET) >/dev/null 2>&1; then \
	  virsh -c qemu:///system net-define "$(CURDIR)/my-talos-net.xml" || exit $$?; \
	fi
	@virsh -c qemu:///system net-autostart $(TALOS_NET)
	@virsh -c qemu:///system net-info $(TALOS_NET) | awk '$$1 == "Active:" && $$2 == "yes" { found=1 } END { exit !found }' || \
	  virsh -c qemu:///system net-start $(TALOS_NET)

createcontrolvm:
	@test -r "$(TALOS_ISO)" || { echo "Talos ISO not readable: $(TALOS_ISO)" >&2; exit 1; }
	virt-install --connect qemu:///system --virt-type kvm --name $(VM_NAME) \
	  --memory $(VM_RAM_MB) --vcpus $(VM_VCPUS) \
	  --disk path=$(VM_DISK),bus=virtio,size=40,format=qcow2 \
	  --cdrom "$(TALOS_ISO)" --os-variant=linux2022 \
	  --network network=$(TALOS_NET),model=virtio --boot hd,cdrom --autostart --noautoconsole

startvms:
	@virsh -c qemu:///system domstate $(VM_NAME) 2>/dev/null | grep -qx running || \
	  virsh -c qemu:///system start $(VM_NAME)
	@echo "Waiting up to 120 seconds for the Talos VM DHCP lease..."
	@i=0; node=; while test -z "$$node" && test $$i -lt 60; do \
	  node=$$(virsh -c qemu:///system domifaddr $(VM_NAME) --source lease | awk '$$1 ~ /^vnet/ {sub("/.*", "", $$4); print $$4}'); \
	  test -n "$$node" || sleep 2; i=$$((i + 1)); \
	done; test -n "$$node" || { echo "No DHCP lease for $(VM_NAME) on $(TALOS_NET)" >&2; exit 1; }
	@echo "Talos VM address: $$(virsh -c qemu:///system domifaddr $(VM_NAME) --source lease | awk '$$1 ~ /^vnet/ {sub("/.*", "", $$4); print $$4}')"

wait-node:
	@i=0; node=; while test -z "$$node" && test $$i -lt 60; do \
	  node=$$(virsh -c qemu:///system domifaddr $(VM_NAME) --source lease | awk '$$1 ~ /^vnet/ {sub("/.*", "", $$4); print $$4}'); \
	  test -n "$$node" || sleep 2; i=$$((i + 1)); \
	done; test -n "$$node" || { echo "No DHCP lease for $(VM_NAME) on $(TALOS_NET)" >&2; exit 1; }
	@echo "Talos VM address: $$(virsh -c qemu:///system domifaddr $(VM_NAME) --source lease | awk '$$1 ~ /^vnet/ {sub("/.*", "", $$4); print $$4}')"

wait-maintenance:
	@echo "Waiting up to 10 minutes for the Talos maintenance API..."
	@i=0; until output=$$(talosctl apply-config --insecure --endpoints $(NODE) --nodes $(NODE) --file configs/controlplane.yaml --dry-run 2>&1); do \
	  case "$$output" in *"no configuration data read"*) exit 0;; esac; \
	  i=$$((i + 1)); test $$i -lt 120 || { echo "Talos maintenance API did not become ready" >&2; exit 1; }; sleep 5; \
	done

# Initial cluster setup only: insecure apply is for maintenance mode; bootstrap is one-time.
setup-k8s: setup-vm wait-maintenance applyconfig wait-talos bootstrap health

wait-talos:
	@echo "Waiting up to 10 minutes for the configured Talos API..."
	@i=0; until talosctl --endpoints $(NODE) --nodes $(NODE) version >/dev/null 2>&1; do \
	  i=$$((i + 1)); test $$i -lt 120 || { echo "Talos API did not become ready" >&2; exit 1; }; sleep 5; \
	done

check-prereqs:
	@command -v virsh >/dev/null || { echo "virsh not found" >&2; exit 1; }
	@command -v virt-install >/dev/null || { echo "virt-install not found" >&2; exit 1; }
	@command -v talosctl >/dev/null || { echo "talosctl not found; add its directory to PATH" >&2; exit 1; }
	@test -r "$(TALOS_ISO)" || { echo "Talos ISO not readable: $(TALOS_ISO)" >&2; exit 1; }

install-deps: install-tools check-deps install-kubeconfig

install-tools: install-helm install-helmfile

install-helm:
	@if ! command -v helm >/dev/null 2>&1; then \
	  set -eu; mkdir -p "$(BIN_DIR)"; tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	  archive=helm-$(HELM_VERSION)-linux-amd64.tar.gz; \
	  curl -fsSL "https://get.helm.sh/$$archive" -o "$$tmp/$$archive"; \
	  curl -fsSL "https://get.helm.sh/$$archive.sha256sum" | (cd "$$tmp" && sha256sum -c -); \
	  tar -xzf "$$tmp/$$archive" -C "$$tmp" linux-amd64/helm; \
	  install -m 0755 "$$tmp/linux-amd64/helm" "$(BIN_DIR)/helm"; \
	fi

install-helmfile:
	@if ! command -v helmfile >/dev/null 2>&1; then \
	  set -eu; mkdir -p "$(BIN_DIR)"; tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	  archive=helmfile_$(patsubst v%,%,$(HELMFILE_VERSION))_linux_amd64.tar.gz; \
	  curl -fsSL "https://github.com/helmfile/helmfile/releases/download/$(HELMFILE_VERSION)/$$archive" -o "$$tmp/$$archive"; \
	  curl -fsSL "https://github.com/helmfile/helmfile/releases/download/$(HELMFILE_VERSION)/helmfile_$(patsubst v%,%,$(HELMFILE_VERSION))_checksums.txt" -o "$$tmp/checksums.txt"; \
	  (cd "$$tmp" && grep "  $$archive$$" checksums.txt | sha256sum -c -); \
	  tar -xzf "$$tmp/$$archive" -C "$$tmp" helmfile; \
	  install -m 0755 "$$tmp/helmfile" "$(BIN_DIR)/helmfile"; \
	fi

install-tools: install-helm install-helmfile

check-deps:
	@command -v talosctl >/dev/null || { echo "talosctl not found" >&2; exit 1; }
	@command -v kubectl >/dev/null || { echo "kubectl not found" >&2; exit 1; }
	@command -v helm >/dev/null || { echo "helm not found" >&2; exit 1; }
	@command -v curl >/dev/null || { echo "curl not found" >&2; exit 1; }
	@command -v sha256sum >/dev/null || { echo "sha256sum not found" >&2; exit 1; }
	@$(HELMFILE) --version >/dev/null
	@talosctl version --client >/dev/null
	@kubectl version --client >/dev/null
	@helm version --short >/dev/null
	@helmfile --version >/dev/null

install-kubeconfig:
	test -n "$(NODE)" || { echo "No DHCP lease for $(VM_NAME)" >&2; exit 1; }
	talosctl --endpoints $(NODE) --nodes $(NODE) kubeconfig --merge=false --force $(CURDIR)/configs/kubeconfig

bootstrap:
	talosctl --endpoints $(NODE) --nodes $(NODE) bootstrap

health:
	talosctl --endpoints $(NODE) --nodes $(NODE) health --control-plane-nodes $(NODE) --wait-timeout=10m

deploy: check-deps install-kubeconfig
	$(HELMFILE) apply

ips:
	echo NODE: $(NODE), roles: control-plane and worker

dashboard:
	talosctl dashboard -n "$(CP_IP)"

services:
	talosctl -n $(CP_IP) services 

# Use only for the initial install when the node is in maintenance mode.
applyconfig:
	test -n "$(NODE)" || { echo "No DHCP lease for $(VM_NAME)" >&2; exit 1; }
	@tmp=configs/controlplane.generated.yaml; trap 'rm -f "$$tmp"' EXIT; \
	  sed -e 's#endpoint: https://ranzigerserver.lan:6443#endpoint: https://$(NODE):6443#g' \
	      -e 's#issuerURL: https://ranzigerserver.lan:6443#issuerURL: https://$(NODE):6443#g' \
	      -e '/^certExtraSANs:/a\    - $(NODE)' configs/controlplane.yaml > "$$tmp"; \
	  talosctl apply-config --insecure --endpoints $(NODE) --nodes $(NODE) --file "$$tmp"

applyconfig: wait-node wait-maintenance

# Remove only this Talos VM and attached disks before a fresh all-in-one setup.
destroy-vm:
	@if virsh -c qemu:///system dominfo $(VM_NAME) >/dev/null 2>&1; then \
	  virsh -c qemu:///system destroy $(VM_NAME) 2>/dev/null || true; \
	  if virsh -c qemu:///system snapshot-info $(VM_NAME) $(VM_SNAPSHOT) >/dev/null 2>&1; then \
	    virsh -c qemu:///system snapshot-delete $(VM_NAME) $(VM_SNAPSHOT) --metadata || exit $$?; \
	  fi; \
	  disks=$$(virsh -c qemu:///system domblklist $(VM_NAME) --details | awk '$$2 == "disk" && $$4 != "-" {printf "%s%s", sep, $$4; sep=","}'); \
	  for disk in "$(VM_DISK)" /var/lib/libvirt/images/$(VM_NAME).qcow2; do \
	    test ! -e "$$disk" || disks="$${disks:+$$disks,}$$disk"; \
	  done; \
	  virsh -c qemu:///system undefine $(VM_NAME) --remove-all-storage --snapshots-metadata || exit $$?; \
	else echo "VM $(VM_NAME) does not exist"; fi

# kubernetes realted commands

getnodes:
	kubectl get nodes -o wide

getdeployments:
	kubectl get deployments -o wide

getpods:
	kubectl get pods -o wide --show-labels

getendpoints:
	kubectl get endpoints

# quiet with just the pod ids
qpods:
	#kubectl get pod $(shell kubectl get pods --no-headers -o name) -o yaml
	kubectl get pods -o yaml

# todo get from get pods -q or something
getlogs:
	kubectl logs collect-69b7d8f456-jmr5w -f

# expose services when ingress is not yet available
proxy:
	kubectl proxy



apply:
	kubectl apply -f .

destroyall:
	kubectl delete all --all

descnode:
	kubectl describe nodes

descpods:
	# only works well if just one pod is deployed
	kubectl describe $(shell kubectl get pods --no-headers -o name)

installcollect:
	helm install collect collect/

uninstallcollect:
	helm uninstall collect

forwardtraefik:
	kubectl port-forward svc/my-traefik 8080:80

traefikstatus:
	kubectl get svc my-traefik

installlearn:
	helm install learn learn/

uninstalllearn:
	helm uninstall learn

upgradelearn:
	helm upgrade --install learn ./learn

learnendpointslice:
	kubectl get endpointslice -l kubernetes.io/service-name=learn -o yaml

k9s:
	k9s


# metalllb is a bare metal load balancer so that traefik is accessible and gets a ip assigned

podsmetallb:
	kubectl -n metallb-system get pods
	kubectl get crd ipaddresspools.metallb.io

### keycloak
uninstallkeycloakhelm:
	helm uninstall my-keycloak

keycloakresetadminpw:
	kubectl exec my-keycloak-0 -- env \
	PASSWORD=123456 \
	KC_DB=postgres \
	KC_DB_URL='jdbc:postgresql://my-keycloak-postgres:5432/keycloak' \
	/opt/keycloak/bin/kc.sh bootstrap-admin user \
	--username tempadmin --password:env PASSWORD

taloscreatedisk:
	talosctl --nodes "$(NODE_IP)" patch mc --patch @./configs/local-storage.yaml

talsodeletedisk:
	talosctl --nodes "$(NODE_IP)" patch mc --patch @./configs/delete-local-storage.yaml


talosdiskstate:
	talosctl -n ${NODE_IP} get volumestatus u-local-path-provisioner
	talosctl -n ${NODE_IP} get mountstatus

taloskustommem:
	kubectl apply -k ./kustomize

pvcstate:
	kubectl get pods -n local-path-storage
	kubectl get storageclass
	kubectl get pvc

accessheadlamp:
	kubectl create token my-headlamp --namespace kube-system
	echo "Visit http://127.0.0.1:8080 to use your application"
	# kubectl --namespace kube-system port-forward <pod> <local-port>:<container-port>
  


consultoken:
	kubectl -n consul get secret consul-bootstrap-acl-token  -o jsonpath='{.data.token}' | base64 --decode

