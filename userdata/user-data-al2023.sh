#!/bin/bash
# User Data lengkap: Amazon Linux 2023 + Docker + Minikube + Ingress + Inventaris + HTTPS
# WAJIB: isi MYSQL_ROOT_PASSWORD, MYSQL_APP_PASSWORD, dan CP_SALT sebelum launch.
# Repository harus berisi k8s/00-namespace.yaml, 10-database.yaml, 20-application.yaml,
# serta k8s/tls/30-issuer-staging.yaml, 31-ingress-staging.yaml,
# 40-issuer-production.yaml, 41-ingress-production.yaml.
set -Eeuo pipefail
exec > >(tee -a /var/log/inventaris-user-data.log | logger -t inventaris-user-data -s 2>/dev/console) 2>&1
trap 'rc=$?; echo "[GAGAL] baris ${LINENO}, exit ${rc}. Log: /var/log/inventaris-user-data.log"; exit "$rc"' ERR

REPO_URL="https://github.com/JonaRubenManalu/kubernetes-inventaris.git"
APP_DIR="/opt/kubernetes-inventaris"
DOMAIN="jona.fti.ukdw.ac.id"
# Isi dengan kredensial yang memang digunakan aplikasi. Jangan commit file ini ke GitHub.
MYSQL_ROOT_PASSWORD="GANTI_PASSWORD_ROOT"
MYSQL_APP_PASSWORD="GANTI_PASSWORD_APLIKASI"
CP_SALT="GANTI_CP_SALT"

[[ "$MYSQL_ROOT_PASSWORD" != GANTI_* && "$MYSQL_APP_PASSWORD" != GANTI_* && "$CP_SALT" != GANTI_* ]] || {
  echo "Isi tiga nilai rahasia di User Data sebelum menjalankan instance."; exit 1;
}

echo "===== 1. Paket OS dan Docker ====="
dnf update -y
# Amazon Linux 2023 menggunakan curl-minimal; jangan install paket curl yang konflik.
dnf install -y docker wget git socat conntrack-tools iptables
systemctl enable --now docker
usermod -aG docker ec2-user

echo "===== 2. kubectl, Minikube, Helm ====="
KUBECTL_VERSION="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl"
chmod 0755 /usr/local/bin/kubectl
curl -fsSLo /tmp/minikube https://storage.googleapis.com/minikube/releases/latest/minikube-linux-amd64
install -m 0755 /tmp/minikube /usr/local/bin/minikube
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

echo "===== 3. Cluster Minikube ====="
runuser -l ec2-user -c 'minikube start --driver=docker --cpus=2 --memory=2300mb --disk-size=16g'
export KUBECONFIG=/home/ec2-user/.kube/config
kubectl get nodes

echo "===== 4. Ingress NGINX ====="
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo update
kubectl create namespace ingress-nginx --dry-run=client -o yaml | kubectl apply -f -
helm upgrade --install edge-gateway ingress-nginx/ingress-nginx \
  --namespace ingress-nginx \
  --set controller.service.type=NodePort \
  --set controller.service.nodePorts.http=30080 \
  --set controller.service.nodePorts.https=30443 \
  --wait --timeout 10m
