#!/bin/bash
# Installs k3s on a tailnet machine over Tailscale SSH and joins it to the cluster as an agent or server
set -euo pipefail
NODE=${1:?Usage: $0 <tailnet name> [agent|server]}
ROLE=${2:-agent}
source "$(dirname "$0")/../../scripts/config.sh" k3s.prod

API_SERVER=$(config api_server)

case $ROLE in
agent)
    TAGS=tag:k3s
    TOKENS=(agent)
    ROLE_CONFIG=$(printf '%s\n' 'token-file: /etc/rancher/k3s/agent-token' 'flannel-iface: tailscale0')
    ;;
server)
    TAGS=tag:k3s,tag:k3s-server
    TOKENS=(server agent)
    ROLE_CONFIG=$(grep -v -e '^cluster-init' -e '^#' providers/k3s/k3s.yaml && echo "tls-san: [$API_SERVER]")
    ;;
*)
    echo "ERROR: Unsupported role $ROLE" >&2
    exit 1
    ;;
esac

# Tailnet grants target these tags, so an untagged node can neither be reached over SSH nor reach the API
tailscale status --json | jq -e --arg node "$NODE" --arg tags "$TAGS" \
    'any((.Peer // {})[]; (.DNSName | split(".")[0]) == $node and ($tags | split(",")) - (.Tags // []) == [])' >/dev/null \
    || { echo "ERROR: Tag $NODE first, on it: sudo tailscale up --ssh --advertise-tags=$TAGS" >&2; exit 1; }

{
    echo 'set -e'
    echo 'mkdir -p /etc/rancher/k3s'
    echo "cat >/etc/systemd/system/k3s-block-pod-ssh.service <<'EOF'"
    cat providers/k3s/k3s-block-pod-ssh.service
    echo 'EOF'
    echo 'systemctl enable --now k3s-block-pod-ssh.service'
    for token in "${TOKENS[@]}"; do
        echo "printf %s $(cat "providers/k3s/tokens/$token") >/etc/rancher/k3s/$token-token"
        echo "chmod 600 /etc/rancher/k3s/$token-token"
    done
    if [ "$ROLE" = server ]; then
        echo "cat >/etc/rancher/k3s/pod-security.yaml <<'EOF'"
        cat providers/k3s/pod-security.yaml
        echo 'EOF'
    fi
    echo "cat >/etc/rancher/k3s/config.yaml <<'EOF'"
    echo "server: https://$API_SERVER:6443"
    echo "node-name: $NODE"
    echo "$ROLE_CONFIG"
    echo 'EOF'
    echo 'echo "node-ip: $(tailscale ip -4)" >>/etc/rancher/k3s/config.yaml'
    echo "curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION=$(config k3s_version) sh -s - $ROLE"
} | tailscale ssh "root@$NODE" sh

sudo k3s kubectl wait --for=condition=Ready "node/$NODE" --timeout=300s
