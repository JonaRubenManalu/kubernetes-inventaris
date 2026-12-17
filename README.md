# Kubernetes Inventaris - EC2, Minikube, dan HTTPS

Repository ini berisi manifest Kubernetes untuk aplikasi Inventaris Barang (Node.js/Express + MySQL) dan User Data untuk menyiapkan EC2 secara otomatis.

## Isi repository

```text
kubernetes-inventaris/
├── README.md
├── userdata/
│   └── user-data.sh
└── k8s/
    ├── 00-namespace.yaml
    ├── 10-database.yaml
    ├── 20-application.yaml
    └── tls/
        ├── 30-issuer-staging.yaml
        ├── 31-ingress-staging.yaml
        ├── 40-issuer-production.yaml
        └── 41-ingress-production.yaml
```

## Konfigurasi aplikasi yang digunakan

Manifest mengikuti repository aplikasi sumber:

- Image: `rphlfelio/inventaris-app:2.0.0` (pastikan tag ini benar-benar sudah tersedia di Docker Hub).
- Port aplikasi: `3000`.
- Database: `inventaris_db`.
- User database: `inventaris_app`.
- Password aplikasi dibaca dari `DB_PASSWORD_FILE`.
- Health endpoint: `/api/health`.
- Skema tabel `barang` disalin dari `sql/init.sql` pada repository aplikasi.

## Sebelum mengunggah ke GitHub

1. Ganti isi `userdata/user-data.sh` hanya jika kamu perlu mengubah repository atau versi image.
2. Jangan masukkan password asli ke repository.
3. File User Data berisi placeholder password. Isi password yang kuat hanya pada salinan lokal saat akan membuat EC2, atau gunakan AWS Systems Manager Parameter Store/Secrets Manager.
4. Jangan commit salinan User Data yang sudah diisi password.
5. Jika sebelumnya password `cloud-pass` pernah dipublikasikan, rotasi/ganti password tersebut.

## Membuat EC2

1. Gunakan Amazon Linux 2023.
2. Disarankan minimal 2 vCPU, RAM 4 GiB, dan disk 20 GiB.
3. Security Group: TCP 22 hanya dari IP admin; TCP 80 dan 443 dari internet.
4. Kaitkan Elastic IP.
5. Pastikan A record `jona.fti.ukdw.ac.id` mengarah ke Elastic IP EC2.
6. Pada Advanced details → User data, masukkan isi `userdata/user-data.sh` yang sudah disalin dan diisi password.
7. Tunggu proses otomatisasi. Log tersedia di `/var/log/inventaris-user-data.log`.

## Pemeriksaan

```bash
kubectl get nodes
kubectl get pods -n inventaris
kubectl get svc -n inventaris
kubectl get ingress -n inventaris
kubectl get certificates -n inventaris
kubectl get challenges -n inventaris
```

Jika sertifikat staging berhasil dan Ingress production sudah diterapkan, periksa:

```bash
kubectl describe certificate inventaris-tls -n inventaris
```

## Jika DNS belum siap

User Data memasang aplikasi dan issuer staging terlebih dahulu. Jika DNS belum mengarah ke IP EC2, proses berhenti sebelum meminta sertifikat production. Setelah DNS diperbaiki, jalankan:

```bash
cd /opt/kubernetes-inventaris
kubectl apply -f k8s/tls/40-issuer-production.yaml
kubectl apply -f k8s/tls/41-ingress-production.yaml
kubectl get certificate -n inventaris -w
```

## Catatan

- MySQL dibuat satu replika dengan PersistentVolumeClaim. Ini menyimpan data saat Pod diganti, tetapi bukan high availability.
- SQL inisialisasi MySQL hanya dijalankan saat volume data masih kosong.
- Mengganti Kubernetes Secret tidak otomatis mengubah password user pada database yang sudah terinisialisasi.
- Sertifikat Let's Encrypt production memerlukan DNS publik yang benar dan HTTP port 80 yang dapat diakses dari internet.
- Minikube pada satu EC2 ditujukan untuk demonstrasi/tugas, bukan cluster produksi high availability.
