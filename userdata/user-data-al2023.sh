#!/bin/bash
set -Eeuo pipefail
exec > >(tee -a /var/log/inventaris-user-data.log | logger -t inventaris-user-data -s 2>/dev/console) 2>&1

# EC2 User Data: initial provisioning only.
# For secrets, use AWS Systems Manager Parameter Store/Secrets Manager in production.
REPO_URL="https://github.com/JonaRubenManalu/kubernetes-inventaris.git"
APP_DIR="/opt/kubernetes-inventaris"

dnf update -y
# Amazon Linux 2023 ships curl-minimal. Do NOT install the conflicting curl package.
dnf install -y docker wget git socat conntrack-tools iptables
systemctl enable --now docker
usermod -aG docker ec2-user

KUBECTL_VERSION="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl"
chmod 0755 /usr/local/bin/kubectl

curl -fsSLo /tmp/minikube https://storage.googleapis.com/minikube/releases/latest/minikube-linux-amd64
install -m 0755 /tmp/minikube /usr/local/bin/minikube
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

runuser -l ec2-user -c 'minikube start --driver=docker --cpus=2 --memory=2300mb --disk-size=16g'
install -d -m 0700 /root/.kube
cp /home/ec2-user/.kube/config /root/.kube/config
chown root:root /root/.kube/config
export KUBECONFIG=/root/.kube/config

git clone --depth 1 "$REPO_URL" "$APP_DIR"
# This User Data expects the repository to contain scripts/deploy-current-ec2.sh and k8s/.
# Credentials are deliberately not embedded in User Data.
echo "Initial provisioning complete. Configure secrets, then run $APP_DIR/scripts/deploy-current-ec2.sh"
