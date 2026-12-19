import UPicLocalization
import SwiftUI
#if DEBUG
import StoreKit
#endif

struct ProView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var registeredErrorPresenter = false
    #if DEBUG
    @State private var trialTransactionEvidence = ""
    #endif

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            DesktopPanelHeader(title: "uPic Pro", symbol: "checkmark.seal.fill")
            macOffer
            DesktopPanelFooter {
                Spacer()
                Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("pro.done")
            }
        }
        .background(MacCanvasBackground())
        .frame(width: 520, height: 648)
        .onAppear(perform: registerErrorPresenter)
        .onDisappear(perform: unregisterErrorPresenter)
        .task { if !model.entitlements.isPro { await model.entitlements.loadProducts() } }
        #if DEBUG
        .task { await readTrialTransactionEvidence() }
        #endif
        #else
        NavigationStack {
            offer
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("完成")) { dismiss() }.accessibilityIdentifier("pro.done")
                } }
        }
        .onAppear(perform: registerErrorPresenter)
        .onDisappear(perform: unregisterErrorPresenter)
        .task { if !model.entitlements.isPro { await model.entitlements.loadProducts() } }
            #if DEBUG
            .task { await readTrialTransactionEvidence() }
            #endif
        #endif
    }

    private func registerErrorPresenter() {
        guard !registeredErrorPresenter else { return }
        model.entitlements.clearMessage()
        registeredErrorPresenter = true
        model.modalErrorPresenterCount += 1
    }

    private func unregisterErrorPresenter() {
        guard registeredErrorPresenter else { return }
        model.entitlements.clearMessage()
        registeredErrorPresenter = false
        model.modalErrorPresenterCount = max(0, model.modalErrorPresenterCount - 1)
    }

    @ViewBuilder private var purchaseGrace: some View {
        if let end = model.entitlements.purchaseGraceEnd {
            VStack(spacing: 8) {
                Text(L10n.tr("请在 \(end.formatted(date: .abbreviated, time: .shortened)) 前用购买时的 Apple 账户恢复购买，以继续在本机使用 Pro。"))
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.tr("恢复购买")) { Task { await model.entitlements.restore() } }
                    .buttonStyle(.bordered)
                    .disabled(model.entitlements.busy)
                    .accessibilityIdentifier("pro.restore")
            }
        }
    }

    #if !os(macOS)
    private var offer: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(UPicTheme.brandSky.opacity(0.18))
                            .frame(width: 108, height: 108)
                            .blur(radius: 22)
                        UPicCloudMark(size: 68)
                    }

                    VStack(spacing: 4) {
                        Text(model.entitlements.isPro ? L10n.tr("已解锁 uPic Pro") : "uPic Pro")
                            .font(.title.weight(.bold))
                            .multilineTextAlignment(.center)
                        Text(model.entitlements.isPro ? L10n.tr("感谢你支持 uPic。") : L10n.tr("一次购买，永久使用"))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    let statusTint: Color = model.entitlements.isPro ? .green : UPicTheme.brandAzure
                    HStack(spacing: 5) {
                        Image(systemName: model.entitlements.isPro ? "checkmark.seal.fill" : "sparkles")
                            .font(.caption2.weight(.semibold))
                        Text(model.entitlements.status)
                            .font(.caption.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(statusTint)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(statusTint.opacity(0.13))
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.tr("当前状态"))
                    .accessibilityValue(iosStatusAccessibilityValue)
                    .accessibilityIdentifier("pro.status")
                }

                VStack(spacing: 0) {
                    iosFeatureRow(
                        title: L10n.tr("上传照片、视频和文件"),
                        subtitle: L10n.tr("文件从设备直传你自己的存储，不经过中转"),
                        symbol: "arrow.up.doc.fill",
                        tint: UPicTheme.brandAzure
                    )
                    Divider().padding(.leading, 68)
                    iosFeatureRow(
                        title: L10n.tr("内置服务与第三方插件"),
                        subtitle: L10n.tr("覆盖主流云存储，也支持按需扩展其他服务"),
                        symbol: "puzzlepiece.extension.fill",
                        tint: .indigo
                    )
                    Divider().padding(.leading, 68)
                    iosFeatureRow(
                        title: L10n.tr("配置与历史通过 iCloud 同步"),
                        subtitle: L10n.tr("多设备自动保持一致，原文件不占 iCloud 空间"),
                        symbol: "icloud.fill",
                        tint: .teal
                    )
                }
                .iosFlagshipCard()

                if !model.entitlements.isPro {
                    VStack(spacing: 12) {
                        if model.entitlements.trialStartedAt == nil {
                            iosPrimaryTrialButton
                        }

                        VStack(spacing: 0) {
                            if model.entitlements.productsLoading {
                                HStack(spacing: 10) {
                                    ProgressView().controlSize(.small)
                                    Text(L10n.tr("正在读取 App Store 项目…"))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(16)
                                .frame(maxWidth: .infinity)
                                .accessibilityIdentifier("pro.productsLoading")
                            } else if let product = model.entitlements.proProduct {
                                if model.entitlements.trialStartedAt != nil {
                                    Button {
                                        Task { await model.entitlements.purchase() }
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: "checkmark.seal.fill")
                                            Text(L10n.tr("永久解锁 · \(product.displayPrice)"))
                                                .multilineTextAlignment(.center)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .frame(maxWidth: .infinity, minHeight: 54)
                                        .background(UPicTheme.brandGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    }
                                    .buttonStyle(UPicTactileButtonStyle(.primaryHero, cornerRadius: 16, haptic: .mediumImpact))
                                    .disabled(model.entitlements.busy)
                                    .padding(12)
                                    .accessibilityIdentifier("pro.purchase")
                                } else {
                                    Button {
                                        Task { await model.entitlements.purchase() }
                                    } label: {
                                        HStack(spacing: 12) {
                                            IOSTintedSymbolBadge(symbol: "checkmark.seal.fill", color: UPicTheme.brandAzure, size: 36)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(L10n.tr("永久解锁"))
                                                    .font(.headline)
                                                    .foregroundStyle(.primary)
                                                    .fixedSize(horizontal: false, vertical: true)
                                                Text(L10n.tr("一次买断，本平台永久使用"))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                            Spacer(minLength: 8)
                                            Text(product.displayPrice)
                                                .font(.headline.monospacedDigit())
                                                .foregroundStyle(UPicTheme.brandAzure)
                                                .fixedSize()
                                        }
                                        .padding(16)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(UPicTactileButtonStyle(.listRow, cornerRadius: 12, haptic: .mediumImpact))
                                    .disabled(model.entitlements.busy)
                                    .accessibilityIdentifier("pro.purchase")
                                }
                                Divider().padding(.horizontal, 16)
                            }

                            if shouldOfferReload {
                                Button { Task { await model.entitlements.loadProducts() } } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "arrow.clockwise")
                                        Text(L10n.tr("重新载入购买项目"))
                                    }
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(UPicTheme.brandAzure)
                                    .frame(maxWidth: .infinity, minHeight: 46)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(UPicTactileButtonStyle(.listRow, cornerRadius: 12, haptic: .lightImpact))
                                .disabled(model.entitlements.busy)
                                .accessibilityIdentifier("pro.reloadProducts")
                                Divider().padding(.horizontal, 16)
                            }

                            Button { Task { await model.entitlements.restore() } } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.subheadline.weight(.medium))
                                    Text(L10n.tr("恢复购买"))
                                        .font(.subheadline.weight(.medium))
                                }
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(UPicTactileButtonStyle(.listRow, cornerRadius: 12, haptic: .lightImpact))
                            .disabled(model.entitlements.busy)
                            .accessibilityIdentifier("pro.restore")

                            if model.entitlements.busy {
                                Divider().padding(.horizontal, 16)
                                HStack(spacing: 10) {
                                    ProgressView().controlSize(.small)
                                    Text(L10n.tr("正在处理 App Store 请求…"))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(14)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous))
                        .iosFlagshipCard(radius: UPicTheme.tileRadius)
                    }
                }

                purchaseGrace
                if let message = model.entitlements.message ?? model.entitlements.purchaseNotice {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                        .accessibilityIdentifier("pro.message")
                }

                if !model.entitlements.isPro {
                    VStack(spacing: 6) {
                        Text(L10n.tr("没有订阅，也不会自动续费。"))
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                        if model.entitlements.trialStartedAt == nil {
                            permanentPriceNotice
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        Text(L10n.tr("体验到期后将停止新上传，已有历史仍可查看、复制和导出。"))
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 8)
                }
            }
            .padding(.horizontal, UPicTheme.pageHorizontalPadding)
            .padding(.top, 6)
            .padding(.bottom, 32)
            .iosCenteredColumn(maxWidth: 540)
        }
        .background(UPicTheme.canvasBackground.ignoresSafeArea())
    }

    private var iosStatusAccessibilityValue: String {
        #if DEBUG
        isIsolatedUITest ? trialTransactionEvidence : model.entitlements.status
        #else
        model.entitlements.status
        #endif
    }

    private var iosPrimaryTrialButton: some View {
        let disabled = model.entitlements.trialProduct == nil || model.entitlements.proProduct == nil ||
            model.entitlements.busy || model.entitlements.productsLoading
        return Button {
            Task {
                await model.entitlements.startTrial()
                if model.entitlements.trialStartedAt != nil && model.entitlements.remainingDays > 0 {
                    dismiss()
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "gift.fill")
                Text(L10n.tr("开始 7 天免费体验"))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(UPicTheme.brandGradient)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(0.24), lineWidth: 1)
            }
            .shadow(color: UPicTheme.brandAzure.opacity(disabled ? 0 : 0.25), radius: 14, y: 6)
        }
        .buttonStyle(UPicTactileButtonStyle(.primaryHero, cornerRadius: 16, haptic: .mediumImpact))
        .opacity(disabled ? 0.55 : 1.0)
        .disabled(disabled)
        .accessibilityIdentifier("pro.startTrial")
        #if DEBUG
        .accessibilityValue(trialProductMetadata)
        #endif
    }

    private func iosFeatureRow(title: String, subtitle: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 14) {
            IOSTintedSymbolBadge(symbol: symbol, color: tint, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
    #endif

    #if os(macOS)
    private var macOffer: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 8) {
                    UPicCloudMark(size: 54)
                        .background {
                            Circle()
                                .fill(
                                    RadialGradient(
                                        colors: [UPicTheme.brandSky.opacity(0.24), UPicTheme.brandSky.opacity(0.06), .clear],
                                        center: .center,
                                        startRadius: 12,
                                        endRadius: 68
                                    )
                                )
                                .frame(width: 136, height: 136)
                        }
                        .padding(.top, 6)
                    VStack(spacing: 3) {
                        Text(model.entitlements.isPro ? L10n.tr("已解锁 uPic Pro") : L10n.tr("一次购买，永久使用"))
                            .font(.title3.weight(.bold))
                        Text(model.entitlements.isPro ? L10n.tr("感谢你支持 uPic。") : L10n.tr("没有订阅，也不会自动续费。"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    MacMetadataPill(
                        text: model.entitlements.status,
                        symbol: model.entitlements.isPro ? "checkmark.seal.fill" : "sparkles",
                        tint: model.entitlements.isPro ? .green : UPicTheme.brandAzure,
                        prominent: true
                    )
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.tr("当前状态"))
                    .accessibilityValue(macStatusAccessibilityValue)
                    .accessibilityIdentifier("pro.status")
                }

                VStack(spacing: 0) {
                    macFeatureRow(
                        title: L10n.tr("上传照片、视频和文件"),
                        subtitle: L10n.tr("文件从设备直传你自己的存储，不经过中转"),
                        symbol: "arrow.up.doc.fill",
                        tint: UPicTheme.brandAzure
                    )
                    Divider().padding(.leading, 56)
                    macFeatureRow(
                        title: L10n.tr("内置服务与第三方插件"),
                        subtitle: L10n.tr("覆盖主流云存储，也支持按需扩展其他服务"),
                        symbol: "puzzlepiece.extension.fill",
                        tint: .indigo
                    )
                    Divider().padding(.leading, 56)
                    macFeatureRow(
                        title: L10n.tr("配置与历史通过 iCloud 同步"),
                        subtitle: L10n.tr("多设备自动保持一致，原文件不占 iCloud 空间"),
                        symbol: "icloud.fill",
                        tint: .teal
                    )
                }
                .macFlagshipCard(radius: MacTheme.cardRadius)

                if !model.entitlements.isPro {
                    macGroup {
                        if model.entitlements.trialStartedAt == nil {
                            VStack(alignment: .leading, spacing: 8) {
                                permanentPriceNotice
                                trialButton
                                    .buttonStyle(.borderedProminent)
                                    .tint(UPicTheme.brandAzure)
                                Text(L10n.tr("通过 App Store 确认后即可免费体验 7 天。没有订阅，到期不会自动收费。"))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Divider()
                        }
                        HStack(spacing: 12) {
                            if model.entitlements.productsLoading || model.entitlements.proProduct != nil {
                                macPurchase
                            } else if shouldOfferReload {
                                reloadProductsButton
                            }
                            Spacer(minLength: 8)
                            Button { Task { await model.entitlements.restore() } } label: {
                                Text(L10n.tr("恢复购买"))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(MacRowButtonStyle(cornerRadius: 6))
                            .disabled(model.entitlements.busy)
                            .accessibilityIdentifier("pro.restore")
                        }
                        if (model.entitlements.productsLoading || model.entitlements.proProduct != nil) && shouldOfferReload {
                            reloadProductsButton
                        }
                        if model.entitlements.busy {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(L10n.tr("正在处理 App Store 请求…")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                purchaseGrace
                if let message = model.entitlements.message ?? model.entitlements.purchaseNotice {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("pro.message")
                }
                if !model.entitlements.isPro {
                    Text(L10n.tr("体验到期后将停止新上传，已有历史仍可查看、复制和导出。"))
                        .font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
    }

    private var macStatusAccessibilityValue: String {
        #if DEBUG
        isIsolatedUITest ? trialTransactionEvidence : model.entitlements.status
        #else
        model.entitlements.status
        #endif
    }

    private func macFeatureRow(title: String, subtitle: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .center, spacing: 12) {
            MacTintedBadge(symbol: symbol, color: tint, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    @ViewBuilder private var macPurchase: some View {
        if model.entitlements.productsLoading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.tr("正在读取 App Store 项目…")).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("pro.productsLoading")
        } else if let product = model.entitlements.proProduct {
            let purchase = Button(L10n.tr("永久解锁 · \(product.displayPrice)")) {
                Task { await model.entitlements.purchase() }
            }.disabled(model.entitlements.busy)
                .accessibilityIdentifier("pro.purchase")
            if model.entitlements.trialStartedAt == nil { purchase.buttonStyle(.bordered) }
            else { purchase.buttonStyle(.borderedProminent).tint(UPicTheme.brandAzure) }
        }
    }

    private func macGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        DesktopPanelGroup(content: content)
    }
    #endif

    #if os(macOS)
    private var trialButton: some View {
        Button {
            Task {
                await model.entitlements.startTrial()
                // Cancellation, a pending approval, and failed verification must
                // leave this offer open so the user can retry or restore access.
                if model.entitlements.trialStartedAt != nil && model.entitlements.remainingDays > 0 {
                    dismiss()
                }
            }
        } label: {
            Text(L10n.tr("开始 7 天免费体验"))
        }
        .disabled(model.entitlements.trialProduct == nil || model.entitlements.proProduct == nil ||
            model.entitlements.busy || model.entitlements.productsLoading)
        .accessibilityIdentifier("pro.startTrial")
        #if DEBUG
        .accessibilityValue(trialProductMetadata)
        #endif
    }

    private var reloadProductsButton: some View {
        Button { Task { await model.entitlements.loadProducts() } } label: {
            FormActionLabel(title: L10n.tr("重新载入购买项目"), symbol: "arrow.clockwise")
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
        }
            .buttonStyle(MacRowButtonStyle(cornerRadius: 6))
            .disabled(model.entitlements.busy)
            .accessibilityIdentifier("pro.reloadProducts")
    }
    #endif

    #if DEBUG
    /// Read-only evidence from the app's own StoreKit context. This never
    /// changes ownership and is absent from Release builds and ordinary runs.
    private var isIsolatedUITest: Bool {
        let environment = ProcessInfo.processInfo.environment
        if let namespace = environment["UPIC_TEST_STORAGE_NAME"], namespace.hasPrefix("uPic-"),
           UUID(uuidString: String(namespace.suffix(36))) != nil { return true }
        guard let path = environment["UPIC_TEST_DATA_DIR"] else { return false }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        return (url.pathComponents.contains("uPic-UI-Fixtures") || url.pathComponents.contains("PhotosPickerFixtures"))
            && UUID(uuidString: String(url.lastPathComponent.suffix(36))) != nil
    }

    private var trialProductMetadata: String {
        guard isIsolatedUITest, let pro = model.entitlements.proProduct, let trial = model.entitlements.trialProduct else { return "" }
        let products = [pro, trial].reduce(into: [String: [String: String]]()) { metadata, product in
            metadata[product.id] = ["id": product.id, "name": product.displayName,
                "type": product.type == .nonConsumable ? "NonConsumable" : "Other", "price": product.price.description]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: products, options: .sortedKeys) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private func readTrialTransactionEvidence() async {
        guard isIsolatedUITest else { return }
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.productID == model.entitlements.trialProductID else { continue }
            trialTransactionEvidence = [transaction.productID, transaction.environment == .xcode ? "xcode" : "other",
                transaction.productType == .nonConsumable ? "NonConsumable" : "Other",
                transaction.revocationDate == nil ? "active" : "revoked"].joined(separator: "|")
        }
    }
    #endif

    @ViewBuilder private var permanentPriceNotice: some View {
        if let product = model.entitlements.proProduct {
            Text(L10n.tr("永久解锁价格：\(product.displayPrice)。体验结束后可自行选择购买。"))
                #if os(macOS)
                .font(.caption).foregroundStyle(.secondary)
                #endif
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("pro.permanentPriceNotice")
        }
    }

    private var shouldOfferReload: Bool {
        !model.entitlements.productsLoading && (model.entitlements.proProduct == nil ||
            (model.entitlements.trialStartedAt == nil && model.entitlements.trialProduct == nil))
    }
}
