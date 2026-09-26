import SwiftUI

/// End of the check: the three photos and every detail. On opening it only says the check is finished
/// (the details were read once, before confirming); "Read again" reads them on request.
struct ResultScreen: View {
    let flow: FlowController
    let onReadAgain: () -> Void
    let onStartOver: () -> Void
    let onDebug: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Spacer()
                Button(ScreenText.debug, action: onDebug)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(ScreenText.resultTitle)
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                thumbnail(flow.selfie?.image, label: ScreenText.selfieTitle)
                thumbnail(flow.cardFront?.displayImage, label: ScreenText.cardFront)
                thumbnail(flow.cardBack?.displayImage, label: ScreenText.cardBack)
            }
            .frame(maxHeight: 150)
            ScrollView {
                if let data = flow.identity {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(ScreenText.savedOnPhone)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        IdentityFields(data: data, expired: data.isExpired())
                    }
                } else {
                    Text(ScreenText.detailsNotRead)
                        .font(.title3)
                }
            }
            HStack(spacing: 12) {
                Button(action: onReadAgain) {
                    Text(ScreenText.readAgain)
                        .font(.title2.bold())
                        .frame(maxWidth: .infinity, minHeight: 100)
                }
                .buttonStyle(.bordered)
                .accessibilityHint(ScreenText.readAgainHint)
                Button(action: onStartOver) {
                    Text(ScreenText.startOver)
                        .font(.title2.bold())
                        .frame(maxWidth: .infinity, minHeight: 100)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityHint(ScreenText.startOverHint)
            }
        }
        .padding()
    }

    private func thumbnail(_ image: UIImage?, label: String) -> some View {
        VStack {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(label).font(.caption)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ScreenText.photoLabel(label, missing: image == nil))
    }
}
