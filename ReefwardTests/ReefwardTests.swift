import SwiftUI
import XCTest
@testable import Reefward

final class ReefwardTests: XCTestCase {
    func testProductIdentity() {
        XCTAssertEqual(AppIdentity.displayName, "Reefward")
        XCTAssertEqual(AppIdentity.bundleIdentifier, "com.dimon.reefward")
    }

    func testBuildTargetsExcludePrototypeSources() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let projectURL = repositoryURL.appendingPathComponent("Reefward.xcodeproj/project.pbxproj")
        let projectData = try Data(contentsOf: projectURL)
        var format = PropertyListSerialization.PropertyListFormat.openStep
        let project = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: projectData, format: &format)
                as? [String: Any]
        )
        let objects = try XCTUnwrap(project["objects"] as? [String: Any])

        for targetName in ["Reefward", "ReefwardTests"] {
            let target = try XCTUnwrap(objects.values.compactMap { $0 as? [String: Any] }.first {
                $0["isa"] as? String == "PBXNativeTarget" && $0["name"] as? String == targetName
            })
            let buildPhaseIDs = try XCTUnwrap(target["buildPhases"] as? [String])
            let sourcesPhase = try XCTUnwrap(buildPhaseIDs.compactMap {
                objects[$0] as? [String: Any]
            }.first {
                $0["isa"] as? String == "PBXSourcesBuildPhase"
            })
            let buildFileIDs = try XCTUnwrap(sourcesPhase["files"] as? [String])
            let sourcePaths = try buildFileIDs.map { buildFileID in
                let buildFile = try XCTUnwrap(objects[buildFileID] as? [String: Any])
                let fileReferenceID = try XCTUnwrap(buildFile["fileRef"] as? String)
                let fileReference = try XCTUnwrap(objects[fileReferenceID] as? [String: Any])
                return try XCTUnwrap(fileReference["path"] as? String)
            }

            XCTAssertFalse(
                sourcePaths.contains { $0.hasPrefix("Prototype/") },
                "\(targetName) target 不得编译 Reefward/Prototype 下的规划证据"
            )
        }
    }

    // MARK: - SwiftUI smoke（主要流程入口存在且可构造；ADR-0009 §14 第 6 层）

    @MainActor
    func testContentViewConstructsWithFreshModel() {
        let model = AppModel(
            personalRoots: [],
            persistence: Persistence(directoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString))
        )
        let view = ContentView(model: model)
        XCTAssertNotNil(view.body)
    }

    @MainActor
    func testUpdateResultBannersCoverAllFourOutcomes() {
        // 结果区六类反馈中的更新结果四面：success / noop / cancelled / failed 均可呈现且文案非空。
        let outcomes: [UpdateResult] = [
            .success(checkoutPath: "/tmp/x", targetSHA: String(repeating: "a", count: 40)),
            .upToDate,
            .cancelled(checkoutPath: "/tmp/x"),
            .failed(UpdateRunFailure(reason: .fetchFailure)),
        ]
        for outcome in outcomes {
            switch outcome {
            case .success: break
            case .upToDate: break
            case .cancelled:
                XCTAssertFalse(UpdateResult.cancellationConsequence.isEmpty)
            case .failed(let failure):
                XCTAssertFalse(failure.reason.displayName.isEmpty)
                XCTAssertFalse(failure.recoveryDirection.isEmpty)
            }
        }
    }

    func testPreparedUpdateConfirmationShowsFullSHAAndRejectsSevenCharPrefix() {
        // 错误实现（prefix(7)）会失败：确认页必须展示完整 40/64 位对象名，不能只剩短前缀。
        let head40 = String(repeating: "1", count: 40)
        let target40 = String(repeating: "2", count: 40)
        let text40 = updateConfirmationHeadToTargetText(currentHeadSHA: head40, targetSHA: target40)
        XCTAssertEqual(text40, "\(head40) → \(target40)")
        XCTAssertNotEqual(
            text40,
            "\(String(head40.prefix(7))) → \(String(target40.prefix(7)))",
            "确认页文本只含 7 位短 SHA 则失败"
        )

        let head64 = String(repeating: "ab", count: 32)
        let target64 = String(repeating: "cd", count: 32)
        let text64 = updateConfirmationHeadToTargetText(currentHeadSHA: head64, targetSHA: target64)
        XCTAssertEqual(text64, "\(head64) → \(target64)")
        XCTAssertEqual(head64.count, 64)
        XCTAssertEqual(target64.count, 64)
        XCTAssertNotEqual(
            text64,
            "\(String(head64.prefix(7))) → \(String(target64.prefix(7)))",
            "确认页文本只含 7 位短 SHA 则失败"
        )
    }

    @MainActor
    func testUpdateIntentsExistOnAppModel() {
        let model = AppModel(
            personalRoots: [],
            persistence: Persistence(directoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString))
        )
        // 编译期即可证明 intent 存在；运行时验证互斥与禁用原因。
        XCTAssertFalse(model.canStartUpdateRun)
        XCTAssertFalse(model.updateRunDisabledReason.isEmpty)
        XCTAssertNil(model.pendingUpdateBatch)
        XCTAssertNil(model.updateBatchResult?.items.first?.outcome)
        XCTAssertNil(model.updateBatchResult?.scanFailure)
        model.dismissUpdateResult()
        model.dismissCheckRunSummary()
        model.dismissRegistryResetBackupPath()
    }

    func testContentViewRecoveryQuitDoesNotCallNSApplicationTerminate() throws {
        let contentView = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Reefward/Views/ContentView.swift")
        let source = try String(contentsOf: contentView, encoding: .utf8)
        XCTAssertFalse(
            source.contains("NSApplication.shared.terminate"),
            "受限恢复「退出自行修复」不得由 ContentView 直接 terminate"
        )
        XCTAssertTrue(
            source.contains("model.requestQuit()"),
            "退出自行修复必须走 AppModel.requestQuit"
        )
    }

    // MARK: - Design Tokens（#28：令牌不变量；错误实现会漂密度、按压或状态色）

    func testBrandPaletteUsesAdaptiveMonochromeTheme() {
        XCTAssertEqual(DesignTokens.Brand.themeBackground, Color(nsColor: .windowBackgroundColor))
        XCTAssertEqual(DesignTokens.Brand.accent, Color("AccentColor"))
    }

    func testBrandThemeCoversAllAppOwnedSurfaces() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appSource = try String(
            contentsOf: repositoryURL.appendingPathComponent("Reefward/App/ReefwardApp.swift"),
            encoding: .utf8
        )
        let contentSource = try String(
            contentsOf: repositoryURL.appendingPathComponent("Reefward/Views/ContentView.swift"),
            encoding: .utf8
        )
        let menuSource = try String(
            contentsOf: repositoryURL.appendingPathComponent("Reefward/Views/MenuBarView.swift"),
            encoding: .utf8
        )
        let readerSource = try String(
            contentsOf: repositoryURL.appendingPathComponent("Reefward/Views/SkillFileReader.swift"),
            encoding: .utf8
        )
        let tokensSource = try String(
            contentsOf: repositoryURL.appendingPathComponent("Reefward/Views/DesignTokens.swift"),
            encoding: .utf8
        )

        XCTAssertFalse(
            appSource.contains(".preferredColorScheme(.light)"),
            "黑白原生主题应跟随系统明暗外观，不得强制锁定浅色模式"
        )
        XCTAssertTrue(
            appSource.contains(".menuBarExtraStyle(.window)"),
            "状态栏内容必须使用可着色的 window style"
        )
        XCTAssertTrue(
            contentSource.contains(".background(DesignTokens.Brand.themeBackground, ignoresSafeAreaEdges: .all)"),
            "主题背景令牌必须覆盖主窗口根画布"
        )
        XCTAssertFalse(
            contentSource.contains(".toolbarBackground(DesignTokens.Brand.themeBackground, for: .windowToolbar)"),
            "主窗口工具栏不得覆盖不透明背景，应保留原生半透明材质"
        )
        XCTAssertEqual(
            contentSource.components(separatedBy: ".scrollContentBackground(.hidden)").count - 1,
            1,
            "操作记录的 List 必须移除遮挡主题色的系统滚动背景"
        )
        XCTAssertTrue(
            menuSource.contains(".reefwardGlassSurface(.popover"),
            "状态栏窗口必须消费 ReefwardGlassSurface(.popover)"
        )
        XCTAssertTrue(
            readerSource.contains(".reefwardGlassSurface(.modal"),
            "技能阅读器必须消费 ReefwardGlassSurface(.modal)"
        )
        XCTAssertTrue(tokensSource.contains("struct ReefwardGlassSurface"))
        XCTAssertTrue(tokensSource.contains("#available(macOS 26.0, *)"))
        XCTAssertTrue(tokensSource.contains("@Environment(\\.accessibilityReduceTransparency)"))
        XCTAssertTrue(tokensSource.contains("@Environment(\\.colorSchemeContrast)"))
    }

    func testGlassSurfaceResolvesNativeLiquidGlassOnMacOS26() {
        for role in [ReefwardSurfaceRole.chrome, .popover, .modal, .control] {
            let resolved = ReefwardGlassSurface<Rectangle>.resolve(
                role: role,
                reduceTransparency: false,
                colorSchemeContrast: .standard,
                supportsNativeLiquidGlass: true
            )
            XCTAssertEqual(resolved.fill, .nativeGlass)
            XCTAssertTrue(resolved.usesNativeLiquidGlass)
            XCTAssertFalse(resolved.usesSolidFallback)
        }

        let card = ReefwardGlassSurface<Rectangle>.resolve(
            role: .card,
            reduceTransparency: false,
            colorSchemeContrast: .standard,
            supportsNativeLiquidGlass: true
        )
        XCTAssertEqual(card.fill, .thinMaterial)
        XCTAssertFalse(card.usesNativeLiquidGlass)
        XCTAssertFalse(card.usesSolidFallback)

        let inset = ReefwardGlassSurface<Rectangle>.resolve(
            role: .inset,
            reduceTransparency: false,
            colorSchemeContrast: .standard,
            supportsNativeLiquidGlass: true
        )
        XCTAssertEqual(inset.fill, .ultraThinMaterial)
        XCTAssertFalse(inset.usesNativeLiquidGlass)
        XCTAssertFalse(inset.usesSolidFallback)
    }

    func testGlassSurfaceResolvesMaterialFallbacksOnMacOS14To15() {
        for role in [ReefwardSurfaceRole.chrome, .popover, .modal] {
            let resolved = ReefwardGlassSurface<Rectangle>.resolve(
                role: role,
                reduceTransparency: false,
                colorSchemeContrast: .standard,
                supportsNativeLiquidGlass: false
            )
            XCTAssertEqual(resolved.fill, .regularMaterial)
            XCTAssertFalse(resolved.usesNativeLiquidGlass)
            XCTAssertFalse(resolved.usesSolidFallback)
        }

        let card = ReefwardGlassSurface<Rectangle>.resolve(
            role: .card,
            reduceTransparency: false,
            colorSchemeContrast: .standard,
            supportsNativeLiquidGlass: false
        )
        XCTAssertEqual(card.fill, .thinMaterial)

        for role in [ReefwardSurfaceRole.inset, .control] {
            let resolved = ReefwardGlassSurface<Rectangle>.resolve(
                role: role,
                reduceTransparency: false,
                colorSchemeContrast: .standard,
                supportsNativeLiquidGlass: false
            )
            XCTAssertEqual(resolved.fill, .ultraThinMaterial)
            XCTAssertFalse(resolved.usesNativeLiquidGlass)
            XCTAssertFalse(resolved.usesSolidFallback)
        }
    }

    func testGlassSurfaceResolvesSolidHighContrastForReduceTransparencyAndIncreaseContrast() {
        let states: [(Bool, ColorSchemeContrast, Bool)] = [
            (true, .standard, true),
            (true, .standard, false),
            (false, .increased, true),
            (false, .increased, false),
            (true, .increased, true),
        ]
        for (reduceTransparency, contrast, supportsGlass) in states {
            for role in ReefwardSurfaceRole.allCases {
                let resolved = ReefwardGlassSurface<Rectangle>.resolve(
                    role: role,
                    reduceTransparency: reduceTransparency,
                    colorSchemeContrast: contrast,
                    supportsNativeLiquidGlass: supportsGlass
                )
                let expectedFill: ReefwardSurfaceFillKind = switch role {
                case .chrome, .popover, .modal: .windowBackground
                case .card, .inset, .control: .controlBackground
                }
                XCTAssertEqual(resolved.fill, expectedFill)
                XCTAssertEqual(resolved.stroke, .highContrast)
                XCTAssertFalse(resolved.usesNativeLiquidGlass)
                XCTAssertTrue(resolved.usesSolidFallback)
            }
        }
    }

    func testChildIndentEqualsDisclosureHotspotPlusRowSpacing() {
        XCTAssertEqual(
            DesignTokens.Size.childIndent,
            DesignTokens.Size.disclosureHotspot + DesignTokens.Space.row
        )
    }

    func testPressScaleMatchesBetterUIConstant() {
        XCTAssertEqual(DesignTokens.Motion.pressScale, 0.96)
        XCTAssertEqual(DesignTokens.Motion.pressDuration, 0.1)
        XCTAssertLessThan(DesignTokens.Motion.pressScale, 1)
        XCTAssertGreaterThanOrEqual(DesignTokens.Motion.pressScale, 0.95)
    }

    func testCheckoutStatusColorsFollowSemanticRoles() {
        XCTAssertEqual(DesignTokens.statusColor(for: .updateAvailable), DesignTokens.Status.ok)
        XCTAssertEqual(DesignTokens.statusColor(for: .upToDate), DesignTokens.Status.ok)
        XCTAssertEqual(DesignTokens.statusColor(for: .dirty), DesignTokens.Status.warning)
        XCTAssertEqual(DesignTokens.statusColor(for: .diverged), DesignTokens.Status.warning)
        XCTAssertEqual(DesignTokens.statusColor(for: .inspectionFailed), DesignTokens.Status.error)
        XCTAssertEqual(DesignTokens.statusColor(for: .upstreamMismatch), DesignTokens.Status.error)
        XCTAssertEqual(DesignTokens.statusColor(for: .noRemote), DesignTokens.Status.neutral)
        XCTAssertEqual(DesignTokens.statusColor(for: .checkUnknown), DesignTokens.Status.neutral)
        XCTAssertEqual(DesignTokens.statusColor(for: .aheadOnly), DesignTokens.Status.neutral)
    }

    func testNestedSurfaceNeverBlursAndUsesTonalFillsInStandardMode() {
        for role in ReefwardNestedSurfaceRole.allCases {
            let resolved = ReefwardNestedSurface<Rectangle>.resolve(
                role: role,
                reduceTransparency: false,
                colorSchemeContrast: .standard
            )
            let expectedFill: ReefwardNestedSurfaceFillKind = switch role {
            case .card, .bar: .tonalCard
            case .inset, .control: .tonalInset
            }
            XCTAssertEqual(resolved.fill, expectedFill)
            XCTAssertEqual(resolved.stroke, .subtle)
            XCTAssertEqual(resolved.strokeWidth, 1)
            XCTAssertFalse(resolved.usesBlur)
            XCTAssertFalse(resolved.usesSolidFallback)
        }
    }

    func testNestedSurfaceResolvesSolidHighContrastForAccessibilityModes() {
        let states: [(Bool, ColorSchemeContrast)] = [
            (true, .standard),
            (false, .increased),
            (true, .increased),
        ]
        for (reduceTransparency, contrast) in states {
            for role in ReefwardNestedSurfaceRole.allCases {
                let resolved = ReefwardNestedSurface<Rectangle>.resolve(
                    role: role,
                    reduceTransparency: reduceTransparency,
                    colorSchemeContrast: contrast
                )
                XCTAssertEqual(resolved.fill, .controlBackground)
                XCTAssertEqual(resolved.stroke, .highContrast)
                XCTAssertEqual(resolved.strokeWidth, 1.5)
                XCTAssertFalse(resolved.usesBlur)
                XCTAssertTrue(resolved.usesSolidFallback)
            }
        }
    }

    func testTintedSurfaceResolvesAccessibilityFallbacks() {
        let standard = ReefwardTintedSurface<Rectangle>.resolve(
            reduceTransparency: false,
            colorSchemeContrast: .standard
        )
        XCTAssertFalse(standard.usesHighContrastSolid)
        XCTAssertEqual(standard.strokeWidth, 1)

        for (reduceTransparency, contrast) in [(true, ColorSchemeContrast.standard), (false, .increased), (true, .increased)] {
            let accessible = ReefwardTintedSurface<Rectangle>.resolve(
                reduceTransparency: reduceTransparency,
                colorSchemeContrast: contrast
            )
            XCTAssertTrue(accessible.usesHighContrastSolid)
            XCTAssertEqual(accessible.strokeWidth, 1.5)
        }
    }

    func testActionFeedbackToastShowsElevationShadowOnlyWhenTranslucent() {
        XCTAssertTrue(
            ActionFeedbackToastView.showsElevationShadow(
                reduceTransparency: false,
                colorSchemeContrast: .standard
            )
        )
        XCTAssertFalse(
            ActionFeedbackToastView.showsElevationShadow(
                reduceTransparency: true,
                colorSchemeContrast: .standard
            )
        )
        XCTAssertFalse(
            ActionFeedbackToastView.showsElevationShadow(
                reduceTransparency: false,
                colorSchemeContrast: .increased
            )
        )
        XCTAssertFalse(
            ActionFeedbackToastView.showsElevationShadow(
                reduceTransparency: true,
                colorSchemeContrast: .increased
            )
        )
    }

    func testFeedbackSurfacesPopoverClippingAndModalHierarchyInvariants() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let viewsURL = repositoryURL.appendingPathComponent("Reefward/Views")

        let feedbackSource = try String(contentsOf: viewsURL.appendingPathComponent("ActionFeedbackViews.swift"), encoding: .utf8)
        XCTAssertTrue(feedbackSource.contains(".reefwardTintedSurface(color, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))"))
        XCTAssertTrue(feedbackSource.contains(".reefwardGlassSurface(.popover, in: Capsule())"))
        XCTAssertFalse(feedbackSource.contains("DesignTokens.Surface.bannerTint("))
        XCTAssertFalse(feedbackSource.contains("DesignTokens.Surface.toastBackground"))

        let menuSource = try String(contentsOf: viewsURL.appendingPathComponent("MenuBarView.swift"), encoding: .utf8)
        XCTAssertFalse(menuSource.contains("in: Rectangle()"))
        XCTAssertTrue(menuSource.contains("RoundedRectangle(cornerRadius: DesignTokens.Radius.popover"))

        let readerSource = try String(contentsOf: viewsURL.appendingPathComponent("SkillFileReader.swift"), encoding: .utf8)
        XCTAssertFalse(readerSource.contains(".reefwardGlassSurface(.inset"))
        XCTAssertTrue(readerSource.contains(".reefwardNestedSurface(.inset"))

        for fileName in [
            "SkillSurfaceSheet.swift",
            "SkillSurfaceResults.swift",
        ] {
            let source = try String(contentsOf: viewsURL.appendingPathComponent(fileName), encoding: .utf8)
            XCTAssertFalse(source.contains(".reefwardGlassSurface("), "\(fileName) 不应在模态 sheet 内嵌套透明玻璃材质")
        }

        let updateSource = try String(contentsOf: viewsURL.appendingPathComponent("UpdateDisclosure.swift"), encoding: .utf8)
        XCTAssertFalse(updateSource.contains(".reefwardGlassSurface(.inset"))
        XCTAssertEqual(updateSource.components(separatedBy: ".reefwardGlassSurface(").count - 1, 1)

        let contentSource = try String(contentsOf: viewsURL.appendingPathComponent("ContentView.swift"), encoding: .utf8)
        XCTAssertEqual(
            contentSource.components(separatedBy: ".sheet(").count - 1,
            contentSource.components(separatedBy: ".reefwardGlassSurface(.modal").count - 1
        )
        XCTAssertFalse(contentSource.contains(".reefwardGlassSurface(.card"))
        XCTAssertFalse(contentSource.contains(".reefwardGlassSurface(.inset"))

        let sourceList = try String(contentsOf: viewsURL.appendingPathComponent("SkillSourceList.swift"), encoding: .utf8)
        XCTAssertEqual(
            sourceList.components(separatedBy: ".sheet(").count - 1,
            sourceList.components(separatedBy: ".reefwardGlassSurface(.modal").count - 1
        )
    }

    func testPopoverItemFocusResolutionInStandardMode() {
        let idle = PopoverItemFocusResolution.resolve(
            isHovered: false,
            isKeyboardFocused: false,
            isDisabled: false,
            reduceTransparency: false,
            colorSchemeContrast: .standard
        )
        XCTAssertEqual(idle.fill, .none)
        XCTAssertEqual(idle.border, .none)
        XCTAssertEqual(idle.borderWidth, 0)
        XCTAssertFalse(idle.usesSolidFallback)

        let hovered = PopoverItemFocusResolution.resolve(
            isHovered: true,
            isKeyboardFocused: false,
            isDisabled: false,
            reduceTransparency: false,
            colorSchemeContrast: .standard
        )
        XCTAssertEqual(hovered.fill, .hover)
        XCTAssertEqual(hovered.border, .none)
        XCTAssertEqual(hovered.borderWidth, 0)
        XCTAssertFalse(hovered.usesSolidFallback)

        let focused = PopoverItemFocusResolution.resolve(
            isHovered: false,
            isKeyboardFocused: true,
            isDisabled: false,
            reduceTransparency: false,
            colorSchemeContrast: .standard
        )
        XCTAssertEqual(focused.fill, .focus)
        XCTAssertEqual(focused.border, .accentFocus)
        XCTAssertEqual(focused.borderWidth, 1.5)
        XCTAssertEqual(focused.borderColor, DesignTokens.Brand.accent)
        XCTAssertFalse(focused.usesSolidFallback)

        let disabledHovered = PopoverItemFocusResolution.resolve(
            isHovered: true,
            isKeyboardFocused: false,
            isDisabled: true,
            reduceTransparency: false,
            colorSchemeContrast: .standard
        )
        XCTAssertEqual(disabledHovered.fill, .none)
        XCTAssertEqual(disabledHovered.border, .none)
        XCTAssertEqual(disabledHovered.borderWidth, 0)

        let disabledFocused = PopoverItemFocusResolution.resolve(
            isHovered: false,
            isKeyboardFocused: true,
            isDisabled: true,
            reduceTransparency: false,
            colorSchemeContrast: .standard
        )
        XCTAssertEqual(disabledFocused.fill, .none)
        XCTAssertEqual(disabledFocused.border, .disabledFocus)
        XCTAssertEqual(disabledFocused.borderWidth, 1)
    }

    func testPopoverItemFocusResolutionInAccessibilityModes() {
        let states: [(Bool, ColorSchemeContrast)] = [
            (true, .standard),
            (false, .increased),
            (true, .increased),
        ]
        for (reduceTransparency, contrast) in states {
            let focused = PopoverItemFocusResolution.resolve(
                isHovered: false,
                isKeyboardFocused: true,
                isDisabled: false,
                reduceTransparency: reduceTransparency,
                colorSchemeContrast: contrast
            )
            XCTAssertEqual(focused.fill, .highContrastSolid)
            XCTAssertEqual(focused.fillColor, Color(nsColor: .controlBackgroundColor))
            XCTAssertEqual(focused.border, .accentFocus)
            XCTAssertEqual(focused.borderColor, DesignTokens.Brand.accent)
            XCTAssertGreaterThanOrEqual(focused.borderWidth, 1.5)
            XCTAssertEqual(focused.borderWidth, 2)
            XCTAssertTrue(focused.usesSolidFallback)

            let hovered = PopoverItemFocusResolution.resolve(
                isHovered: true,
                isKeyboardFocused: false,
                isDisabled: false,
                reduceTransparency: reduceTransparency,
                colorSchemeContrast: contrast
            )
            XCTAssertEqual(hovered.fill, .highContrastSolid)
            XCTAssertEqual(hovered.border, .highContrastHover)
            XCTAssertEqual(hovered.borderWidth, 1.5)
            XCTAssertTrue(hovered.usesSolidFallback)

            let disabledFocused = PopoverItemFocusResolution.resolve(
                isHovered: true,
                isKeyboardFocused: true,
                isDisabled: true,
                reduceTransparency: reduceTransparency,
                colorSchemeContrast: contrast
            )
            XCTAssertEqual(disabledFocused.fill, .none)
            XCTAssertEqual(disabledFocused.border, .disabledFocus)
            XCTAssertEqual(disabledFocused.borderWidth, 1.5)
            XCTAssertTrue(disabledFocused.usesSolidFallback)
        }
    }

    func testPopoverMenuItemActivationGuardsDisabledRows() {
        var invocations = 0
        let disabledResult = PopoverMenuItem<EmptyView>.activate(isDisabled: true) {
            invocations += 1
        }
        XCTAssertEqual(disabledResult, .ignored)
        XCTAssertEqual(invocations, 0)

        let enabledResult = PopoverMenuItem<EmptyView>.activate(isDisabled: false) {
            invocations += 1
        }
        XCTAssertEqual(enabledResult, .handled)
        XCTAssertEqual(invocations, 1)
    }

    func testExposureLevelMenuAccessibilityHintPrefersDisabledReason() {
        XCTAssertEqual(
            ExposureLevelMenu.accessibilityHint(for: .indexed, disabledReason: "仅支持常驻自动与停用"),
            "仅支持常驻自动与停用"
        )
        XCTAssertEqual(
            ExposureLevelMenu.accessibilityHint(for: .indexed, disabledReason: nil),
            ExposureLevel.indexed.usageSummary
        )
    }

    func testPopoverMenusUseUnifiedPopoverMenuItemInvariants() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let viewsURL = repositoryURL.appendingPathComponent("Reefward/Views")

        let exposureSource = try String(contentsOf: viewsURL.appendingPathComponent("ExposureControls.swift"), encoding: .utf8)
        XCTAssertFalse(exposureSource.contains("PopoverItemFocus"))
        XCTAssertFalse(exposureSource.contains(".popoverItemFocus("))
        XCTAssertTrue(exposureSource.contains("struct PopoverMenuItem"))
        XCTAssertTrue(exposureSource.contains("Self.accessibilityHint(for: option, disabledReason: disabledReason)"))
        XCTAssertTrue(exposureSource.contains(".frame(width: 266)"))

        let sourceList = try String(contentsOf: viewsURL.appendingPathComponent("SkillSourceList.swift"), encoding: .utf8)
        XCTAssertFalse(sourceList.contains(".popoverItemFocus("))
        XCTAssertGreaterThanOrEqual(
            sourceList.components(separatedBy: "PopoverMenuItem(").count - 1,
            5
        )
    }

    func testFourHundredSkillsScanAndReadModelPerformance() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("reefward-400-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempRoot) }
        let claudeRoot = tempRoot.appendingPathComponent(".claude/skills")
        let codexRoot = tempRoot.appendingPathComponent(".codex/skills")
        let agentsRoot = tempRoot.appendingPathComponent(".agents/skills")
        try fm.createDirectory(at: claudeRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: codexRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: agentsRoot, withIntermediateDirectories: true)

        for i in 0..<400 {
            let dir = agentsRoot.appendingPathComponent(String(format: "skill-%03d", i))
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let md = "---\nname: skill-\(i)\ndescription: Synthetic benchmark skill number \(i)\n---\n\n# Skill \(i)\nBody content.\n"
            try md.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            if i % 2 == 0 {
                try fm.createSymbolicLink(at: claudeRoot.appendingPathComponent(String(format: "skill-%03d", i)), withDestinationURL: dir)
            }
            if i % 3 == 0 {
                try fm.createSymbolicLink(at: codexRoot.appendingPathComponent(String(format: "skill-%03d", i)), withDestinationURL: dir)
            }
        }

        let roots = [claudeRoot.path, codexRoot.path, agentsRoot.path]
        let clock = ContinuousClock()
        var scanResult: ScanResult!
        let scanElapsed = clock.measure {
            scanResult = Discovery.scanAll(personalRoots: roots, projectRoots: [])
        }
        XCTAssertEqual(scanResult.outcome, .complete)
        XCTAssertGreaterThanOrEqual(scanResult.skills.count, 400)

        let contents = SkillDirectory.contents(
            from: scanResult,
            homeDirectory: tempRoot,
            gitFactsByCheckoutPath: [:],
            mappings: [:],
            managedRecords: []
        )
        XCTAssertEqual(contents.unattributedInstallations.count, 400)
        XCTAssertLessThan(scanElapsed, .seconds(2), "400-skill scanAll took \(scanElapsed)")
    }
}
