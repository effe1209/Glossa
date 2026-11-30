# M0 — Spike tecnico Glossa × Typst

Stato: **approvato** (T0.5), 29 novembre 2026.
Data: 29 novembre 2026 · Specifica di riferimento: `Glossa-Typst-Architettura.md` v1 · Typst **0.15.1** · Rust stable 1.100.1 (MSRV Typst 1.92) · macOS 15+, Apple Silicon.

Legenda: **[V]** misurato o verificato in questo spike · **[NV]** non verificato · **[I]** inferenza.

---

## 1. Esito

**ADR-T01 confermato**: motore Typst nativo (Rust, in-process) dietro la C ABI, con CLI solo come oracolo di test. Tutti e sei i criteri di accettazione di M0 sono soddisfatti. Restano quattro punti non verificati (§6), nessuno dei quali contraddice la decisione; due vanno chiusi presto (build dentro Xcode, RAM).

| # | Criterio di accettazione M0 | Esito | Evidenza |
|---|---|---|---|
| 1 | xcframework riproducibile da script con un solo comando | ✅ | `scripts/build-xcframework.sh`; `lipo -info` → `x86_64 arm64`; header cbindgen e modulemap inclusi |
| 2 | Compilazione da cartella concessa in un'app sandboxed | ✅ | App SwiftUI ad hoc con `app-sandbox` + `user-selected.read-write`; cartella da `NSOpenPanel` (provata a mano dall'utente) e da LaunchServices; senza concessione → `access denied` |
| 3 | Incrementale ≤ 200 ms p50 su 300 pagine | ✅ | p50 **74 ms** (310 pagine, 3 serie da 50 modifiche) |
| 4 | Un panic Rust restituisce un errore senza crash | ✅ | `catch_unwind` → `GT_ERR_PANIC`; il World resta utilizzabile |
| 5 | Dimensione della libreria documentata | ✅ | §3.3 |
| 6 | Comportamento su `while true {}` documentato | ✅ | §4 |

## 2. Cosa è stato costruito (fuori dal repository)

| Task | Artefatto | Note |
|---|---|---|
| T0.1 | crate con `World` in memoria → PDF | `typst`, `typst-pdf`, `typst-layout`, `typst-assets` bloccati a `=0.15.1` |
| T0.2 | `staticlib` con C ABI `gt_*`, cbindgen, `build-xcframework.sh` | build di `aarch64` e `x86_64`, `lipo`, `xcodebuild -create-xcframework` |
| T0.3 | `FsWorld` confinato alla root; app SwiftUI sandboxed | rifiuta `..` e symlink verso l'esterno |
| T0.4 | `GtWorld` persistente: overlay, cartelle font, pacchetti (`typst-kit`), `comemo::evict(10)`; driver C di benchmark | stesso percorso FFI che userà Swift |

Il codice dello spike non entra nel repository: è la base di riferimento per T2.1–T2.8, non una bozza da copiare.

## 3. Misure

Apple Silicon, build release (LTO, `codegen-units = 1`), driver C che chiama l'ABI. Fixture di 310 pagine: 10 capitoli con lorem, formule e sommario; **sintetico, senza immagini, figure né bibliografia**.

### 3.1 Latenza

| Scenario | Risultato |
|---|---|
| Documento banale, processo a freddo (×3) | 9 / 2 / 2 ms |
| 310 pagine, a freddo (×3) | 176 / 173 / 175 ms |
| 310 pagine, incrementale (×3, 50 modifiche ciascuno) | p50 74 / 75 / 74 ms · p95 78–93 ms |
| 310 pagine, nessuna modifica | circa 52 ms |
| Costruzione del World con i soli font incorporati | circa 2–7 ms (17 font) |
| Caricamento di 839 font di sistema e utente | circa 1,2 s, una volta sola |

Letture: l'incrementale è dominato dall'esportazione PDF (≈ 52 ms anche senza modifiche), che non viene memoizzata; la compilazione vera pesa ≈ 20 ms. I numeri non sono confrontabili con quelli della specifica (CLI a freddo ≈ 1 s su 308 pagine): macchina, documento e metodo sono diversi. **[V]** per il valore assoluto, **[NV]** per il confronto con il CLI.

### 3.2 Latenza tasto → anteprima, ordine di grandezza **[I]**
Debounce 250 ms + ≈ 75 ms di compilazione + costruzione del `PDFDocument` e `land(on:)` (non misurata) resta sotto il budget di 400 ms p95 della specifica con margine. Da confermare in M3/M10 sulla UI reale.

### 3.3 Dimensione **[V]**

| Voce | Valore |
|---|---|
| Libreria statica `aarch64` | 57,8 MB |
| Libreria statica `x86_64` | 58,0 MB |
| Libreria statica universale (`lipo`) | 115,8 MB |
| Eseguibile di prova linkato (`-dead_strip`, poi `strip -x`) | **37,5 MB (arm64) · 39,4 MB (x86_64)** |

Il costo reale nell'app è quindi ≈ **+37–39 MB per architettura** (nella stima della specifica: +30–40 MB). La xcframework universale non va versionata: 116 MB sono incompatibili con un repository normale (conferma la proposta D2).

## 4. Casi limite

| Caso | Comportamento osservato |
|---|---|
| Panic dentro `World::file` (dentro Typst/`comemo`) | `GT_ERR_PANIC`, processo vivo; lo stesso World compila di nuovo |
| `#{ while true { } }` | errore statico "condition is always true" |
| `while i >= 0 { i += 1 }` | errore dopo 10.000 iterazioni ("loop seems to be infinite", `MAX_ITERATIONS` in `typst-eval/flow.rs`) |
| Ricorsione infinita | "maximum function call depth exceeded", anche su stack da 512 KB |
| 310 pagine su thread con stack da 512 KB | compila (Typst usa `stacker`); nello spike i thread di compilazione usano comunque 16 MB per prudenza |
| `for` finito ma lungo (20 M iterazioni) | 1,3 s, **non interrompibile** |
| Lettura fuori root (`../x`, symlink) | rifiutata (`would escape the project root` / `access denied`) |

Conseguenza: i loop sono limitati da Typst; resta non cancellabile il lavoro lungo ma finito (rischio R3 invariato: coda 1+1, avviso "compilazione lunga").
Un abort nativo (es. OOM) resta fatale: `catch_unwind` non lo copre (R2).

## 5. Sandbox: font e pacchetti

| Verifica | Esito **[V]** |
|---|---|
| Lettura di `/System/Library/Fonts` | sì (785 facce) |
| Lettura di `/Library/Fonts` | sì (1 faccia) |
| Lettura di `~/Library/Fonts` (home reale) | **sì**, senza concessione (18 facce); un font utente (Comfortaa) risulta incorporato nel PDF |
| Download di `@preview/oxifmt:0.2.1` (11.994 byte) **senza** `network.client` | fallisce (DNS bloccato) |
| Stesso download **con** `network.client` (già presente negli entitlement sandboxed di Glossa) | ok, in `Library/Caches/typst-packages` del container |
| Compilazione successiva con rete disattivata e cache presente | ok |

La mitigazione prevista in §7.6 (concessione esplicita delle cartelle font via `FolderAccessStore`) vale quindi per le cartelle personalizzate, non per `~/Library/Fonts`.

## 6. Scostamenti dalla specifica e punti non verificati

### 6.1 Scostamenti emersi (da riportare nei task)
1. `PagedDocument` non è riesportato da `typst` 0.15.1: si importa da `typst-layout`, che è una dipendenza diretta (impatta T2.1).
2. `PagedDocument::pages` è privato: si usa `pages()`.
3. Gli oggetti `World` usano `FileId`/`RootedPath`/`VirtualRoot` (nuovo modello dei percorsi 0.15); i percorsi dei pacchetti passano da `VirtualRoot::Package`.
4. `cbindgen` raddoppia i prefissi se si imposta `export.prefix` con tipi già prefissati; `stdbool.h` va in `sys_includes` (con `no_includes`).
5. Il link statico in un'app richiede i framework `Security`, `CoreFoundation` e `SystemConfiguration` (native-tls del downloader); da riflettere in `Package.swift` (`linkerSettings`) in T2.8.
6. Nelle app GCD lo stack dei thread secondari è 512 KB: usare thread con stack esplicito per il servizio di compilazione.
7. `x86_64-apple-darwin` va aggiunto con `rustup target add`; lo script lo controlla e fallisce con messaggio chiaro.
8. La specifica prevede `rust-toolchain.toml` a 1.92 (T2.1); lo spike usa `stable` (1.100.1), compatibile.

### 6.2 Non verificato **[NV]**
| Punto | Perché conta | Quando chiuderlo |
|---|---|---|
| Build della xcframework **dentro il progetto Xcode** con `ENABLE_USER_SCRIPT_SANDBOXING = YES` | R1: lo spike ha usato `swiftc` e uno script fuori da Xcode, non il progetto Glossa | T2.8 (primo task che modifica `Package.swift`/pbxproj) |
| Configurazioni Release e Release-Direct (lo spike è firmato ad hoc con gli stessi entitlement di Debug/Release) | Criterio 1 della Definition of Done | M3 |
| RAM a regime e sessioni lunghe (`comemo`) | Budget ≤ +500 MB a 300 pagine, R9 | M2 (conteggio allocazioni) e M10 (soak) |
| Confronto con il CLI 0.15.1 come oracolo | Misure della specifica non riproducibili 1:1 | T2.12 |
| Pacchetto con rete fornita da proxy aziendale / certificato custom | `SystemDownloader` ha `with_cert` | M8 |

## 7. ADR-T01 (definitivo)

**ADR-T01 — Compilatore in-process via Rust.** *Stato: confermato, con le condizioni qui sotto.*

**Contesto.** Le build Debug e Release di Glossa sono sandboxed: un processo figlio eredita solo i diritti statici dell'app, non gli accessi concessi dall'utente con `NSOpenPanel`/bookmark. Il CLI Typst non ha diagnostica JSON né sincronizzazione sorgente↔anteprima.

**Decisione.** Il compilatore è il crate `GlossaTypstCore` (typst `=0.15.1`) con C ABI `gt_*`, distribuito come xcframework statica universale costruita da script e consumata come `binaryTarget` SwiftPM, dietro il protocollo Swift `TypstCompiling`. Il CLI resta solo come oracolo di test fuori dall'app.

**Evidenze (M0).** Compilazione in sandbox da cartella concessa; incrementale p50 74 ms su 310 pagine; panic contenuto; loop limitati da Typst; font di sistema e `~/Library/Fonts` leggibili; download pacchetti funzionante con `network.client`; costo ≈ +37–39 MB per architettura.

**Conseguenze.**
- Toolchain Rust ≥ 1.92 per chi compila; xcframework non versionata (D2), ricostruita da script.
- Bridge da adattare a ogni minor di Typst (§12 R4, playbook in T10.4).
- Nessuna cancellazione di compilazioni lunghe (R3); un abort nativo resta fatale (R2).
- Il ripiego ADR-T01-bis (CLI solo Release-Direct) **non** serve; il protocollo `TypstCompiling` lo rende comunque locale.

**Condizioni di revisione.** ADR-T01 va riaperto se T2.8 non riesce a integrare la xcframework in Xcode con `ENABLE_USER_SCRIPT_SANDBOXING` senza workaround strutturali, o se la memoria a regime supera il budget in M2/M10.

## 8. Decisioni D1–D8 dopo M0

| ID | Stato dopo M0 | Nota |
|---|---|---|
| D1 | **Supportata dai dati**: B confermata | Da approvare formalmente |
| D2 | **Supportata**: xcframework universale 116 MB, non versionabile | Da approvare |
| D3, D4, D5, D7, D8 | Non toccate da M0 | Restano da approvare prima di M3 |
| D6 | Non toccata (UTI di `.typ`) | Serve `mdls -name kMDItemContentType file.typ` prima di T3.2 |

## 9. Prossimi passi
1. ~~Approvazione di report e ADR-T01~~: ottenuta.
2. M1 (T1.1–T1.5) può partire in parallelo, come da specifica §16; è indipendente da M0.
3. M2 inizia con T2.1 (crate definitivo in `Vendor/GlossaTypstCore/`), tenendo conto di §6.1.
