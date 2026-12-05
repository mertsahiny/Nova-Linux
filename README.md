# NOVA Linux

**Sürüm:** 0.1.0 — **Kod adı:** Supernova

NOVA Linux, Debian 13 Trixie temel alınarak debootstrap ile oluşturulan, erken geliştirme aşamasındaki bağımsız bir Linux dağıtımıdır.

> **Durum:** Geliştirme ve test sürümüdür. Tüm masaüstleri ve donanımlar fiziksel cihazlarda doğrulanmış değildir. Önemli verilerin bulunduğu bir bilgisayara kurmadan önce sanal makinede veya yedeklenmiş test cihazında deneyin.

## Masaüstü sürümleri

- KDE Plasma
- GNOME
- Xfce
- Cinnamon
- LXQt
- LXDE
- MATE
- Hyprland (Wayland compositor)

## Başlatma sistemleri (init)

NOVA iki ayrı init yapılandırmasıyla derlenir:

- **OpenRC:** Servis yönetimi OpenRC tarafından yapılır; Debian Trixie'de PID 1 olarak `sysvinit-core` kullanılır. Bu yapılandırma `openrc-init` kullanmaz.
- **systemd:** PID 1 ve servis yönetimi systemd tarafından yapılır.

Her init yapılandırması sekiz masaüstü hedefini içerir: toplam **16 yapılandırma kombinasyonu**.

GNOME'un OpenRC sürümü deneysel kabul edilir. Hyprland, Debian Trixie Backports deposundan kurulur; Wayland oturumu SDDM üzerinden başlatılır. Masaüstü ve donanım uyumluluğu, kullanılan grafik kartına, Wi-Fi yongasına ve diğer donanımlara göre değişebilir.

## ISO dosyaları

ISO'lar Git deposuna eklenmez. GitHub Actions başarılı bir derleme tamamladığında her masaüstü için ISO ve SHA-256 dosyalarını workflow artifact'i olarak yükler. Artifact'ler 14 gün saklanır.

Dosya adlandırma biçimi:

`NOVA-Linux-<sürüm>-<init>-<masaüstü>-amd64.iso`

## Yerel derleme

Derleme Debian/Ubuntu x86_64 üzerinde root yetkisiyle çalıştırılır. Gerekli ana araçlar: `debootstrap`, `squashfs-tools`, `xorriso`, `grub-pc-bin`, `grub-efi-amd64-bin`, `grub-common`, `mtools`.

Tek ISO:

```bash
sudo env NOVA_INIT=openrc NOVA_DESKTOP=kde bash build/build-one.sh
sudo env NOVA_INIT=systemd NOVA_DESKTOP=xfce bash build/build-one.sh
```

Bir init yapılandırmasının yedi masaüstünü derlemek için:

```bash
sudo bash build/build-openrc.sh
sudo bash build/build-systemd.sh
```

Çıktılar `out/` dizinine yazılır. Derleyici, ISO'nun yanına SHA-256 checksum dosyası da üretir.

## Ağ ve donanım

NetworkManager, wpa_supplicant ve yaygın Intel, Realtek, Atheros, Broadcom ve MediaTek firmware paketleri imaja eklenir. Bluetooth servisi de etkinleştirilir. Bu, her Wi-Fi/Bluetooth aygıtının kesin çalışacağı anlamına gelmez; donanıma özgü firmware ve fiziksel test gerekir.

## Test kapsamı

GitHub Actions shell sözdizimini, temel yapılandırma dosyalarını ve ISO yapısını kontrol eder. OpenRC ve systemd iş akışları KDE ISO'su için QEMU açılış kontrolü de yapar. Bu kontrol, yedi masaüstünün tamamının fiziksel donanımda test edildiği anlamına gelmez.

Katkı veya hata bildirimi öncesinde lütfen hangi init sürümünü, masaüstünü ve donanımı kullandığınızı belirtin.


## Kurulum ve çift önyükleme

NOVA'nın grafik kurucusu Calamares'tir. Kurulum şu anda güvenli yan yana kurulum için UEFI modunu ve NOVA'ya ayrılmış ayrı bir EFI System Partition (ESP) gerektirir. Debian'ın mevcut EFI bölümünü yeniden kullanmaz veya biçimlendirmez.

Kurulum öncesinde boş alan hazırlayın. Calamares içinde elle bölümleme seçin ve yalnızca NOVA için oluşturduğunuz yeni bölümleri biçimlendirin. Ayrıntılı bölüm düzeni, UEFI menüsündeki NOVA adı ve güvenlik kontrolleri için [kurulum kılavuzuna](docs/installation.md) bakın.

**Önemli:** Eski BIOS/CSM kurulumları şu an güvenlik nedeniyle engellenir. Secure Boot ve gerçek donanımda kurulum henüz doğrulanmamıştır. Bu dal test edilmeden mevcut Debian kurulumunun bulunduğu diske kurulum yapmayın.
