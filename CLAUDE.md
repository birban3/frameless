# Frameless — regole per Claude Code
App iOS (SwiftUI, iOS 17, nessuna dipendenza esterna) che guida utenti ciechi a scattare selfie e foto del documento con vibrazione + poche parole, poi controlla la foto con Claude.
- Unico sviluppatore: A. Lavoro su `capture`, merge su main ai checkpoint.
- Si possono modificare tutte le cartelle (Capture, App, Guidance, QualityCheck, Baseline, lab). Evita di modificare Contracts.swift; se serve, proponilo prima.
- Frasi pronunciate e UI in inglese, tutte in `App/Strings.swift`.
- Mai committare segreti: la chiave API sta in Secrets.xcconfig / Secrets.plist (ignorati da git).
- Non committare modifiche a project.pbxproj dovute solo a Team/Bundle ID personali.
- Dopo ogni modifica compila con xcodebuild e correggi gli errori.
- Frasi pronunciate brevi e non visive. Fotocamera e Vision a ~15 fps.
