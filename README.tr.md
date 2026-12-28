<p align="center"><img src="docs/images/icon.png" width="128" alt="Kadraj simgesi"></p>

<h1 align="center">Kadraj</h1>

<p align="center">Mac için ekran görüntüsü, ekran kaydı ve ölçüm.<br>Yerel, küçük, ücretsiz; çekimlerin Mac’inden çıkmaz.</p>

<p align="center"><a href="../../releases/latest"><b>macOS için indir</b></a> · <a href="README.md">English</a> · <a href="CHANGELOG.md">Yenilikler</a></p>

![Ekran görüntüsüne not ekleme](docs/images/editor-tr.png)

## Kurulum

1. [Son sürümden](../../releases/latest) `Kadraj-….dmg` dosyasını indir, aç ve Kadraj’ı Uygulamalar klasörüne sürükle.
2. Kadraj’ı aç. macOS izin vermezse **Sistem Ayarları → Gizlilik ve Güvenlik → Yine de Aç** yolunu izle. Bu, Apple’ın noter
   onayı olmayan sürümlerde bir kez gerekir.
3. Tanıtım sorduğunda Ekran Kaydı iznini ver ve oturum açılınca başlayıp başlamayacağını seç.

Kadraj artık menü çubuğunda durur. macOS 15 veya sonrası gerekir. Uygulama hem Apple silicon hem Intel için kod içerir; Apple
silicon üzerinde denendi.

## Neler yapar

**Çekim.** Alan, gerçek saydamlığıyla pencere, tek ekran ya da tüm ekranlar, kayan sayfa, aynı alan yeniden veya
zamanlayıcıyla. Seçim yaparken ekran donar. Tek bir çubuktan her moda ulaşılır.

**Çekimden sonra.** Görüntü, odağı asla çalmayan küçük bir kart olarak kalır. Üzerine gelince kopyala, kaydet, düzenle,
sabitle ya da başka bir uygulamaya sürükle. Geçmiş, eski çekimleri içlerindeki metinle de bulur.

**Not ekleme.** Ok, şekil, metin, numaralı adım, fosforlu kalem, spot, bulanıklaştırma, pikselleştirme ve düz kapatma. Dışa
aktarılan dosyada kapatılan içerik bulunmaz. Arka plan, kırpma, birden çok görüntüyü birleştirme ve düzenlenebilir kalan
`.kadraj` projeleri.

**Kayıt.** Tam Retina çözünürlükte, saniyede 120 kareye kadar MP4 ya da GIF. Mac’in sesi, mikrofon, kamera, akıcı imleç,
tıklama efektleri, basılan tuşlar ve arka plan. Durdurduğunda dosya hazırdır.

**Video düzenleme.** Kısalt, böl, hızı ve sesi değiştir, yumuşak yakınlaştırma ekle, kırp ve dışa aktar. Özgün dosyaya
dokunulmaz.

**Ölçüm.** Genişliği görmek için bir yerin üzerine gel, yükseklik için tekrar tıkla ya da bir alanı sürükle.

**Okuma.** Ekrandaki metni, QR kodlarını ve renkleri kopyala.

| | |
|---|---|
| ![Çekim çubuğu](docs/images/overlay-tr.png) | ![Kayıt seçenekleri](docs/images/record-tr.png) |
| ![Video düzenleyici](docs/images/video-tr.png) | ![Ölçüm](docs/images/measure-tr.png) |
| ![Arka planlar](docs/images/background-tr.png) | ![Geçmiş](docs/images/history-tr.png) |

Görsellerdeki içerik uydurmadır. [docs/FEATURES.md](docs/FEATURES.md) her özelliği ve nasıl denendiğini listeler (İngilizce).

## Klavye kısayolları

Hepsi Ayarlar’dan değiştirilebilir.

| | |
|---|---|
| ⌃⇧1 | Hepsi bir arada |
| ⌃⇧2 / ⌃⇧3 / ⌃⇧4 | Alan / pencere / ekran |
| ⌃⇧5, ⌃⇧P, ⌃⇧. | Kaydı başlat, duraklat, durdur |
| ⌃⇧6 | Kaydırmalı çekim |
| ⌃⇧7 | Metin tanıma |
| ⌃⇧8 | Ölçüm |
| ⌃⇧H | Geçmiş |

Kaydı durduran tuş, ABD klavyesindeki nokta tuşunun yeridir; Türkçe Q klavyede bu tuş Ç’dir. Alan seçerken Boşluk taşır, Shift
yönü kilitler, Option merkezden büyütür, ok tuşları bir piksel oynatır, Escape vazgeçer. Video düzenleyicide Boşluk oynatır,
S böler, Z yakınlaştırır, C kırpar, M sesi kapatır; I ve O oynatma imlecinden öncesini ya da sonrasını siler.

## Gizlilik

Hesap, analiz ya da telemetri yoktur; çekimler hiçbir yere yüklenmez. Tek ağ bağlantısı güncelleme denetimidir: Kadraj günde bir
kez GitHub’a en yeni sürümü sorar ve yalnızca Güncelle’ye basarsan indirir. İstek, her web isteğinde bulunanların ötesinde
sen ya da Mac’in hakkında bir şey söylemez. Tanıtımda ya da Ayarlar → Hakkında bölümünde kapatabilirsin. Hepsi tek dosyadadır:

```sh
grep -rlE "URLSession|NWConnection|CFSocket" App/Sources Packages/KadrajCore/Sources   # App/Sources/System/Updater.swift
```

Çekimlerin `~/Library/Application Support/Kadraj` klasöründe ve kaydettiğin yerde kalır. Geçmiş sınırlandırılabilir ya da
kapatılabilir. Tuşlar yalnızca kayıtta gösterilirken okunur; bir parola alanı etkinken asla okunmaz.

| İzin | Ne için | Ne zaman sorulur |
|---|---|---|
| Ekran Kaydı | Tüm çekimler ve kayıtlar | Tanıtımda |
| Mikrofon, Kamera | Bunlarla kayıt | Açtığında |
| Erişilebilirlik | Kaydırmalı çekimde otomatik kaydırma | Kullandığında |
| Giriş İzleme | Basılan tuşları kayıtta gösterme | Açtığında |

Ekran Kaydı dışındakilerin hepsi isteğe bağlıdır.

## Sık sorulanlar

**Simge menü çubuğunda görünmüyor.** Menü çubuğu doluysa macOS simgeleri çentiğin arkasında gizler. Kadraj’ı Uygulamalar’dan
yeniden aç ve Ayarlar → Genel → Geri Getir’e bas. Yerini değiştirmek için ⌘ tuşunu basılı tutup simgeyi sürükle.

**Güncellemeden sonra macOS Ekran Kaydı iznini yeniden istiyor ya da çekimler boş çıkıyor.** macOS izni uygulamanın imzasına
bağlar. Gizlilik ve Güvenlik → Ekran ve Sistem Sesi Kaydı listesinden Kadraj’ı çıkarıp yeniden izin ver.

**Tamamen kaldırmak.** Oturum açılınca başlatmayı kapat, uygulamadan çık, Çöp Sepeti’ne taşı ve
`~/Library/Application Support/Kadraj` klasörünü sil.

## Otomasyon

Kestirmeler uygulamasında çekim, kayıt ve geçmiş eylemleri vardır. Bağlantılar her yerde çalışır:

```
kadraj://capture/area?delay=3&action=copy
kadraj://capture/{area,window,screen,all-screens,all-in-one,scrolling,text,color,measure,repeat}
kadraj://record/{start,stop,pause,resume}
kadraj://open/{history,settings,clipboard}
```

Bir bağlantı ancak menüden yapılabilecek bir şeyi başlatır. Hiçbiri dosya yolu almaz ve hiçbir şey silmez.

## Sınırlar

- macOS yazamadığı için WebP olarak dışa aktarılamaz.
- Bulanıklaştırma ve pikselleştirme dışa aktarımda geri alınamaz; yine de gizli bilgiler için en güvenlisi düz kapatmadır.
- Kaydırmalı çekim, bütün hâlinde kayan içerik ister; animasyonlu sayfalarda ikinci bir deneme gerekebilir.

## Kendin derle

Xcode 26 ve [XcodeGen](https://github.com/yonaskolb/XcodeGen) gerekir.

```sh
scripts/bootstrap.sh       # araçları denetler ve Xcode projesini oluşturur
scripts/build.sh           # build/Kadraj.app
scripts/test.sh --lint     # testler, SwiftLint ve eksik çeviriler
scripts/package.sh         # DMG ve ZIP
```

Kurulum için [CONTRIBUTING.md](CONTRIBUTING.md), kod için [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), sürüm yayımlamak için
[docs/RELEASING.md](docs/RELEASING.md), planlananlar için [docs/ROADMAP.md](docs/ROADMAP.md) dosyasına bak (İngilizce).
Güvenlik sorunları için [SECURITY.md](SECURITY.md).

## Lisans

[MIT](LICENSE). Üçüncü taraf bağımlılığı yoktur.
