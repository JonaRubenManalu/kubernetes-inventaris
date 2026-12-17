#!/usr/bin/env bash
set -Eeuo pipefail

LOG_FILE="/var/log/inventaris-deploy.log"
exec > >(tee -a "$LOG_FILE" | logger -t inventaris-deploy -s 2>/dev/console) 2>&1

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DOMAIN="jona.fti.ukdw.ac.id"
NAMESPACE="inventaris"
IMAGE="rphlfelio/inventaris-app:2.0.0"

trap 'rc=$?; echo "[ERROR] Deployment gagal pada baris ${LINENO} (exit ${rc}). Periksa: sudo tail -n 100 /var/log/inventaris-deploy.log"; exit "$rc"' ERR

echo "[1/9] Memastikan tools dan Docker"
command -v docker >/dev/null
command -v kubectl >/dev/null
command -v minikube >/dev/null
command -v helm >/dev/null
systemctl enable --now docker
usermod -aG docker ec2-user || true
docker info >/dev/null

echo "[2/9] Memastikan Minikube aktif"
if ! minikube status 2>/dev/null | grep -q 'host: Running'; then
  runuser -l ec2-user -c 'minikube start --driver=docker --cpus=2 --memory=2300mb --disk-size=16g'
fi
runuser -l ec2-user -c 'minikube update-context'
export KUBECONFIG=/home/ec2-user/.kube/config
kubectl get nodes

echo "[3/9] Memasang Ingress NGINX"
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo update
kubectl create namespace ingress-nginx --dry-run=client -o yaml | kubectl apply -f -
helm upgrade --install edge-gateway ingress-nginx/ingress-nginx \
  --namespace ingress-nginx \
  --set controller.service.type=NodePort \
  --set controller.service.nodePorts.http=30080 \
  --set controller.service.nodePorts.https=30443 \
  --wait --timeout 10m

echo "[4/9] Menghubungkan port publik EC2 ke Minikube"
MINIKUBE_IP="$(runuser -l ec2-user -c 'minikube ip')"
cat >/etc/systemd/system/inventaris-http.service <<EOF
[Unit]
Description=Forward public HTTP to Minikube ingress
After=docker.service
[Service]
ExecStart=/usr/bin/socat TCP-LISTEN:80,fork,reuseaddr,bind=0.0.0.0 TCP:${MINIKUBE_IP}:30080
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
EOF
cat >/etc/systemd/system/inventaris-https.service <<EOF
[Unit]
Description=Forward public HTTPS to Minikube ingress
After=docker.service
[Service]
ExecStart=/usr/bin/socat TCP-LISTEN:443,fork,reuseaddr,bind=0.0.0.0 TCP:${MINIKUBE_IP}:30443
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now inventaris-http.service inventaris-https.service

echo "[5/9] Meminta kredensial database dengan aman"
install -d -m 0700 /root/inventaris
if [[ ! -s /root/inventaris/secrets.env ]]; then
  echo "Masukkan password MySQL root dan password user aplikasi (input tidak ditampilkan)."
  read -rsp "MySQL root password: " MYSQL_ROOT_PASSWORD; echo
  read -rsp "MySQL app password: " MYSQL_APP_PASSWORD; echo
  read -rsp "CP_SALT (nilai salt aplikasi): " CP_SALT; echo
  [[ -n "$MYSQL_ROOT_PASSWORD" && -n "$MYSQL_APP_PASSWORD" && -n "$CP_SALT" ]]
  umask 077
  printf 'MYSQL_ROOT_PASSWORD=%q\nMYSQL_APP_PASSWORD=%q\nCP_SALT=%q\n' \
    "$MYSQL_ROOT_PASSWORD" "$MYSQL_APP_PASSWORD" "$CP_SALT" > /root/inventaris/secrets.env
fi
source /root/inventaris/secrets.env
: "${MYSQL_ROOT_PASSWORD:?Missing MYSQL_ROOT_PASSWORD}"
: "${MYSQL_APP_PASSWORD:?Missing MYSQL_APP_PASSWORD}"
: "${CP_SALT:?Missing CP_SALT}"

echo "[6/9] Memvalidasi dan menerapkan manifest"
kubectl apply -f "$REPO_DIR/k8s/00-namespace.yaml"
kubectl create secret generic inventaris-db-secret \
  -n "$NAMESPACE" \
  --from-literal=mysql-root-password="$MYSQL_ROOT_PASSWORD" \
  --from-literal=db-password="$MYSQL_APP_PASSWORD" \
  --from-literal=cp-salt="$CP_SALT" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f "$REPO_DIR/k8s/10-database.yaml"
kubectl rollout status statefulset/inventaris-mysql -n "$NAMESPACE" --timeout=15m
kubectl apply -f "$REPO_DIR/k8s/20-application.yaml"
kubectl rollout status deployment/inventaris-app -n "$NAMESPACE" --timeout=12m

echo "[7/9] Memasang cert-manager"
kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.20.5/cert-manager.yaml
kubectl wait -n cert-manager --for=condition=Available deployment/cert-manager --timeout=10m
kubectl wait -n cert-manager --for=condition=Available deployment/cert-manager-webhook --timeout=10m
kubectl wait -n cert-manager --for=condition=Available deployment/cert-manager-cainjector --timeout=10m

echo "[8/9] Memastikan DNS domain menunjuk ke Elastic IP EC2"
PUBLIC_IPV4="$(curl -fsS https://checkip.amazonaws.com | tr -d '[:space:]')"
DNS_IPV4="$(getent ahostsv4 "$DOMAIN" | awk 'NR==1 {print $1}' || true)"
echo "EC2 public IPv4: $PUBLIC_IPV4"
echo "Domain IPv4: ${DNS_IPV4:-belum ter-resolve}"
if [[ "$DNS_IPV4" != "$PUBLIC_IPV4" ]]; then
  echo "STOP: A record $DOMAIN belum menunjuk ke $PUBLIC_IPV4."
  echo "Perbaiki DNS dahulu, lalu jalankan ulang script ini."
  exit 2
fi

echo "[9/9] Meminta sertifikat staging dan memvalidasi challenge"
kubectl apply -f "$REPO_DIR/k8s/tls-30-issuer-staging.yaml"
kubectl apply -f "$REPO_DIR/k8s/tls-31-ingress-staging.yaml"
STAGING_READY="False"
for attempt in $(seq 1 36); do
  STAGING_READY="$(kubectl get certificate inventaris-staging-tls -n "$NAMESPACE" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
  [[ "$STAGING_READY" == "True" ]] && break
  sleep 10
done
if [[ "$STAGING_READY" != "True" ]]; then
  echo "Sertifikat staging belum Ready. Tidak akan meminta sertifikat production."
  kubectl describe certificate inventaris-staging-tls -n "$NAMESPACE" || true
  kubectl get challenges,orders -n "$NAMESPACE" || true
  exit 3
fi

kubectl apply -f "$REPO_DIR/k8s/tls-40-issuer-production.yaml"
kubectl apply -f "$REPO_DIR/k8s/tls-41-ingress-production.yaml"
echo "Menunggu sertifikat production..."
kubectl wait -n "$NAMESPACE" --for=condition=Ready certificate/inventaris-tls --timeout=10m

echo "Deployment selesai."
kubectl get pods,svc,ingress,certificate -n "$NAMESPACE"
echo "Akses: https://$DOMAIN"
