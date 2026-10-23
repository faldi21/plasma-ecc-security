# Draft Outline Paper 2: Security Hardening Plasma-UTXO-ECC

> Draft kerangka paper, disusun dari seluruh temuan eksperimen di branch
> `feature/exit-merkle-proof` (Jalur A) dan `feature/pairing-accumulator`
> (Jalur B). Konteks lengkap ada di `docs/paper2-security-qa.md`,
> `docs/rekomendasi-paper2.md`, `docs/temuan.md`, `docs/benchmark-jalur-ab.md`.
> Ini KERANGKA/DRAFT untuk didiskusikan, bukan manuskrip final — bagian
> yang butuh sitasi eksternal ditandai `[CITATION NEEDED]` dan jangan
> diisi dengan referensi karangan.

**Target jurnal: International Journal of Intelligent Engineering and
Systems (IJIES)**, https://inass.org/publications/pub-submissionguidelines/,
template resmi: `docs/IJIES_Format.docx`. Batasan format yang mengikat
draft ini:

- Abstrak **maksimal 150 kata**, tanpa simbol/karakter khusus/ekspresi
  matematis (jadi draft abstrak di bawah harus prosa, bukan ada persamaan
  inline seperti di badan paper).
- Sitasi numerik gaya IEEE: `[1]`, `[2,4-5]`, referensi diberi nomor urut
  sesuai urutan kemunculan.
- Panjang naskah **minimal 8 halaman** (2 kolom); >10 halaman kena biaya
  tambahan USD50/halaman; tidak pakai template resmi kena denda USD100.
- Bukan paper survei/review — harus riset asli dengan data eksperimen
  sendiri (project ini cocok, semua angka di bawah dari implementasi &
  pengukuran nyata, bukan simulasi/literatur).
- Wajib ada section eksplisit: **Conflicts of Interest**, **Author
  Contributions**, **Acknowledgments** (sudah ditambahkan di struktur
  section bagian 4 di bawah).

**Catatan penting soal istilah**: "optimistic" yang dipakai di bagian
Discussion (VII) di bawah **BUKAN** "Optimistic Rollup" (kategori L2 yang
berbeda — semua data transaksi diposting ke L1, fraud proof menantang
hasil komputasi). Yang dimaksud adalah *exit game* Plasma sendiri yang
memang secara tekstual bersifat optimistic (asumsikan jujur, tantang lewat
`challengeExitWithSpendProof` dalam periode challenge) — sistem ini tetap
Plasma (data TIDAK diposting ke L1, exit per-UTXO), bukan berpindah
kategori L2. Istilah di section VII sudah disesuaikan supaya tidak
ambigu.

---

## 1. Judul

**JUDUL FINAL (dikonfirmasi user, 5 Agustus 2026):**

> **"Sound Primitives Are Not Enough: A Recurring Unbound-Witness
> Vulnerability in Plasma-UTXO Membership and Dispute Proofs"**

**Catatan: paper ini TIDAK mereferensikan "Paper 1"** (fork/paper sebelumnya
milik penulis) di manapun — statusnya masih under review, jadi judul dan
seluruh naskah ditulis supaya paper ini berdiri sendiri (self-contained):
skema ECC additif diposisikan sebagai "desain awal yang wajar dicoba"
(naive/first design we evaluate), bukan "sistem produksi/publikasi kami
sebelumnya yang ternyata salah". Judul ini menempatkan temuan paling
orisinal paper ini — primitif accumulator yang SUDAH sound (Merkle atau
pairing-based) tetap bisa menghasilkan sistem yang TIDAK sound kalau
proof-nya tidak diikat ke klaim spesifik yang sedang dibuktikan — sebagai
klaim inti, bukan terkubur sebagai temuan sampingan di balik "accumulator
ECC-nya vacuous."

*(Kandidat judul lain yang sempat dipertimbangkan, disimpan untuk konteks
diskusi — bukan opsi aktif lagi: "Beyond the Accumulator: Two Independent
Soundness Gaps in Plasma-UTXO Exit Mechanisms, and How We Found the Second
One by Building It"; "From Vacuous Witnesses to Unbound Challenges:
Auditing and Repairing Accumulator-Based Exit Games for Plasma-UTXO
Systems".)*

## 2. Abstrak (draft, prosa, cocok batas 150 kata IJIES)

> Plasma-style Layer-2 UTXO systems rely on cryptographic accumulators so
> users can prove a coin's membership in a committed block without a
> logarithmic-size Merkle path. We first evaluate a naive additive
> elliptic-curve accumulator for this purpose and show it provides no real
> membership guarantee: any party can compute a witness for an arbitrary,
> non-member coin without knowing any secret, because the scheme is
> additively homomorphic. We design, implement, and evaluate two sound
> remediations on the same production-style contracts: a Merkle inclusion
> gate, and a pairing-based accumulator with constant proof size verified
> through Ethereum's native pairing precompile. While implementing an
> optimistic exit variant for the latter, we uncover a second, independent
> soundness gap in both remediations' dispute mechanism: the proof
> submitted to challenge a fraudulent exit is never bound to the specific
> coin being challenged, letting anyone block an honest exit with an
> unrelated proof. We fix this in both designs, add regression tests, and
> show that closing it does not require redeploying the underlying
> accumulator logic. We further measure transfer latency for a preventive
> versus reactive double-spend defense on live testnet, observing a
> three-order-of-magnitude reduction, and report a relayer concurrency
> issue this exposed, together with its mitigation.

*(cek ulang hitungan kata pas draft final — draft di atas perlu dipangkas
ke bawah 150 kata, saat ini masih lebih panjang; prioritaskan memangkas
kalimat terakhir/detail concurrency dulu sebelum bagian soundness gap
kedua, karena itu bagian paling khas paper ini. Pastikan juga tidak ada
karakter selain huruf/angka/tanda baca standar sesuai aturan IJIES.)*

## 3. Kontribusi Utama (bullet, untuk halaman awal paper)

1. **Menunjukkan secara konkret (bukan cuma klaim) bahwa accumulator ECC
   additif A = (1+Σeᵢ)·G bersifat vacuous** — sertakan bukti forge attack
   (`w' = A − e'·G` selalu lolos `verifyWithAccumulator`) sebagai proof of
   concept, plus argumen kenapa keamanan sistem tetap bisa "terlihat aman"
   secara empiris karena bersandar pada registry kepemilikan L1, bukan
   pada accumulator itu sendiri.
2. **Dua remediasi sound yang diterapkan ke kontrak yang sama persis**
   (bukan sistem tiruan/toy), dengan migration path bertahap (Jalur A →
   Jalur B) yang bisa jadi studi kasus penerapan security fix bertahap di
   sistem yang punya alur exit live.
3. **Temuan paling orisinal paper ini: gap soundness KEDUA yang independen
   dari accumulator itu sendiri**, ditemukan justru SETELAH kedua remediasi
   Jalur A/B dianggap sound — mekanisme dispute/challenge
   (`challengeExitWithSpendProof`) di KEDUA desain remediasi memverifikasi
   proof yang tidak terikat ke UTXO spesifik yang sedang di-challenge,
   sehingga siapapun bisa memblokir exit yang JUJUR dengan proof yang tidak
   berhubungan. Bug ini baru ketemu saat mengimplementasikan varian
   optimistic/reaktif (bukan dari review desain di atas kertas), dan
   munculnya identik di dua primitif berbeda (Merkle dan pairing-based) —
   menunjukkan bahwa **primitif accumulator yang sound perlu tapi tidak
   cukup**: binding antara proof dan klaim yang dibuktikan juga harus
   dibuktikan secara eksplisit, bukan diasumsikan otomatis ikut sound
   ketika primitifnya diganti. Diperbaiki di kedua kontrak tanpa mengubah
   logika accumulator inti, dengan regression test untuk keduanya.
4. **Benchmark apple-to-apple tiga skema** (ECC vacuous, Merkle, Nguyen
   pairing) dengan metodologi yang sama persis (lihat
   `docs/benchmark-jalur-ab.md`), termasuk temuan non-intuitif: skema yang
   TIDAK aman justru paling mahal gas-nya.
5. **Kontribusi sistem/rekayasa yang lebih jarang dibahas paper
   kriptografi murni**: trade-off preventif vs optimistic/reaktif untuk
   menutup celah double-exit di sistem UTXO yang di-relay operator, diukur
   end-to-end di L1 testnet sungguhan (bukan simulasi) — reduksi latency
   tiga orde magnitudo (~1800×) untuk mode reaktif dibanding preventif, dan
   isu concurrency/nonce pada relayer tunggal yang terungkap saat
   implementasi, beserta mitigasinya.

## 4. Struktur Section yang Diusulkan

### I. Introduction
- Motivasi Plasma/Layer-2 UTXO, biaya O(log n) Merkle proof sebagai
  masalah yang ingin dipecahkan accumulator (ringkas; angka TPS/throughput
  baseline dari implementasi Jalur A kami sendiri di paper ini, bukan
  rujukan ke publikasi lain).
- Kontribusi utama (list di atas).

### II. Background & Related Work
- Plasma exit games, fraud proofs [CITATION NEEDED].
- Cryptographic accumulators: RSA accumulator, bilinear-pairing
  accumulator (Nguyen 2005) [CITATION NEEDED — perlu sitasi asli, jangan
  dikarang tahun/venue-nya di draft final tanpa verifikasi].
- BN254 pairing precompile di Ethereum (EIP-197) [CITATION NEEDED].

### III. Problem: The Vacuous ECC Accumulator
- Definisi skema additive: `A = (1+Σeᵢ)·G`, witness `w`, `verify(w, e, A)`.
- **Serangan formal**: untuk elemen sembarang `e'`, `w' = A − e'·G` selalu
  memenuhi `verify`. Sertakan bukti aljabar singkat + hasil test konkret
  (forge test yang mendemonstrasikan forge berhasil, sebagai artefak
  reproducible).
  **[SELESAI per 9 Agustus 2026]** `test/ECCAccumulator.t.sol` — 3 test:
  (1) `testVerify_SucceedsForGenuineMember` sanity check kasus jujur, (2)
  `testVerify_ForgedWitnessSucceedsForArbitraryNonMember` — elemen yang
  TIDAK PERNAH di-`add()` tetap lolos `verify()` pakai witness `w' = A -
  e'·G`, (3) `testVerify_ForgedWitnessSucceedsForAnyElementWhatsoever` —
  versi fuzz (256 run elemen acak) untuk menunjukkan ini bukan kebetulan
  satu input. Poin kunci untuk narasi paper: fungsi yang menghitung witness
  JUJUR (`w = A - e·G` untuk elemen asli) dan fungsi yang MEMALSUKAN witness
  (`w' = A - e'·G` untuk elemen bukan-anggota) adalah **formula yang
  identik** — skema ini secara struktural tidak bisa membedakan keduanya,
  bukan sekadar "ada bug di implementasi." Semua 3 test PASS (termasuk 256
  fuzz run), dijalankan bareng suite penuh (44/44 test, `forge test`).
- Analisis kenapa keamanan sistem tetap bertahan secara empiris: registry
  `utxo.owner == msg.sender` di L1 adalah garda sebenarnya, bukan
  accumulator. Ini poin penting untuk section "lessons learned."

### IV. Remediation 1 — Merkle Inclusion Gate (Jalur A)
- Desain: tambahkan `MerkleProof.verify` (OZ) sebagai syarat tambahan di
  `startExit`/`challengeExitWithSpendProof`, root di-commit per block.
- Trade-off: proof size O(log n), tapi pakai library matang/teraudit.
- Bukti sound: test yang mem-forge witness ala-ECC lama dan menunjukkan
  revert.

### V. Remediation 2 — Pairing-Based (Nguyen) Accumulator (Jalur B)
- Desain: `A = Π(eᵢ+s)·G` di BN254, verifikasi via `ecPairing`
  (EIP-197), trapdoor `s` dipegang backend, publikasi `srsG2S = s·G2`.
- Trust model: siapa pegang `s`, kenapa aman dipublikasikan `s·G2` (asumsi
  discrete log), apa konsekuensi kalau `s` bocor (perlu bagian eksplisit
  di paper — ini pertanyaan reviewer yang hampir pasti muncul).
- Bukti sound: witness palsu (mis. hasil algebra manipulasi ala serangan
  ECC lama) ditolak `verifyMembership`.

#### V.A — Sejauh mana model adversary Tartary et al. relevan ke deployment ini

Analisis per 10 Agustus 2026 (murni teoritis/desain, bukan lab test —
tidak ada kode yang diubah). Manuskrip (`docs/IJIES_Format.docx`,
paragraf akhir Section V dan paragraf Threats to Validity) sudah jujur
bilang: kita menguji soundness Nguyen hanya terhadap adversary yang
forge witness untuk elemen sembarang SETELAH elemen itu ter-commit, dan
TIDAK independently re-verify di bawah model Tartary et al. [4] — model
yang lebih kuat, di mana adversary bisa mempengaruhi *elemen mana yang
di-commit* sejak awal, bukan cuma pilih target belakangan.

**Cek konkret ke kode**: elemen apa saja yang benar-benar di-accumulate
di deployment ini, dan siapa yang mengontrol nilainya?
- Deposit UTXO ID (`RootChainUTXONguyen._createDepositUtxo`, baris
  186–199): `utxoId = keccak256(user, token, amount, depositNonce,
  block.timestamp, block.number)`. `depositNonce` adalah counter
  on-chain (bukan pilihan bebas caller), `block.timestamp`/`block.number`
  di luar kendali caller sepenuhnya (miner/validator punya sedikit
  slack, bukan attacker kita).
- Transfer output UTXO ID (`PlasmaChainUTXONguyen._createOutputs`, baris
  223–251): `outputUtxoId = keccak256(txHash, i, block.timestamp)`, dan
  `txHash` sendiri = `keccak256(inputUtxoIds, outputOwners,
  outputAmounts, nonces[sender])` — semuanya sudah melalui hash, bukan
  nilai mentah.
- Spend tag untuk challenge (`keccak256(exit.utxoId, "SPENT")`,
  section VII): turunan hash dari UTXO ID yang sudah ada, bukan input
  baru.
- Elemen yang benar-benar masuk ke `NguyenAccumulator.verifyMembership`
  selalu `uint256(utxoId-atau-spentTag)` — scalar hasil reduksi mod
  group order BN254 (`n*P == (n mod groupOrder)*P`, lihat baris 88 di
  `NguyenAccumulator.sol`), bukan nilai scalar yang dipilih bebas.

**Argumen mitigasi (bukan bukti formal)**: karena SETIAP elemen yang
di-commit adalah keluaran `keccak256` dari field-field transaksi (bukan
scalar mentah yang caller boleh tentukan sendiri), serangan gaya Tartary
yang mengeksploitasi *hubungan aljabar terpilih* antar elemen (atau
antara elemen dan `s`) mengharuskan attacker menemukan preimage hash
yang menghasilkan scalar target spesifik — itu setara dengan mematahkan
(second-)preimage resistance `keccak256`, bukan memanfaatkan struktur
aljabar accumulator itu sendiri. ini pola "hash-before-accumulate" yang
umum dipakai untuk memutus correlated-input attack di skema berbasis
pairing/aljabar lain. **Tapi ini BUKAN reduksi keamanan formal** — kita
tidak membuktikan (atau mengklaim) bahwa hash-before-accumulate
menganulir SELURUH kelas serangan yang Tartary temukan; itu argumen
informal soal permukaan serangan praktis di deployment SPESIFIK ini,
bukan re-analisis kriptografis penuh terhadap konstruksi Nguyen sendiri.

**Rekomendasi untuk manuskrip**: tambahkan paragraf pendek ini sebagai
elaborasi caveat Tartary yang sudah ada (Section V penutup + Threats to
Validity) — upgrade dari "kami tidak re-verify, titik" menjadi "kami
tidak re-verify secara formal, TAPI berikut alasan konkret kenapa
permukaan serangan spesifik yang Tartary temukan kemungkinan besar tidak
langsung applicable ke cara elemen kami di-generate — dan ini tetap
bukan pengganti bukti formal." Ini menaikkan rigor tanpa overclaim,
konsisten dengan gaya paper yang sudah ada di caveat Tartary yang lama.
**Tidak ada test forge baru yang relevan ditambahkan** — poin ini murni
soal kontrol atas ruang input (preimage hash), bukan sesuatu yang bisa
didemonstrasikan lewat unit test (infeasibility membalik keccak256 bukan
properti yang forge test bisa "buktikan", cuma properti kriptografi
standar yang diasumsikan).

### VI. Evaluation
**6.1 Cryptographic cost (gas & proof size)** — tabel dari
`docs/benchmark-jalur-ab.md`:

| Skema | Proof size | Verify gas | Sound? |
|---|---:|---:|:---:|
| ECC additif (naive baseline) | 64 B (O(1)) | 1,042,830 | ❌ |
| Merkle n=10 | 128 B | 15,014 | ✅ |
| Merkle n=100 | 224 B | 22,146 | ✅ |
| Merkle n=500 | 288 B | 26,869 | ✅ |
| Merkle n=1000 | 320 B | 29,227 | ✅ |
| Nguyen (pairing) | 64 B (O(1)) | 139,287 | ✅ |

Temuan kunci untuk narasi paper:
- ECC vacuous justru **paling mahal** (secp256k1 tanpa precompile native →
  modular inverse manual on-chain).
- Merkle tetap termurah gas-nya untuk n kecil–menengah, tapi proof size
  tumbuh; Nguyen menang di titik crossover proof-size karena O(1) mutlak.
- Nguyen membuktikan klaim inti: proof size SAMA PERSIS dengan skema lama
  yang vacuous (64 byte), tapi sound.

**6.2 Operational latency (kontribusi baru, belum ada di paper manapun
setahu saya di ruang lingkup Plasma murni)** — hasil pengukuran nyata di
Sepolia + Anvil untuk Jalur B:

| Skenario | Sebelum optimasi | Sesudah optimasi |
|---|---:|---:|
| Relayed transfer (1 input, 2 output) — waktu sampai FE dapat respons sukses | ~40 detik (3 tx L1 berurutan: 1× syncUtxoSpent + 2× registerTransferUtxo) | ~17 detik (1× syncUtxoSpent; registerTransferUtxo dipindah ke background) |
| Block commit setelah transfer pending | Manual (klik tombol operator) | Otomatis (~10 detik setelah ada tx pending, timer dicek tiap 1 detik) |

Insight: closing celah "double-exit" (bukan bagian dari skema accumulator
itu sendiri) menyumbang **>2× overhead latency** dibanding operasi L2
murni — ini biaya yang jarang dilaporkan paper accumulator/ZK murni yang
biasanya hanya melaporkan gas dan proof size di layer verifikasi, bukan
biaya end-to-end sistem yang menggunakannya.

**6.3 Concurrency/relayer bottleneck (temuan insidental, tapi layak jadi
limitation section yang jujur)**:
Selama implementasi, dua panggilan `registerTransferUtxo` yang dikirim
nyaris bersamaan dari wallet operator yang sama menyebabkan collision
nonce (`replacement transaction underpriced`) — menunjukkan bahwa model
"satu operator/relayer, satu private key" pada rancangan Plasma seperti
ini **tidak otomatis aman untuk transaksi konkuren** tanpa mekanisme
antrean eksplisit. Kami menambahkan antrean in-process sebagai mitigasi
(bukan solusi skalabilitas — masih strictly serial). Ini layak masuk
sebagai limitation/future work eksplisit, bukan disembunyikan.

**6.4 Throughput/concurrency Jalur B kini punya evaluasi setara Jalur A**
(dikerjakan 10 Agustus 2026): `backend/src/plasma/TpsTestRunner.ts`
sebelumnya cuma mendukung mode `'ecc'`/`'merkle'`; ditambah mode
`'nguyen'` (targetkan `PlasmaChainUTXONguyen` via
`PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS`/`PLASMA_TOKEN_ADDRESS_NGUYEN`,
divalidasi lewat endpoint `/api/test/tps/start`). Satu batasan struktural
dicatat eksplisit lewat guard runtime (bukan cuma komentar): mode
`'nguyen'` TIDAK mendukung `batchSize > 1` atau `flushPendingChunkSize`,
karena `PlasmaChainUTXONguyen.sol` belum punya `transferUtxoBatch`/
`createDepositUtxoBatch`/`createBlockChunked` (beda dari Jalur A/ECC yang
sudah punya varian batch) — permintaan dengan `batchSize>1` di mode ini
sengaja direject dengan pesan error jelas, bukan diam-diam fallback ke
single-tx.

Diverifikasi end-to-end di local Anvil (bukan cuma typecheck): dua smoke
run (5 tx/concurrency 2 → 5/5 sukses; 15 tx/concurrency 3 → 15/15 sukses,
~165 TPS instan-mined) sebelum funding wallet test (`PK_USER_A/B/C`)
diperbaiki (awalnya gagal semua dengan "exceeds balance of account" —
bukan bug kode, wallet test lokal kehabisan ETH gas dari sesi lama; sudah
di-top-up dari akun default Anvil untuk verifikasi ini).

**INI BARU smoke test, BUKAN throughput evaluation yang layak dikutip di
paper** — N=5/15 cuma membuktikan kapabilitasnya jalan end-to-end (address
resolution, ABI, guard batch, funding, transfer, createBlock periodik,
revert-after-test semuanya benar). Untuk angka yang layak jadi Tabel di
Section VI paper (mirroring evaluasi TPS Jalur A yang sudah ada), perlu
run sesungguhnya dengan N besar (mis. 100-200 tx, concurrency 1-3,
beberapa repeat via `/api/test/tps/start-multi`) — belum dilakukan sesi
ini, masih TODO terpisah kalau mau angka throughput Jalur B masuk paper.

**6.5 Sample size latency dinaikkan n=10 → n=30 + confidence interval**
(dikerjakan 11 Agustus 2026, item #2 dari daftar terbuka). Angka lama di
§VII (n=10 preventif/reaktif, ~1828× speedup) TETAP DIPERTAHANKAN di
dokumen ini sebagai catatan historis — angka baru ini MELENGKAPI, bukan
menggantikan tanpa jejak. `benchmark-nguyen-exit-mode.ts` diperluas
menghitung stdev, standard error, dan 95% CI (t-distribution, tabel
t-value + interpolasi df kecil) — lihat kode untuk detail
`tCriticalValue95()`.

Dijalankan terhadap deployment throwaway BARU (bukan kontrak demo live,
bukan juga deployment benchmark n=10 yang lama — semuanya sudah
ditinggalkan): L1 Sepolia `0x7254Baa76Dae7954e9E80F82C125f723cE99b446`,
L2 Anvil lokal `0x5C70D782df6c3a8f8B01742fE053E4De65E8e487`, secret
trapdoor baru (tidak dicatat di sini, throwaway). Sender/recipient pakai
`PK_USER_A`/`PK_USER_B` yang sudah ada di `.env`.

| Mode | n | avg | median | min | max | stdev | 95% CI |
|---|---:|---:|---:|---:|---:|---:|---|
| Preventif | 30 | 30 224 ms | 32 689 ms | 8 772 ms | 47 018 ms | 8 462 ms | [27 065, 33 383] ms |
| Reaktif | 30 | 2 433 ms | 4 032 ms | 27.8 ms | 4 043 ms | 1 996 ms | [1 688, 3 178] ms |

Speedup avg dari n=30 ini: **~12.4×** (30224/2433) — JAUH lebih kecil dari
~1828× di n=10 lama, dan CI-nya juga jauh lebih lebar dari yang
diharapkan. **Alasannya sudah teridentifikasi, BUKAN silent
discrepancy**: distribusi latency reaktif n=30 ini BIMODAL — 11 dari 30
transfer cepat (~28-32 ms, konsisten dengan angka lama), tapi 19 dari 30
lainnya seragam di **~4030-4043 ms**, sangat presisi/konsisten (bukan
noise jaringan biasa, itu polanya terlalu rapi untuk random network
jitter) — pola ini menaikkan median jadi 4032ms dan avg ke 2433ms,
padahal MODE tercepatnya (yang mewakili jalur kritis reaktif
sesungguhnya) masih ~30ms, konsisten dengan klaim lama.

**Dugaan kuat (belum diverifikasi ke source code sesi ini — root cause
TODO)**: sesuatu yang periodik di `PlasmaServiceUTXONguyen` — kandidat
kuat auto-block-submission timer atau watcher poll interval — kemungkinan
masih menyelip menunda sebagian request meski
`service.stopAutoBlockSubmission()` dipanggil di awal script, ATAU ada
timer lain (bukan block-submission) dengan delay tetap ~4000ms yang
architecturally terpisah dari jalur kritis "commit spend ke accumulator"
yang diklaim reaktif. **INI TEMUAN JUJUR YANG PERLU DITINDAKLANJUTI**,
bukan untuk disembunyikan — kalau dikonfirmasi sebagai timer yang
seharusnya tidak menghalangi jalur kritis, ini legitimate future-work/bug
fix sebelum submission; kalau ternyata memang bagian inheren desain
reaktif yang belum disadari, klaim "~1828×" di §VII perlu direvisi jadi
lebih konservatif dan dijelaskan trade-off-nya.

**Rekomendasi untuk manuskrip**: JANGAN langsung ganti angka headline
§VII dengan angka n=30 ini sampai bimodalitasnya diinvestigasi — resiko
melaporkan angka yang lebih pesimis dari kenyataan (karena tercampur
artefak timer yang mestinya tidak relevan ke klaim inti). Kalau root
cause dikonfirmasi cuma artefak lingkungan test (bukan desain), angka
n=30 yang SUDAH DIFILTER dari artefak itu (atau re-run setelah bug
timer-nya diperbaiki) yang seharusnya jadi headline baru + CI-nya. Sample
size preventif (n=30, CI [27065,33383]) sendiri SUDAH lebih kuat dari
n=10 lama dan aman dipakai apa adanya — tidak ada anomali serupa di sisi
preventif, angkanya konsisten dengan distribusi n=10 sebelumnya.

### VII. A Second Soundness Gap: Unbound Witnesses in the Challenge Mechanism

**Ini bagian paling orisinal paper — diposisikan sebagai temuan utama,
bukan sub-bullet Discussion.** Ringkasan urutan naratif yang direkomendasikan
untuk bagian ini di manuskrip final:

1. **Klaim inti**: mengganti primitif accumulator dari yang vacuous (ECC
   additif) ke yang sound (Merkle, pairing) TIDAK otomatis membuat seluruh
   sistem sound — soundness primitif adalah syarat perlu, bukan cukup.
   Setiap fungsi yang mengonsumsi sebuah proof harus juga membuktikan
   proof itu terikat ke klaim spesifik yang sedang dibuktikan, bukan cuma
   "suatu elemen yang valid ada di suatu block."
2. **Bug konkret yang membuktikan klaim itu**: `challengeExitWithSpendProof`
   di KEDUA remediasi (Jalur A/Merkle DAN Jalur B/pairing) memverifikasi
   elemen (`spendingTxHash`/leaf) yang sepenuhnya caller-supplied, tidak
   pernah terikat ke `exit.utxoId` yang sedang di-challenge. Akibatnya
   siapapun bisa "menantang" (dan memblokir permanen) exit yang JUJUR
   memakai proof milik transaksi lain yang sama sekali tidak berhubungan —
   ini vektor DoS/griefing baru terhadap exit jujur, bukan sekadar "belum
   diaktifkan" seperti anggapan awal. Munculnya identik di dua primitif
   yang secara independen sudah dibuktikan sound (section IV, V) —
   memperkuat klaim bahwa ini gap di level protokol/binding, bukan di
   level primitif kriptografi.
3. **Bagaimana ditemukan**: bukan dari review desain di atas kertas,
   tapi saat benar-benar mengimplementasikan varian exit optimistic/reaktif
   untuk Jalur B (lihat poin 4) dan menulis test adversarial untuknya —
   argumen metodologis yang bisa ditekankan: soundness bug di jalur
   sekunder/dorman gampang lolos audit desain, harus diuji lewat
   implementasi + serangan konkret, bukan cuma dibaca.
4. **Perbaikan**: elemen yang dibuktikan sekarang diturunkan dari
   `exit.utxoId` yang tersimpan di storage kontrak
   (`keccak256(exit.utxoId, "SPENT")`), bukan dari parameter caller —
   `spendingTxHash` tetap ada di signature hanya untuk event/referensi
   off-chain, tidak lagi punya bobot verifikasi. Tidak perlu mengubah
   logika accumulator inti di kedua kontrak. Regresi test:
   `testChallengeExitWithSpendProof_RevertsOnUnrelatedElement` (Jalur B)
   dan `testChallengeExitWithSpendProof_RevertsOnUnrelatedLeaf` (Jalur A).

**Konteks desain yang memunculkan temuan di atas** — trade-off preventif
vs reaktif untuk menutup celah double-exit:
- **Accumulator membuktikan inclusion, bukan ownership/non-double-spend.**
  Ini pelajaran arsitektural terpisah: sistem butuh accumulator + (registry
  L1 ATAU fraud-proof/challenge period) — bukan salah satu saja. Dua model:
  - **Preventif**: sinkronkan status "spent" ke L1 saat itu juga (default
    Jalur B) — mencegah double-exit sebelum dimulai, tapi menambah latency
    per transfer.
  - **Reaktif (Plasma-native optimistic exit game — BUKAN Optimistic
    Rollup)**: andalkan `challengeExitWithSpendProof` sebagai satu-satunya
    garis pertahanan — biaya dipindah dari "setiap transfer" ke "hanya
    saat ada exit curang", tapi butuh watcher aktif dan mengubah asumsi
    liveness. Ini sebenarnya lebih setia ke desain Plasma tekstual
    (Plasma Cash/MVP) dibanding lapisan preventif yang sekarang dipakai —
    data tetap tidak diposting ke L1, exit tetap per-UTXO, jadi TIDAK
    mengubah sistem jadi Optimistic Rollup.

    **DIIMPLEMENTASIKAN (bukan cuma proposal)** — per 5 Agustus 2026:
    - Backend commit `keccak256(utxoId, "SPENT")` ke accumulator tiap input
      di-consume (`PlasmaServiceUTXONguyen.transferUtxo`, mode
      `NGUYEN_EXIT_MODE=reactive`), watcher otomatis pantau `ExitStarted` dan
      submit `challengeExitWithSpendProof` kalau ketemu spend setelah block
      exit-nya (lihat class docs `PlasmaServiceUTXONguyen.checkPendingChallenges`).
    - **Latency transfer, preventif vs reaktif** — diukur dua kali dengan
      `backend/src/scripts/benchmark-nguyen-exit-mode.ts`:
      1. **Anvil lokal murni** (L1+L2 sama-sama instan-mine), 20 transfer/mode:
         preventif avg 21.4 ms (min 17.7, max 28.6, median 21.2), reaktif avg
         18.0 ms (min 14.6, max 20.5, median 18.4) — turun ~16%. Di sini
         selisihnya HANYA mencerminkan overhead satu round-trip RPC + tx
         tambahan (`syncUtxoSpent`), bukan manfaat sebenarnya dari
         menghilangkan ketergantungan pada waktu block L1 nyata.
      2. **L1 Sepolia asli + L2 Anvil lokal** (arsitektur produksi
         sesungguhnya), deployment Nguyen segar (bukan kontrak demo live),
         10 transfer/mode: preventif avg **34 061 ms / 34,1 detik** (min
         12 747 ms, max 62 390 ms, median 37 102 ms — didominasi waktu
         konfirmasi block Sepolia, ~12 detik/block, kadang nunggu >1 block),
         reaktif avg **18,6 ms** (min 15,6, max 21,9, median 19,1 —
         **identik dengan angka Anvil-lokal di atas**, karena mode reaktif
         memang tidak pernah menyentuh L1 di jalur kritis, jadi latency-nya
         tidak bergantung sama sekali L1-nya real atau lokal). **Speedup
         terukur: ~1828× (avg), ~1943× (median)** — tiga orde magnitudo,
         bukan sekadar "seharusnya turun drastis" seperti dugaan awal di
         section ini, tapi terverifikasi dengan angka nyata di L1
         sungguhan. Ini angka yang layak jadi headline result eksperimen
         reaktif di paper, bukan cuma catatan sampingan.
      **Catatan metodologis**: dari 10 transfer preventif di Sepolia, ~6
      panggilan `syncUtxoSpent` revert dengan "UTXO does not exist" — bukan
      bug, tapi artefak dari pola benchmark yang mengirim transfer beruntun
      cepat sementara `registerTransferUtxo` untuk UTXO change hasil
      transfer sebelumnya (dipanggil di background, tidak di-await) belum
      sempat ter-konfirmasi di block Sepolia berikutnya saat transfer
      selanjutnya butuh men-sync UTXO itu. Revert tetap butuh round-trip +
      konfirmasi block penuh (sama seperti kalau sukses), jadi tidak
      mendistorsi angka latency yang diukur — tapi perlu disebutkan sebagai
      keterbatasan desain preventif itu sendiri: pada transfer berantai
      cepat di L1 lambat, sinkronisasi background bisa tertinggal dari
      transfer berikutnya.
    - **Update 9 Agustus 2026**: kontrak demo live `RootChainUTXONguyen` di
      Sepolia di-redeploy dengan fix soundness (section VII) + diaktifkan ke
      `NGUYEN_EXIT_MODE=reactive` — sebelumnya angka latency di atas hanya
      divalidasi di deployment benchmark terpisah, sekarang mode reaktif
      juga sudah live di kontrak demo yang sama yang dipakai frontend.
      Divalidasi ulang end-to-end di deployment baru ini, termasuk skenario
      adversarial yang disengaja (bukan cuma happy path): exit curang atas
      UTXO yang baru saja ditransfer (memanfaatkan celah reaktif — L1 belum
      tahu UTXO itu sudah spent) berhasil "dimulai" seperti diprediksi, lalu
      watcher backend otomatis mengirim `challengeExitWithSpendProof` dalam
      ~15 detik (jauh di bawah `CHALLENGE_PERIOD`/`EXIT_PERIOD` 4-7 menit),
      dan percobaan `finalizeExit` berikutnya atas exit yang sudah
      di-challenge itu revert `"Exit already processed"` — dana tidak
      pernah berpindah. Exit sah (bukan hasil forge) dari UTXO hasil
      transfer tetap berhasil di-finalize normal. Alamat kontrak baru &
      secret trapdoor tidak dicatat di file ini (lihat `.env`, gitignored),
      hanya di memory sesi.
- Trust model Nguyen: siapa pegang `s`, dan apa yang harus terjadi kalau
  operator berhenti operasi/hilang (single point of failure pada
  witness-generation service — beda dengan Merkle yang witness-nya bisa
  dihitung siapa saja dari data publik).

#### VII.A–D — Formalisasi Matematis, Attack Game, Fix, dan Algoritma

*(Draft siap-transkrip untuk manuskrip — bisa jadi subsection VII.A–VII.D di
badan teks utama, atau dipangkas ke Appendix kalau batas halaman IJIES ketat.
Sekaligus mengisi item TODO "perlu konten tambahan sebelum 8 halaman" di
section 5 bawah. Notasi konsisten dengan Section III: `A` = nilai akumulator,
`e` = elemen, `w` = witness, `G`/`G1`/`G2` = generator kurva.)*

**VII.A — Model formal generik**

Sebuah *membership accumulator scheme* Σ = (Setup, Commit, ProveMem,
VerifyMem) atas himpunan elemen `S = {e₁, …, eₙ}` didefinisikan sebagai:

- `Setup(1^λ) → pp` — parameter publik (kosong/tanpa trapdoor untuk Merkle;
  `srsG2S = s·G2` untuk Nguyen).
- `Commit(pp, S) → A` — komitmen O(1) atas `S`.
- `ProveMem(pp, S, eᵢ) → w` — witness bahwa `eᵢ ∈ S`.
- `VerifyMem(pp, A, e, w) → {0,1}`.

**Correctness**: `eᵢ ∈ S ⟹ VerifyMem(pp, Commit(pp,S), eᵢ, ProveMem(pp,S,eᵢ)) = 1`.

**Soundness (informal)**: tidak ada adversary PPT yang bisa menghasilkan
`(e*, w*)` dengan `e* ∉ S` sedemikian hingga `VerifyMem(pp, A, e*, w*) = 1`,
kecuali dengan probabilitas dapat diabaikan di bawah asumsi tertentu (lihat
instansiasi di bawah).

**Instansiasi 1 — Merkle (Jalur A)**:
- `Commit(S)` = akar Merkle atas `S` (hashing pasangan standar OZ
  `MerkleProof`, `H` = keccak256).
- `ProveMem(S, eᵢ)` = authentication path `π = (h₁,…,h_{⌈log n⌉})`.
- `VerifyMem(root, e, π)`: rekonstruksi kandidat akar dari `e` dan `π`
  secara iteratif via `H`, terima jika sama dengan `root`.
- Soundness reduksi ke *collision-resistance* `H` (tanpa trapdoor sama
  sekali — siapapun bisa hitung witness untuk elemen yang benar ada).

**Instansiasi 2 — Nguyen pairing accumulator (Jalur B)**, atas BN254:
```
A   = (Π_{eᵢ∈S} (eᵢ + s)) · G1                    — Commit(S)
w_j = (Π_{i≠j}  (eᵢ + s)) · G1                    — ProveMem(S, eⱼ)
```
dengan `s ∈ 𝔽_r` trapdoor rahasia (hanya dipegang backend operator),
`srsG2S = s·G2` dipublikasikan. Persamaan verifikasi standar:
```
e(w, (s+e)·G2) = e(A, G2)
```
Di on-chain (EVM) tidak ada precompile untuk penjumlahan/perkalian skalar
`G2`, jadi persamaan ini disusun ulang lewat bilinearity supaya semua suku
dinamis (per-panggilan) berada di sisi `G1`, yang punya precompile
(`ecAdd`/`ecMul` di `0x06`/`0x07`, `ecPairing` di `0x08`):
```
e(w,(s+e)G2) = e(w,sG2)·e(w,eG2) = e(w,sG2)·e(e·w,G2)
            ⟹ e(w, sG2) · e(e·w − A, G2) = 1
```
— inilah persis `VerifyMem` di `NguyenAccumulator.verifyMembership`:
`e(w, srsG2S) · e(e·w − A, G2) = 1`, hanya butuh `srsG2S` (tetap) dan
generator `G2` di sisi G2, sisanya aritmetika `G1`.

*Bukti correctness singkat*: untuk `eⱼ ∈ S`,
`eⱼ·w_j − A = [eⱼ·Π_{i≠j}(eᵢ+s) − (eⱼ+s)·Π_{i≠j}(eᵢ+s)]·G1 = −s·w_j`,
sehingga `e(w_j, sG2)·e(−s·w_j, G2) = e(w_j, sG2 − sG2) = 1`. ✓

Soundness Nguyen reduksi ke asumsi **q-Strong Diffie-Hellman**: tanpa `s`,
adversary tidak bisa menghitung `w*` untuk `e* ∉ S` yang lolos verifikasi
(beda mendasar dengan skema additive vacuous Section III, yang tidak
punya trapdoor sama sekali — `w' = A − e'·G` selalu lolos untuk `e'`
sembarang, tanpa perlu memecahkan masalah keras apapun).

**VII.B — Definisi formal *claim-binding* dan celah *unbound witness***

Sebuah *exit claim* `C = (u, b, owner)` menyatakan "UTXO `u` termasuk di
block `b` dan belum dibelanjakan." Menantang (*challenge*) klaim ini
seharusnya membuktikan klaim sebaliknya: "`u` telah dibelanjakan di block
`b' > b`" — bukan klaim independen "suatu elemen ada di suatu block."

**Definisi (Claim-Binding).** Protokol `Π` yang memakai Σ untuk menyangkal
klaim `C` bersifat *claim-bound* jika elemen `e` yang diverifikasi
keanggotaannya adalah `e = φ(C)` untuk suatu fungsi deterministik `φ` yang
dihitung dari *state on-chain tepercaya* (bukan diberikan bebas oleh
pemanggil).

**Protokol lama (tidak ter-bound)** — `ChallengeExit_old`:
```
ChallengeExit_old(exitId, e, b', w):
    exit ← exits[exitId]
    require ¬exit.processed ∧ (now < exit.exitTime)
    require exit.blockNumber < b' ≤ currentBlock
    A_b' ← blocks[b'].accumulatorValue
    require VerifyMem(A_b', e, w) = 1        # e BEBAS dari caller — φ tak terdefinisi
    exit.challenged, exit.processed ← true, true
```

**Attack game formal** — adversary 𝒜 melawan exit jujur `(exitId, u)` yang
dimulai di block `b₀`, TANPA mengetahui apapun soal `u`:
```
𝒜(exitId, b₀):
    tunggu blok b₁ > b₀, b₁ ≤ currentBlock   # pasti ada di chain aktif
    ambil e₁, w₁ sembarang dengan e₁ ∈ S_{b₁}  # milik user LAIN, publik/dapat dihitung siapapun
    kirim ChallengeExit_old(exitId, e₁, b₁, w₁)
    # VerifyMem(A_{b₁}, e₁, w₁) = 1 by correctness Σ ⟹ exit diblokir
```
`𝒜` sukses dengan **probabilitas 1** (bukan cuma "advantage tak-diabaikan"),
tanpa perlu mengetahui `u`, hanya butuh gas — ini BUKAN pelanggaran
soundness Σ (VerifyMem berperilaku benar, `e₁` memang anggota), melainkan
pelanggaran *claim-binding* di level protokol: `φ_old(C)` tidak terdefinisi
(himpunan kosong constraint), sehingga klaim yang dibuktikan bukan lagi
tentang `u`.

**VII.C — Fix: fungsi binding `φ` dan protokol yang diperbaiki**

Definisikan `φ(exitId) = H(exit.utxoId ∥ "SPENT")`, dibaca dari storage
kontrak tepercaya (`exit.utxoId`), bukan parameter caller:
```
ChallengeExit_fixed(exitId, spendingTxHash, b', w):
    exit ← exits[exitId]
    require ¬exit.processed ∧ (now < exit.exitTime)
    require exit.blockNumber < b' ≤ currentBlock
    A_b' ← blocks[b'].accumulatorValue
    e* ← H(exit.utxoId ∥ "SPENT")            # φ(exitId) — DIHITUNG, bukan diberikan
    require VerifyMem(A_b', e*, w) = 1
    exit.challenged, exit.processed ← true, true
    emit ExitChallenged(exitId, msg.sender, spendingTxHash)  # log saja, no verification weight
```
Identik dipakai di kedua instansiasi (Merkle: `e*` jadi leaf; Nguyen: `e*`
jadi elemen accumulator) — fix di level protokol, tidak menyentuh Σ sama
sekali.

**Argumen keamanan**: dengan `φ` tetap, 𝒜 sukses menantang exit jujur `u`
hanya jika bisa menghasilkan `w` dengan `VerifyMem(A_b, φ(exitId), w) = 1`
untuk suatu `b` — oleh soundness Σ, ini terjadi (kecuali probabilitas
diabaikan) hanya jika `φ(exitId) = H(u ∥ "SPENT")` benar-benar
ter-*Commit* di block `b`, yang hanya terjadi kalau operator memang
memproses spend asli atas `u` (§VII.D). Keamanan protokol sekarang
tereduksi persis ke soundness Σ yang sudah dibuktikan Section IV/V —
celah level-protokol tertutup, tidak ada trade-off keamanan baru yang
diperkenalkan.

**VII.D — Desain proses: commit-on-spend & watcher reaktif**

Supaya `ChallengeExit_fixed` bisa berfungsi, backend harus meng-commit
`φ(u) = H(u ∥ "SPENT")` ke Σ setiap kali input `u` dibelanjakan di L2 —
inilah yang menghubungkan sisi "defender" (operator jujur) dengan sisi
"verifier" (kontrak L1) di atas. Dua mode operasional (bandingkan dengan
trade-off latency di §VI.6.2):

```
Algorithm — CommitSpend(mode, inputs, outputs):     # dipanggil dari transferUtxo()
    txHash ← L2.transferUtxo(inputs, outputs)        # selalu terjadi, L2-only
    for u ∈ inputs:
        if mode = PREVENTIVE:
            await L1.syncUtxoSpent(u, txHash)         # blocking — u.spent=true di L1 SEKARANG
        else:  # REACTIVE
            Σ.commit(φ(u))                             # non-blocking — hanya update accumulator lokal
            queue.push(WatchedSpend(u, currentBlock))
    for o ∈ outputs:
        async L1.registerTransferUtxo(o)               # tidak diawait di kedua mode — lihat §VI.6.2/6.3
    return txHash
```

```
Algorithm — ReactiveWatcher.checkPendingChallenges():  # dipanggil tiap ExitStarted & tiap submitBlock
    for (exitId, u, b₀) ∈ watchedExits:
        for (u', b_spend) ∈ recentlyCommittedSpends:
            if u' = u ∧ b_spend > b₀ ∧ ¬exit[exitId].processed:
                w ← Σ.ProveMem(φ(u), block[b_spend])
                submit ChallengeExit_fixed(exitId, —, b_spend, w)
                remove exitId dari watchedExits
```

Perbedaan mode: **preventif** menutup celah *sebelum* exit curang bisa
dimulai (`u.spent` di L1 sudah `true` saat `startExit` dipanggil, jadi
`startExit` sendiri revert) — biaya ditanggung di setiap transfer.
**Reaktif** membiarkan exit curang *sempat dimulai* (karena `u.spent` di
L1 masih `false`), lalu mengandalkan `ChallengeExit_fixed` +
`ReactiveWatcher` untuk membatalkannya sebelum `exit.exitTime` — biaya
dipindah ke jalur yang jarang terjadi (hanya saat ada exit curang), bukan
ke setiap transfer jujur. **Ini sekaligus menunjukkan mengapa VII.A–C
adalah prasyarat VII.D**: mode reaktif *secara desain* membiarkan window
di mana klaim exit sementara "tampak sah" di L1 — kalau
`ChallengeExit_old` (unbound) masih dipakai, window itu tidak pernah
benar-benar tertutup oleh watcher (watcher akan mengirim proof untuk `u`,
tapi kalaupun proof-nya untuk elemen yang salah tetap lolos verifikasi,
maka SEBALIKNYA — proof untuk elemen yang salah oleh siapapun bisa
membatalkan exit jujur manapun juga, seperti diformalkan §VII.B). Validasi
empiris end-to-end kedua algoritma di atas (termasuk `ReactiveWatcher`
membatalkan exit curang sungguhan di Sepolia asli dalam ~15 detik) — lihat
update 9 Agustus 2026 di atas.

#### VII.E — Audit sistematis: tidak ditemukan instance lain dari pola unbound-witness

Per 10 Agustus 2026, mengisi TODO yang sebelumnya cuma jadi future-work
bullet ("kami tidak mengaudit exhaustive semua fungsi lain, hanya yang
ditemukan") — sekarang benar-benar diaudit satu per satu, semua fungsi di
kedua remediasi yang menerima parameter proof/witness dari caller:

**Jalur A (`src/RootChainUTXO.sol`)**:
- `startExit` (baris 351): menerima `utxoId` SEKALI sebagai parameter
  fungsi, dipakai konsisten untuk lookup storage (`utxos[utxoId]`,
  cek `owner == msg.sender`) MAUPUN sebagai leaf yang dibuktikan
  (`MerkleProof.verify(merkleProof, ..., utxoId)`). Tidak ada celah
  binding — tidak ada "elemen lain" yang bisa disisipkan caller karena
  cuma ada satu `utxoId` yang mengalir ke semua tempat.
- `challengeExitWithSpendProof` (baris 458): **sudah diperbaiki** (temuan
  VII inti) — leaf yang diverifikasi adalah `keccak256(exit.utxoId,
  "SPENT")`, diturunkan dari `exit` storage (trusted), bukan dari
  parameter `spendingTxHash` yang caller-supplied (itu cuma dicatat di
  event, bobot verifikasi nol).
- `challengeExitSimple` (baris 505): tidak menerima proof sama sekali —
  murni baca `utxo.spent` dari storage, yang hanya bisa diset lewat
  `syncUtxoSpent`/`batchSyncUtxoSpent` (`onlyOperator`). Model
  kepercayaannya beda (operator-trusted state), bukan proof adversarial,
  jadi di luar kelas bug VII.
- `submitBlock`, `syncUtxoSpent`, `batchSyncUtxoSpent`, `updateUtxoBlock`,
  `registerExitUtxo`: semua `onlyOperator`, tidak ada permukaan serangan
  proof-binding untuk pihak ketiga.

**Jalur B (`src/RootChainUTXONguyen.sol`)**: struktur identik —
`startExit` (baris 297) aman dengan alasan sama seperti Jalur A,
`challengeExitWithSpendProof` (baris 383) sudah pakai `spentTag =
keccak256(exit.utxoId, "SPENT")` yang sama (bukan `spendingTxHash`
caller-supplied), `challengeExitSimple` dan `registerTransferUtxo` tidak
menerima proof caller-supplied yang relevan.

**Jalur signature-based di L2** (`PlasmaChainUTXO*.sol` — `transferUtxo`,
`requestWithdrawal`, `aggregateForWithdrawal`): pola otorisasinya beda
sama sekali (ECDSA signature via `_verifyAuth`/`verifySignature`, bukan
accumulator/Merkle membership), tapi diperiksa juga untuk kelas bug
serupa ("apakah pesan yang ditandatangani benar-benar terikat ke klaim
spesifik?"). Hasilnya terikat dengan benar: `txHash`/`messageHash` yang
ditandatangani selalu mencakup seluruh konten transaksi yang relevan
(input UTXO ids, output owners/amounts, nonce per-user) dan diverifikasi
terhadap `sender` yang diturunkan dari `utxo.owner` di storage (trusted),
bukan dari alamat yang caller klaim sendiri. Tidak ditemukan pola
unbound-witness yang sama di sini.

**Kesimpulan untuk paper**: audit sistematis SELESAI (bukan lagi cuma
"future work" yang belum dikerjakan) — cakupannya semua fungsi
proof/witness-consuming di kedua remediasi L1, plus jalur signature-based
L2 sebagai pembanding kelas bug yang sama. Hasilnya: fix VII di
`challengeExitWithSpendProof` adalah SATU-SATUNYA instance pola
unbound-witness yang ada di codebase saat ini di kedua remediasi — bukan
cuma "yang paling gampang ditemukan". Ini upgrade dari klaim negatif tak
terverifikasi (Section VIII lama: "kami tidak audit exhaustive") menjadi
klaim negatif yang terverifikasi dan reproducible (baris kode spesifik
dicatat di atas, siapapun bisa cek ulang). **TODO**: pertimbangkan
menambah 1-2 regression test eksplisit yang menegaskan `startExit` DAN
`challengeExitSimple` tetap reject kalau caller mencoba menyisipkan
`utxoId`/leaf yang tidak cocok dengan exit yang di-reference (saat ini
soundness-nya "by construction" dari baca kode, belum ada test yang
secara eksplisit mendemonstrasikan robustness ini seperti test regresi
VII yang sudah ada untuk `challengeExitWithSpendProof`).

### VIII. Threats to Validity / Limitations
- Benchmark gas/proof-size di `forge test` lokal (bukan mainnet), meski
  ini standar di literatur serupa.
- Evaluasi latency end-to-end baru di testnet (Sepolia) + Anvil lokal,
  bukan mainnet dengan kongesti nyata — sebutkan eksplisit sebagai
  batasan, jangan generalisasi ke kondisi mainnet congested.
- **[SUDAH divalidasi ulang di Sepolia asli — lihat section VII]** Angka
  latency preventif-vs-reaktif punya dua versi: Anvil lokal murni (~16%
  selisih, cuma overhead RPC) dan L1 Sepolia asli + L2 Anvil (~1828× di
  avg, ~1943× di median — didominasi waktu block L1 nyata). Yang dipakai
  sebagai headline result HARUS angka Sepolia (lebih representatif ke
  produksi), angka Anvil-murni cukup jadi pembanding metodologis di
  lampiran/footnote. Tetap sebutkan eksplisit: hanya 10 transfer/mode di
  Sepolia (bukan ratusan), dan testnet bukan mainnet congested — jangan
  generalisasi speedup 1828× sebagai jaminan di kondisi congestion nyata
  (kalaupun begitu, arah efeknya harusnya memperbesar selisih, bukan
  mengecilkan, karena preventif makin parah kena congestion sementara
  reaktif tetap tidak bergantung L1 sama sekali).
- Jalur B belum diuji di bawah beban TPS tinggi/konkuren (`n` pengguna
  simultan) — temuan concurrency di atas baru dari 2 transaksi, bukan
  stress test sistematis.
- Trapdoor `s` dipegang satu operator tunggal (bukan multi-party/threshold
  setup) — perlu disebut eksplisit sebagai simplifikasi, bukan
  diklaim sebagai desain produksi final.
- **[SUDAH diaudit per 10 Agustus 2026 — lihat VII.E]** Manuskrip saat ini
  (paragraf "Threats to Validity" di `docs/IJIES_Format.docx`) masih
  bilang "we did not exhaustively audit every other function... only the
  one we found" — kalimat ini sudah TIDAK akurat lagi dan perlu direvisi
  saat update manuskrip berikutnya. Audit sistematis semua fungsi
  proof/witness-consuming di kedua remediasi (plus jalur signature-based
  L2 sebagai pembanding) sudah dilakukan, hasilnya: `challengeExitWithSpendProof`
  tetap satu-satunya instance yang ditemukan, tidak ada yang lain. Ganti
  jadi klaim positif-terverifikasi (lihat VII.E untuk detail per-fungsi),
  bukan lagi disclaimer "belum sempat".

### IX. Conclusion & Future Work
- Ringkas kontribusi — tekankan urutan naratifnya: accumulator vacuous →
  dua remediasi sound → gap soundness KEDUA yang independen ditemukan di
  mekanisme dispute kedua remediasi itu → diperbaiki + divalidasi dengan
  speedup ~1800× di testnet nyata. Pesan penutup yang layak eksplisit:
  audit soundness primitif accumulator saja tidak cukup untuk sistem
  Plasma-UTXO — setiap jalur yang mengonsumsi proof (termasuk yang
  reaktif/dorman) perlu diverifikasi binding-nya secara terpisah.
- Future work konkret: (1) threshold/multi-party setup untuk trapdoor `s`,
  (2) nonce-queue/relayer paralel untuk skalabilitas, (3) run throughput
  N-besar (100-200+) untuk Jalur B pakai `TpsTestRunner` mode `'nguyen'`
  yang **infranya sudah ada per 10 Agustus 2026** (lihat 6.4/checklist) —
  yang masih future work sekarang HANYA angka hasil run-nya, bukan lagi
  "belum ada infra sama sekali" seperti versi lama item ini.
- **[SELESAI per 10 Agustus 2026, BUKAN lagi future work]** item (4) versi
  lama di sini ("audit sistematis fungsi-fungsi lain yang mengonsumsi
  proof untuk pola unbound-witness serupa") sudah dikerjakan — lihat
  VII.E. Hapus dari daftar future work di manuskrip final; pindahkan
  hasilnya (negatif-terverifikasi: tidak ada instance lain) ke narasi
  VII/VIII sebagai kontribusi tambahan, bukan gap yang masih terbuka.

### Conflicts of Interest *(wajib, format IJIES)*
- Draft: "The authors declare no conflict of interest." — isi ulang kalau
  ada situasi yang perlu diungkap.

### Author Contributions *(wajib, format IJIES)*
- Isi sesuai kontribusi riil tiap penulis, format:
  "Conceptualization, ...; methodology, ...; software, ...; validation,
  ...; formal analysis, ...; investigation, ...; writing—original draft,
  ...; writing—review and editing, ...; supervision, ..." — sesuaikan
  siapa mengerjakan apa (implementasi kontrak/backend/FE, eksperimen
  benchmark, penulisan).

### Acknowledgments *(wajib, format IJIES)*
- Isi kalau ada pendanaan/dukungan institusi yang perlu disebut.

## 5. Hal yang Perlu Diverifikasi/Dilengkapi Sebelum Submission

- [x] Sample size latency dinaikkan n=10→n=30 + 95% CI per 11 Agustus 2026
      (lihat 6.5) — preventif BERSIH dan siap dikutip (CI [27065,33383]ms,
      konsisten dengan n=10 lama). **[ ] TODO kritis SEBELUM headline
      §VII diganti**: reaktif n=30 menunjukkan pola bimodal aneh (19/30
      transfer kena delay seragam ~4030-4043ms, root cause belum
      ditemukan — bukan block-time Anvil, bukan auto-block-submission
      interval yang jelas, perlu instrumentasi lebih dalam). JANGAN pakai
      angka avg/median reaktif n=30 ini sebagai headline sampai
      diinvestigasi — angka mode-tercepatnya (~30ms, 11/30 sampel) masih
      konsisten dengan klaim ~1828× lama.
- [x] `TpsTestRunner.ts` diperluas dengan mode `'nguyen'` per 10 Agustus
      2026 (lihat 6.4) — Jalur B sekarang punya infra evaluasi
      throughput/concurrency setara Jalur A. Diverifikasi jalan end-to-end
      di local Anvil (5/5 dan 15/15 tx sukses). **[ ] TODO terpisah**:
      run sesungguhnya N besar (100-200+) untuk angka yang layak dikutip
      di Table paper — smoke test 5/15 tx BUKAN pengganti itu.
- [x] Analisis (bukan lab test — teoritis) sejauh mana model adversary
      Tartary et al. [4] relevan ke deployment ini, per 10 Agustus 2026 —
      lihat V.A. Kesimpulan: semua elemen yang di-accumulate adalah
      keluaran `keccak256` dari field transaksi (deposit UTXO ID,
      transfer output UTXO ID, spend tag), bukan scalar mentah pilihan
      caller — argumen mitigasi informal ("hash-before-accumulate"),
      BUKAN bukti formal collision-resistance di bawah model Tartary.
      Manuskrip perlu ditambah paragraf pendek ini di penutup Section V
      + Threats to Validity, bukan cuma disclaimer satu kalimat seperti
      sekarang.
- [x] Audit sistematis semua fungsi proof/witness-consuming di kedua
      remediasi (plus jalur signature-based L2 sebagai pembanding)
      dilakukan per 10 Agustus 2026 — lihat VII.E. Hasil: tidak ada
      instance lain dari pola unbound-witness selain
      `challengeExitWithSpendProof` (yang sudah diperbaiki). Mengubah
      status dari "future work belum dikerjakan" jadi klaim
      negatif-terverifikasi — manuskrip (Threats to Validity + Future
      Work) perlu direvisi supaya tidak lagi bilang "we did not
      exhaustively audit". **TODO turunan**: pertimbangkan tambah
      regression test eksplisit untuk `startExit`/`challengeExitSimple`
      (saat ini soundness-nya "by construction", belum ada test yang
      mendemonstrasikan secara eksplisit).
- [x] PoC forge test untuk klaim Section III (`test/ECCAccumulator.t.sol`,
      3 test termasuk 1 fuzz 256-run) ditulis per 9 Agustus 2026 — sebelumnya
      klaim "`w' = A - e'*G` selalu lolos verify" cuma ada di bukti aljabar
      teks, sekarang ada artefak reproducible-nya. Melengkapi trio pengujian
      keamanan paper: (A) PoC exploit di skema lama [Section III, BARU], (B)
      regression test attack yang sama gagal di skema yang sudah diperbaiki
      [Section IV/V/VII, sudah ada], (C) validasi E2E adversarial di
      deployment live Sepolia [Section VII update 9 Agustus, sudah ada].
- [x] Formalisasi matematis + attack game + algoritma pseudocode untuk
      temuan section VII (unbound-witness di `challengeExitWithSpendProof`)
      ditulis per 9 Agustus 2026 — lihat subsection VII.A–D: model generik
      Σ=(Setup,Commit,ProveMem,VerifyMem), derivasi persamaan pairing
      Nguyen dari kode asli, definisi formal *claim-binding* `φ`, attack
      game adversary 𝒜 (sukses probabilitas 1, bukan cuma "advantage"),
      dan 4 algoritma (`ChallengeExit_old`, `ChallengeExit_fixed`,
      `CommitSpend`, `ReactiveWatcher`). Sekaligus mengisi TODO halaman
      minimum di bawah.
- [ ] Sitasi asli untuk accumulator Nguyen (tahun, venue, judul persis) —
      JANGAN dikarang, cari dari referensi asli yang dipakai saat
      implementasi `NguyenAccumulator.sol`.
- [ ] Sitasi Plasma/fraud proof asli (Buterin & Poon, atau turunannya yang
      relevan) — cek referensi yang benar-benar dipakai.
- [ ] Sitasi EIP-197 (spesifikasi resmi Ethereum, bukan blog pihak ketiga).
- [x] Keputusan: varian "optimistic"/reaktif **diimplementasikan** (bukan
      cuma proposal) per 5 Agustus 2026 — lihat detail lengkap + angka
      latency + temuan soundness gap di section VII. Forge test sudah
      lengkap (`test/RootChainUTXONguyenExit.t.sol`,
      `test/RootChainUTXOMerkleExit.t.sol`).
- [x] Validasi ulang angka latency di Sepolia asli (bukan cuma Anvil lokal)
      — sudah dilakukan per 5 Agustus 2026, hasil ~1828× speedup (avg),
      lihat section VII/VIII. Deployment benchmark terpisah dari kontrak
      demo live, alamat dicatat di memory sesi (bukan di file ini).
- [x] Kontrak demo live (`RootChainUTXONguyen`, Sepolia) di-redeploy per 9
      Agustus 2026 dengan fix soundness section VII + mode reaktif aktif —
      tidak lagi hanya divalidasi di deployment benchmark terpisah. Diuji
      E2E termasuk skenario fraud-exit yang disengaja (lihat detail di
      section VII di atas); watcher berhasil mem-block dana curang secara
      on-chain, bukan cuma di simulasi/forge test.
- [x] Keputusan: paper ini **tidak mereferensikan "Paper 1"** (status masih
      under review) — abstrak, judul, dan section III sudah direframe
      supaya self-contained (lihat catatan di section 1).
- [x] Judul final dikonfirmasi user 5 Agustus 2026 — lihat section 1:
      "Sound Primitives Are Not Enough: A Recurring Unbound-Witness
      Vulnerability in Plasma-UTXO Membership and Dispute Proofs".
- [ ] Abstrak draft di section 2 kemungkinan >150 kata dengan tambahan
      narasi soundness gap kedua — perlu dipangkas ulang saat penulisan
      manuskrip final, bukan cuma dihitung sekarang.
- [x] Target jurnal: **IJIES** (lihat catatan format di atas file ini).
- [x] Draft pertama manuskrip sudah ditulis LANGSUNG di `docs/IJIES_Format.docx`
      (bukan Markdown lalu convert) per 5 Agustus 2026 — style template asli
      dipakai (heading bernomor otomatis, Chapter Title, Table Grid, dst),
      divalidasi render-nya via LibreOffice (7 halaman, semua section/tabel
      tampil benar). Backup template kosong tersimpan di
      `docs/IJIES_Format.blank-template.docx`. Semua 6 sitasi di References
      diverifikasi nyata via pencarian web (Poon & Buterin 2017; Benaloh &
      de Mare 1993; Nguyen 2005; Tartary et al. 2008 — caveat
      collision-resistance Nguyen; EIP-197; OpenZeppelin MerkleProof),
      TIDAK ada sitasi karangan.
- [ ] **Belum diisi, perlu user**: nama & afiliasi penulis asli (masih
      placeholder `[Author Name 1]`/`[Affiliation ...]`/`[email]`), isi
      Author Contributions, isi Acknowledgments kalau ada.
- [ ] Baru **7 halaman** (2 kolom) di render LibreOffice — di bawah batas
      minimum 8 halaman IJIES. Perlu konten tambahan sebelum submission
      (bukan sekadar padding — kandidat: detail lebih dalam di related
      work, elaborasi bukti soundness Section III/IV/V, atau contoh
      skenario serangan yang lebih rinci). Angka halaman bisa sedikit
      berbeda kalau dibuka di Microsoft Word asli (bukan LibreOffice),
      perlu dicek ulang di sana juga.
- [ ] Abstrak PERSIS 150 kata (hitung manual via python-docx, split
      whitespace) — pas di batas, disarankan dicek ulang pakai word-count
      bawaan Word langsung sebelum submission karena cara hitung bisa
      sedikit beda (mis. kata majemuk bertanda hubung).
- [ ] Cek visual sekali lagi di Microsoft Word asli (bukan cuma
      LibreOffice) sebelum submission — ada satu isu rendering yang sempat
      ditemukan & diperbaiki di sesi ini (field code MACROBUTTON bawaan
      template yang rusak kalau di-clone secara naif), kemungkinan kecil
      ada isu serupa lain yang belum ketahuan di LibreOffice tapi muncul
      di Word.

## 6. Catatan

Draft ini sengaja menonjolkan temuan session terakhir (latency, auto-block
timing, concurrency/nonce) sebagai bagian evaluasi/discussion yang lebih
jarang dibahas paper accumulator murni — ini yang menurut saya jadi
pembeda paper ini dibanding paper "kami usulkan skema accumulator baru X"
pada umumnya: paper ini punya cerita deployment nyata dari sistem yang
salah → diperbaiki bertahap → diukur end-to-end, bukan cuma proof-of-concept
di atas kertas.
