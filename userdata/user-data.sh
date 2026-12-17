#!/bin/bash
set -Eeuo pipefail
exec > >(tee -a /var/log/inventaris-user-data.log | logger -t inventaris-user-data -s 2>/dev/console) 2>&1

# Nilai deployment
REPOSITORY="https://github.com/JonaRubenManalu/kubernetes-inventaris.git"
APP_DOMAIN="jona.fti.ukdw.ac.id"
APP_IMAGE="rphlfelio/inventaris-app:2.0.0"

# Ganti placeholder ini pada salinan User Data lokal sebelum membuat EC2.
MYSQL_ROOT_PASSWORD="GANTI_DENGAN_PASSWORD_ROOT_KUAT"
MYSQL_APP_PASSWORD="GANTI_DENGAN_PASSWORD_APP_KUAT"

if [[ "$MYSQL_ROOT_PASSWORD" == GANTI_* || "$MYSQL_APP_PASSWORD" == GANTI_* ]]; then
  echo "Password database belum diatur. Hentikan proses agar Secret tidak dibuat dengan password contoh."
  exit 1
fi

echo "[1/8] Menyiapkan paket sistem dan Docker"
dnf update -y
dnf install -y docker curl wget git socat conntrack-tools iptables
systemctl enable --now docker
usermod -aG docker ec2-user

echo "[2/8] Memasang kubectl, Minikube, dan Helm"
KUBECTL_VERSION="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl"
chmod 0755 /usr/local/bin/kubectl

curl -fsSLo /tmp/minikube "https://storage.googleapis.com/minikube/releases/latest/minikube-linux-amd64"
install -m 0755 /tmp/minikube /usr/local/bin/minikube

curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

echo "[3/8] Menyalakan cluster Minikube"
runuser -l ec2-user -c 'minikube start --driver=docker --cpus=2 --memory=2500mb --disk-size=16g'
install -d -m 0700 /root/.kube
cp /home/ec2-user/.kube/config /root/.kube/config
chown root:root /root/.kube/config
export KUBECONFIG=/root/.kube/config

echo "[4/8] Memasang Ingress Controller dengan NodePort tetap"
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo update
kubectl create namespace ingress-nginx --dry-run=client -o yaml | kubectl apply -f -
helm upgrade --install edge-gateway ingress-nginx/ingress-nginx \
  --namespace ingress-nginx \
  --set controller.service.type=NodePort \
  --set controller.service.nodePorts.http=30080 \
  --set controller.service.nodePorts.https=30443 \
  --wait --timeout 8m

echo "[5/8] Menghubungkan port publik EC2 ke Ingress Minikube"
MINIKUBE_IP="$(runuser -l ec2-user -c 'minikube ip')"
cat >/etc/systemd/system/inventaris-http.service <<EOF
[Unit]
Description=Forward HTTP to Minikube ingress
After=docker.service
Requires=docker.service
[Service]
ExecStart=/usr/bin/socat TCP-LISTEN:80,fork,reuseaddr TCP:${MINIKUBE_IP}:30080
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
EOF

cat >/etc/systemd/system/inventaris-https.service <<EOF
[Unit]
Description=Forward HTTPS to Minikube ingress
After=docker.service
Requires=docker.service
[Service]
ExecStart=/usr/bin/socat TCP-LISTEN:443,fork,reuseaddr TCP:${MINIKUBE_IP}:30443
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now inventaris-http.service inventaris-https.service

echo "[6/8] Mengambil manifest dan menyiapkan kredensial database"
git clone --depth 1 "$REPOSITORY" /opt/kubernetes-inventaris
cd /opt/kubernetes-inventaris

kubectl apply -f k8s/00-namespace.yaml
kubectl create secret generic inventaris-db-secret \
  --namespace inventaris \
  --from-literal=mysql-root-password="$MYSQL_ROOT_PASSWORD" \
  --from-literal=db-password="$MYSQL_APP_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "[7/8] Menjalankan database dan aplikasi"
kubectl apply -f k8s/10-database.yaml
kubectl rollout status statefulset/inventaris-mysql -n inventaris --timeout=10m

kubectl apply -f k8s/20-application.yaml
kubectl rollout status deployment/inventaris-web -n inventaris --timeout=8m

echo "[8/8] Memasang cert-manager dan meminta sertifikat"
kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.20.5/cert-manager.yaml
kubectl wait --namespace cert-manager --for=condition=Available deployment/cert-manager --timeout=8m
kubectl wait --namespace cert-manager --for=condition=Available deployment/cert-manager-webhook --timeout=8m
kubectl wait --namespace cert-manager --for=condition=Available deployment/cert-manager-cainjector --timeout=8m

kubectl apply -f k8s/tls/30-issuer-staging.yaml
kubectl apply -f k8s/tls/31-ingress-staging.yaml

PUBLIC_IPV4="$(curl -fsS https://checkip.amazonaws.com | tr -d '[:space:]')"
echo "EC2 public IPv4: ${PUBLIC_IPV4}"

DNS_IPV4=""
for attempt in $(seq 1 40); do
  DNS_IPV4="$(getent ahostsv4 "$APP_DOMAIN" | awk 'NR==1 {print $1}' || true)"
  if [[ "$DNS_IPV4" == "$PUBLIC_IPV4" ]]; then
    break
  fi
  echo "DNS belum mengarah ke EC2 (percobaan ${attempt}/40). Menunggu 30 detik."
  sleep 30
done

if [[ "$DNS_IPV4" != "$PUBLIC_IPV4" ]]; then
  echo "DNS ${APP_DOMAIN} belum mengarah ke ${PUBLIC_IPV4}."
  echo "Aplikasi dan issuer staging sudah diterapkan. Production TLS belum diminta."
  exit 0
fi

# Beri kesempatan challenge staging selesai sebelum beralih ke production.
for attempt in $(seq 1 30); do
  READY="$(kubectl get certificate inventaris-staging-certificate -n inventaris -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
  if [[ "$READY" == "True" ]]; then
    break
  fi
  sleep 20
done

kubectl apply -f k8s/tls/40-issuer-production.yaml
kubectl apply -f k8s/tls/41-ingress-production.yaml

echo "Otomatisasi selesai. Periksa Certificate dengan: kubectl get certificates -n inventaris"
