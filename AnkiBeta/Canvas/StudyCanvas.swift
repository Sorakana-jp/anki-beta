import SwiftUI
import UIKit

struct MaskSnapshot: Equatable {
    let id: UUID
    let rect: CGRect
    var isCovered: Bool
    let colorHex: String
}

struct PageSnapshot: Equatable {
    let id: UUID
    let source: PageSource
    let aspectRatio: CGFloat
    let masks: [MaskSnapshot]
}

struct CanvasViewport: Equatable {
    var zoomScale: CGFloat
    var offsetFractionX: CGFloat
    var offsetFractionY: CGFloat
}

struct StudyCanvas: UIViewRepresentable {
    let pages: [PageSnapshot]
    let isEditing: Bool
    let selectedMaskID: UUID?
    let resetZoomToken: Int
    let initialViewport: CanvasViewport?
    let onToggleMask: (UUID) -> Void
    let onSelectMask: (UUID?) -> Void
    let onAddMask: (UUID, CGRect) -> Void
    let onUpdateMask: (UUID, CGRect) -> Void
    let onViewportChange: (CanvasViewport) -> Void

    func makeUIView(context: Context) -> StudyCanvasView {
        let view = StudyCanvasView()
        view.resetZoomToken = resetZoomToken
        view.pendingViewport = initialViewport
        return view
    }

    func updateUIView(_ view: StudyCanvasView, context: Context) {
        view.onToggleMask = onToggleMask
        view.onSelectMask = onSelectMask
        view.onAddMask = onAddMask
        view.onUpdateMask = onUpdateMask
        view.onViewportChange = onViewportChange
        view.apply(pages: pages, isEditing: isEditing, selectedMaskID: selectedMaskID)
        if view.resetZoomToken != resetZoomToken {
            view.resetZoomToken = resetZoomToken
            view.resetZoom()
        }
    }
}

final class StudyCanvasView: UIView, UIScrollViewDelegate {
    private enum EditAction {
        case draw(PageView, start: CGPoint)
        case move(PageView, maskID: UUID, original: CGRect, start: CGPoint)
        case resize(PageView, maskID: UUID, anchor: CGPoint)
    }

    private static let pageSpacing: CGFloat = 12
    private static let horizontalInset: CGFloat = 8
    private static let handleTouchRadius: CGFloat = 26
    private static let handleSize: CGFloat = 14

    var onToggleMask: ((UUID) -> Void)?
    var onSelectMask: ((UUID?) -> Void)?
    var onAddMask: ((UUID, CGRect) -> Void)?
    var onUpdateMask: ((UUID, CGRect) -> Void)?
    var onViewportChange: ((CanvasViewport) -> Void)?
    var resetZoomToken = 0
    var pendingViewport: CanvasViewport?

    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let tapRecognizer = UITapGestureRecognizer()
    private let editRecognizer = UIPanGestureRecognizer()
    private let drawingView = UIView()

    private var pages: [PageSnapshot] = []
    private var pageViews: [PageView] = []
    private var layoutWidth: CGFloat = 0
    private var isEditingMasks = false
    private var selectedMaskID: UUID?
    private var activeEdit: EditAction?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground

        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 6
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceVertical = true
        scrollView.contentInsetAdjustmentBehavior = .automatic
        addSubview(scrollView)
        scrollView.addSubview(contentView)

        tapRecognizer.addTarget(self, action: #selector(handleTap(_:)))
        contentView.addGestureRecognizer(tapRecognizer)

        editRecognizer.addTarget(self, action: #selector(handleEdit(_:)))
        editRecognizer.maximumNumberOfTouches = 1
        editRecognizer.isEnabled = false
        contentView.addGestureRecognizer(editRecognizer)

        drawingView.isUserInteractionEnabled = false
        drawingView.backgroundColor = UIColor.systemRed.withAlphaComponent(0.3)
        drawingView.layer.borderColor = UIColor.systemRed.cgColor
        drawingView.layer.borderWidth = 1.5
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
        if bounds.width > 0, bounds.width != layoutWidth {
            relayoutPages()
        }
        applyPendingViewportIfNeeded()
        updateVisiblePages()
    }

    func apply(pages newPages: [PageSnapshot], isEditing: Bool, selectedMaskID newSelectedMaskID: UUID?) {
        let structureChanged = newPages.count != pages.count || zip(newPages, pages).contains { new, old in
            new.id != old.id || new.source != old.source || new.aspectRatio != old.aspectRatio
        }
        pages = newPages
        selectedMaskID = newSelectedMaskID
        if structureChanged {
            rebuildPageViews()
        }
        setEditing(isEditing)
        for (pageView, page) in zip(pageViews, pages) {
            pageView.update(masks: page.masks, selectedMaskID: newSelectedMaskID, isEditing: isEditingMasks)
        }
    }

    func resetZoom() {
        scrollView.setZoomScale(1, animated: true)
    }

    private func setEditing(_ editing: Bool) {
        guard editing != isEditingMasks else { return }
        if !editing { finishEdit(commit: false) }
        isEditingMasks = editing
        editRecognizer.isEnabled = editing
        scrollView.panGestureRecognizer.minimumNumberOfTouches = editing ? 2 : 1
    }

    private func rebuildPageViews() {
        var existing: [UUID: PageView] = [:]
        for pageView in pageViews {
            existing[pageView.pageID] = pageView
        }

        var newPageViews: [PageView] = []
        for page in pages {
            if let pageView = existing.removeValue(forKey: page.id), pageView.source == page.source {
                newPageViews.append(pageView)
            } else {
                let pageView = PageView(pageID: page.id, source: page.source, aspectRatio: page.aspectRatio)
                contentView.addSubview(pageView)
                newPageViews.append(pageView)
            }
        }
        for pageView in existing.values {
            pageView.releaseImage()
            pageView.removeFromSuperview()
        }
        pageViews = newPageViews
        updateHandleSizes()

        if bounds.width > 0 {
            relayoutPages()
            updateVisiblePages()
        }
    }

    private func relayoutPages() {
        let zoomScale = scrollView.zoomScale
        scrollView.setZoomScale(1, animated: false)

        layoutWidth = bounds.width
        let pageWidth = max(layoutWidth - Self.horizontalInset * 2, 1)
        var y = Self.pageSpacing
        for (pageView, page) in zip(pageViews, pages) {
            let height = max((pageWidth * page.aspectRatio).rounded(), 1)
            pageView.frame = CGRect(x: Self.horizontalInset, y: y, width: pageWidth, height: height)
            y += height + Self.pageSpacing
        }
        contentView.frame = CGRect(x: 0, y: 0, width: layoutWidth, height: max(y, bounds.height))
        scrollView.contentSize = contentView.frame.size
        scrollView.setZoomScale(zoomScale, animated: false)
    }

    private func applyPendingViewportIfNeeded() {
        guard let viewport = pendingViewport, !pageViews.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
        pendingViewport = nil
        let zoom = min(max(viewport.zoomScale, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
        scrollView.setZoomScale(zoom, animated: false)

        let size = scrollView.contentSize
        let inset = scrollView.adjustedContentInset
        let minX = -inset.left
        let minY = -inset.top
        let maxX = max(minX, size.width - scrollView.bounds.width + inset.right)
        let maxY = max(minY, size.height - scrollView.bounds.height + inset.bottom)
        let x = min(max(viewport.offsetFractionX * size.width - inset.left, minX), maxX)
        let y = min(max(viewport.offsetFractionY * size.height - inset.top, minY), maxY)
        scrollView.setContentOffset(CGPoint(x: x, y: y), animated: false)
        updateHandleSizes()
    }

    private func currentViewport() -> CanvasViewport? {
        let size = scrollView.contentSize
        guard size.width > 0, size.height > 0 else { return nil }
        let inset = scrollView.adjustedContentInset
        return CanvasViewport(
            zoomScale: scrollView.zoomScale,
            offsetFractionX: max(0, (scrollView.contentOffset.x + inset.left) / size.width),
            offsetFractionY: max(0, (scrollView.contentOffset.y + inset.top) / size.height)
        )
    }

    private func reportViewport() {
        guard pendingViewport == nil, let viewport = currentViewport() else { return }
        onViewportChange?(viewport)
    }

    private func updateHandleSizes() {
        let size = Self.handleSize / max(scrollView.zoomScale, 0.01)
        for pageView in pageViews {
            pageView.handleSize = size
        }
    }

    private func updateVisiblePages() {
        guard !pageViews.isEmpty, bounds.height > 0 else { return }
        let visibleRect = scrollView.convert(scrollView.bounds, to: contentView)
        let preloadRect = visibleRect.insetBy(dx: 0, dy: -visibleRect.height)
        let keepRect = visibleRect.insetBy(dx: 0, dy: -visibleRect.height * 3)
        let isChangingZoom = scrollView.isZooming || scrollView.isZoomBouncing
        let zoomScale = isChangingZoom ? 1 : scrollView.zoomScale
        let displayScale = max(traitCollection.displayScale, 2)

        for pageView in pageViews {
            if pageView.frame.intersects(preloadRect) {
                let pixelWidth = PageImageLoader.bucket(for: pageView.bounds.width * displayScale * zoomScale)
                pageView.requestImage(pixelWidth: pixelWidth)
            } else if !pageView.frame.intersects(keepRect) {
                pageView.releaseImage()
            }
        }
    }

    private func pageView(at point: CGPoint) -> PageView? {
        pageViews.first { $0.frame.contains(point) }
    }

    // MARK: - Tap

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: contentView)
        guard let pageView = pageView(at: point) else {
            if isEditingMasks { onSelectMask?(nil) }
            return
        }
        let localPoint = contentView.convert(point, to: pageView)
        let slop = 8 / scrollView.zoomScale
        guard let maskID = pageView.maskID(at: localPoint, slop: slop) else {
            if isEditingMasks { onSelectMask?(nil) }
            return
        }
        if isEditingMasks {
            onSelectMask?(maskID == selectedMaskID ? nil : maskID)
        } else {
            pageView.toggleLocally(maskID: maskID)
            onToggleMask?(maskID)
        }
    }

    // MARK: - Edit gestures (draw / move / resize)

    @objc private func handleEdit(_ recognizer: UIPanGestureRecognizer) {
        let point = recognizer.location(in: contentView)
        switch recognizer.state {
        case .began:
            let translation = recognizer.translation(in: contentView)
            let start = CGPoint(x: point.x - translation.x, y: point.y - translation.y)
            beginEdit(at: start)
            updateEdit(to: point)
        case .changed:
            updateEdit(to: point)
        case .ended:
            updateEdit(to: point)
            finishEdit(commit: true)
        default:
            finishEdit(commit: false)
        }
    }

    private func beginEdit(at start: CGPoint) {
        activeEdit = nil
        let touchRadius = Self.handleTouchRadius / scrollView.zoomScale

        if let selectedID = selectedMaskID,
           let pageView = pageViews.first(where: { $0.maskFrame(id: selectedID) != nil }),
           let frame = pageView.maskFrame(id: selectedID) {
            let local = contentView.convert(start, to: pageView)
            let inner = frame.insetBy(
                dx: min(touchRadius * 0.6, frame.width * 0.25),
                dy: min(touchRadius * 0.6, frame.height * 0.25)
            )
            if inner.contains(local) {
                activeEdit = .move(pageView, maskID: selectedID, original: frame, start: local)
                return
            }
            let corners = [
                CGPoint(x: frame.minX, y: frame.minY),
                CGPoint(x: frame.maxX, y: frame.minY),
                CGPoint(x: frame.minX, y: frame.maxY),
                CGPoint(x: frame.maxX, y: frame.maxY)
            ]
            let opposites = [corners[3], corners[2], corners[1], corners[0]]
            if let index = corners.indices.min(by: { Self.distance(corners[$0], local) < Self.distance(corners[$1], local) }),
               Self.distance(corners[index], local) <= touchRadius {
                activeEdit = .resize(pageView, maskID: selectedID, anchor: opposites[index])
                return
            }
            if frame.insetBy(dx: -touchRadius / 2, dy: -touchRadius / 2).contains(local) {
                activeEdit = .move(pageView, maskID: selectedID, original: frame, start: local)
                return
            }
        }

        guard let pageView = pageView(at: start) else { return }
        let local = clamped(contentView.convert(start, to: pageView), in: pageView)
        drawingView.frame = CGRect(origin: local, size: .zero)
        pageView.addSubview(drawingView)
        activeEdit = .draw(pageView, start: local)
    }

    private func updateEdit(to point: CGPoint) {
        guard let action = activeEdit else { return }
        switch action {
        case .draw(let pageView, let start):
            let current = clamped(contentView.convert(point, to: pageView), in: pageView)
            drawingView.frame = Self.rect(from: start, to: current)
        case .move(let pageView, let maskID, let original, let start):
            let current = contentView.convert(point, to: pageView)
            var frame = original.offsetBy(dx: current.x - start.x, dy: current.y - start.y)
            frame.origin.x = min(max(frame.minX, 0), max(pageView.bounds.width - frame.width, 0))
            frame.origin.y = min(max(frame.minY, 0), max(pageView.bounds.height - frame.height, 0))
            pageView.setMaskFrame(id: maskID, frame: frame)
        case .resize(let pageView, let maskID, let anchor):
            let current = clamped(contentView.convert(point, to: pageView), in: pageView)
            pageView.setMaskFrame(id: maskID, frame: Self.rect(from: anchor, to: current))
        }
    }

    private func finishEdit(commit: Bool) {
        guard let action = activeEdit else { return }
        activeEdit = nil
        let drawnRect = drawingView.frame
        drawingView.removeFromSuperview()
        let zoomScale = scrollView.zoomScale

        switch action {
        case .draw(let pageView, _):
            guard commit, drawnRect.width * zoomScale >= 12, drawnRect.height * zoomScale >= 8 else { return }
            onAddMask?(pageView.pageID, Self.normalized(drawnRect, in: pageView))
        case .move(let pageView, let maskID, _, _), .resize(let pageView, let maskID, _):
            guard commit, let frame = pageView.maskFrame(id: maskID),
                  frame.width * zoomScale >= 8, frame.height * zoomScale >= 6 else {
                pageView.resetMaskLayout()
                return
            }
            onUpdateMask?(maskID, Self.normalized(frame, in: pageView))
        }
    }

    private func clamped(_ point: CGPoint, in view: UIView) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 0), view.bounds.width),
            y: min(max(point.y, 0), view.bounds.height)
        )
    }

    private static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    private static func normalized(_ rect: CGRect, in view: UIView) -> CGRect {
        let width = max(view.bounds.width, 1)
        let height = max(view.bounds.height, 1)
        return CGRect(
            x: rect.minX / width,
            y: rect.minY / height,
            width: rect.width / width,
            height: rect.height / height
        )
    }

    // MARK: - UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        contentView
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateVisiblePages()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateHandleSizes()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        updateVisiblePages()
        updateHandleSizes()
        reportViewport()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { reportViewport() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        reportViewport()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        reportViewport()
    }
}

final class PageView: UIView {
    let pageID: UUID
    let source: PageSource
    private let aspectRatio: CGFloat
    private let imageView = UIImageView()
    private var maskViews: [UUID: MaskView] = [:]
    private var masks: [MaskSnapshot] = []
    private var selectedMaskID: UUID?
    private var isEditing = false
    private var loadedPixelWidth: CGFloat = 0
    private var requestedPixelWidth: CGFloat = 0
    private var loadOperation: Operation?

    var handleSize: CGFloat = 14 {
        didSet {
            guard handleSize != oldValue else { return }
            for maskView in maskViews.values {
                maskView.handleSize = handleSize
            }
        }
    }

    init(pageID: UUID, source: PageSource, aspectRatio: CGFloat) {
        self.pageID = pageID
        self.source = source
        self.aspectRatio = aspectRatio
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .white
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        imageView.contentMode = .scaleToFill
        imageView.isUserInteractionEnabled = false
        addSubview(imageView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        layer.shadowPath = UIBezierPath(rect: bounds).cgPath
        layoutMasks()
    }

    func requestImage(pixelWidth: CGFloat) {
        guard pixelWidth > max(loadedPixelWidth, requestedPixelWidth) else { return }
        loadOperation?.cancel()
        requestedPixelWidth = pixelWidth
        loadOperation = PageImageLoader.shared.load(source, aspectRatio: aspectRatio, pixelWidth: pixelWidth) { [weak self] image in
            guard let self, self.requestedPixelWidth == pixelWidth else { return }
            self.loadOperation = nil
            if let image {
                self.imageView.image = image
                self.loadedPixelWidth = pixelWidth
            } else {
                self.requestedPixelWidth = self.loadedPixelWidth
            }
        }
    }

    func releaseImage() {
        loadOperation?.cancel()
        loadOperation = nil
        imageView.image = nil
        loadedPixelWidth = 0
        requestedPixelWidth = 0
    }

    func update(masks newMasks: [MaskSnapshot], selectedMaskID newSelectedMaskID: UUID?, isEditing editing: Bool) {
        selectedMaskID = newSelectedMaskID
        isEditing = editing
        let newIDs = Set(newMasks.map(\.id))
        for (id, maskView) in maskViews where !newIDs.contains(id) {
            maskView.removeFromSuperview()
            maskViews[id] = nil
        }
        for mask in newMasks {
            let maskView: MaskView
            if let existing = maskViews[mask.id] {
                maskView = existing
            } else {
                maskView = MaskView()
                maskView.handleSize = handleSize
                addSubview(maskView)
                maskViews[mask.id] = maskView
            }
            bringSubviewToFront(maskView)
        }
        if let id = newSelectedMaskID, let selectedView = maskViews[id] {
            bringSubviewToFront(selectedView)
        }
        masks = newMasks
        refreshMaskAppearance()
        layoutMasks()
    }

    func toggleLocally(maskID: UUID) {
        guard let index = masks.firstIndex(where: { $0.id == maskID }) else { return }
        masks[index].isCovered.toggle()
        refreshMaskAppearance()
    }

    func maskID(at point: CGPoint, slop: CGFloat) -> UUID? {
        for mask in masks.reversed() {
            if let maskView = maskViews[mask.id], maskView.frame.contains(point) {
                return mask.id
            }
        }
        for mask in masks.reversed() {
            if let maskView = maskViews[mask.id], maskView.frame.insetBy(dx: -slop, dy: -slop).contains(point) {
                return mask.id
            }
        }
        return nil
    }

    func maskFrame(id: UUID) -> CGRect? {
        guard masks.contains(where: { $0.id == id }) else { return nil }
        return maskViews[id]?.frame
    }

    func setMaskFrame(id: UUID, frame: CGRect) {
        maskViews[id]?.frame = frame
    }

    func resetMaskLayout() {
        layoutMasks()
    }

    private func refreshMaskAppearance() {
        for mask in masks {
            let isSelected = mask.id == selectedMaskID
            maskViews[mask.id]?.configure(
                colorHex: mask.colorHex,
                isCovered: mask.isCovered,
                isSelected: isSelected,
                showsHandles: isEditing && isSelected
            )
        }
    }

    private func layoutMasks() {
        let size = bounds.size
        for mask in masks {
            maskViews[mask.id]?.frame = CGRect(
                x: mask.rect.minX * size.width,
                y: mask.rect.minY * size.height,
                width: mask.rect.width * size.width,
                height: mask.rect.height * size.height
            )
        }
    }
}

final class MaskView: UIView {
    private static let referenceHandleSize: CGFloat = 14

    private let handles: [UIView] = (0..<4).map { _ in UIView() }
    private var baseBorderWidth: CGFloat = 0

    var handleSize: CGFloat = 14 {
        didSet {
            guard handleSize != oldValue else { return }
            setNeedsLayout()
            updateBorderWidth()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 2
        for handle in handles {
            handle.backgroundColor = .white
            handle.layer.borderColor = UIColor.systemBlue.cgColor
            handle.isHidden = true
            handle.isUserInteractionEnabled = false
            addSubview(handle)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = handleSize
        let points = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: bounds.width, y: 0),
            CGPoint(x: 0, y: bounds.height),
            CGPoint(x: bounds.width, y: bounds.height)
        ]
        for (handle, point) in zip(handles, points) {
            handle.frame = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
            handle.layer.cornerRadius = size / 2
            handle.layer.borderWidth = size / 7
        }
    }

    func configure(colorHex: String, isCovered: Bool, isSelected: Bool, showsHandles: Bool) {
        let color = UIColor(hex: colorHex) ?? .systemRed
        let style = MaskAppearance(isCovered: isCovered, isSelected: isSelected)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        if let fill = style.fillOverride(for: colorHex), let pink = UIColor(hex: fill) {
            backgroundColor = pink
        } else if isCovered, color.getRed(&red, green: &green, blue: &blue, alpha: nil) {
            backgroundColor = UIColor(
                red: style.fillChannel(red), green: style.fillChannel(green),
                blue: style.fillChannel(blue), alpha: style.fillAlpha
            )
        } else {
            backgroundColor = color.withAlphaComponent(style.fillAlpha)
        }
        let border = isSelected ? UIColor.systemBlue : color
        layer.borderColor = border.withAlphaComponent(style.borderAlpha).cgColor
        baseBorderWidth = style.borderWidth
        for handle in handles {
            handle.isHidden = !showsHandles
        }
        updateBorderWidth()
    }

    private func updateBorderWidth() {
        layer.borderWidth = baseBorderWidth * handleSize / Self.referenceHandleSize
    }
}

extension UIColor {
    convenience init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        self.init(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}
