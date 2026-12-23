import StoreKit
import SwiftUI

/// The unlock screen: what Pro adds, the price, and Restore Purchases.
struct ProView: View {
    var feature: ProFeature?
    private let store = ProStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 22) {
                    header
                    VStack(alignment: .leading, spacing: 16) {
                        row("square.and.arrow.up", "Export", "Save or share documents as HTML and PDF.")
                        row("play.rectangle", "Slides", "Present any document, or export its slides as PDF.")
                        row("paintpalette", "Themes", "Academic, Minimal and your own custom CSS.")
                    }
                    .frame(maxWidth: 360, alignment: .leading)
                    Text("Writing, live preview, math, diagrams, copying and printing stay free.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
            }
            .scrollBounceBehavior(.basedOnSize)
            footer
        }
        #if os(macOS)
        .frame(width: 440, height: 540)
        #endif
        .task {
            store.resetState()
            await store.loadProduct()
        }
        .onChange(of: store.isUnlocked) { _, unlocked in
            if unlocked { dismiss() }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Image(.appIcon)
                .resizable()
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityHidden(true)
            Text("Markdown Studio Pro").font(.title.bold())
            Text(feature?.reason ?? "Share your documents, your way.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            switch store.state {
            case .failed(let message):
                Text(message).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            case .pending:
                Text("Waiting for approval. Pro unlocks as soon as the purchase is approved.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            case .idle, .purchasing:
                EmptyView()
            }
            Button {
                Task { await store.purchase() }
            } label: {
                Group {
                    if store.state == .purchasing {
                        ProgressView().controlSize(.small)
                    } else if let price = store.product?.displayPrice {
                        Text("Unlock for \(price)")
                    } else {
                        Text("Unlock Pro")
                    }
                }
                .fontWeight(.semibold)
                .frame(maxWidth: 320, minHeight: 28)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            Text("Pay once. No subscription. Works on iPhone, iPad and Mac.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 20) {
                Button("Restore Purchases") { Task { await store.restore() } }
                Button("Not Now", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .buttonStyle(.borderless)
        }
        .disabled(store.state == .purchasing)
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The Pro section in Settings: buy, restore, or see that it's unlocked.
struct ProSettingsSection: View {
    private let store = ProStore.shared
    @State private var isShowingPro = false

    var body: some View {
        Section("Markdown Studio Pro") {
            if store.isUnlocked {
                Label("Pro is unlocked. Thank you!", systemImage: "checkmark.seal.fill")
            } else {
                Button("Unlock Export, Slides and Themes…") { isShowingPro = true }
                Button("Restore Purchases") { Task { await store.restore() } }
                    .disabled(store.state == .purchasing)
                if case .failed(let message) = store.state {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented: $isShowingPro) { ProView() }
    }
}
