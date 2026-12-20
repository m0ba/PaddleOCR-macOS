import SwiftUI
import AppKit
import AVFoundation
import CoreGraphics
import UniformTypeIdentifiers
import Shared

// MARK: - Draggable four-corner perspective editor

struct BookCameraCanvasView: NSViewRepresentable {
    let controller: CameraCaptureController
    @Binding var quad: BookQuad
    var onEditingEnded: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator {
        var parent: BookCameraCanvasView
        weak var canvas: BookQuadNSView?

        init(_ parent: BookCameraCanvasView) { self.parent = parent }

        func bind(_ canvas: BookQuadNSView, controller: CameraCaptureController) {
            self.canvas = canvas
            canvas.onQuadChange = { [weak self] newQuad in
                self?.update(newQuad)
            }
            canvas.onEditingEnded = { [weak self] in
                self?.parent.onEditingEnded?()
            }
            controller.onPreviewFrame = { [weak canvas] image in
                canvas?.setFrameImage(image)
            }
            // The first frame may have arrived before SwiftUI created this
            // view. Pull the cached frame immediately instead of waiting for
            // a second sample (Xiaomi MiCamera can be slow to produce one).
            canvas.setFrameImage(controller.currentPreviewFrame())
        }

        func update(_ newQuad: BookQuad) {
            guard abs(parent.quad.topLeft.x - newQuad.topLeft.x) > 0.0005 ||
                    abs(parent.quad.topRight.y - newQuad.topRight.y) > 0.0005 ||
                    abs(parent.quad.bottomRight.x - newQuad.bottomRight.x) > 0.0005 ||
                    abs(parent.quad.bottomLeft.y - newQuad.bottomLeft.y) > 0.0005 ||
                    abs(parent.quad.topLeft.y - newQuad.topLeft.y) > 0.0005 ||
                    abs(parent.quad.topRight.x - newQuad.topRight.x) > 0.0005 ||
                    abs(parent.quad.bottomRight.y - newQuad.bottomRight.y) > 0.0005 ||
                    abs(parent.quad.bottomLeft.x - newQuad.bottomLeft.x) > 0.0005 else { return }
            DispatchQueue.main.async {
                self.parent.quad = newQuad
            }
        }
    }

    func makeNSView(context: Context) -> BookQuadNSView {
        let view = BookQuadNSView()
        context.coordinator.bind(view, controller: controller)
        view.setQuad(quad)
        return view
    }

    func updateNSView(_ nsView: BookQuadNSView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.bind(nsView, controller: controller)
        if !nsView.isDragging {
            nsView.setQuad(quad)
        }
    }
}

final class BookQuadNSView: NSView {
    var onQuadChange: ((BookQuad) -> Void)?
    var onEditingEnded: (() -> Void)?

    private(set) var isDragging = false
    private var frameImage: CGImage?
    private var imageSize: CGSize = .zero
    private var quad = BookQuad.default
    private var activeCorner: Int?
    private var dragStart = CGPoint.zero
    private var dragInitialQuad = BookQuad.default
    private var movingWholeQuad = false

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setFrameImage(_ image: CGImage?) {
        frameImage = image
        if let image {
            imageSize = CGSize(width: image.width, height: image.height)
        } else {
            imageSize = .zero
        }
        needsDisplay = true
    }

    func setQuad(_ q: BookQuad) {
        guard !isDragging else { return }
        if !quad.isApproximatelyEqual(to: q) {
            quad = q
            needsDisplay = true
        }
    }

    private func imageRect() -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return bounds }
        // The book viewfinder uses aspect-fill so it can be much taller than
        // the source 16:9 camera frame without introducing black bars.
        let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func viewPoint(for point: BookPoint) -> CGPoint {
        let ir = imageRect()
        return CGPoint(x: ir.minX + CGFloat(point.x) * ir.width, y: ir.minY + CGFloat(point.y) * ir.height)
    }

    private func normalized(_ point: CGPoint) -> BookPoint {
        let ir = imageRect()
        guard ir.width > 0, ir.height > 0 else { return BookPoint(x: 0, y: 0) }
        return BookPoint(
            x: min(1, max(0, Double((point.x - ir.minX) / ir.width))),
            y: min(1, max(0, Double((point.y - ir.minY) / ir.height)))
        )
    }

    private var cornerPoints: [BookPoint] {
        [quad.topLeft, quad.topRight, quad.bottomRight, quad.bottomLeft]
    }

    private func setCorner(_ index: Int, to raw: BookPoint) {
        var p = BookPoint(x: min(0.99, max(0.01, raw.x)), y: min(0.99, max(0.01, raw.y)))
        switch index {
        case 0:
            p.x = min(p.x, max(0.02, quad.topRight.x - 0.05))
            p.y = min(p.y, max(0.02, quad.bottomLeft.y - 0.05))
            quad.topLeft = p
        case 1:
            p.x = max(p.x, min(0.98, quad.topLeft.x + 0.05))
            p.y = min(p.y, max(0.02, quad.bottomRight.y - 0.05))
            quad.topRight = p
        case 2:
            p.x = max(p.x, min(0.98, quad.bottomLeft.x + 0.05))
            p.y = max(p.y, min(0.98, quad.topRight.y + 0.05))
            quad.bottomRight = p
        case 3:
            p.x = min(p.x, max(0.02, quad.bottomRight.x - 0.05))
            p.y = max(p.y, min(0.98, quad.topLeft.y + 0.05))
            quad.bottomLeft = p
        default: break
        }
    }

    private func hitCorner(_ point: CGPoint) -> Int? {
        var best: (Int, CGFloat)?
        for (index, p) in cornerPoints.enumerated() {
            let cp = viewPoint(for: p)
            let d = hypot(cp.x - point.x, cp.y - point.y)
            if d <= 24, d < (best?.1 ?? .greatestFiniteMagnitude) {
                best = (index, d)
            }
        }
        return best?.0
    }

    private func pointInsideQuad(_ point: CGPoint) -> Bool {
        let pts = cornerPoints.map(viewPoint(for:))
        var inside = false
        var j = pts.count - 1
        for i in pts.indices {
            let pi = pts[i], pj = pts[j]
            if ((pi.y > point.y) != (pj.y > point.y)) &&
                (point.x < (pj.x - pi.x) * (point.y - pi.y) / (pj.y - pi.y + 0.0001) + pi.x) {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard imageRect().contains(point) else { return }
        dragStart = point
        dragInitialQuad = quad
        if let corner = hitCorner(point) {
            activeCorner = corner
            movingWholeQuad = false
        } else if pointInsideQuad(point) {
            activeCorner = nil
            movingWholeQuad = true
        } else {
            return
        }
        isDragging = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let point = convert(event.locationInWindow, from: nil)
        let ir = imageRect()
        guard ir.width > 0, ir.height > 0 else { return }
        if let corner = activeCorner {
            setCorner(corner, to: normalized(point))
        } else if movingWholeQuad {
            let dx = Double((point.x - dragStart.x) / ir.width)
            let dy = Double((point.y - dragStart.y) / ir.height)
            let all = dragInitialQuad.points
            let minX = all.map(\.x).min() ?? 0
            let maxX = all.map(\.x).max() ?? 1
            let minY = all.map(\.y).min() ?? 0
            let maxY = all.map(\.y).max() ?? 1
            let clampedDX = min(0.01 - minX, max(0.99 - maxX, dx))
            let clampedDY = min(0.01 - minY, max(0.99 - maxY, dy))
            func shift(_ p: BookPoint) -> BookPoint { BookPoint(x: p.x + clampedDX, y: p.y + clampedDY) }
            quad = BookQuad(
                topLeft: shift(dragInitialQuad.topLeft),
                topRight: shift(dragInitialQuad.topRight),
                bottomRight: shift(dragInitialQuad.bottomRight),
                bottomLeft: shift(dragInitialQuad.bottomLeft)
            )
        }
        needsDisplay = true
        onQuadChange?(quad)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        activeCorner = nil
        movingWholeQuad = false
        onQuadChange?(quad)
        onEditingEnded?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let graphics = NSGraphicsContext.current?.cgContext else { return }
        graphics.setFillColor(NSColor.black.cgColor)
        graphics.fill(bounds)

        if let frameImage, bounds.width > 1, bounds.height > 1 {
            let iw = CGFloat(frameImage.width), ih = CGFloat(frameImage.height)
            if iw > 0, ih > 0 {
                let viewAspect = bounds.width / bounds.height
                let imageAspect = iw / ih
                var src = CGRect(x: 0, y: 0, width: iw, height: ih)
                if imageAspect > viewAspect {
                    let cropW = ih * viewAspect
                    src = CGRect(x: (iw - cropW) / 2, y: 0, width: cropW, height: ih)
                } else {
                    let cropH = iw / viewAspect
                    src = CGRect(x: 0, y: (ih - cropH) / 2, width: iw, height: cropH)
                }
                let image = NSImage(cgImage: frameImage, size: NSSize(width: iw, height: ih))
                image.draw(in: bounds, from: src, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.low])
            }
        }

        let ir = imageRect()
        guard ir.width > 2, ir.height > 2 else { return }
        let pts = cornerPoints.map(viewPoint(for:))
        let path = NSBezierPath()
        path.move(to: pts[0])
        for p in pts.dropFirst() { path.line(to: p) }
        path.close()

        // Darken everything outside the selected perspective region.
        let mask = NSBezierPath(rect: bounds)
        mask.append(path)
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.50).setFill()
        mask.fill()

        // Subtle guide lines help line up the page.
        NSColor.white.withAlphaComponent(0.22).setStroke()
        let guides = NSBezierPath()
        guides.lineWidth = 0.8
        let midTop = CGPoint(x: (pts[0].x + pts[1].x) / 2, y: (pts[0].y + pts[1].y) / 2)
        let midBottom = CGPoint(x: (pts[2].x + pts[3].x) / 2, y: (pts[2].y + pts[3].y) / 2)
        let midLeft = CGPoint(x: (pts[0].x + pts[3].x) / 2, y: (pts[0].y + pts[3].y) / 2)
        let midRight = CGPoint(x: (pts[1].x + pts[2].x) / 2, y: (pts[1].y + pts[2].y) / 2)
        guides.move(to: midTop); guides.line(to: midBottom)
        guides.move(to: midLeft); guides.line(to: midRight)
        guides.setLineDash([4, 4], count: 2, phase: 0)
        guides.stroke()

        let color: NSColor = quad.isUsable
            ? NSColor(calibratedRed: 0.08, green: 0.46, blue: 1.0, alpha: 1)
            : NSColor.systemRed
        // Dark under-stroke gives the border contrast against both paper and desk.
        path.lineWidth = 5
        NSColor.black.withAlphaComponent(0.28).setStroke()
        path.stroke()
        path.lineWidth = 2.2
        color.setStroke()
        path.stroke()

        for (index, cp) in pts.enumerated() {
            let outer = NSBezierPath(ovalIn: CGRect(x: cp.x - 8, y: cp.y - 8, width: 16, height: 16))
            NSColor.white.setFill()
            outer.fill()
            color.setStroke()
            outer.lineWidth = 2.3
            outer.stroke()
            let inner = NSBezierPath(ovalIn: CGRect(x: cp.x - 2.2, y: cp.y - 2.2, width: 4.4, height: 4.4))
            color.setFill()
            inner.fill()
            _ = index
        }
    }
}

private extension BookQuad {
    func isApproximatelyEqual(to other: BookQuad) -> Bool {
        let a = points
        let b = other.points
        for i in a.indices {
            if abs(a[i].x - b[i].x) > 0.0005 || abs(a[i].y - b[i].y) > 0.0005 { return false }
        }
        return true
    }
}

// MARK: - Main book scan window content

struct BookScanView: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var manager: BookScanManager
    @StateObject private var camera = CameraCaptureController()

    @State private var quad = BookQuad.default
    @State private var preciseMode = true
    @State private var captureTarget: BookCaptureTarget = .append
    @State private var isCapturing = false
    @State private var lastCaptureAt = Date.distantPast
    @State private var flashOpacity: Double = 0
    @State private var message = ""
    @State private var messageIsError = false
    @State private var pendingDeletePageID: String?
    @State private var showDeleteConfirm = false
    @State private var showNewDraftConfirm = false
    @State private var exportStatus = ""
    @State private var exportStatusTask: Task<Void, Never>?
    @State private var isExporting = false
    @State private var cornerSaveTask: Task<Void, Never>?
    @State private var activityToken: NSObjectProtocol?
    @State private var editRequest: MarkdownEditRequest?
    @State private var cameraStoppedForFinish = false

    private var session: BookSession? { manager.activeSession }

    private var isBackgroundFinishing: Bool {
        guard let session else { return false }
        return manager.finishingSessionID == session.id
    }

    var body: some View {
        ZStack {
            AppBackground()

            VStack(spacing: 8) {
                header
                mainContent
            }
            .padding(.horizontal, 12)
            .padding(.top, 7)
            .padding(.bottom, 11)
        }
        .frame(minWidth: 880, minHeight: 620)
        .ignoresSafeArea()
        .onAppear(perform: onAppear)
        .onDisappear(perform: onDisappear)
        .onChange(of: manager.activeSession?.id) { _, _ in
            syncFromSession()
        }
        .onChange(of: quad) { _, newValue in scheduleCornerSave(newValue) }
        .onChange(of: preciseMode) { _, newValue in manager.updateDefaultMode(newValue) }
        .onChange(of: app.isModelReady) { _, _ in manager.pumpQueueIfNeeded() }
        .alert("删除这一页？", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) { pendingDeletePageID = nil }
            Button("删除", role: .destructive) {
                if let id = pendingDeletePageID, !manager.deletePage(id) {
                    setMessage("当前页正在识别，暂时不能删除", error: true)
                }
                pendingDeletePageID = nil
            }
        } message: {
            Text("这一页的解析内容会从整本书中移除，操作不可撤销。")
        }
        .alert("新建整书？", isPresented: $showNewDraftConfirm) {
            Button("取消", role: .cancel) {}
            Button("新建") {
                manager.beginDraft()
                captureTarget = .append
                message = ""
                restartCameraIfNeeded()
            }
        } message: {
            Text("当前整书会保留在历史记录中，之后可以继续扫描或查看。")
        }
        .onExitCommand { BookScanPanelController.shared.close() }
        .sheet(item: $editRequest) { request in
            MarkdownEditorSheet(title: request.title, initialText: request.initialText, onSave: request.onSave)
        }
        .overlay(alignment: .bottom) {
            if !exportStatus.isEmpty {
                Text(exportStatus)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.appLabel)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule(style: .continuous))
                    .overlay(Capsule(style: .continuous).strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.7))
                    .shadow(color: .black.opacity(0.14), radius: 8, x: 0, y: 3)
                    .padding(.bottom, 12)
            }
        }
    }

    // MARK: Header

    private var mainContent: some View {
        GeometryReader { geo in
            let gap: CGFloat = 10
            let usable = max(0, geo.size.width - gap)
            let leftWidth = usable * 0.5
            let rightWidth = usable - leftWidth
            HStack(alignment: .top, spacing: gap) {
                leftPane
                    .frame(width: leftWidth)
                    .frame(maxHeight: .infinity)
                rightPane
                    .frame(width: rightWidth)
                    .frame(maxHeight: .infinity)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 7) {
            ZStack {
                WindowDragHandle()
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.appSecondary.opacity(0.62))
                    .allowsHitTesting(false)
            }
            .frame(width: 18, height: 28)
            .help("拖动窗口")

            IconTile(systemName: "book.closed.fill", size: 29, colors: [.appAccent, .appIndigo])
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text("整书扫描")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appLabel)
                    if let session {
                        Text(session.title)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.appSecondary)
                            .lineLimit(1)
                        Button {
                            promptRename()
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color.appSecondary)
                        }
                        .buttonStyle(.plain)
                        .help("重命名整书")
                    }
                }
                Text(session == nil ? "固定四角，翻页后连续拍摄；原照片不保存" : "边拍边解析，已拍内容即时写入本地")
                    .font(.system(size: 9.3))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                BookHistoryPanelController.shared.show(app: app)
            } label: {
                Label("历史", systemImage: "folder")
            }
            .buttonStyle(SecondaryButtonStyle())
            .help("打开整书历史记录")
            if session != nil {
                Button {
                    if manager.activeSession?.pages.isEmpty == true {
                        manager.beginDraft()
                        restartCameraIfNeeded()
                    } else {
                        showNewDraftConfirm = true
                    }
                } label: {
                    Label("新建", systemImage: "plus")
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(manager.isWorking)
                .help("新建一本整书（旧记录会保留）")
            }
            Button {
                BookScanPanelController.shared.close()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.appSecondary)
                    .frame(width: 26, height: 26)
                    .background(Color.appCard, in: Circle())
                    .overlay(Circle().strokeBorder(Color.appSeparator.opacity(0.6), lineWidth: 0.7))
            }
            .buttonStyle(.plain)
            .help("关闭整书扫描")
            .accessibilityLabel("关闭整书扫描")
        }
    }

    // MARK: Left: parsed content

    private var leftPane: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 6) {
                Text("解析内容")
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                Spacer(minLength: 4)
                if let session {
                    Button {
                        copyBookMarkdown()
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.appSecondary)
                            .frame(width: 26, height: 26)
                            .background(Color.appCard, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(session.resolvedCount == 0)
                    .help("复制整书 Markdown")
                    Menu {
                        Button("导出 Markdown…") { exportActiveBook("md") }
                        Button("导出自包含 HTML…") { exportActiveBook("html") }
                        Divider()
                        Button("导出 Word…") { exportActiveBook("docx") }
                        Button("导出 PDF…") { exportActiveBook("pdf") }
                    } label: {
                        Label("导出整书", systemImage: "square.and.arrow.up")
                            .font(.system(size: 10.2, weight: .semibold))
                            .foregroundStyle(Color.appLabel)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(Color.appCard, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.appSeparator.opacity(0.66), lineWidth: 0.7))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(session.resolvedCount == 0 || isExporting)
                }
            }

            statusRow

            ScrollView(.vertical, showsIndicators: true) {
                if let session, !session.pages.isEmpty {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(session.pages.enumerated()), id: \.element.id) { index, page in
                            BookPageCard(
                                page: page,
                                index: index,
                                sessionID: session.id,
                                isReplaceTarget: captureTarget == .replace(page.id),
                                isInsertTarget: captureTarget == .insertAfter(page.id),
                                onEdit: {
                                    editRequest = MarkdownEditRequest(
                                        title: "编辑第 \(index + 1) 页",
                                        initialText: page.markdown,
                                        onSave: { updated in
                                            _ = manager.updatePageMarkdown(pageID: page.id, markdown: updated)
                                        }
                                    )
                                },
                                onReplace: { armCaptureTarget(.replace(page.id), label: "下一张将替换第 \(index + 1) 页") },
                                onInsert: { armCaptureTarget(.insertAfter(page.id), label: "下一张将插入到第 \(index + 1) 页后") },
                                onRetry: { retryPage(page) },
                                onDelete: {
                                    pendingDeletePageID = page.id
                                    showDeleteConfirm = true
                                }
                            )
                        }
                    }
                    .padding(.bottom, 4)
                } else {
                    emptyBookView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if let session, !session.pages.isEmpty {
                HStack(spacing: 6) {
                    if captureTarget != .append {
                        Button {
                            captureTarget = .append
                            message = ""
                        } label: {
                            Label("取消替换/插入", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                    Spacer(minLength: 0)
                    Text("整书 \(session.pages.count) 页 · 已解析 \(session.resolvedCount) 页")
                        .font(.system(size: 9.2, weight: .medium))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(Color.appCard.opacity(0.90))
                .shadow(color: .black.opacity(0.045), radius: 10, x: 0, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.appSeparator.opacity(0.58), lineWidth: 0.8)
        )
    }

    private var statusRow: some View {
        HStack(alignment: .center, spacing: 5) {
            Circle()
                .fill(modelStatusColor)
                .frame(width: 6.5, height: 6.5)
            Text(modelStatusTitle)
                .font(.system(size: 10.4, weight: .semibold, design: .rounded))
                .foregroundStyle(modelStatusColor)
                .lineLimit(1)
            if let session {
                Text("已拍 \(session.pages.count) · 已解析 \(session.resolvedCount) · 排队 \(session.pendingCount)")
                    .font(.system(size: 10.1, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            Spacer(minLength: 2)
            if manager.isWorking {
                ProgressView().controlSize(.small).scaleEffect(0.52).frame(width: 10, height: 10)
                Text(manager.activeStatusMessage.isEmpty ? "正在识别…" : manager.activeStatusMessage)
                    .font(.system(size: 9.2, weight: .medium))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if modelNeedsAction {
                Button(modelActionTitle) {
                    performModelAction()
                }
                .font(.system(size: 9.4, weight: .semibold))
                .foregroundStyle(Color.appAccent)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 7)
        .frame(height: 25)
        .background(Color.appBackground.opacity(0.54), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.appSeparator.opacity(0.42), lineWidth: 0.7))
    }

    private var modelStatusTitle: String {
        if !app.helperReady { return "本地引擎准备中" }
        if !app.requiredModelsReady { return "模型未下载" }
        if !app.modelOn { return "模型未启动" }
        if app.isPrewarming || !app.isPrewarmed { return "模型启动中" }
        if app.modelError != nil { return "模型启动失败" }
        return "模型已就绪"
    }

    private var modelStatusColor: Color {
        if !app.helperReady || !app.requiredModelsReady || app.modelOn && (app.isPrewarming || !app.isPrewarmed) || app.modelError != nil {
            return .orange
        }
        if app.modelOn && app.isPrewarmed { return .appTeal }
        return app.helperReady ? Color.appSecondary.opacity(0.85) : .orange
    }

    private var modelNeedsAction: Bool {
        app.helperReady && (!app.requiredModelsReady || !app.modelOn || (!app.isPrewarmed && !app.isPrewarming) || app.modelError != nil)
    }

    private var modelActionTitle: String {
        if !app.requiredModelsReady { return "去下载" }
        if app.modelError != nil { return "重试" }
        return "启动模型"
    }

    private func performModelAction() {
        if !app.requiredModelsReady {
            app.selectedTab = .models
            NSApp.windows.first(where: { $0.title == "PaddleOCR" })?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        if app.modelError != nil || !app.modelOn {
            app.startModel()
        }
    }

    private var emptyBookView: some View {
        let started = session != nil
        return VStack(spacing: 11) {
            Image(systemName: started ? "viewfinder" : "book.closed")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Color.appAccent)
                .frame(width: 72, height: 72)
                .background(Color.appAccent.opacity(0.09), in: RoundedRectangle(cornerRadius: 21, style: .continuous))
            Text(started ? "识别范围已固定" : "还没有解析内容")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(Color.appLabel)
            Text(started
                 ? "翻页后点击右侧「拍下一页」即可开始。\n第一张解析完成后，会立即显示在这里并自动保存。"
                 : "在右侧拖动四个蓝点，对齐书页四角，然后点击「按此范围开始扫描」。\n之后每翻一页，点一次「拍下一页」即可。")
                .font(.system(size: 11.2))
                .foregroundStyle(Color.appSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 370)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Label("四角透视校正", systemImage: "perspective")
                Label("逐页持久化", systemImage: "internaldrive")
                Label("原照片不保存", systemImage: "hand.raised.fill")
            }
            .font(.system(size: 9.6, weight: .medium))
            .foregroundStyle(Color.appSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 58)
    }

    // MARK: Right: camera and controls

    private var rightPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            modeAndDeviceRow
            viewfinder
            controlArea
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(Color.appCard.opacity(0.90))
                .shadow(color: .black.opacity(0.045), radius: 10, x: 0, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.appSeparator.opacity(0.58), lineWidth: 0.8)
        )
    }

    private var modeAndDeviceRow: some View {
        HStack(spacing: 6) {
            PillSegmentedControl(options: [true, false], selection: $preciseMode) { enabled in
                enabled ? "精准解析" : "极速 OCR"
            }
            .help("精准解析：识别版面、表格、公式和图片（默认）\n极速 OCR：只做文字识别，约快 1.8–2.0 倍。\n切换只影响之后新拍的页面，不会改动已解析内容。")

            Spacer(minLength: 2)

            Menu {
                if camera.devices.isEmpty {
                    Text("未发现摄像头")
                } else {
                    ForEach(camera.devices) { device in
                        Button {
                            camera.selectDevice(device.id)
                        } label: {
                            HStack {
                                Text(device.name)
                                if device.id == camera.selectedDeviceID { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
                Divider()
                Button("刷新设备") {
                    camera.refreshDevices()
                    camera.activateCameraIfAuthorized()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "video.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text(currentDeviceName)
                        .font(.system(size: 10.2, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7.5, weight: .bold))
                        .opacity(0.62)
                }
                .foregroundStyle(Color.appLabel)
                .padding(.horizontal, 7)
                .frame(height: 28)
                .background(Color.appCard, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.appSeparator.opacity(0.68), lineWidth: 0.7))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button {
                camera.refreshDevices()
                camera.activateCameraIfAuthorized()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.appSecondary)
                    .frame(width: 28, height: 28)
                    .background(Color.appCard, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.appSeparator.opacity(0.68), lineWidth: 0.7))
            }
            .buttonStyle(.plain)
            .help("刷新摄像头设备")
        }
    }

    private var currentDeviceName: String {
        if let device = camera.devices.first(where: { $0.id == camera.selectedDeviceID }) {
            return device.name
        }
        return camera.devices.isEmpty ? "选择摄像头" : "选择设备"
    }

    private var viewfinder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.black)
            if isBackgroundFinishing {
                backgroundFinishingPlaceholder
            } else if camera.authState == .authorized {
                BookCameraCanvasView(controller: camera, quad: $quad) {
                    scheduleCornerSave(quad)
                }
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                if !camera.hasFrame {
                    waitingForCameraOverlay
                }
            } else {
                cameraPlaceholder
            }

            if camera.hasFrame, camera.previewSize.width > 0 {
                VStack {
                    HStack {
                        Label("固定识别范围", systemImage: "viewfinder")
                            .font(.system(size: 9.2, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.90))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.42), in: Capsule(style: .continuous))
                        Spacer()
                        if !quad.isUsable {
                            Text("四角顺序不正确")
                                .font(.system(size: 9.2, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.red.opacity(0.76), in: Capsule(style: .continuous))
                        } else {
                            Button {
                                resetQuad()
                            } label: {
                                Label("重置", systemImage: "arrow.counterclockwise")
                                    .font(.system(size: 9.2, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.black.opacity(0.42), in: Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help("恢复四角识别范围")
                        }
                    }
                    .padding(8)
                    Spacer()
                    if !camera.frameWarning.isEmpty {
                        Text(camera.frameWarning)
                            .font(.system(size: 9.2, weight: .medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(.orange.opacity(0.78), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .padding(9)
                    }
                }
            }

            Color.white
                .opacity(flashOpacity)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, minHeight: 320, idealHeight: 555, maxHeight: 555)
        .layoutPriority(1)
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.appSeparator.opacity(0.62), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 4)
    }

    @ViewBuilder
    private var cameraPlaceholder: some View {
        VStack(spacing: 8) {
            switch camera.authState {
            case .idle:
                Image(systemName: "camera.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                Text("开启摄像头")
                    .font(.system(size: 13.2, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Button("启用摄像头") { enableCamera() }
                    .buttonStyle(PrimaryButtonStyle())
            case .requesting:
                ProgressView().controlSize(.small).tint(.white)
                Text("请在系统弹窗中允许访问摄像头…")
                    .font(.system(size: 11.2, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
            case .denied:
                Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("摄像头权限未开启")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Button("打开系统设置") { camera.openCameraSettings() }
                    .buttonStyle(SecondaryButtonStyle())
            case .noDevice:
                Image(systemName: "video.slash.fill")
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Text("未发现可用摄像头")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text("请连接内置、USB、连续互通或虚拟摄像头后刷新")
                    .font(.system(size: 9.4))
                    .foregroundStyle(.white.opacity(0.62))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
            case .failed(let error):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("摄像头无法启动")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text(error)
                    .font(.system(size: 9.3))
                    .foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
            case .authorized:
                ProgressView().controlSize(.small).tint(.white)
                Text("正在获取摄像头画面…")
                    .font(.system(size: 10.8, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.84))
                if !camera.frameWarning.isEmpty {
                    Text(camera.frameWarning)
                        .font(.system(size: 9.2))
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }
            }
        }
    }

    private var waitingForCameraOverlay: some View {
        VStack(spacing: 7) {
            ProgressView().controlSize(.small).tint(.white)
            Text("正在获取摄像头画面…")
                .font(.system(size: 10.8, weight: .semibold))
                .foregroundStyle(.white.opacity(0.90))
            if !camera.frameWarning.isEmpty {
                Text(camera.frameWarning)
                    .font(.system(size: 9.2))
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
                    .fixedSize(horizontal: false, vertical: true)
                Button("重新连接") { enableCamera() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var backgroundFinishingPlaceholder: some View {
        VStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(.white)
            Text("摄像头已关闭")
                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.95))
            Text("剩余 \(session?.pendingCount ?? 0) 页正在后台解析…")
                .font(.system(size: 10.2, weight: .medium))
                .foregroundStyle(.white.opacity(0.68))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controlArea: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let session {
                if case .replace(let id) = captureTarget,
                   let index = session.pages.firstIndex(where: { $0.id == id }) {
                    targetBanner(text: "下一张将替换第 \(index + 1) 页", icon: "arrow.triangle.2.circlepath")
                } else if case .insertAfter(let id) = captureTarget {
                    let after = id.flatMap { target in session.pages.firstIndex(where: { $0.id == target }).map { $0 + 1 } }
                    targetBanner(text: after.map { "下一张将插入到第 \($0) 页后" } ?? "下一张将追加到末尾", icon: "plus.rectangle.on.rectangle")
                }

                Button(action: capturePhoto) {
                    HStack(spacing: 8) {
                        if isCapturing {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: "camera.fill")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(shutterTitle(for: session))
                            .font(.system(size: 13.2, weight: .bold, design: .rounded))
                        if !session.isCompleted {
                            Text("空格")
                                .font(.system(size: 8.6, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.72))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(.white.opacity(0.14), in: Capsule(style: .continuous))
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 39)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: shutterEnabled(for: session) ? [.appAccent, .appAccent.opacity(0.84)] : [Color.gray.opacity(0.48), Color.gray.opacity(0.36)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .shadow(color: shutterEnabled(for: session) ? Color.appAccent.opacity(0.25) : .clear, radius: 8, x: 0, y: 4)
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(!shutterEnabled(for: session))
                .keyboardShortcut(.space, modifiers: [])
                .help(cameraHint(for: session))

                HStack(spacing: 6) {
                    Button {
                        if let last = session.pages.last {
                            pendingDeletePageID = last.id
                            showDeleteConfirm = true
                        }
                    } label: {
                        Label("撤销上一页", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(session.pages.isEmpty || manager.isWorking || isBackgroundFinishing)

                    Spacer(minLength: 0)

                    if session.isCompleted {
                        Button {
                            BookDocumentPanelController.shared.show(app: app, sessionID: session.id)
                        } label: {
                            Label("查看整书", systemImage: "doc.text.magnifyingglass")
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    } else {
                        Button {
                            finishBook(session)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isBackgroundFinishing ? "gearshape.2.fill" : "checkmark.seal.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(isBackgroundFinishing ? "后台解析中" : "完成整书")
                                    .font(.system(size: 11.2, weight: .semibold))
                                if session.pendingCount > 0 {
                                    Text("\(session.pendingCount) 页")
                                        .font(.system(size: 8.8, weight: .semibold, design: .rounded))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1.5)
                                        .background(Color.appAccent.opacity(0.14), in: Capsule(style: .continuous))
                                }
                            }
                            .foregroundStyle(session.pages.isEmpty ? Color.appSecondary : Color.appAccent)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(Color.appAccent.opacity(session.pages.isEmpty ? 0.04 : 0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.appAccent.opacity(session.pages.isEmpty ? 0.14 : 0.35), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .disabled(session.pages.isEmpty || isCapturing || isBackgroundFinishing)
                        .help(session.pendingCount > 0 ? "停止摄像头，保持整书扫描窗口，剩余页面在后台继续解析" : "完成整书并打开整书文档")
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Button {
                        resetQuad()
                    } label: {
                        Label("重置四角", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    Spacer(minLength: 0)
                    Text("拖动四角，让纸边与蓝线重合")
                        .font(.system(size: 9.2, weight: .medium))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(1)
                }

                Button {
                    startBookScan()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "viewfinder")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("按此范围开始扫描")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 39)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: canStartScanning ? [.appAccent, .appAccent.opacity(0.84)] : [Color.gray.opacity(0.48), Color.gray.opacity(0.36)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .shadow(color: canStartScanning ? Color.appAccent.opacity(0.25) : .clear, radius: 8, x: 0, y: 4)
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(!canStartScanning)
                .help(canStartScanning ? "确认四角范围并开始整书扫描" : "等待摄像头画面，并确保四角顺序正确")
            }

            HStack(spacing: 5) {
                Image(systemName: manager.isWorking ? "info.circle.fill" : "lock.shield.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(manager.isWorking ? Color.appAccent : Color.appTeal)
                Text(footerHint)
                    .font(.system(size: 9.0))
                    .foregroundStyle(messageIsError ? .red : Color.appSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var canStartScanning: Bool {
        camera.hasFrame && quad.isUsable && !isCapturing
    }

    private var footerHint: String {
        if messageIsError, !message.isEmpty { return message }
        if isBackgroundFinishing {
            return "摄像头已关闭，剩余 \(session?.pendingCount ?? 0) 页正在后台解析；完成后自动打开整书文档。"
        }
        if let session, session.isCompleted {
            return cameraStoppedForFinish
                ? "整书已完成，摄像头已关闭；点「启用摄像头」可继续追加或重拍。"
                : "整书已完成，可随时查看或导出；点「新建」开始下一本。"
        }
        if !message.isEmpty { return message }
        if manager.isWorking { return manager.activeStatusMessage.isEmpty ? "正在识别当前页…" : manager.activeStatusMessage }
        if let session {
            if session.pendingCount > 0 {
                return "可点「完成整书」停止摄像头，剩余页面会在后台继续解析。"
            }
            return "下一页拍完后可继续调整四角；调整只影响之后新拍的页面。"
        }
        return "四角可拖动；开始后仍可随时微调，原照片不会保存。"
    }

    private func shutterTitle(for session: BookSession) -> String {
        switch captureTarget {
        case .append:
            return session.isCompleted ? "继续追加一页" : "拍下一页"
        case .replace(let id):
            if let index = session.pages.firstIndex(where: { $0.id == id }) { return "拍照并替换第 \(index + 1) 页" }
            return "拍照并替换"
        case .insertAfter:
            return "拍照并插入"
        }
    }

    private func shutterEnabled(for session: BookSession) -> Bool {
        guard !cameraStoppedForFinish, !isBackgroundFinishing else { return false }
        guard camera.hasFrame, quad.isUsable, !isCapturing else { return false }
        if Date().timeIntervalSince(lastCaptureAt) < 0.55 { return false }
        return true
    }

    private func cameraHint(for session: BookSession) -> String {
        if isBackgroundFinishing { return "剩余页面正在后台解析" }
        if camera.authState == .idle { return "请先点击取景框中的「启用摄像头」" }
        if !camera.hasFrame { return "等待摄像头画面" }
        if !quad.isUsable { return "四角顺序不正确，请调整后再拍" }
        return "点击拍照（空格）"
    }

    private func targetBanner(text: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.orange)
            Text(text)
                .font(.system(size: 9.8, weight: .semibold))
                .foregroundStyle(Color.appLabel)
                .lineLimit(1)
            Spacer(minLength: 2)
            Button {
                captureTarget = .append
                message = ""
                messageIsError = false
            } label: {
                Text("取消")
                    .font(.system(size: 9.2, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.orange.opacity(0.30), lineWidth: 0.7))
    }

    // MARK: Actions

    private func onAppear() {
        syncFromSession()
        camera.observeSessionErrors()
        camera.refreshDevices()
        camera.disarmCamera()
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "整书扫描进行中"
        )
        manager.pumpQueueIfNeeded()
    }

    private func onDisappear() {
        cornerSaveTask?.cancel()
        if session != nil { manager.updateQuad(quad) }
        camera.stopAll()
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
        manager.flush()
    }

    private func syncFromSession() {
        guard let session else { return }
        quad = session.quad
        preciseMode = session.defaultUseLayoutDetection
    }

    private func scheduleCornerSave(_ newQuad: BookQuad) {
        guard manager.activeSession != nil else { return }
        cornerSaveTask?.cancel()
        cornerSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard !Task.isCancelled else { return }
            manager.updateQuad(newQuad)
        }
    }

    private func resetQuad() {
        quad = BookQuad.default
        if manager.activeSession != nil {
            manager.updateQuad(quad)
        }
    }

    private func startBookScan() {
        guard canStartScanning else { return }
        do {
            _ = try manager.startNewSession(quad: quad, useLayoutDetection: preciseMode)
            captureTarget = .append
            setMessage("识别范围已固定；翻页后点「拍下一页」。", error: false)
        } catch {
            setMessage(error.localizedDescription, error: true)
        }
    }

    private func armCaptureTarget(_ target: BookCaptureTarget, label: String) {
        guard !manager.isWorking else {
            setMessage("当前页正在识别，请稍候再操作", error: true)
            return
        }
        captureTarget = target
        setMessage(label + "，取景后点快门。", error: false)
    }

    private func retryPage(_ page: BookPage) {
        do {
            try manager.retryPage(page.id)
            setMessage("已重新加入识别队列", error: false)
        } catch {
            setMessage(error.localizedDescription, error: true)
        }
    }

    private func capturePhoto() {
        guard let session = manager.activeSession, !isCapturing else { return }
        if camera.authState == .idle {
            setMessage("请先点击取景框中的「启用摄像头」", error: false)
            return
        }
        guard camera.hasFrame else {
            setMessage("摄像头画面尚未就绪", error: true)
            return
        }
        guard quad.isUsable else {
            setMessage("四角顺序不正确，请调整后再拍", error: true)
            return
        }
        guard Date().timeIntervalSince(lastCaptureAt) >= 0.55 else { return }

        let target = captureTarget
        let snapshotQuad = quad
        let useLayout = preciseMode
        let profileName = app.activeProfileName
        let layoutModel = app.activeProfile?.layoutModelName ?? ""
        isCapturing = true
        message = ""
        messageIsError = false

        camera.grabFrame(networkMode: false) { result in
            switch result {
            case .failure(let error):
                isCapturing = false
                setMessage("拍照失败：\(error.localizedDescription)", error: true)
            case .success(let frame):
                DispatchQueue.global(qos: .userInitiated).async {
                    let corrected = BookPerspectiveCorrector.correct(frame, quad: snapshotQuad)
                    let data = corrected.flatMap { BookPerspectiveCorrector.jpegData(from: $0) }
                    DispatchQueue.main.async {
                        guard let data else {
                            isCapturing = false
                            setMessage("透视校正失败，请调整四角后重试", error: true)
                            return
                        }
                        do {
                            let page = try manager.acceptCapturedPage(
                                jpegData: data,
                                target: target,
                                useLayoutDetection: useLayout,
                                profileName: profileName,
                                layoutModel: layoutModel
                            )
                            let index = manager.activeSession?.pages.firstIndex(where: { $0.id == page.id }) ?? 0
                            switch target {
                            case .append:
                                setMessage("第 \(index + 1) 页已拍入，正在排队解析。", error: false)
                            case .replace:
                                setMessage("第 \(index + 1) 页已更换，等待重新解析。", error: false)
                            case .insertAfter:
                                setMessage("已插入新页（第 \(index + 1) 页），正在排队解析。", error: false)
                            }
                            captureTarget = .append
                            lastCaptureAt = Date()
                            flash()
                        } catch {
                            setMessage(error.localizedDescription, error: true)
                        }
                        isCapturing = false
                    }
                }
            }
        }
        _ = session
    }

    private func flash() {
        withAnimation(.easeOut(duration: 0.06)) { flashOpacity = 0.58 }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 95_000_000)
            withAnimation(.easeOut(duration: 0.16)) { flashOpacity = 0 }
        }
    }

    private func setMessage(_ text: String, error: Bool) {
        message = text
        messageIsError = error
    }

    private func promptRename() {
        guard let session = manager.activeSession else { return }
        let alert = NSAlert()
        alert.messageText = "重命名整书"
        alert.informativeText = "名称会显示在历史记录和导出文件标题中。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 290, height: 24))
        field.stringValue = session.title
        alert.accessoryView = field
        if alert.runModal() == .alertFirstButtonReturn {
            manager.renameActiveSession(field.stringValue)
        }
    }

    private func resetCameraForManualStart() {
        cameraStoppedForFinish = false
        camera.refreshDevices()
        camera.disarmCamera()
    }

    private func restartCameraIfNeeded() {
        resetCameraForManualStart()
    }

    private func enableCamera() {
        cameraStoppedForFinish = false
        camera.refreshDevices()
        camera.requestCameraAccess()
    }

    private func finishBook(_ session: BookSession) {
        guard !session.pages.isEmpty else {
            setMessage("至少先拍一页，再完成整书", error: true)
            return
        }
        if session.pages.contains(where: { $0.status == .failed }) {
            setMessage("还有识别失败的页面，请先重试、重拍或删除后再完成整书", error: true)
            return
        }
        if session.pendingCount == 0 {
            if manager.completeSession() {
                BookDocumentPanelController.shared.show(app: app, sessionID: session.id)
            } else {
                setMessage("整书保存失败，请稍后重试", error: true)
            }
            return
        }
        guard app.isModelReady else {
            setMessage(app.modelOn ? "模型正在启动，请等待就绪后再完成整书" : "还有 \(session.pendingCount) 页待解析，请先启动本地模型", error: true)
            return
        }
        if manager.beginBackgroundFinish() {
            camera.disarmCamera()
            cameraStoppedForFinish = true
            setMessage("摄像头已关闭，剩余 \(session.pendingCount) 页正在后台解析…", error: false)
        } else {
            setMessage("暂时无法进入后台完成，请稍后重试", error: true)
        }
    }

    private func copyBookMarkdown() {
        let text = manager.combinedMarkdown()
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        app.showToast("已复制整书 Markdown")
        flashExportStatus("已复制 Markdown")
    }

    private func exportActiveBook(_ format: String) {
        guard let session = manager.activeSession, session.resolvedCount > 0, !isExporting else { return }
        let panel = NSSavePanel()
        let base = session.title
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        switch format {
        case "md":
            panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
            panel.nameFieldStringValue = "\(base).md"
        case "html":
            panel.allowedContentTypes = [.html]
            panel.nameFieldStringValue = "\(base).html"
        case "docx":
            panel.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
            panel.nameFieldStringValue = "\(base).docx"
        default:
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = "\(base).pdf"
        }
        panel.title = "导出整书"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        if format == "md" {
            do {
                let text = manager.combinedMarkdown()
                try (text + "\n").write(to: url, atomically: true, encoding: .utf8)
                app.showToast("已导出 Markdown")
                flashExportStatus("已导出 Markdown")
            } catch {
                setMessage("导出失败：\(error.localizedDescription)", error: true)
            }
            return
        }

        isExporting = true
        flashExportStatus("正在导出…")
        BookExportService.export(session: session, format: format, output: url) { result in
            isExporting = false
            switch result {
            case .success:
                flashExportStatus("已导出")
                app.showToast("整书导出完成")
            case .failure(let error):
                flashExportStatus("导出失败")
                setMessage("导出失败：\(error.localizedDescription)", error: true)
            }
        }
    }

    private func flashExportStatus(_ text: String) {
        exportStatusTask?.cancel()
        exportStatus = text
        if text == "正在导出…" { return }
        exportStatusTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            exportStatus = ""
        }
    }
}

// MARK: - Individual page card

private struct BookPageCard: View {
    let page: BookPage
    let index: Int
    let sessionID: String
    let isReplaceTarget: Bool
    let isInsertTarget: Bool
    let onEdit: () -> Void
    let onReplace: () -> Void
    let onInsert: () -> Void
    let onRetry: () -> Void
    let onDelete: () -> Void

    private var baseDir: String {
        BookWorkspaceStore.pageDir(sessionID: sessionID, pageID: page.id).path
    }

    private var isHighlighted: Bool { isReplaceTarget || isInsertTarget }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow
            Rectangle()
                .fill(Color.appSeparator.opacity(0.38))
                .frame(height: 0.7)
            pageContent
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.appCard.opacity(0.86)))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isHighlighted ? Color.orange.opacity(0.72) : Color.appSeparator.opacity(0.52),
                    lineWidth: isHighlighted ? 1.4 : 0.8
                )
        )
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 6) {
            headerBadges
            Spacer(minLength: 2)
            headerActions
        }
        .padding(.horizontal, 9)
        .frame(height: 34)
        .background(isHighlighted ? Color.orange.opacity(0.10) : Color.appBackground.opacity(0.42))
    }

    private var headerBadges: some View {
        HStack(spacing: 5) {
            Text("第 \(index + 1) 页")
                .font(.system(size: 11.4, weight: .bold, design: .rounded))
                .foregroundStyle(Color.appLabel)
            StatusBadge(text: page.status.title, color: statusColor, showsDot: page.status == .recognizing || page.status == .queued)
            if page.status == .done && !page.useLayoutDetection {
                StatusBadge(text: "极速 OCR", color: .orange, showsDot: false)
            }
        }
    }

    @ViewBuilder
    private var headerActions: some View {
        if page.status == .done || page.status == .failed {
            Text(String(format: "%.1f 秒", max(0, page.elapsed)))
                .font(.system(size: 9.2, weight: .medium, design: .rounded))
                .foregroundStyle(Color.appSecondary)
            Button(action: onEdit) {
                Label("编辑", systemImage: "pencil")
                    .font(.system(size: 9.3, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background(Color.appAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("编辑第 \(index + 1) 页的 Markdown 内容")
            Button(action: onReplace) {
                Label("重拍替换", systemImage: "camera.fill")
                    .font(.system(size: 9.3, weight: .semibold))
                    .foregroundStyle(isReplaceTarget ? Color.white : Color.appAccent)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(
                        (isReplaceTarget ? Color.appAccent : Color.appAccent.opacity(0.10)),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help("重新拍这一页，只替换第 \(index + 1) 页")
        }
        pageMenu
    }

    private var pageMenu: some View {
        Menu {
            Button("在后面补拍一页") { onInsert() }
            if page.status == .failed, page.queueFile != nil {
                Button("重试识别") { onRetry() }
            }
            Divider()
            Button("删除此页", role: .destructive) { onDelete() }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Color.appSecondary)
                .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("更多页面操作")
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page.status {
        case .done:
            if page.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("（本页未识别到文字，可重拍替换）")
                    .font(.system(size: 10.8))
                    .foregroundStyle(Color.appSecondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                MarkdownDocumentView(markdown: page.markdown, baseDir: baseDir)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        case .queued:
            HStack(spacing: 7) {
                Image(systemName: "clock")
                    .foregroundStyle(Color.appAccent)
                Text("等待前面的页面识别完成…")
                    .font(.system(size: 10.8))
                    .foregroundStyle(Color.appSecondary)
                Spacer(minLength: 0)
            }
            .padding(12)
        case .recognizing:
            HStack(spacing: 7) {
                ProgressView().controlSize(.small).scaleEffect(0.68)
                Text("正在识别这一页，结果会自动显示在这里…")
                    .font(.system(size: 10.8))
                    .foregroundStyle(Color.appSecondary)
                Spacer(minLength: 0)
            }
            .padding(12)
        case .failed:
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(page.error?.isEmpty == false ? page.error! : "识别失败，可重试或重拍替换")
                        .font(.system(size: 10.6))
                        .foregroundStyle(Color.appLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 7) {
                    if page.queueFile != nil {
                        Button("重试识别", action: onRetry)
                            .buttonStyle(SecondaryButtonStyle())
                    }
                    Button("重拍替换", action: onReplace)
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            .padding(10)
        }
    }

    private var statusColor: Color {
        switch page.status {
        case .done: return .appTeal
        case .queued, .recognizing: return .appAccent
        case .failed: return .orange
        }
    }
}

// MARK: - Scan panel controller

@MainActor
final class BookScanPanelController {
    static let shared = BookScanPanelController()

    private var panel: BookScanPanel?
    private weak var app: AppState?

    func show(app: AppState, sessionID: String? = nil, forceNewDraft: Bool = false) {
        self.app = app
        app.bookScan.cancelBackgroundFinish()
        app.bookScan.prepareForPresentation(preferredSessionID: sessionID, forceNewDraft: forceNewDraft)

        if let panel {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let defaultSize = NSSize(width: 1040, height: 780)
        let panel = BookScanPanel(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "整书扫描"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.backgroundColor = .windowBackgroundColor
        panel.hasShadow = true
        panel.contentMinSize = NSSize(width: 880, height: 620)

        let host = NSHostingView(
            rootView: BookScanView(manager: app.bookScan)
                .environmentObject(app)
                .background(AppBackground())
        )
        host.frame = NSRect(origin: .zero, size: defaultSize)
        host.autoresizingMask = [.width, .height]
        host.sizingOptions = []
        panel.contentView = host

        panel.onCloseRequested = { [weak self] in self?.close() }
        restoreFrame(for: panel, defaultSize: defaultSize)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = panel
    }

    func close() {
        if let panel {
            UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: "bookScan.panel.frame.v15")
            panel.onCloseRequested = nil
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panel = nil
    }

    private func restoreFrame(for panel: NSPanel, defaultSize: NSSize) {
        let visible = (NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
        if let saved = UserDefaults.standard.string(forKey: "bookScan.panel.frame.v15") {
            let rect = NSRectFromString(saved)
            let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(rect) }) ?? NSScreen.main
            if let vf = screen?.visibleFrame, rect.width >= 860, rect.height >= 600 {
                let clamped = NSRect(
                    x: min(max(vf.minX, rect.minX), max(vf.minX, vf.maxX - rect.width)),
                    y: min(max(vf.minY, rect.minY), max(vf.minY, vf.maxY - rect.height)),
                    width: min(rect.width, vf.width),
                    height: min(rect.height, vf.height)
                )
                panel.setFrame(clamped, display: true)
                return
            }
        }
        let width = min(defaultSize.width, max(880, visible.width - 54))
        let height = min(defaultSize.height, max(620, visible.height - 54))
        let frame = NSRect(
            x: (visible.midX - width / 2).rounded(),
            y: (visible.midY - height / 2).rounded(),
            width: width,
            height: height
        )
        panel.setFrame(frame, display: true)
    }
}

final class BookScanPanel: NSPanel {
    var onCloseRequested: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func performClose(_ sender: Any?) {
        if let onCloseRequested {
            onCloseRequested()
        } else {
            super.performClose(sender)
        }
    }
}
