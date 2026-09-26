# Frameless — regole per Claude Code
App iOS (SwiftUI, iOS 17, nessuna dipendenza esterna) che guida utenti ciechi a scattare selfie e foto del documento con vibrazione + poche parole, poi controlla la foto con Claude.
- Unico sviluppatore: A. Un solo branch: `main`, sempre con l'ultima versione.
- Si possono modificare tutte le cartelle (Capture, App, Guidance, QualityCheck, Baseline, lab). Evita di modificare Contracts.swift; se serve, proponilo prima.
- Frasi pronunciate e UI in inglese, tutte in `App/Strings.swift`.
- Mai committare segreti: la chiave API sta in Secrets.xcconfig / Secrets.plist (ignorati da git).
- Non committare modifiche a project.pbxproj dovute solo a Team/Bundle ID personali.
- Dopo ogni modifica compila con xcodebuild e correggi gli errori.
- Frasi pronunciate brevi e non visive. Fotocamera e Vision a ~15 fps.
- Cartelle: App (flusso, schermate, Strings), Capture (fotocamera, Vision, raddrizzamento carta), Guidance (vibrazione, voce),
  Identity (MRZ, conferma sì/no, salvataggio sul telefono), QualityCheck (controllo con Claude), lab (strumenti fuori dall'app).
- Voce, vibrazione e fotocamera mai da dentro un `Task`: usa `MainQueue` / `MainTicker` (App/MainQueue.swift). Mai dati personali nei log.

## Sessioni in cloud (Claude Code sul web)
- Parti da `main` (è l'unico branch e ha l'ultima versione).
- L'ambiente cloud è Linux, senza Xcode né simulatore: non si può compilare né provare l'app. Scrivi codice che compili
  con Swift 6 strict e iOS 17 (isolamento di default MainActor), e scrivi nel riepilogo cosa va provato sull'iPhone.
- Pusha le modifiche su un branch tuo: A lo scarica, compila e prova in Xcode, poi lo unisce a `main` e lo cancella
  (su GitHub resta solo `main`).
- I file nuovi dentro `Frameless/` entrano nel target da soli (cartella sincronizzata): non toccare project.pbxproj per aggiungerli.
- `Secrets.plist` non c'è nel repo (è ignorato): non crearla e non chiedere la chiave; senza chiave l'app usa le regole locali.
