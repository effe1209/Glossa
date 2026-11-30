# M2 — Core Typst e servizi in isolamento: riepilogo

Stato: **bozza per revisione**. Nessuna modifica è committata. Base: `main` @ `05b9134`, branch `claude/glossa-typst-incremental-3d82cf`, 30 novembre 2026.
Obiettivo di M2 (specifica §10): `TypstCore` + `TypstCompileService` + `TypstDiagnosticsStore` testati in isolamento, **senza toccare l'app**.

## 1. Esito

T2.1–T2.12 completati. Il crate Rust e il pacchetto Swift sono verdi; l'oracolo concorda con il CLI Typst 0.15.1 su 43 fixture. Nessun file di `Glossa/` è stato modificato in M2 (il diff dei file esistenti resta quello di M1: 7 file, +100 −48).

## 2. Che cosa esiste

Tutto sotto `Vendor/GlossaTypstCore/` (non tracciato):

| Parte | File principali |
|---|---|
| Crate Rust (Typst 0.15.1 fissato, toolchain 1.92.0) | `src/{world,fonts,packages,diagnostics,highlight,jump,json,ffi,lib}.rs`, `Cargo.toml`, `Cargo.lock` (331 pacchetti) |
| ABI C (`gt_*`, `catch_unwind` ovunque, buffer di Rust liberati da `gt_*_free`) | `include/glossa_typst_core.h` (generato con cbindgen), `scripts/generate-header.sh` |
| xcframework universale (solo staticlib, ~113 MB, ignorato da git) | `scripts/build-xcframework.sh` |
| Pacchetto SwiftPM `GlossaTypstCore` (prodotto `TypstCore`) | `Package.swift`, `Sources/TypstCore/*` |
| Wrapper Swift | `Bridge`, `TypstEngine`, `TypstWorld`, `TypstSyntax`, `TypstModels`, `TypstError` |
| Conversione delle posizioni | `TextOffsets` (byte UTF-8 ↔ UTF-16 ↔ riga/colonna) |
| Servizio di compilazione | `TypstCompileService` (T2.10) |
| Diagnostici | `TypstDiagnosticKind`, `TypstDiagnosticsStore` (T2.11) |
| Oracolo CLI | `tests/oracle.rs`, `scripts/run-oracle.sh` (T2.12) |

Regole del core: nessuna lettura fuori dalla radice del progetto (canonicalize + starts_with, anche per i file dei pacchetti); overlay per il testo non salvato; font incorporati più quelli di sistema/cartelle, costruiti una volta; pacchetti da `@local`, cache e solo `@preview` dal download, con modalità offline; tutte le posizioni sono byte UTF-8, convertite solo in Swift.

## 3. Verifiche

| Suite | Test | Esito |
|---|---|---|
| `cargo test --locked` | 102 eseguiti, 4 ignorati (3 oracolo, 1 rete reale) | verdi |
| `swift test` (pacchetto `GlossaTypstCore`) | 80 | verdi (esecuzioni ripetute) |
| Oracolo con CLI 0.15.1 (`scripts/run-oracle.sh`) | 5 (3 richiedono il CLI) | verdi: 43 fixture, 22 su 23 PDF identici byte per byte, l'altro equivalente |
| Pacchetti SwiftPM dell'app (M1) | 567 | verdi (non rieseguiti in M2: nessun file dell'app è cambiato) |

Ogni task è stato controllato con mutazioni (si rompe il codice e si verifica che un test fallisca). Sopravvivono solo mutazioni equivalenti o ridondanze, documentate nei report: guardie difensive di `TypstCompileService` (token del debounce, `guard !closed` dopo lo shutdown, stop del timer in `cancelPending`).

Criteri della specifica:
- Raffica di 100 richieste → al più 2 compilazioni; generazioni ordinate; shutdown sicuro: soddisfatti (compilatore finto e `TypstWorld` reale).
- File mancante, pacchetto e font classificati con i messaggi reali di Typst: soddisfatto.
- Core e CLI d'accordo su 30 fixture: soddisfatto (43).

## 4. Scostamenti dalla specifica

1. **Posizione di servizio e store.** La specifica li mette in `Glossa/Typst/Services/` e i test in `Tests/TypstCoreTests`. Stanno nel pacchetto, perché `Glossa/` è un gruppo sincronizzato dell'app: un file che importa `TypstCore` lì dentro romperebbe la build finché il pacchetto non è collegato al progetto Xcode (M3, rischio R1). Si sposteranno con `git mv`.
2. **Oracolo.** Il CLI di Homebrew è 0.14.2, quindi ho compilato il CLI 0.15.1 nello scratchpad. I PDF si confrontano dopo la decompressione degli stream, perché le versioni di `flate2`/`zlib-rs` del lockfile del CLI differiscono dalle nostre e cambiano i byte compressi e l'ID del documento (contenuto identico).
3. **Dipendenze del core non esposte**: `dependencies` (come `--deps`) non è raggiungibile dall'ABI; `gt_evict` non è chiamato dall'ABI ma dal servizio.

## 5. Scoperte utili per le fasi successive

- Le colonne del CLI in formato `short` partono da 0; le nostre da 1, come in un editor.
- Il CLI segue i symlink fuori dal progetto, il core no (scelta di sicurezza, a registro in `known_difference_a_symlink_out_of_the_project`).
- Il quirk di macOS 27 / Xcode 27.2: impostare `MACOSX_DEPLOYMENT_TARGET` per cargo rompe le dylib dei proc-macro; lo script usa `CFLAGS_<target>`.

## 6. Limiti e non verificato

- Integrazione in Xcode con `ENABLE_USER_SCRIPT_SANDBOXING` (R1): **non verificata**.
- Budget di RAM e prestazioni a freddo/incrementale su documenti grandi (da M0): non misurati dopo M2.
- L'oracolo passa dal `GlossaWorld` e da `typst_pdf` direttamente, non dall'ABI C: l'identità dei PDF attraverso l'FFI non è provata dall'oracolo (l'FFI ha i suoi test).
- Test di rete reale (download di un pacchetto) ignorato per regola; il download fallito è coperto solo da test su stringa.
- I messaggi di classificazione sono quelli inglesi di Typst 0.15.1: a un aggiornamento i test su compilazioni reali falliscono.
- Solo macOS arm64 per xcframework e test.

## 7. Isolamento e residui

- Test solo con cartelle temporanee e storage del sistema in `/tmp`; nessun accesso a preferenze, dati o Application Support reali di Glossa; nessun `sudo`, nessun Full Disk Access.
- **Non cancellati, in attesa di autorizzazione**: `/private/tmp/x` (file isolato), 117 cartelle di container clone vuote in `~/Library/Containers/`, scratchpad della sessione (compresi la build del CLI 0.15.1 `oracle-build`, `oracle-tools`, `oracle-dump*` e gli scratch SwiftPM).
- Fuori dal repo: CLI 0.15.1 in `scratchpad/oracle-tools/bin/typst`.

## 8. Prima di M3

- Approvare le decisioni **D3–D8** (D6 richiede `mdls -name kMDItemContentType` su un `.typ`).
- Collegare il pacchetto al progetto Xcode (modifica a `project.pbxproj`, xcframework da costruire in fase di build) e verificare R1; poi spostare servizio e store in `Glossa/Typst/Services/`.
- Proposta per i commit (non eseguita), uno per tema: M1 (quattro commit come da riepilogo M1), `docs:` per `docs/typst/`, e `feat:` per `Vendor/GlossaTypstCore` (eventualmente separando crate+ABI, wrapper Swift, servizi). Nessun commit né push senza una tua richiesta esplicita.

## 9. Decisioni D3–D8 (approvate il 30 novembre 2026)

| # | Decisione | Esito |
|---|---|---|
| D3 | Una scheda = un workspace; i file del progetto non diventano schede Glossa | Approvata |
| D4 | Anteprima su `StablePDFView` senza annotazioni | Approvata |
| D5 | Nessun file scritto nella cartella dell'utente senza azione esplicita (preferenza «esporta al salvataggio») | Approvata |
| D6 | UTI di `.typ` | **Dichiarazione esportata con ID proprio, rivista in D6' (sezione 15): il tipo di documento rivendica anche `com.unknown.typ`.** Base originale: dichiarazione esportata con ID proprio, conforme a `public.plain-text`, estensione `typ` (ID esatto da fissare in T3.2, nello spazio `io.github.effe1209.Glossa.*`). Verifica fatta: su questo Mac `mdls` dà `com.unknown.typ`. **Correzione del 30 novembre 2026 (T3.2):** non è un segnaposto dinamico e un'app lo dichiara: TeXShop (`/Applications/TeX/TeXShop.app`) *importa* `com.unknown.typ` con tag `.typ` (conforme a `public.text`), quindi la frase «nessuna app registrata dichiara `.typ`» era sbagliata. Vedi il report di T3.2 |
| D7 | Download automatico dei pacchetti `@preview` | Attivo di default, visibile e disattivabile |
| D8 | Target XCTest/XCUITest in Xcode | No: restare su SwiftPM + harness QA; riconsiderare in M10 |

Restano aperti D1 (confermata da M0) e D2 (xcframework non versionata, costruita da script: già così).

## 10. Verifica R1: integrazione in Xcode (30 novembre 2026)

Fatta su una **copia** del progetto nello scratchpad (il worktree non è stato toccato): pacchetto locale `Vendor/GlossaTypstCore` collegato come `EPUBKit`/`swift-markdown-engine` (riferimento locale + prodotto `TypstCore` nel target), più una sonda usa e getta che chiama il core all'avvio.

| Prova | Esito |
|---|---|
| Build Debug dello schema `Glossa` con `ENABLE_USER_SCRIPT_SANDBOXING = YES` | **BUILD SUCCEEDED**; lo script esistente «Seal Codeless Package Resources» continua a girare |
| Build Release | **BUILD SUCCEEDED**, arm64; app 101 MB (Release) / 127 MB (Debug), simboli `gt_*` presenti nel binario |
| Esecuzione in una **copia con bundle ID dedicato** (`…Glossa.R1QA.<uuid>`), sandbox attiva (`app-sandbox`, container creato) | `typst 0.15.1 abi 1`; compilato un documento: 1 pagina, PDF di 7098 byte, nessun errore, sandboxed = true |
| `xcframework` assente (checkout nuovo) | la build **fallisce subito** con «local binary target 'GlossaTypstCore' … does not contain a binary artifact» |
| Run Script sotto `ENABLE_USER_SCRIPT_SANDBOXING` | gira con `sandbox-exec`; in questo ambiente `cargo` e `~/.cargo` erano raggiungibili e una scrittura nella cartella del progetto riuscita, ma la copia sta in `/tmp`, quindi la prova sulle scritture **non è conclusiva** |

Conclusioni:
1. **R1 chiuso per il design scelto**: xcframework costruita fuori da Xcode e consumata come `binaryTarget`. Nessuna fase di script serve, quindi lo sandboxing degli script non incide.
2. **Conseguenza da decidere**: collegando il pacchetto, l'xcframework diventa **obbligatoria per ogni build di Glossa** (anche per chi non usa Typst e per la CI). Dopo un checkout nuovo serve prima `Vendor/GlossaTypstCore/scripts/build-xcframework.sh` (richiede la toolchain Rust 1.92.0). Da documentare nel README e in un controllo con messaggio chiaro, oppure da gestire diversamente (es. xcframework in cache/artefatto di CI).
3. **Non provato**: build x86_64 (l'xcframework è universale ma Xcode ha compilato solo arm64), firma/notarizzazione, avvio da Finder, impatto sul tempo di build a freddo del progetto.
4. Residui di questa prova: una cartella container `io.github.effe1209.Glossa.R1QA.*`, copie e build nello scratchpad (`r1/`, ~GB). Non cancellati. In più `Vendor/GlossaTypstCore/target` pesa 5,7 GB (ignorato da git, ricostruibile).

## 11. Collegamento reale del pacchetto al progetto (30 novembre 2026)

Autorizzato dall'utente, solo in questo worktree/branch (`claude/glossa-typst-incremental-3d82cf`). Modifiche:
- `Glossa.xcodeproj/project.pbxproj`: riferimento al pacchetto locale `Vendor/GlossaTypstCore` e prodotto `TypstCore` collegato al target `Glossa` (+12 righe, nessun'altra modifica al progetto).
- `Glossa/Typst/Services/`: `TypstCompileService`, `TypstDiagnosticsStore`, `TypstDiagnosticKind` spostati dal pacchetto, ora interni al modulo dell'app, con `nonisolated` sui tipi di valore/protocolli per il default `MainActor` del target.
- `Tests/TypstCoreTests/`: nuovo pacchetto SwiftPM (sorgenti = link simbolici ai tre file), con i 36 test di servizio e store spostati dal pacchetto vendor.
- `Vendor/GlossaTypstCore/Package.swift`: se l'XCFramework manca, il manifest si ferma con un messaggio che indica `scripts/bootstrap.sh`.
- `Vendor/GlossaTypstCore/scripts/bootstrap.sh` e `README.md`; `README.md` radice (sezione «Build from source» e test).

Verifiche (arm64 e x86_64, `ENABLE_USER_SCRIPT_SANDBOXING = YES`):
- Debug (schema `Glossa`), Release universale (`x86_64 arm64`), Release-Direct (schema `Glossa Direct`): tutte **BUILD SUCCEEDED**.
- App con le funzioni di servizio e store reali, avviata in clone sandboxed con bundle ID dedicato (`…Glossa.LinkQA.<uuid>`), sia arm64 sia x86_64 (Rosetta): `typst 0.15.1`, un errore classificato alla riga 2 colonna 2, secondo compile 1 pagina / PDF 7098 byte, generazioni [1, 2].
- Pacchetti SwiftPM: 567 test dell'app invariati + 36 (servizi) + 44 (core Swift) verdi; `cargo test --locked`: 102 passati, 4 ignorati.
- QA (clone dedicati): RestoreOpenQA 3/3, WindowCloseQA foreground 10/10, OpenDocumentQA foreground passed, PDFOpenQA warm passed / cold failed (come in M1). RecoveryQA `early-quit` e `restore` passed; `write` fallisce o passa a seconda delle esecuzioni sul solo check `background` (focus), come sulla build non collegata.

## 12. Chiusura tecnica dopo il collegamento (30 novembre 2026)

- **Licenze.** `Glossa/Resources/ThirdPartyNotices.txt` ha un blocco generato (`Vendor/GlossaTypstCore/scripts/generate-third-party-notices.py`, `--check` per verificarlo): LICENSE e NOTICE di Typst 0.15.1 riprodotti senza modifiche (prelevati dal tag `v0.15.1`, conservati in `Vendor/GlossaTypstCore/licenses/`), 277 crate con licenza dichiarata, 172 testi distinti, avviso della libreria standard di Rust 1.92.0, dichiarazione di disponibilità dei sorgenti per l'unico crate MPL-2.0. Voci aperte: 9 crate senza testo di licenza proprio nel pacchetto pubblicato (elencati, senza inventare nulla) e i pattern di sillabazione di `hypher`, i cui testi non sono nel crate. `THIRD-PARTY-LICENSES.md` aggiornato.
- **Bootstrap.** Un solo punto di verifica, `scripts/toolchain.sh`, usato da `bootstrap.sh`, `build-xcframework.sh`, `run-oracle.sh`, `generate-header.sh` e dal generatore delle note. Di default solo diagnostica: nessuno installa toolchain senza `--install-toolchain`. `RUSTUP_AUTO_INSTALL=0` è impostato perché rustup 1.29.3 installa da solo un toolchain mancante, anche con `cargo +X`. Rileva anche una versione errata (override `RUSTUP_TOOLCHAIN`). Provato con toolchain assente, versione errata e rustup assente: nulla installato o rimosso (toolchain, target e impostazioni di rustup identici prima e dopo).
- **QA.** `PDFOpenQA cold` falliva per il runner: il documento deve arrivare al lancio (`open -a app file`), e `run-open.sh` non lo consegnava. Consegnato al lancio, passa sia sulla build non collegata (M1) sia su quella collegata; senza consegna fallisce uguale su entrambe. Era quindi preesistente. `RecoveryQA write`, check `background`: 6/8 passati sulla build non collegata, 5/8 su quella collegata, sempre e solo il check `background`; regressione non esclusa in modo statistico, nessuna evidenza.
- **Revisione.** `git diff --check` pulito; 3 link simbolici in `Tests/TypstCoreTests/` validi (56 in `Tests/`, nessuno rotto); i tre file di `Glossa/Typst/Services/` compilati nel target `Glossa` (gruppo sincronizzato, eccezioni solo per i plist); nessun altro worktree modificato.

## 13. Approfondimenti su licenze, controlli e QA (30 novembre 2026)

- **Licenze.** Il generatore ora registra per ogni crate la licenza su cui Glossa fa affidamento quando ne è offerta più di una (regola fissa: Apache-2.0 se offerta, poi MIT, poi la famiglia BSD/Zlib/ISC, …; proposta di policy, non parere legale) e riepiloga i conteggi. Verificato a monte (sola lettura, ai commit esatti dei crate) che per otto dei nove crate senza testo di licenza esistono file ufficiali upstream, **non ancora riprodotti** perché richiedono un download da approvare; per `glidesort` non esiste alcun file di licenza upstream. Le pattern di `hypher` sono tutte e 48 nella libreria; i loro header upstream dichiarano licenze diverse, tra cui **GPL 2 o successiva (slovacco)**: punto che richiede una valutazione legale, come il codice adattato da `resvg` (MPL) in `krilla`. Elenco completo in `THIRD-PARTY-LICENSES.md`.
- **Controlli.** `generate-third-party-notices.py` ha `--verify-inputs` (veloce, senza cargo, confronta gli hash di Cargo.lock, toolchain, LICENSE/NOTICE di Typst e dello script) oltre a `--check`; `scripts/check-release.sh [Glossa.app]` li riunisce, verifica toolchain e XCFramework e, dato un'app compilata, che le note incluse siano identiche a quelle del repository. Non è una fase di build di Xcode, per scelta motivata nello script.
- **QA.** Il riepilogo M1 è corretto: `PDFOpenQA cold` falliva per il runner, non per il prodotto. Scenari Swift non modificati.

## 14. Testi di licenza upstream scaricati (30 novembre 2026)

Con l'approvazione del maintainer sono stati scaricati, ai commit esatti dei crate, 9 file di licenza di `krilla`/`krilla-svg`, `roman-numerals-rs`, `wasmi` (×4) e `wasmparser` e gli header dei 48 file di pattern di `hypher`, in `Vendor/GlossaTypstCore/licenses/upstream/` (con `SOURCE.txt`: repository, commit, URL, sha256). Le note includono ora 177 testi distinti e un solo crate senza alcun testo, `glidesort`, che upstream non ha un file di licenza. Restano da valutare legalmente i punti elencati in `THIRD-PARTY-LICENSES.md`. I numeri della sezione 12 (172 testi, 9 crate senza testo) sono lo stato precedente.

## 15. Revisione di D6 (30 novembre 2026): D6' approvata

**Motivo.** La verifica originale di D6 era sbagliata: TeXShop importa `com.unknown.typ` con tag `.typ`. Su questo Mac `UTType(filenameExtension: "typ")` restituisce quel tipo e il nostro UTI esportato viene dopo (`types(tag:)` → `["com.unknown.typ", "io.github.effe1209.glossa.typst-source"]`).

**Esperimenti** (app finte con estensione inventata `zzqd6`, un'app «Foreign» che importa `com.unknown.zzqd6` come TeXShop, registrate in LaunchServices e poi deregistrate e rimosse; LaunchServices non propone app in `/private/tmp`, quindi le app di prova stavano in una cartella normale):
- Con un UTI esportato proprio, con tag dell'estensione, e un claim su quel solo UTI, Glossa risolve per prima e diventa predefinita (A, C, D, F identici). Nella realtà questo **non** è successo: l'ordine sul Mac è invertito, per un motivo che non ho potuto riprodurre (TeXShop sta in `/Applications`, e non posso installare lì).
- Se l'estensione risolve al tipo dell'altra app (emulato togliendo il tag dal nostro tipo), un claim sul solo UTI proprio **non** rende Glossa un gestore (G1). Un claim che include anche l'UTI dell'altra app lo rende gestore e predefinito (G2).
- Importare lo stesso UTI segnaposto e rivendicarlo (E) funziona, ma non serve un nome proprio.

**D6' (approvata il 30 novembre 2026, applicata in T3.2).** Tenere l'UTI esportato `io.github.effe1209.Glossa.typst-source` (conforme a `public.plain-text`, tag `typ`) e far rivendicare al tipo di documento **entrambi** gli UTI: il nostro e `com.unknown.typ`. Così Glossa è un gestore valido qualunque dei due tipi risolva per un file `.typ`. Limiti: si appoggia al nome del segnaposto di TeXShop; app con un altro UTI segnaposto non sarebbero coperte; il predefinito resta una scelta dell'utente (Glossa e TeXShop hanno entrambe rango Default, e Glossa non lo imposta da sola).
