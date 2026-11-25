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

struct StudyCanvas: UIViewRepresentable {
    let pages: [PageSnapshot]
    let isEditing: Bool
    let selectedMaskID: UUID?
    let resetZoomToken: Int
    let onToggleMask: (UUID) -> Void
    let onSelectMask: (UUID?) -> Void
    let onAddMask: (UUID, CGRect) -> Void

    func makeUIView(context: Context) -> StudyCanvasView {
        let view = StudyCanvasView()
        view.resetZoomToken = resetZoomToken
        return view
    }

    func updateUIView(_ view: StudyCanvasView, context: Context) {
        view.onToggleMask = onToggleMask
        view.onSelectMask = onSelectMask
        view.onAddMask = onAddMask
        view.apply(pages: pages, isEditing: isEditing, selectedMaskID: selectedMaskID)
        if view.resetZoomToken != resetZoomToken {
            view.resetZoomToken = resetZoomToken
            view.resetZoom()
        }
    }
}

final class StudyCanvasView: UIView, UIScrollViewDelegate {
    private static let pageSpacing: CGFloat = 12
    private static let horizontalInset: CGFloat = 8

    var onToggleMask: ((UUID) -> Void)?
    var onSelectMask: ((UUID?) -> Void)?
    var onAddMask: ((UUID, CGRect) -> Void)?
    var resetZoomToken = 0

    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let tapRecognizer = UITapGestureRecognizer()
    private let drawRecognizer = UIPanGestureRecognizer()
    private let drawingView = UIView()

    private var pages: [PageSnapshot] = []
    private var pageViews: [PageView] = []
    private var layoutWidth: CGFloat = 0
    private var isEditingMasks = false
    private var selectedMaskID: UUID?
    private weak var drawingPage: PageView?
    private var drawingStart: CGPoint = .zero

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

        drawRecognizer.addTarget(self, action: #selector(handleDraw(_:)))
        drawRecognizer.maximumNumberOfTouches = 1
        drawRecognizer.isEnabled = false
        contentView.addGestureRecognizer(drawRecognizer)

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
        for (pageView, page) in zip(pageViews, pages) {
            pageView.update(masks: page.masks, selectedMaskID: newSelectedMaskID)
        }
        setEditing(isEditing)
    }

    func resetZoom() {
        scrollView.setZoomScale(1, animated: true)
    }

    private func setEditing(_ editing: Bool) {
        guard editing != isEditingMasks else { return }
        isEditingMasks = editing
        drawRecognizer.isEnabled = editing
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

    @objc private func handleDraw(_ recognizer: UIPanGestureRecognizer) {
        let point = recognizer.location(in: contentView)
        switch recognizer.state {
        case .began:
            let translation = recognizer.translation(in: contentView)
            let start = CGPoint(x: point.x - translation.x, y: point.y - translation.y)
            guard let pageView = pageView(at: start) else {
                drawingPage = nil
                return
            }
            drawingPage = pageView
            drawingStart = clamped(contentView.convert(start, to: pageView), in: pageView)
            drawingView.frame = CGRect(origin: drawingStart, size: .zero)
            pageView.addSubview(drawingView)
            updateDrawing(to: point)
        case .changed:
            updateDrawing(to: point)
        case .ended:
            updateDrawing(to: point)
            finishDrawing(commit: true)
        default:
            finishDrawing(commit: false)
        }
    }

    private func updateDrawing(to point: CGPoint) {
        guard let pageView = drawingPage else { return }
        let current = clamped(contentView.convert(point, to: pageView), in: pageView)
        drawingView.frame = CGRect(
            x: min(drawingStart.x, current.x),
            y: min(drawingStart.y, current.y),
            width: abs(current.x - drawingStart.x),
            height: abs(current.y - drawingStart.y)
        )
    }

    private func finishDrawing(commit: Bool) {
        defer {
            drawingView.removeFromSuperview()
            drawingPage = nil
        }
        guard commit, let pageView = drawingPage else { return }
        let rect = drawingView.frame
        let zoomScale = scrollView.zoomScale
        guard rect.width * zoomScale >= 12, rect.height * zoomScale >= 8,
              pageView.bounds.width > 0, pageView.bounds.height > 0 else { return }
        let normalized = CGRect(
            x: rect.minX / pageView.bounds.width,
            y: rect.minY / pageView.bounds.height,
            width: rect.width / pageView.bounds.width,
            height: rect.height / pageView.bounds.height
        )
        onAddMask?(pageView.pageID, normalized)
    }

    private func clamped(_ point: CGPoint, in view: UIView) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 0), view.bounds.width),
            y: min(max(point.y, 0), view.bounds.height)
        )
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        contentView
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateVisiblePages()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        updateVisiblePages()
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
    private var loadedPixelWidth: CGFloat = 0
    private var requestedPixelWidth: CGFloat = 0
    private var loadOperation: Operation?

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

    func update(masks newMasks: [MaskSnapshot], selectedMaskID newSelectedMaskID: UUID?) {
        selectedMaskID = newSelectedMaskID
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
                addSubview(maskView)
                maskViews[mask.id] = maskView
            }
            bringSubviewToFront(maskView)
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

    private func refreshMaskAppearance() {
        for mask in masks {
            maskViews[mask.id]?.configure(
                color: UIColor(hex: mask.colorHex) ?? .systemRed,
                isCovered: mask.isCovered,
                isSelected: mask.id == selectedMaskID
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
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 2
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(color: UIColor, isCovered: Bool, isSelected: Bool) {
        if isCovered {
            backgroundColor = color
            layer.borderColor = (isSelected ? UIColor.systemBlue : color).cgColor
            layer.borderWidth = isSelected ? 3 : 0
        } else {
            backgroundColor = color.withAlphaComponent(0.06)
            layer.borderColor = (isSelected ? UIColor.systemBlue : color.withAlphaComponent(0.8)).cgColor
            layer.borderWidth = isSelected ? 3 : 1.5
        }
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
