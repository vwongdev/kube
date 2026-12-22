TARGET ?= k3s.prod
ROLE ?= agent
ENVIRONMENT := $(word 2,$(subst ., ,$(TARGET)))
DIR := $(dir $(lastword $(MAKEFILE_LIST)))
TOKENS := $(DIR)tokens
config = $(shell yq -e '.$(TARGET).$(1)' $(DIR)../config.yaml)

.DEFAULT_GOAL := k3s-create

# Install k3s on this machine, push its kubeconfig to GitHub, then deploy Terraform and ArgoCD through the workflow
k3s-create: $(TOKENS)/server $(TOKENS)/agent
	@tailscale status --json | jq -e '["tag:k3s", "tag:k3s-server"] - (.Self.Tags // []) == []' >/dev/null \
		|| { echo "ERROR: Tag this machine first: sudo tailscale up --ssh --advertise-tags=tag:k3s,tag:k3s-server" >&2; exit 1; }
	@sudo install -D -m 600 $(TOKENS)/server /etc/rancher/k3s/server-token
	@sudo install -D -m 600 $(TOKENS)/agent /etc/rancher/k3s/agent-token
	@sudo install -m 644 $(DIR)pod-security.yaml /etc/rancher/k3s/
	@{ cat $(DIR)k3s.yaml; \
		echo "node-ip: $$(tailscale ip -4)"; \
		echo "tls-san: [$(call config,api_server)]"; \
	} | sudo tee /etc/rancher/k3s/config.yaml >/dev/null
	@sudo install -m 644 $(DIR)k3s-block-pod-ssh.service /etc/systemd/system/
	@sudo systemctl enable --now k3s-block-pod-ssh.service
	@curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION=$(call config,k3s_version) sh -
	@sudo sed 's|https://127.0.0.1:6443|https://$(call config,api_server):6443|' /etc/rancher/k3s/k3s.yaml \
		| gh secret set K3S_KUBECONFIG --env $(ENVIRONMENT)
	@gh workflow run k3s.yaml

# Uninstall k3s, then remove the Cloudflare resources through the workflow
k3s-destroy:
	@if [ -x /usr/local/bin/k3s-uninstall.sh ]; then sudo /usr/local/bin/k3s-uninstall.sh; fi
	@gh workflow run k3s.yaml -f destroy=true

# Join a tailnet machine tagged tag:k3s to the cluster: make k3s-join NODE=<tailnet name> [ROLE=server]
k3s-join:
	@test -n "$(NODE)" || { echo "Usage: make k3s-join NODE=<tailnet name> [ROLE=server]" >&2; exit 1; }
	@$(DIR)scripts/join-node.sh $(NODE) $(ROLE)

# Drain and remove a node, then uninstall k3s on it before it can register again
k3s-leave:
	@test -n "$(NODE)" || { echo "Usage: make k3s-leave NODE=<tailnet name>" >&2; exit 1; }
	@sudo k3s kubectl drain $(NODE) --ignore-daemonsets --delete-emptydir-data --timeout=300s
	@tailscale ssh root@$(NODE) 'for script in k3s-agent-uninstall.sh k3s-uninstall.sh; do \
		if [ -x /usr/local/bin/$$script ]; then /usr/local/bin/$$script; fi; done'
	@sudo k3s kubectl delete node $(NODE)

# Join tokens are generated once and kept out of git, so rebuilds and new nodes reuse them
$(TOKENS)/%:
	@mkdir -p $(@D)
	@tr -dc a-f0-9 </dev/urandom | head -c 64 >$@
