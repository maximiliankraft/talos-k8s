
# https://docs.siderolabs.com/talos/v1.14/platform-specific-installations/virtualized-platforms/kvm#ipv4-only
# https://kubernetes.io/docs/tutorials/kubernetes-basics/

export TALOSCONFIG := $(CURDIR)/configs/talosconfig
export CP_IP := $(shell virsh -c qemu:///system domifaddr control-plane-node-1 --source lease | awk '$$1 ~ /^vnet/ {sub("/.*", "", $$4); print $$4}')
export NODE_IP := $(shell virsh -c qemu:///system domifaddr worker-node-1 --source lease | awk '$$1 ~ /^vnet/ {sub("/.*", "", $$4); print $$4}')
export KUBECONFIG := $(CURDIR)/configs/kubeconfig


ips:
	echo NODE: $(NODE_IP), Control Plane: $(CP_IP)

dashboard:
	talosctl dashboard -n "$(CP_IP)"

services:
	talosctl -n $(CP_IP) services 

serviceswn:
	talosctl -n "$(NODE_IP)" services

create-kubeconfig:
	talosctl -n $(CP_IP) kubeconfig $(CURDIR)/configs/kubeconfig

createcontrolvm:
	virt-install \
	  --virt-type kvm \
	  --name control-plane-node-1 \
	  --ram 4096 \
	  --vcpus 2 \
	  --disk path=/var/lib/libvirt/images/control-plane-node-1-disk.qcow2,bus=virtio,size=40,format=qcow2 \
	  --cdrom /var/lib/libvirt/images/metal-amd64.iso \
	  --os-variant=linux2022 \
	  --network network=my-talos-net \
	  --boot hd,cdrom --noautoconsole \
	  --connect qemu:///system

createworkervm:
	virt-install \
	--virt-type kvm \
	--name worker-node-1 \
	--ram 4086 \
	--vcpus 2 \
	--disk path=/var/lib/libvirt/images/worker-node-1-disk.qcow2,bus=virtio,size=40,format=qcow2 \
	--cdrom /var/lib/libvirt/images/metal-amd64.iso \
	--os-variant=linux2022 \
	--network network=my-talos-net \
	--boot hd,cdrom --noautoconsole \
	--connect qemu:///system

# todo move to ansible playbook
startvms:
	@if virsh -c qemu:///system domstate worker-node-1 2>/dev/null | grep -qx running; then \
		echo "worker-node-1 is already running"; \
	else \
		virsh -c qemu:///system start worker-node-1; \
	fi
	@if virsh -c qemu:///system domstate control-plane-node-1 2>/dev/null | grep -qx running; then \
		echo "control-plane-node-1 is already running"; \
	else \
		virsh -c qemu:///system start control-plane-node-1; \
	fi

stopvms:
	@if virsh -c qemu:///system domstate worker-node-1 2>/dev/null | grep -qx running; then \
		virsh -c qemu:///system shutdown worker-node-1; \
	else \
		echo "worker-node-1 is already stopped"; \
	fi
	@if virsh -c qemu:///system domstate control-plane-node-1 2>/dev/null | grep -qx running; then \
		virsh -c qemu:///system shutdown control-plane-node-1; \
	else \
		echo "control-plane-node-1 is already stopped"; \
	fi

applyconfig:
	talosctl apply-config --insecure --nodes $(CP_IP) --file configs/controlplane.yaml
	talosctl apply-config --insecure --nodes $(NODE_IP) --file configs/worker.yaml

destroycontrolvm:
	virsh undefine control-plane-node-1 --remove-all-storage

destroynet:
	virsh net-destroy --network my-talos-net
	virsh net-undefine --network my-talos-net

createnet:
	@if ! distrobox-host-exec virsh -c qemu:///system net-info my-talos-net >/dev/null 2>&1; then \
		distrobox-host-exec virsh -c qemu:///system net-define "$(CURDIR)/my-talos-net.xml" || exit $$?; \
	fi
	@distrobox-host-exec virsh -c qemu:///system net-autostart my-talos-net
	@if ! distrobox-host-exec virsh -c qemu:///system net-info my-talos-net | awk '$$1 == "Active:" && $$2 == "yes" { found=1 } END { exit !found }'; then \
		distrobox-host-exec virsh -c qemu:///system net-start my-talos-net; \
	fi
	@distrobox-host-exec virsh -c qemu:///system net-info my-talos-net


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
	talosctl -n 10.0.0.152 get mountstatus

taloskustommem:
	kubectl apply -k ./kustomize

pvcstate:
	kubectl get pods -n local-path-storage
	kubectl get storageclass
	kubectl get pvc

export POD_NAME=$(shell kubectl get pods --namespace kube-system -l "app.kubernetes.io/name=headlamp,app.kubernetes.io/instance=my-headlamp" -o jsonpath="{.items[0].metadata.name}")
export CONTAINER_PORT=$(shell kubectl get pod --namespace kube-system $$POD_NAME -o jsonpath="{.spec.containers[0].ports[0].containerPort}")
  

accessheadlamp:
	kubectl create token my-headlamp --namespace kube-system
	echo "Visit http://127.0.0.1:8080 to use your application"
	# kubectl --namespace kube-system port-forward $(POD_NAME) 8080:$(CONTAINER_PORT)
  


consultoken:
	kubectl -n consul get secret consul-bootstrap-acl-token  -o jsonpath='{.data.token}' | base64 --decode

