SIGERLOKA - CHECKOUT COD (TAHAP UJI COBA)

Isi paket:
- index.html: katalog Supabase, keranjang, checkout COD.
- admin.html: dashboard admin yang sudah ada.

Cara pakai:
1. Ekstrak ZIP.
2. Buka index.html melalui hosting lokal/static hosting. Untuk modul JavaScript, disarankan jalankan melalui server lokal (mis. VS Code Live Server), bukan file://.
3. Masuk menggunakan akun pembeli.
4. Pilih produk dari satu toko saja.
5. Buka Keranjang, isi alamat dan estimasi jarak jalan (km), lalu buat pesanan COD.

Catatan:
- Checkout memanggil RPC public.create_sigerloka_order yang telah dibuat di Supabase.
- Ongkir menggunakan delivery_tariffs di database.
- Jarak masih dimasukkan manual untuk tahap uji coba; belum dihitung otomatis dari rute jalan.
- Transfer bank sengaja belum diaktifkan karena payment gateway belum terhubung.
- Sebelum produksi, perlu pengujian pembatalan/pengembalian stok, status pembayaran COD, dan pencatatan saldo/ledger.
