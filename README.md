# Kubernetes Inventaris — perbaikan deployment

Paket ini disusun untuk melanjutkan EC2 yang saat ini sudah memiliki Docker, kubectl, Minikube, dan Helm, serta menyediakan User Data yang sudah diperbaiki untuk provisioning EC2 baru.

## Perhatian penting dari pemeriksaan repository

Repository `JonaRubenManalu/kubernetes-inventaris` yang diperiksa saat ini hanya menampilkan `README.md` dan `deployment.yaml`. `deployment.yaml` lama menaruh kredensial dalam `Secret` plaintext, memakai Issuer namespaced, dan resource tidak konsisten namespace/nama dengan script awal. Jangan jalankan manifest lama bersamaan dengan paket ini.

Aplikasi yang dipakai tetap image `rphlfelio/inventaris-app:2.0.0`, port 3000, DB `cloud-db`, DB user `cloud`, berdasarkan deployment.yaml yang saat ini ada di repository. SQL tabel barang mengikuti definisi yang ada pada file tersebut.

## File

- `scripts/deploy-current-ec2.sh`: jalankan pada EC2 yang sekarang. Memasang ingress, port forwarding, membuat Secret secara interaktif, deploy MySQL dan aplikasi, memasang cert-manager, memvalidasi DNS, lalu meminta sertifikat staging dan production.
- `k8s/`: manifest Kubernetes yang konsisten memakai namespace `inventaris`.
- `userdata/user-data-al2023.sh`: contoh User Data provisioning EC2 baru. Tidak memuat password.

## Cara menggunakan pada EC2 sekarang

1. Upload isi folder paket ini ke repository GitHub `kubernetes-inventaris` (gantikan deployment.yaml lama dengan file YAML di folder `k8s`, serta tambahkan folder `scripts`).
2. SSH ke EC2 dan jalankan:

   ```bash
   sudo dnf install -y git wget socat conntrack-tools iptables
   sudo rm -rf /opt/kubernetes-inventaris
   sudo git clone https://github.com/JonaRubenManalu/kubernetes-inventaris.git /opt/kubernetes-inventaris
   sudo chmod +x /opt/kubernetes-inventaris/scripts/deploy-current-ec2.sh
   sudo /opt/kubernetes-inventaris/scripts/deploy-current-ec2.sh
   ```

3. Saat diminta, masukkan MySQL root password, password user aplikasi, dan CP_SALT. Nilai disimpan root-only di `/root/inventaris/secrets.env` agar dapat menjalankan ulang script tanpa mengetik ulang.
4. Pastikan DNS A record `jona.fti.ukdw.ac.id` menunjuk ke Elastic IP `34.194.43.242`, serta inbound TCP 80 dan 443 terbuka.
5. Lihat log:

   ```bash
   sudo tail -n 100 /var/log/inventaris-deploy.log
   ```

## Catatan

- User Data EC2 hanya berjalan otomatis saat first boot. Mengedit User Data pada instance yang sudah berjalan tidak menjalankannya kembali.
- EC2 t3.medium memiliki memori terbatas. Script menggunakan Minikube 2300 MiB untuk memberi ruang bagi OS dan workload.
- Sertifikat production hanya diminta jika sertifikat staging sudah Ready. Jika DNS atau HTTP-01 gagal, script berhenti dan menampilkan log/status.
- Jangan commit password, `.env`, atau `secrets.env` ke GitHub. Secret Kubernetes dibuat langsung di cluster.
- Validasi image Docker dan kecocokan `CP_SALT` tetap perlu dipastikan dengan Docker Hub dan konfigurasi aplikasi sumber.
