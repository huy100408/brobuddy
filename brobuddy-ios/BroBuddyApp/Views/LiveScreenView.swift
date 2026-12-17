import SwiftUI

/// Full-screen interactive view of the MacBook display with pinch-to-zoom,
/// tap-to-click, right-click, drag, scroll mode, HITL target highlight overlay,
/// and pop-up virtual Mac keyboard.
public struct LiveScreenView: View {
    @ObservedObject public var screenClient: ScreenWebSocketClient
    @ObservedObject public var agentClient: AgentWebSocketClient
    public let settings: ServerConnectionSettings

    @State private var interactionMode: ScreenInteractionMode = .leftTap
    @State private var zoomScale: CGFloat = 1.0
    @State private var committedZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var committedPanOffset: CGSize = .zero
    @State private var showVirtualKeyboard: Bool = false
    @State private var tapRipples: [TapRippleMarker] = []
    @State private var dragStartNormalized: CGPoint?
    /// Identity of this view as a consumer of the screen stream.
    @State private var streamConsumerID = UUID()

    public init(
        screenClient: ScreenWebSocketClient,
        agentClient: AgentWebSocketClient,
        settings: ServerConnectionSettings
    ) {
        self.screenClient = screenClient
        self.agentClient = agentClient
        self.settings = settings
    }

    public var body: some View {
        ZStack {
            BroBuddyTheme.backgroundDeep.ignoresSafeArea()

            VStack(spacing: 0) {
                telemetryHeaderBar

                // Interactive Remote Display Viewport
                GeometryReader { proxy in
                    let viewportSize = proxy.size
                    ZStack {
                        BroBuddyTheme.backgroundDeep

                        if let cgImage = screenClient.currentFrame {
                            Image(decorative: cgImage, scale: 1.0, orientation: .up)
                                .interpolation(.high)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .scaleEffect(zoomScale)
                                .offset(panOffset)
                                .overlay(
                                    hitlHighlightOverlay(in: viewportSize)
                                )
                        } else {
                            disconnectedPlaceholder
                        }

                        // Visual tap feedback ripples
                        ForEach(tapRipples) { ripple in
                            Circle()
                                .stroke(
                                    ripple.isRightClick ? BroBuddyTheme.amberWarning : BroBuddyTheme.cyanPrimary,
                                    lineWidth: 2.5
                                )
                                .frame(width: 34, height: 34)
                                .position(ripple.position)
                        }
                    }
                    .contentShape(Rectangle())
                    .clipped()
                    .gesture(viewportInteractiveGesture(in: viewportSize))
                    .simultaneousGesture(viewportMagnificationGesture())
                }

                if showVirtualKeyboard {
                    VirtualKeyboardBar(
                        onSendText: { text in
                            screenClient.sendText(text)
                        },
                        onSendKey: { key, modifiers in
                            screenClient.sendKey(key, modifiers: modifiers)
                        },
                        onSendHotkey: { keys in
                            screenClient.sendHotkey(keys)
                        },
                        onClose: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showVirtualKeyboard = false
                            }
                        }
                    )
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                }

                interactionToolbar
            }
        }
        // The stream exists only while this view is on screen (tab change, sheet close,
        // window occlusion and app deactivation are handled by ScreenStreamCoordinator).
        .onAppear {
            ScreenStreamCoordinator.shared.acquire(streamConsumerID, client: screenClient, settings: settings)
        }
        .onDisappear {
            ScreenStreamCoordinator.shared.release(streamConsumerID)
        }
        .onChange(of: settings) { newSettings in
            ScreenStreamCoordinator.shared.acquire(streamConsumerID, client: screenClient, settings: newSettings)
        }
    }

    // MARK: - Top Telemetry Strip

    private var telemetryHeaderBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(screenClient.isConnected ? BroBuddyTheme.emeraldReady : BroBuddyTheme.crimsonAlert)
                    .frame(width: 8, height: 8)
                Text(screenClient.isConnected ? "MAC DISPLAY LIVE" : "STREAM OFFLINE")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(BroBuddyTheme.textPrimary)
            }

            Spacer()

            Text("\(Int(screenClient.remoteScreenSize.width))×\(Int(screenClient.remoteScreenSize.height))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(BroBuddyTheme.textSecondary)

            Text(String(format: "%.1f FPS", screenClient.measuredFPS))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(BroBuddyTheme.cyanPrimary)

            Text("\(screenClient.latencyMs) ms")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(BroBuddyTheme.amberWarning)

            Button {
                if screenClient.isConnected {
                    screenClient.disconnect()
                } else {
                    screenClient.connect(using: settings)
                }
            } label: {
                Image(systemName: screenClient.isConnected ? "bolt.horizontal.fill" : "arrow.clockwise")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(BroBuddyTheme.cyanPrimary)
                    .padding(6)
                    .background(BroBuddyTheme.backgroundElevated)
                    .cornerRadius(6)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(BroBuddyTheme.backgroundPanel.opacity(0.95))
    }

    // MARK: - Bottom Control Toolbar

    private var interactionToolbar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                AppleSegmentedControl(
                    selection: $interactionMode,
                    items: ScreenInteractionMode.allCases.map { mode in
                        AppleSegmentedItem(mode, title: mode.shortLabel, icon: mode.systemIcon)
                    },
                    controlHeight: 34,
                    horizontalPadding: 12,
                    fullWidth: false
                )
                .padding(.vertical, 2)
            }

            if zoomScale > 1.01 || panOffset != .zero {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                        zoomScale = 1.0
                        committedZoomScale = 1.0
                        panOffset = .zero
                        committedPanOffset = .zero
                    }
                } label: {
                    Text("1:1")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(BroBuddyTheme.amberWarning)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(BroBuddyTheme.amberWarning.opacity(0.14))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(BroBuddyTheme.amberWarning.opacity(0.3), lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showVirtualKeyboard.toggle()
                }
            } label: {
                Image(systemName: showVirtualKeyboard ? "keyboard.fill" : "keyboard")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(showVirtualKeyboard ? BroBuddyTheme.backgroundDeep : BroBuddyTheme.cyanPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minHeight: 40)
                    .background(showVirtualKeyboard ? BroBuddyTheme.cyanPrimary : BroBuddyTheme.backgroundElevated)
                    .cornerRadius(10)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(BroBuddyTheme.backgroundPanel.opacity(0.95))
    }

    private var disconnectedPlaceholder: some View {
        VStack(spacing: 14) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.system(size: 44))
                .foregroundColor(BroBuddyTheme.cyanPrimary.opacity(0.75))

            Text("AWAITING MAC SCREEN STREAM")
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundColor(BroBuddyTheme.textPrimary)

            Text(settings.screenWebSocketURL?.absoluteString ?? "ws://127.0.0.1:20129/ws/screen")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(BroBuddyTheme.textSecondary)

            Button {
                screenClient.connect(using: settings)
            } label: {
                Text("CONNECT DISPLAY STREAM")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(BroBuddyTheme.backgroundDeep)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(BroBuddyTheme.cyanPrimary)
                    .cornerRadius(8)
            }
        }
        .padding(24)
    }

    // MARK: - HITL Bounding Box Highlight Overlay

    @ViewBuilder
    private func hitlHighlightOverlay(in viewportSize: CGSize) -> some View {
        if let approval = agentClient.activeApprovalModal,
           let bbox = approval.highlightBox,
           screenClient.remoteScreenSize.width > 0,
           screenClient.remoteScreenSize.height > 0 {
            let fitted = ViewportCoordinateMapper.fittedRect(
                for: screenClient.remoteScreenSize,
                in: viewportSize
            )
            let scaleX = fitted.width / screenClient.remoteScreenSize.width
            let scaleY = fitted.height / screenClient.remoteScreenSize.height

            let boxWidth = CGFloat(bbox.width) * scaleX
            let boxHeight = CGFloat(bbox.height) * scaleY
            let boxCenterX = fitted.minX + CGFloat(bbox.x) * scaleX + boxWidth / 2.0
            let boxCenterY = fitted.minY + CGFloat(bbox.y) * scaleY + boxHeight / 2.0

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(BroBuddyTheme.crimsonAlert, lineWidth: 2.5)
                    .background(BroBuddyTheme.crimsonAlert.opacity(0.18))
                    .frame(width: max(boxWidth, 24), height: max(boxHeight, 24))
                    .position(x: boxCenterX, y: boxCenterY)
            }
        }
    }

    // MARK: - Gestures

    private func performTap(at location: CGPoint, in viewportSize: CGSize) {
        guard let normalized = ViewportCoordinateMapper.normalizedPoint(
            from: location,
            in: viewportSize,
            remoteScreenSize: screenClient.remoteScreenSize,
            zoomScale: zoomScale,
            panOffset: panOffset
        ) else {
            return
        }

        spawnRipple(
            at: location,
            isRightClick: interactionMode == .rightClick
        )

        switch interactionMode {
        case .leftTap, .drag:
            screenClient.sendTap(normalizedPoint: normalized, button: .left, doubleClick: false)
        case .doubleTap:
            screenClient.sendTap(normalizedPoint: normalized, button: .left, doubleClick: true)
        case .rightClick:
            screenClient.sendRightClick(normalizedPoint: normalized)
        case .scroll, .panZoom:
            break
        }
    }

    private func viewportInteractiveGesture(in viewportSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let translationDist = hypot(value.translation.width, value.translation.height)
                switch interactionMode {
                case .panZoom:
                    panOffset = CGSize(
                        width: committedPanOffset.width + value.translation.width,
                        height: committedPanOffset.height + value.translation.height
                    )
                case .scroll:
                    if translationDist > 4 {
                        let dx = Int((-value.translation.width / 18.0).rounded())
                        let dy = Int((value.translation.height / 14.0).rounded())
                        screenClient.sendScroll(dx: dx, dy: dy)
                    }
                case .drag:
                    if dragStartNormalized == nil {
                        dragStartNormalized = ViewportCoordinateMapper.normalizedPoint(
                            from: value.startLocation,
                            in: viewportSize,
                            remoteScreenSize: screenClient.remoteScreenSize,
                            zoomScale: zoomScale,
                            panOffset: panOffset
                        )
                    }
                case .leftTap, .doubleTap, .rightClick:
                    if zoomScale > 1.05 && translationDist > 6 {
                        panOffset = CGSize(
                            width: committedPanOffset.width + value.translation.width,
                            height: committedPanOffset.height + value.translation.height
                        )
                    }
                }
            }
            .onEnded { value in
                let translationDist = hypot(value.translation.width, value.translation.height)
                switch interactionMode {
                case .panZoom:
                    committedPanOffset = panOffset
                case .scroll:
                    break
                case .drag:
                    if translationDist > 6,
                       let startNorm = dragStartNormalized,
                       let endNorm = ViewportCoordinateMapper.normalizedPoint(
                           from: value.location,
                           in: viewportSize,
                           remoteScreenSize: screenClient.remoteScreenSize,
                           zoomScale: zoomScale,
                           panOffset: panOffset
                       ) {
                        screenClient.sendDrag(from: startNorm, to: endNorm)
                    } else {
                        performTap(at: value.startLocation, in: viewportSize)
                    }
                    dragStartNormalized = nil
                case .leftTap, .doubleTap, .rightClick:
                    if zoomScale > 1.05 && translationDist > 8 {
                        committedPanOffset = panOffset
                    } else {
                        performTap(at: value.startLocation, in: viewportSize)
                    }
                }
            }
    }

    private func viewportMagnificationGesture() -> some Gesture {
        MagnificationGesture()
            .onChanged { scale in
                zoomScale = min(max(committedZoomScale * scale, 1.0), 4.5)
            }
            .onEnded { _ in
                committedZoomScale = zoomScale
                if zoomScale <= 1.02 {
                    zoomScale = 1.0
                    committedZoomScale = 1.0
                    panOffset = .zero
                    committedPanOffset = .zero
                }
            }
    }

    private func spawnRipple(at location: CGPoint, isRightClick: Bool) {
        let marker = TapRippleMarker(position: location, isRightClick: isRightClick)
        tapRipples.append(marker)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 420_000_000)
            tapRipples.removeAll { $0.id == marker.id }
        }
    }
}
