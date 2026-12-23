import Observation
import StoreKit

/// The parts of the app that need the one-time Pro unlock. Writing, previewing,
/// copying and printing are free.
enum ProFeature: String, Identifiable {
    case export, slides, themes

    var id: Self { self }

    /// Why the unlock screen appeared.
    var reason: String {
        switch self {
        case .export: "Exporting to HTML and PDF is part of Pro."
        case .slides: "Presenting and exporting slides is part of Pro."
        case .themes: "The Academic and Minimal themes and custom CSS are part of Pro."
        }
    }
}

/// Knows whether Pro is unlocked: bought as an in-app purchase, or because the
/// app itself was bought when it was still a paid app.
@Observable
final class ProStore {
    static let shared = ProStore()
    static let productID = "nl.mennospijker.MarkdownStudio.pro"

    /// The first version that is free to download. iOS reports the build number
    /// and macOS the marketing version as the original version, so iOS builds
    /// must be numbered 2 or higher from this release on.
    nonisolated static let firstFreeVersion = "1.1"
    private static let cacheKey = "proUnlocked"

    enum PurchaseState: Equatable {
        case idle, purchasing, pending, failed(String)
    }

    private(set) var isUnlocked: Bool
    private(set) var product: Product?
    private(set) var state = PurchaseState.idle

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var updatesTask: Task<Void, Never>?

    /// Starts from the last known answer, so Pro doesn't flicker (or lock) at
    /// launch or offline. `refresh()` replaces it with what the App Store says.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isUnlocked = defaults.bool(forKey: Self.cacheKey)
    }

    /// Listens for purchases made elsewhere, refunds and approved requests.
    func start() {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            await self?.refresh()
            for await update in Transaction.updates {
                if case .verified(let transaction) = update { await transaction.finish() }
                await self?.refresh()
            }
        }
    }

    func loadProduct() async {
        guard product == nil else { return }
        product = try? await Product.products(for: [Self.productID]).first
    }

    func refresh() async {
        if await Self.ownsPro() {
            setUnlocked(true)
            return
        }
        // Without an answer from the App Store (offline, signed out) keep what we knew.
        guard let boughtApp = await Self.boughtPaidApp() else { return }
        setUnlocked(boughtApp)
    }

    func purchase() async {
        guard state != .purchasing else { return }
        state = .purchasing
        await loadProduct()
        guard let product else {
            state = .failed("The App Store can't be reached right now. Please try again later.")
            return
        }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                await transaction.finish()
                setUnlocked(true)
                state = .idle
            case .success(.unverified):
                state = .failed("The App Store couldn't verify the purchase.")
            case .pending:
                state = .pending
            case .userCancelled:
                state = .idle
            @unknown default:
                state = .idle
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func restore() async {
        guard state != .purchasing else { return }
        state = .purchasing
        do {
            try await AppStore.sync()
            await refresh()
            state = isUnlocked ? .idle : .failed("No earlier purchase was found for this Apple Account.")
        } catch StoreKitError.userCancelled {
            state = .idle
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Clears an old error when the unlock screen opens again.
    func resetState() {
        if case .failed = state { state = .idle }
    }

    /// The preview settings that apply: without Pro, the GitHub theme without custom CSS.
    /// The chosen settings themselves are kept.
    func allowed(_ configuration: PreviewConfiguration) -> PreviewConfiguration {
        guard !isUnlocked else { return configuration }
        var free = configuration
        free.theme = .github
        free.customCSS = ""
        return free
    }

    func setUnlocked(_ unlocked: Bool) {
        if isUnlocked != unlocked { isUnlocked = unlocked }
        defaults.set(unlocked, forKey: Self.cacheKey)
    }

    private static func ownsPro() async -> Bool {
        for await result in Transaction.currentEntitlements(for: productID) {
            if case .verified(let transaction) = result, transaction.revocationDate == nil { return true }
        }
        return false
    }

    /// `nil` when the App Store gave no verified answer.
    private static func boughtPaidApp() async -> Bool? {
        guard let result = try? await AppTransaction.shared, case .verified(let app) = result else { return nil }
        // The sandbox (TestFlight, App Review) always reports "1.0", which would
        // unlock Pro for everyone there and hide the purchase from App Review.
        guard app.environment == .production else { return false }
        return isPaidVersion(app.originalAppVersion)
    }

    /// Whether the app was a paid download when this version was current.
    nonisolated static func isPaidVersion(_ version: String) -> Bool {
        version.compare(firstFreeVersion, options: .numeric) == .orderedAscending
    }
}

extension PreviewTheme {
    var requiresPro: Bool { self != .github }
}
