//
//  GuidanceStrings.swift
//  Frameless — Guidance (B)
//
//  Tutte le frasi pronunciate dalla guida, in un solo posto.
//

import Foundation

enum Lang {
    case en
    case it

    /// Codice lingua per la voce di sistema / VoiceOver.
    var voiceCode: String {
        switch self {
        case .en: return "en-US"
        case .it: return "it-IT"
        }
    }
}

/// Lingua della guida vocale. Cambia qui per la demo.
let guidanceLanguage: Lang = .en

/// Le uniche frasi che la guida pronuncia da sola. Brevi e non visive.
enum Phrase: CaseIterable {
    case closer, farther
    case moveLeft, moveRight
    case moveUp, moveDown
    case holdStill
    case done

    var text: String { text(in: guidanceLanguage) }

    func text(in lang: Lang) -> String {
        switch lang {
        case .en:
            switch self {
            case .closer:    return "closer"
            case .farther:   return "farther"
            case .moveLeft:  return "move left"
            case .moveRight: return "move right"
            case .moveUp:    return "move up"
            case .moveDown:  return "move down"
            case .holdStill: return "hold still"
            case .done:      return "done"
            }
        case .it:
            switch self {
            case .closer:    return "più vicino"
            case .farther:   return "più lontano"
            case .moveLeft:  return "sposta a sinistra"
            case .moveRight: return "sposta a destra"
            case .moveUp:    return "sposta su"
            case .moveDown:  return "sposta giù"
            case .holdStill: return "fermo"
            case .done:      return "fatto"
            }
        }
    }
}
