//
//  PointMapQueryView.swift
//  Memor
//
//  Map-based query rendering: marker view, pan/zoom map canvas, and content-wrapper helpers.
//

import AppKit
import CoreLocation
import MapKit
import SwiftUI

enum QueryRenderContent {
    case html(question: String, answer: String, revealAnswer: Bool)
    case pointMap(PointMapStudyPayload, revealName: Bool)
    case boundaryMap(BoundaryMapStudyPayload, revealName: Bool)
}

// MARK: - HTML point names

// Point names may contain a small slice of HTML, authored in the Add/Edit Point
// popup: <br> line breaks, <b>/<strong>, <i>/<em>, <u>, and character entities.
// SwiftUI Text surfaces (map tooltips, the prompt/answer line, editor rows)
// render names through this; unknown tags are stripped but keep their inner text.

private let pointNameTagRegex = try! NSRegularExpression(pattern: #"</?[a-zA-Z][^>]*>"#)
private let pointNameEntityRegex = try! NSRegularExpression(
    pattern: #"&(?:[a-zA-Z][a-zA-Z0-9]*|#[0-9]+|#[xX][0-9a-fA-F]+);"#
)

func attributedPointName(_ html: String, lineBreakReplacement: String = "\n") -> AttributedString {
    var result = AttributedString()
    var boldDepth = 0
    var italicDepth = 0
    var underlineDepth = 0
    var atLineStart = true

    func appendText(_ text: String) {
        guard !text.isEmpty else { return }
        // Mimic HTML whitespace handling: runs of literal whitespace (including
        // the "\n" the editor writes after each "<br>") render as one space, and
        // whitespace at the start of a line renders as nothing. Entities decode
        // afterwards so "&nbsp;" survives as a non-collapsing space.
        var collapsed = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        if atLineStart {
            collapsed = String(collapsed.drop(while: { $0 == " " }))
        }
        guard !collapsed.isEmpty else { return }
        atLineStart = false
        var segment = AttributedString(decodePointNameEntities(collapsed))
        var intent: InlinePresentationIntent = []
        if boldDepth > 0 { intent.insert(.stronglyEmphasized) }
        if italicDepth > 0 { intent.insert(.emphasized) }
        if !intent.isEmpty { segment.inlinePresentationIntent = intent }
        if underlineDepth > 0 { segment.underlineStyle = .single }
        result += segment
    }

    let nsString = html as NSString
    var cursor = 0
    pointNameTagRegex.enumerateMatches(in: html, range: NSRange(location: 0, length: nsString.length)) { match, _, _ in
        guard let match else { return }
        appendText(nsString.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
        cursor = match.range.location + match.range.length

        let tag = nsString.substring(with: match.range)
        let isClosing = tag.hasPrefix("</")
        let tagName = tag.drop(while: { $0 == "<" || $0 == "/" })
            .prefix(while: { $0.isLetter || $0.isNumber })
            .lowercased()
        switch tagName {
        case "br":
            if !isClosing {
                result += AttributedString(lineBreakReplacement)
                atLineStart = true
            }
        case "b", "strong":
            boldDepth = max(0, boldDepth + (isClosing ? -1 : 1))
        case "i", "em":
            italicDepth = max(0, italicDepth + (isClosing ? -1 : 1))
        case "u":
            underlineDepth = max(0, underlineDepth + (isClosing ? -1 : 1))
        default:
            break
        }
    }
    appendText(nsString.substring(from: cursor))
    return result
}

private func decodePointNameEntities(_ text: String) -> String {
    guard text.contains("&") else { return text }
    let nsString = text as NSString
    var result = ""
    var cursor = 0
    pointNameEntityRegex.enumerateMatches(in: text, range: NSRange(location: 0, length: nsString.length)) { match, _, _ in
        guard let match else { return }
        result += nsString.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
        cursor = match.range.location + match.range.length
        let entity = nsString.substring(with: match.range)
        result += decodePointNameEntity(entity) ?? entity
    }
    result += nsString.substring(from: cursor)
    return result
}

private func decodePointNameEntity(_ entity: String) -> String? {
    let body = entity.dropFirst().dropLast()
    switch body.lowercased() {
    case "lt": return "<"
    case "gt": return ">"
    case "amp": return "&"
    case "quot": return "\""
    case "apos": return "'"
    case "nbsp": return "\u{00A0}"
    default: break
    }
    guard body.hasPrefix("#") else { return nil }
    let numeric = body.dropFirst()
    let scalarValue: UInt32?
    if numeric.hasPrefix("x") || numeric.hasPrefix("X") {
        scalarValue = UInt32(numeric.dropFirst(), radix: 16)
    } else {
        scalarValue = UInt32(numeric)
    }
    guard let scalarValue, let scalar = Unicode.Scalar(scalarValue) else { return nil }
    return String(Character(scalar))
}

struct QueryContentView: View {
    let content: QueryRenderContent
    var disableUserInteraction: Bool = false
    var onInstanceLinkActivated: ((Int64) -> Void)? = nil

    var body: some View {
        switch content {
        case .html(_, _, _):
            // Callers pre-render HTML via buildRenderedAnswerHTML/buildRenderedQuestionHTML
            // and pass the result through pointMapHTML path; this case is not used currently.
            EmptyView()
        case .pointMap(let payload, let revealName):
            PointMapQueryView(payload: payload, revealName: revealName)
        case .boundaryMap(let payload, let revealName):
            BoundaryMapQueryView(payload: payload, revealName: revealName)
        }
    }
}

struct MapPointMarker: View {
    let name: String
    let size: CGFloat
    let isHighlighted: Bool
    let showTooltipOnHover: Bool
    /// A steady magenta ring just outside the marker — the editor's mark for
    /// a point highlighted in its Points list — in the Study locator pulse's
    /// magenta (`locatorRingColor`). Drawn past the frame; the hit area stays
    /// the marker's circle.
    var showsLocatorRing: Bool = false
    var onHoverChange: (Bool) -> Void = { _ in }

    /// Shared by Study's locator pulse rings and the editor's highlight ring.
    static let locatorRingColor = Color(nsColor: .magenta)
    private static let locatorRingGap: CGFloat = 4        // clear space between marker edge and ring, points
    private static let locatorRingLineWidth: CGFloat = 2

    @State private var isHovered = false

    var body: some View {
        Circle()
            .fill(isHighlighted ? Color.red : Color.yellow.opacity(0.85))
            .overlay {
                Circle()
                    .stroke(isHighlighted ? Color.white : Color.black.opacity(0.3), lineWidth: 1)
            }
            .frame(width: size, height: size)
            .overlay {
                if showsLocatorRing {
                    // The stroke straddles its path, so the path's diameter is
                    // the marker's plus the gap and half the line on each side.
                    let diameter = size + 2 * (Self.locatorRingGap + Self.locatorRingLineWidth / 2)
                    Circle()
                        .stroke(Self.locatorRingColor, lineWidth: Self.locatorRingLineWidth)
                        .frame(width: diameter, height: diameter)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Circle())
            .onHover { hovering in
                isHovered = hovering
                onHoverChange(hovering)
            }
            .overlay(alignment: .bottom) {
                if showTooltipOnHover && isHovered && !name.isEmpty {
                    Text(attributedPointName(name))
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.85))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .fixedSize()
                        .offset(y: size + 14)
                        .allowsHitTesting(false)
                }
            }
    }
}

// Shared map tooltip styling, reused for both the hover tooltip and the
// persistent forward-answer tooltip.
struct MapTooltipLabel: View {
    let name: String
    var font: Font = .caption

    var body: some View {
        Text(attributedPointName(name))
            .font(font)
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.85))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .fixedSize()
            .allowsHitTesting(false)
    }
}

struct PointMapQueryView: View {
    let payload: PointMapStudyPayload
    var revealName: Bool
    // Locator-pulse request: Study mode hands over a fresh id every time it
    // ADVANCES to a PointMap query (never on ⌘Z, which restores an already-seen
    // query), and each new id plays the magenta locator rings once around the
    // query point. nil = no pulse (Query Preview, previews, reverse queries).
    var locatorPulseID: UUID?
    var onAnswerSelected: () -> Void

    @State private var hoverInfo: HoverInfo?
    @State private var answerInfo: HoverInfo?
    // Reverse queries: which point the user clicked (their guess), if any.
    @State private var clickedPointID: Int64?
    // The locator pulse currently playing (removed shortly after it fades out).
    @State private var locatorPulse: LocatorPulse?

    private struct LocatorPulse {
        let id: UUID
        let startDate = Date()
    }

    // The locator rings only make sense on forward queries, where the query
    // point is already the highlighted (red) marker — on a reverse query they
    // would give the answer away.
    private var showsLocatorPulse: Bool {
        !payload.isReverse && payload.showHighlight
    }

    // The persistent answer tooltip is only for forward queries after reveal.
    private var showsAnswerTooltip: Bool {
        revealName && payload.showHighlight && !payload.isReverse
    }

    // After a reverse query is revealed, color the prompt by whether the user
    // clicked the correct point: green if correct, red if wrong. Neutral if no
    // guess was made (e.g. revealed via the keyboard) or for forward queries.
    private var answerTextColor: Color {
        guard payload.isReverse, revealName, let clickedPointID else { return .primary }
        return clickedPointID == payload.pointID ? .green : .red
    }

    // Reddish tint for the pre-reveal hint text on Forward point queries.
    private static let hintColor = Color(red: 0.85, green: 0.26, blue: 0.26)

    // Height of the name/hint strip under the map: room for TWO lines of the
    // .title2 name (22pt each on macOS) plus slack, so a multi-line point name
    // shows its first two lines instead of truncating after one — the old 40pt
    // strip fit a single line. Fixed rather than content-sized so the map
    // above never resizes between queries or at reveal.
    private static let answerAreaHeight: CGFloat = {
        let font = NSFont.preferredFont(forTextStyle: .title2)
        let lineHeight = (font.ascender - font.descender + font.leading).rounded(.up)
        return 2 * lineHeight + 4
    }()

    // In a reverse query the user is shown the name and must click the matching
    // point. Before they reveal, the answer must not be pre-highlighted and the
    // points become interactive (hover-red + pointer + click-to-reveal).
    private var reverseInteractive: Bool { payload.isReverse && !revealName }

    // The bottom-left zoomed-in mini-map needs a highlighted (red) query point
    // to center on. It stays MOUNTED for every such query — forward or reverse
    // — and is merely made invisible when it must not show (miniMapIsVisible):
    // the inset's MKMapView leaks VectorKit resources on teardown, so mounting
    // and unmounting it per query (reveal → advance → reveal on a reverse-only
    // stack) is exactly the crash pattern PointMapMiniMap's comment describes.
    private var hasMiniMap: Bool {
        payload.showHighlight
            && payload.points.contains { $0.id == payload.pointID }
    }

    // Forward queries show the inset throughout. On a reverse query the answer
    // point is the secret until the user clicks, so the inset (centered on it,
    // with the point in red) appears only once the answer is revealed.
    private var miniMapIsVisible: Bool {
        !payload.isReverse || revealName
    }

    init(
        payload: PointMapStudyPayload,
        revealName: Bool = false,
        locatorPulseID: UUID? = nil,
        onAnswerSelected: @escaping () -> Void = {}
    ) {
        self.payload = payload
        self.revealName = revealName
        self.locatorPulseID = locatorPulseID
        self.onAnswerSelected = onAnswerSelected
    }

    struct HoverInfo: Equatable {
        let pointID: Int64
        let name: String
        let position: CGPoint
        let markerSize: CGFloat
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .topLeading) {
                PointMapMKMapView(
                    payload: payload,
                    revealName: revealName,
                    reverseInteractive: reverseInteractive,
                    onAnswerSelected: { clickedID in
                        clickedPointID = clickedID
                        onAnswerSelected()
                    },
                    onHoverChange: { info in
                        hoverInfo = info
                    },
                    onAnswerPositionChange: { info in
                        // Dedupe to avoid an update → setState → update feedback loop,
                        // since reportAnswerPosition runs on every updateNSView.
                        if answerInfo != info {
                            answerInfo = info
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Locator pulse: three concentric magenta rings around the query
                // point, fading out over one second after every advance so the
                // eye finds the point immediately. The pointID check drops the
                // one frame where answerInfo may still describe the previous
                // query's point; clipped so rings near the edge stay on the map.
                if showsLocatorPulse,
                   let pulse = locatorPulse,
                   let answer = answerInfo,
                   answer.pointID == payload.pointID {
                    PointLocatorPulseView(startDate: pulse.startDate, markerSize: answer.markerSize)
                        .position(x: answer.position.x, y: answer.position.y)
                        .clipped()
                        .allowsHitTesting(false)
                }

                // Persistent answer tooltip above the answer point (forward queries).
                if showsAnswerTooltip, let answer = answerInfo, !answer.name.isEmpty {
                    MapTooltipLabel(name: answer.name, font: .title3)
                        .position(
                            x: answer.position.x,
                            y: answer.position.y - answer.markerSize / 2 - 14
                        )
                }

                // Hover tooltip below the hovered point.
                if revealName, let hover = hoverInfo, !hover.name.isEmpty {
                    MapTooltipLabel(name: hover.name)
                        .position(
                            x: hover.position.x,
                            y: hover.position.y + hover.markerSize / 2 + 22
                        )
                }

                // Zoomed-in locator inset, pinned to the bottom-left corner.
                // Hidden via opacity, never unmounted (see hasMiniMap).
                if hasMiniMap {
                    PointMapMiniMap(payload: payload)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(12)
                        .opacity(miniMapIsVisible ? 1 : 0)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: payload.pointID) { _, _ in
                hoverInfo = nil
                answerInfo = nil
                clickedPointID = nil
            }
            .onChange(of: revealName) { _, newValue in
                if !newValue {
                    hoverInfo = nil
                    answerInfo = nil
                    clickedPointID = nil
                }
            }
            // Runs on appear and whenever Study mode issues a new pulse id —
            // so a PointMap query reached from an HTML query (fresh view) and
            // one reached from another PointMap query (reused view) both
            // pulse, and re-advancing after ⌘Z pulses again because the id is
            // fresh. A newer pulse cancels this task; the id check keeps it
            // from clearing the pulse that replaced it.
            .task(id: locatorPulseID) {
                guard let locatorPulseID, showsLocatorPulse else {
                    locatorPulse = nil
                    return
                }
                locatorPulse = LocatorPulse(id: locatorPulseID)
                try? await Task.sleep(for: .seconds(PointLocatorPulseView.duration + 0.05))
                if locatorPulse?.id == locatorPulseID {
                    locatorPulse = nil
                }
            }

            ZStack {
                Color.clear
                // Forward query, before reveal: show the point's hint (reddish) in
                // the answer's spot. Reverse queries never show a hint.
                if !revealName, !payload.isReverse, payload.showHighlight, !payload.hint.isEmpty {
                    Text(payload.hint)
                        .font(.title2)
                        .fontWeight(.semibold)
                        .foregroundStyle(Self.hintColor)
                }
                // Forward: show the name only after reveal. Reverse: the name IS
                // the prompt, so show it throughout.
                if (revealName && payload.showHighlight) || payload.isReverse {
                    Text(attributedPointName(payload.pointName))
                        .font(.title2)
                        .fontWeight(.semibold)
                        .foregroundStyle(answerTextColor)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
            }
            .frame(height: Self.answerAreaHeight)
            .padding(.bottom, 12)
        }
    }

    static func span(forZoom zoom: Double) -> MKCoordinateSpan {
        let clamped = max(0.0, min(20.0, zoom))
        let latDelta = max(0.0001, 360.0 / pow(2.0, clamped))
        return MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: latDelta)
    }
}

// Three concentric magenta rings centered on the query point (the caller
// positions this view at the marker's center), sized off the highlighted marker
// so they clear it on every point size. Opacity follows 1 − t² over one second
// — recomputed per frame by TimelineView, like the Study rating flash — so the
// rings hold nearly full strength while the eye lands, then drop away.
private struct PointLocatorPulseView: View {
    let startDate: Date
    let markerSize: CGFloat

    static let duration: TimeInterval = 1.0
    private static let ringCount = 3
    private static let ringGap: CGFloat = 12       // radius step between rings, points
    private static let lineWidth: CGFloat = 2
    // The editor's list-highlight ring uses the same magenta.
    private static let color = MapPointMarker.locatorRingColor

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSince(startDate) / Self.duration
            let opacity = max(0.0, 1.0 - t * t)
            ZStack {
                ForEach(1...Self.ringCount, id: \.self) { index in
                    let diameter = markerSize + 2 * Self.ringGap * CGFloat(index)
                    Circle()
                        .stroke(Self.color, lineWidth: Self.lineWidth)
                        .frame(width: diameter, height: diameter)
                }
            }
            .opacity(opacity)
        }
    }
}

// A small, square, non-interactive map inset zoomed in tight on the query's
// answer point (visible throughout a forward query, only after reveal on a
// reverse one). The query point renders larger and red; every other
// point on the instance renders yellow (regardless of the main map's
// show-all-points filtering), giving the user precise local context. Centering
// is on the query point and the camera is fixed — no pan/zoom/clicks.
//
// The inset wraps a reused `MKMapView` (NSViewRepresentable) rather than a
// SwiftUI `Map`. A SwiftUI `Map` with `.id(payload.pointID)` is torn down and
// rebuilt on every query advance, and its underlying VectorKit map engine leaks
// Metal resources on teardown — over a long study session that climbs past
// VectorKit's 50,000-resource prune threshold and crashes. Reusing one MKMapView
// (re-centered in updateNSView, mirroring `PointMapMKMapView`) keeps the engine
// alive across queries, so nothing accumulates.
private struct PointMapMiniMap: View {
    let payload: PointMapStudyPayload

    // Tunable look-and-feel constants.
    private static let side: CGFloat = 160         // square edge length, points
    private static let cornerRadius: CGFloat = 6
    private static let borderWidth: CGFloat = 4

    var body: some View {
        // No query point to center on → render nothing (the gate in the parent
        // already guards this, but stay defensive).
        if payload.points.contains(where: { $0.id == payload.pointID }) {
            PointMapMiniMKMapView(payload: payload)
                .frame(width: Self.side, height: Self.side)
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: Self.cornerRadius)
                        .stroke(Color.red, lineWidth: Self.borderWidth)
                )
                .allowsHitTesting(false)
        }
    }
}

// Reused-MKMapView backing for the locator inset. Strictly non-interactive: the
// camera is fixed on the query point and the parent disables hit-testing. Reuses
// the file-private `PointMapAnnotation` / `PointMapAnnotationView` machinery (and
// `PointMapMKMapView.Coordinator`, with its interaction callbacks left nil) so
// marker sizing/coloring matches the main map.
private struct PointMapMiniMKMapView: NSViewRepresentable {
    let payload: PointMapStudyPayload

    // Levels more zoomed than the main map (~16x).
    private static let zoomBoost: Double = 4

    private func region(centeredOn queryPoint: PointMapPoint) -> MKCoordinateRegion {
        let center = CLLocationCoordinate2D(latitude: queryPoint.latitude, longitude: queryPoint.longitude)
        let miniZoom = min(20.0, payload.defaultZoom + Self.zoomBoost)
        return MKCoordinateRegion(center: center, span: PointMapQueryView.span(forZoom: miniZoom))
    }

    func makeNSView(context: Context) -> MKMapView {
        let mapView = DeferredRegionMKMapView()
        mapView.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
        mapView.delegate = context.coordinator
        mapView.showsCompass = false
        mapView.showsZoomControls = false
        mapView.showsScale = false
        mapView.showsPitchControl = false
        mapView.isZoomEnabled = false
        mapView.isScrollEnabled = false
        mapView.isPitchEnabled = false
        mapView.isRotateEnabled = false
        mapView.showsUserLocation = false

        context.coordinator.mapView = mapView
        context.coordinator.normalDiameter = payload.pointSize.normalDiameter
        context.coordinator.highlightedDiameter = payload.pointSize.highlightedDiameter

        if let queryPoint = payload.points.first(where: { $0.id == payload.pointID }) {
            mapView.setRegion(region(centeredOn: queryPoint), animated: false)
            context.coordinator.lastPointID = payload.pointID
        }
        applyAnnotations(to: mapView)
        return mapView
    }

    func updateNSView(_ mapView: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.mapView = mapView
        coordinator.normalDiameter = payload.pointSize.normalDiameter
        coordinator.highlightedDiameter = payload.pointSize.highlightedDiameter

        if coordinator.lastPointID != payload.pointID {
            coordinator.lastPointID = payload.pointID
            if let queryPoint = payload.points.first(where: { $0.id == payload.pointID }) {
                mapView.setRegion(region(centeredOn: queryPoint), animated: false)
            }
        }
        applyAnnotations(to: mapView)
    }

    func makeCoordinator() -> PointMapMKMapView.Coordinator {
        PointMapMKMapView.Coordinator()
    }

    // The inset always shows every point; the query point is highlighted
    // (red/large), the rest are normal (yellow). No reverse/hover/tooltip state.
    private func applyAnnotations(to mapView: MKMapView) {
        let visibleIDs = Set(payload.points.map { $0.id })
        let existing = mapView.annotations.compactMap { $0 as? PointMapAnnotation }
        var existingByID: [Int64: PointMapAnnotation] = [:]
        for annotation in existing {
            existingByID[annotation.pointID] = annotation
        }

        let toRemove = existing.filter { !visibleIDs.contains($0.pointID) }
        if !toRemove.isEmpty {
            mapView.removeAnnotations(toRemove)
        }

        for point in payload.points {
            let isHighlighted = point.id == payload.pointID
            let coord = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
            if let annotation = existingByID[point.id] {
                if annotation.isHighlighted != isHighlighted {
                    annotation.isHighlighted = isHighlighted
                    if let view = mapView.view(for: annotation) as? PointMapAnnotationView {
                        view.configure(with: annotation)
                    }
                }
                if annotation.coordinate.latitude != coord.latitude
                    || annotation.coordinate.longitude != coord.longitude {
                    annotation.coordinate = coord
                }
            } else {
                let annotation = PointMapAnnotation(
                    pointID: point.id,
                    coordinate: coord,
                    name: point.name,
                    isHighlighted: isHighlighted,
                    showTooltip: false,
                    reverseInteractive: false
                )
                mapView.addAnnotation(annotation)
            }
        }
    }
}

private struct PointMapMKMapView: NSViewRepresentable {
    let payload: PointMapStudyPayload
    let revealName: Bool
    let reverseInteractive: Bool
    let onAnswerSelected: (Int64) -> Void
    let onHoverChange: (PointMapQueryView.HoverInfo?) -> Void
    let onAnswerPositionChange: (PointMapQueryView.HoverInfo?) -> Void

    // Forward queries report the answer point's screen position from the moment
    // they appear (not just after reveal): the SwiftUI layer pins the locator
    // pulse there pre-reveal and the persistent name tooltip there post-reveal
    // (the tooltip's own gate is `PointMapQueryView.showsAnswerTooltip`). A
    // reverse query never reports it — nothing may mark the answer before the
    // user clicks.
    private var tracksAnswerPosition: Bool {
        payload.showHighlight && !payload.isReverse
    }

    func makeNSView(context: Context) -> MKMapView {
        let mapView = DeferredRegionMKMapView()
        mapView.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
        mapView.delegate = context.coordinator
        mapView.showsCompass = false
        mapView.showsZoomControls = false
        mapView.showsScale = false
        mapView.showsPitchControl = false
        mapView.isPitchEnabled = false
        mapView.isRotateEnabled = false
        mapView.showsUserLocation = false

        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(
                latitude: payload.defaultCenterLat,
                longitude: payload.defaultCenterLng
            ),
            span: PointMapQueryView.span(forZoom: payload.defaultZoom)
        )
        mapView.setRegion(region, animated: false)
        context.coordinator.lastPointID = payload.pointID
        context.coordinator.mapView = mapView
        context.coordinator.onHoverChange = onHoverChange
        context.coordinator.onAnswerSelected = onAnswerSelected
        context.coordinator.onAnswerPositionChange = onAnswerPositionChange
        context.coordinator.answerPointID = payload.pointID
        context.coordinator.answerName = payload.pointName
        context.coordinator.tracksAnswerPosition = tracksAnswerPosition
        context.coordinator.normalDiameter = payload.pointSize.normalDiameter
        context.coordinator.highlightedDiameter = payload.pointSize.highlightedDiameter

        // Safety net for dropped marker mouseExited events (fast passes can skip
        // them): routes map-wide mouseMoved/mouseExited to the coordinator, which
        // force-ends any registered hover whose marker no longer contains the cursor.
        mapView.addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: context.coordinator,
            userInfo: nil
        ))

        applyAnnotations(to: mapView, coordinator: context.coordinator)
        applyOverlays(to: mapView, coordinator: context.coordinator)
        context.coordinator.reportAnswerPosition()

        return mapView
    }

    func updateNSView(_ mapView: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.mapView = mapView
        coordinator.onHoverChange = onHoverChange
        coordinator.onAnswerSelected = onAnswerSelected
        coordinator.onAnswerPositionChange = onAnswerPositionChange
        coordinator.answerPointID = payload.pointID
        coordinator.answerName = payload.pointName
        coordinator.tracksAnswerPosition = tracksAnswerPosition
        coordinator.normalDiameter = payload.pointSize.normalDiameter
        coordinator.highlightedDiameter = payload.pointSize.highlightedDiameter

        if coordinator.lastPointID != payload.pointID {
            coordinator.lastPointID = payload.pointID
            let region = MKCoordinateRegion(
                center: CLLocationCoordinate2D(
                    latitude: payload.defaultCenterLat,
                    longitude: payload.defaultCenterLng
                ),
                span: PointMapQueryView.span(forZoom: payload.defaultZoom)
            )
            mapView.setRegion(region, animated: false)
        }

        applyAnnotations(to: mapView, coordinator: coordinator)
        applyOverlays(to: mapView, coordinator: coordinator)
        coordinator.reportAnswerPosition()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    private var visiblePoints: [PointMapPoint] {
        // Reverse always shows every point so the user has candidates to click.
        if payload.showHighlight && !revealName && !payload.showAllPointsInQuestion && !payload.isReverse {
            return payload.points.filter { $0.id == payload.pointID }
        }
        return payload.points
    }

    private func applyAnnotations(to mapView: MKMapView, coordinator: Coordinator) {
        let visible = visiblePoints
        let visibleIDs = Set(visible.map { $0.id })

        let existing = mapView.annotations.compactMap { $0 as? PointMapAnnotation }
        var existingByID: [Int64: PointMapAnnotation] = [:]
        for annotation in existing {
            existingByID[annotation.pointID] = annotation
        }

        let toRemove = existing.filter { !visibleIDs.contains($0.pointID) }
        if !toRemove.isEmpty {
            mapView.removeAnnotations(toRemove)
        }

        for point in visible {
            // In reverse, never pre-highlight the answer — only after reveal.
            let isHighlighted = payload.showHighlight && point.id == payload.pointID && (!payload.isReverse || revealName)
            let coord = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
            if let annotation = existingByID[point.id] {
                if annotation.isHighlighted != isHighlighted
                    || annotation.showTooltip != revealName
                    || annotation.reverseInteractive != reverseInteractive
                    || annotation.name != point.name {
                    annotation.isHighlighted = isHighlighted
                    annotation.showTooltip = revealName
                    annotation.reverseInteractive = reverseInteractive
                    annotation.name = point.name
                    if let view = mapView.view(for: annotation) as? PointMapAnnotationView {
                        view.configure(with: annotation)
                    }
                }
                if annotation.coordinate.latitude != coord.latitude
                    || annotation.coordinate.longitude != coord.longitude {
                    annotation.coordinate = coord
                }
            } else {
                let annotation = PointMapAnnotation(
                    pointID: point.id,
                    coordinate: coord,
                    name: point.name,
                    isHighlighted: isHighlighted,
                    showTooltip: revealName,
                    reverseInteractive: reverseInteractive
                )
                mapView.addAnnotation(annotation)
            }
        }
    }

    private func applyOverlays(to mapView: MKMapView, coordinator: Coordinator) {
        let newSignature = payload.boundaries.map { "\($0.id):\($0.color.rawValue)" }
        guard newSignature != coordinator.boundarySignature else { return }
        coordinator.boundarySignature = newSignature

        mapView.removeOverlays(mapView.overlays)
        for geo in payload.boundaries {
            for ring in geo.geometry.rings {
                guard let outer = ring.first, outer.count >= 3 else { continue }
                let coords = outer.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
                let polygon = MKPolygon(coordinates: coords, count: coords.count)
                // The renderer callback only sees the polygon, so carry the
                // boundary's color on the (otherwise unused) title.
                polygon.title = geo.color.rawValue
                mapView.addOverlay(polygon)
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var lastPointID: Int64 = .min
        var boundarySignature: [String] = []
        weak var mapView: MKMapView?
        var onHoverChange: ((PointMapQueryView.HoverInfo?) -> Void)?
        var onAnswerSelected: ((Int64) -> Void)?
        var onAnswerPositionChange: ((PointMapQueryView.HoverInfo?) -> Void)?
        var tracksAnswerPosition = false
        var answerPointID: Int64 = .min
        var answerName: String = ""
        // Per-instance marker diameters, set from payload.pointSize in make/updateNSView.
        var normalDiameter: CGFloat = PointMapPointSize.medium.normalDiameter
        var highlightedDiameter: CGFloat = PointMapPointSize.medium.highlightedDiameter

        // Hover bookkeeping. AppKit can drop a marker's mouseExited when the
        // cursor crosses it quickly (the view resizes on hover, so its tracking
        // rect churns mid-gesture), leaving the marker stuck red/enlarged. Every
        // hovered view registers here, and the map-wide tracking area added in
        // makeNSView delivers mouseMoved/mouseExited to this coordinator so
        // stale hovers are force-ended on the next cursor movement.
        private let hoveredViews = NSHashTable<PointMapAnnotationView>.weakObjects()
        // Which point currently owns the SwiftUI hover tooltip, so ending a
        // stale hover doesn't clear the tooltip of the point actually hovered.
        private var hoverTooltipPointID: Int64?

        func registerHover(_ view: PointMapAnnotationView) {
            // Only one marker can genuinely be hovered; any other registered
            // view is a stale hover whose mouseExited was dropped.
            for other in hoveredViews.allObjects where other !== view {
                other.endHover()
            }
            hoveredViews.add(view)
        }

        func unregisterHover(_ view: PointMapAnnotationView) {
            hoveredViews.remove(view)
        }

        // The selectors are pinned explicitly: AppKit messages a tracking-area
        // OWNER as `mouseEntered:`/`mouseMoved:`/`mouseExited:` (unconditionally
        // — no respondsToSelector guard), while plain `@objc` on a non-NSResponder
        // would export `mouseEnteredWith:` etc. and the events would never land.
        // The empty mouseEntered must stay: the area registers enter/exit, so
        // AppKit WILL send it.
        @objc(mouseEntered:) func mouseEntered(with event: NSEvent) {}

        @objc(mouseMoved:) func mouseMoved(with event: NSEvent) {
            guard let mapView, hoveredViews.count > 0 else { return }
            let location = mapView.convert(event.locationInWindow, from: nil)
            for view in hoveredViews.allObjects
            where !view.convert(view.bounds, to: mapView).contains(location) {
                view.endHover()
            }
        }

        @objc(mouseExited:) func mouseExited(with event: NSEvent) {
            // The cursor left the map itself — nothing can still be hovered.
            for view in hoveredViews.allObjects {
                view.endHover()
            }
        }

        // Reports the answer point's current screen position so the SwiftUI overlay
        // can pin the locator pulse on it (forward queries, on advance) and the
        // persistent tooltip above it (forward queries, after reveal).
        // Reuses the same coordinate→view conversion as `reportHover`. The result
        // is delivered asynchronously because this is invoked during the SwiftUI
        // update cycle (make/updateNSView), and mutating @State synchronously there
        // triggers "Modifying state during view update".
        func reportAnswerPosition() {
            guard let mapView else { return }
            let info: PointMapQueryView.HoverInfo?
            if tracksAnswerPosition,
               let annotation = mapView.annotations
                .compactMap({ $0 as? PointMapAnnotation })
                .first(where: { $0.pointID == answerPointID }) {
                let mapPoint = mapView.convert(annotation.coordinate, toPointTo: mapView)
                let positionY = mapView.isFlipped ? mapPoint.y : (mapView.bounds.height - mapPoint.y)
                // A zero-sized or camera-wedged map makes convert() return
                // non-finite points. HoverInfo's synthesized == compares
                // CGFloats, and NaN != NaN, so a NaN position defeats the
                // caller's answerInfo dedupe and turns the report → setState →
                // update cycle into an unbounded loop (plus NaN .position
                // writes). Report "no position" instead — nil == nil holds.
                if mapPoint.x.isFinite, positionY.isFinite {
                    info = PointMapQueryView.HoverInfo(
                        pointID: annotation.pointID,
                        name: answerName,
                        position: CGPoint(x: mapPoint.x, y: positionY),
                        markerSize: highlightedDiameter
                    )
                } else {
                    info = nil
                }
            } else {
                info = nil
            }
            DispatchQueue.main.async { [weak self] in
                self?.onAnswerPositionChange?(info)
            }
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            reportAnswerPosition()
        }

        func reportHover(annotation: PointMapAnnotation, isHovering: Bool) {
            guard let mapView = mapView else { return }
            let info: PointMapQueryView.HoverInfo?
            let hoverPoint = isHovering
                ? mapView.convert(annotation.coordinate, toPointTo: mapView)
                : .zero
            // Same non-finite guard as reportAnswerPosition: never hand the
            // SwiftUI overlay a NaN position.
            if isHovering, hoverPoint.x.isFinite, hoverPoint.y.isFinite {
                let positionY = mapView.isFlipped ? hoverPoint.y : (mapView.bounds.height - hoverPoint.y)
                let size: CGFloat = annotation.isHighlighted ? highlightedDiameter : normalDiameter
                hoverTooltipPointID = annotation.pointID
                info = PointMapQueryView.HoverInfo(
                    pointID: annotation.pointID,
                    name: annotation.name,
                    position: CGPoint(x: hoverPoint.x, y: positionY),
                    markerSize: size
                )
            } else if isHovering {
                // Non-finite conversion: treat as no hover rather than pin a
                // tooltip at a garbage position.
                hoverTooltipPointID = nil
                info = nil
            } else {
                guard hoverTooltipPointID == annotation.pointID else { return }
                hoverTooltipPointID = nil
                info = nil
            }
            // Deferred delivery for the same reason as reportAnswerPosition:
            // endHover can run inside updateNSView (applyAnnotations'
            // removeAnnotations synchronously fires viewWillMove(toWindow: nil)
            // on a hovered marker), and the callback writes SwiftUI @State.
            // Main-queue FIFO preserves the enter/exit ordering decided above.
            DispatchQueue.main.async { [weak self] in
                self?.onHoverChange?(info)
            }
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let pma = annotation as? PointMapAnnotation else { return nil }
            let identifier = "PointMapAnnotation"
            let view: PointMapAnnotationView
            if let dequeued = mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? PointMapAnnotationView {
                dequeued.annotation = pma
                view = dequeued
            } else {
                view = PointMapAnnotationView(annotation: pma, reuseIdentifier: identifier)
            }
            view.coordinator = self
            view.configure(with: pma)
            return view
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let polygon = overlay as? MKPolygon {
                let renderer = MKPolygonRenderer(polygon: polygon)
                let color = BoundaryColor(rawValue: polygon.title ?? "") ?? .red
                renderer.strokeColor = color.nsColor
                renderer.lineWidth = 1.5
                renderer.fillColor = .clear
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

private final class PointMapAnnotation: NSObject, MKAnnotation {
    let pointID: Int64
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var name: String
    var isHighlighted: Bool
    var showTooltip: Bool
    var reverseInteractive: Bool

    init(pointID: Int64, coordinate: CLLocationCoordinate2D, name: String, isHighlighted: Bool, showTooltip: Bool, reverseInteractive: Bool) {
        self.pointID = pointID
        self.coordinate = coordinate
        self.name = name
        self.isHighlighted = isHighlighted
        self.showTooltip = showTooltip
        self.reverseInteractive = reverseInteractive
        super.init()
    }
}

private final class PointMapAnnotationView: MKAnnotationView {
    weak var coordinator: PointMapMKMapView.Coordinator?
    private let circleLayer = CALayer()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    // Keeps NSCursor push/pop balanced even when enter/exit events misbehave.
    private var cursorPushed = false

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        wantsLayer = true
        let containerLayer = CALayer()
        containerLayer.addSublayer(circleLayer)
        layer = containerLayer
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with annotation: PointMapAnnotation) {
        // During a reverse question, a hovered point should look like the chosen
        // answer in a forward query (red).
        let showRed = annotation.isHighlighted || (annotation.reverseInteractive && isHovered)
        let highlightedDiameter = coordinator?.highlightedDiameter ?? PointMapPointSize.medium.highlightedDiameter
        let normalDiameter = coordinator?.normalDiameter ?? PointMapPointSize.medium.normalDiameter
        let size: CGFloat = showRed ? highlightedDiameter : normalDiameter
        // The (0, 0) origin is LOAD-BEARING: macOS MapKit positions the view
        // around a frame of exactly (0, 0, size, size). "Fixing" the origin to
        // preserve the center sends every marker to the map's corner.
        frame = NSRect(x: 0, y: 0, width: size, height: size)
        layer?.frame = NSRect(x: 0, y: 0, width: size, height: size)
        circleLayer.frame = NSRect(x: 0, y: 0, width: size, height: size)
        circleLayer.cornerRadius = size / 2
        circleLayer.borderWidth = 1
        if showRed {
            circleLayer.backgroundColor = NSColor.red.cgColor
            circleLayer.borderColor = NSColor.white.cgColor
        } else {
            circleLayer.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.85).cgColor
            circleLayer.borderColor = NSColor.black.withAlphaComponent(0.3).cgColor
        }
        toolTip = nil
        centerOffset = .zero
        canShowCallout = false
    }

    override func mouseDown(with event: NSEvent) {
        if let annotation = annotation as? PointMapAnnotation, annotation.reverseInteractive {
            coordinator?.onAnswerSelected?(annotation.pointID)
            return
        }
        super.mouseDown(with: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
            trackingArea = nil
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard let pma = annotation as? PointMapAnnotation else { return }
        coordinator?.registerHover(self)
        isHovered = true
        if pma.reverseInteractive {
            configure(with: pma)
            if !cursorPushed {
                NSCursor.pointingHand.push()
                cursorPushed = true
            }
        }
        coordinator?.reportHover(annotation: pma, isHovering: true)
    }

    override func mouseExited(with event: NSEvent) {
        endHover()
    }

    // Central hover teardown — called on mouseExited, but also by the
    // coordinator's validation sweep when this view's exit event was dropped,
    // and on reuse/removal. Safe to call redundantly.
    func endHover() {
        coordinator?.unregisterHover(self)
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
        guard isHovered else { return }
        isHovered = false
        guard let pma = annotation as? PointMapAnnotation else { return }
        if pma.reverseInteractive {
            configure(with: pma)
        }
        coordinator?.reportHover(annotation: pma, isHovering: false)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        endHover()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        // Removed from the window mid-hover (annotation churn, query advance):
        // end the hover so the pushed cursor and the coordinator's registration
        // don't outlive the view's on-screen life.
        if newWindow == nil {
            endHover()
        }
        super.viewWillMove(toWindow: newWindow)
    }
}
