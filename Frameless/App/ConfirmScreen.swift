import SwiftUI

/// Step 3: the details read from the card, with big Yes / No buttons (the answer can also be spoken).
struct ConfirmScreen: View {
    let confirm: ConfirmController
    let onStartOver: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Button(ScreenText.startOver, action: onStartOver)
                    .buttonStyle(.bordered)
                    .accessibilityHint(ScreenText.startOverHint)
                Spacer()
            }
            VStack(spacing: 4) {
                Text(ScreenText.stepThree)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text(ScreenText.confirmTitle)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
            }
            ScrollView {
                if let data = confirm.data {
                    IdentityFields(data: data, expired: confirm.isExpired)
                } else {
                    ProgressView(ScreenText.readingCard)
                        .padding(.top, 40)
                }
            }
            // Always laid out, only shown while listening: a layout change could move VoiceOver's focus.
            Label(ScreenText.listening, systemImage: "mic.fill")
                .font(.headline)
                .foregroundStyle(.red)
                .opacity(confirm.phase == .listening ? 1 : 0)
                .accessibilityHidden(true)
            HStack(spacing: 12) {
                Button { confirm.answer(.no) } label: {
                    Text(ScreenText.no)
                        .font(.largeTitle.bold())
                        .frame(maxWidth: .infinity, minHeight: 140)
                }
                .buttonStyle(.bordered)
                .accessibilityHint(ScreenText.noHint)
                Button { confirm.answer(.yes) } label: {
                    Text(ScreenText.yes)
                        .font(.largeTitle.bold())
                        .frame(maxWidth: .infinity, minHeight: 140)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .accessibilityHint(ScreenText.yesHint)
            }
            .disabled(confirm.data == nil)
        }
        .padding()
    }
}

/// The details, one row per field. VoiceOver reads each row as "label, value", the number one character at a time.
struct IdentityFields: View {
    let data: IdentityData
    let expired: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            row(ScreenText.surname, data.surname.capitalized)
            row(ScreenText.givenNames, data.givenNames.capitalized)
            row(ScreenText.birthDate, ScreenText.date(data.birthDate), spoken: data.birthDate.map(Spoken.spoken))
            row(ScreenText.sex, Spoken.sexName(data.sex).capitalized)
            row(ScreenText.nationality, data.nationality, spoken: Spoken.nationalityName(data.nationality))
            row(ScreenText.documentNumber, data.documentNumber, spoken: Spoken.spelled(data.documentNumber))
            row(ScreenText.expiryDate, ScreenText.date(data.expiryDate) + (expired ? " · \(ScreenText.expired)" : ""),
                spoken: data.expiryDate.map { Spoken.spoken($0) + (expired ? ", \(ScreenText.expired)" : "") })
            if data.verified {
                Text(ScreenText.verified)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ label: String, _ value: String, spoken: String? = nil) -> some View {
        LabeledContent(label, value: value.isEmpty ? "–" : value)
            .font(.title3)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(spoken ?? value)
    }
}
