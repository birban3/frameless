# Frameless — regole per Claude Code
App iOS (SwiftUI, iOS 17, nessuna dipendenza esterna) che guida utenti ciechi a scattare selfie e foto del documento con vibrazione + poche parole, poi controlla la foto con Claude.
- Modifica SOLO la tua cartella: /Capture e /App (A), /Guidance (B), /QualityCheck e /Baseline (C).
- NON modificare mai Contracts.swift: proponi le modifiche in chat.
- Mai committare segreti: la chiave API sta in Secrets.xcconfig (ignorato da git).
- Non committare modifiche a project.pbxproj dovute solo a Team/Bundle ID personali.
- Dopo ogni modifica compila con xcodebuild e correggi gli errori.
- Frasi pronunciate brevi e non visive. Fotocamera e Vision a ~15 fps.
- Lavora sul tuo branch, non fare merge su main.
