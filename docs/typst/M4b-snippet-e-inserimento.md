# M4b — Snippet e barra "Inserisci"

Aggiunta alla roadmap (`Glossa-Typst-Architettura.md`, §10 e §14) tra M4 e M5, richiesta il 2026-12-04.
Il file originale della roadmap non è stato modificato: questa è la sua voce da leggere insieme a M4.

## Obiettivo
Inserire nel documento frammenti Typst pronti da compilare (tabelle, immagini, figure, formule, elenchi…) da una barra o da un menu "Inserisci", dall'autocompletamento o dal menu della barra dei menu, con segnaposto da riempire con Tab.

## Cosa esiste già (da M4)
- `TypstCompletionModel.expand`: espande uno snippet con segnaposto `${nome}` e seleziona il primo (T4.10).
- Il popup di completamento e `TypstSourceTextView.apply(_:)` (un solo passo di annullamento).
- La logica pura dell'editing (`TypstAutoEdit`, `TypstListContinuation`).

## Funzionalità
- **Catalogo**: tabella (righe×colonne scelte dall'utente, intestazione opzionale), immagine, figura con didascalia ed etichetta, titolo (livelli 1–3), elenco puntato e numerato, formula (in linea e a blocco), blocco di codice, link, nota a piè di pagina, riferimento a un'etichetta, interruzione di pagina.
- **Segnaposto navigabili**: Tab e Maiusc-Tab passano da un segnaposto al successivo; Esc li abbandona. Il testo del segnaposto è selezionato, così scrivere lo sostituisce.
- **Barra "Inserisci"**: popover della toolbar Typst e menu "Insert" nella barra dei menu; la tabella ha un selettore di griglia, l'immagine un pannello file.
- **Autocompletamento**: scrivendo `tab`, `fig`, `img`… il popup propone il frammento (kind `snippet`) insieme alle voci del core.
- **Immagine con copia in `assets/`**: il file scelto è copiato in `assets/` accanto al documento con un nome univoco, e si inserisce `#image("assets/…")` relativo al file corrente. Anticipa la parte semplice di T7.4; il drop di immagini e le operazioni sul progetto restano in M7.

## Task
- **T4b.1 — Catalogo snippet puro** · `Typst/Views/TypstSnippets.swift` · voci come testo con segnaposto, generatori parametrici (tabella n×m, titolo di livello n) · test su ogni voce (testo atteso, segnaposti, nessun `${` spaiato) e che ogni snippet compila con `typst` su fixture · T4.10
- **T4b.2 — Segnaposto navigabili** · `TypstSnippetSession` + `TypstSourceTextView` · Tab/Maiusc-Tab/Esc, i segnaposto seguono le modifiche (remap come `underlineSpans`), un solo passo di annullamento per l'inserimento · test su sequenza di segnaposto, modifiche dentro un segnaposto, uscita con Esc, snippet senza segnaposto · T4b.1
- **T4b.3 — Inserimento da codice e menu "Insert"** · `TypstSourceTextView.insertSnippet(_:)`, voce di menu e scorciatoie · inserisce alla selezione (una selezione diventa il contenuto, dove il frammento lo prevede), rientro uguale alla riga · test su rientro, selezione, annullamento · T4b.2
- **T4b.4 — Barra "Inserisci"** · `Typst/Views/TypstInsertBar.swift`, `TypstToolbar.swift` · popover con selettore di griglia per la tabella e pulsanti per gli altri; tastiera e VoiceOver · test sul modello (griglia → snippet) e verifica in app · T4b.3
- **T4b.5 — Immagine con copia in `assets/`** · `Typst/Services/TypstAssetImporter.swift` · pannello file, copia con nome univoco (logica ispirata a `PastedImageStore`), percorso relativo al file corrente, `#image("…", width: …)` · test: nomi univoci, estensioni, percorso relativo da sottocartelle, errore di scrittura, file già dentro `assets/` non copiato due volte · T4b.3
- **T4b.6 — Snippet nell'autocompletamento** · `TypstCompletionCoordinator` · voci `snippet` unite a quelle del core, con scorciatoie testuali (`tab`, `fig`, `img`, `eq`…), senza ritardare il popup · test sull'unione e sull'ordine · T4b.1, T4.10
- **T4b.7 (facoltativo) — Snippet personali** · `Typst/Services/TypstSnippetStore.swift` · file JSON nell'app, modifica da impostazioni · dopo l'uso reale di T4b.1–T4b.6

## Punti da verificare
- **Sandbox** (deciso e fatto in T4b.5): nel file singolo l'accesso in scrittura alla cartella genitore non è garantito (§7). Se la copia in `assets/` è negata, l'app chiede di concedere la cartella (pannello cartella "Allow Access", con la cartella del documento già indicata) e riprova una volta; l'accesso è tenuto finché la scheda è aperta. Se l'utente rifiuta, o sceglie una cartella che non contiene il documento, non si inserisce nulla e si spiega perché: Typst legge solo i file sotto la cartella del documento, quindi un percorso assoluto non servirebbe. **Limite**: il permesso non è ricordato tra una sessione e l'altra (arriverà con `TypstWorkspaceAccess`, T6.1).
- **Documento mai salvato** (deciso e fatto in T4b.5): senza una cartella non c'è `assets/`. L'immagine non si inserisce e un avviso chiede di salvare prima il documento.
- **Snippet nel popup** (deciso e fatto in T4b.6): gli snippet si offrono solo su una parola che inizia la riga (dopo il rientro) e, mentre si scrive, solo quando la parola è esattamente un trigger (`tab`, `fig`, `h2`…), così la prosa non apre mai il popup; con ⌥Esc o F5 si offrono anche quelli il cui trigger inizia con la parola. Vengono prima delle voci del core nello stesso elenco (badge ◆) e si scrivono come dal menu Insert (rientro, blocco su righe proprie) al posto della parola. `img` e `fig` inseriscono lo snippet con il percorso predefinito (da correggere); per scegliere un file e copiarlo in `assets/` si usa il menu o la barra Insert.
- **Stesso file due volte**: un'immagine già in `assets/` è usata dov'è; la stessa immagine inserita due volte è un solo file (confronto del contenuto); un'immagine diversa con lo stesso nome prende un numero (`gatto 2.png`).
- **Scorciatoie**: scegliere le scorciatoie dell'Inserisci senza collidere con `ShortcutCatalog`.

## Accettazione
Da un documento vuoto: Inserisci → Tabella 3×2 produce una tabella che compila, con il primo segnaposto selezionato e Tab che passa al successivo; Inserisci → Immagine copia il file in `assets/` e l'anteprima la mostra; scrivere `fig` nell'editor propone la figura; annullare riporta il testo com'era in un passo; nessun frame sopra i 16 ms con il popup aperto.
