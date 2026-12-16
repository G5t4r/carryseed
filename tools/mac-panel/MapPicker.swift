// SPDX-License-Identifier: GPL-3.0-or-later
// Choosing where iOS is on Apple's map (MapKit): click the map or drag the pin, or search for a
// place. Settings > Device > Location and Device > Location > Custom Location… open it; the
// place chosen becomes the custom location (LocationSync).
import AppKit
import CoreLocation
import MapKit

@MainActor
final class MapPicker: NSObject, MKMapViewDelegate, NSWindowDelegate {
    private static var shown = [ObjectIdentifier: MapPicker]()

    static func close(_ location: LocationSync) {
        shown[ObjectIdentifier(location)]?.window.close()
    }

    // Opens the picker (or brings it forward), starting at iOS's custom place, else this Mac's.
    static func open(_ location: LocationSync) {
        if let shown = shown[ObjectIdentifier(location)] {
            shown.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let picker = MapPicker(start: location.custom ?? location.macCoordinate,
                               mac: { location.macCoordinate }) { coordinate in
            location.use(.custom, coordinate: coordinate)
        }
        shown[ObjectIdentifier(location)] = picker
        picker.window.center()
        picker.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private let window: NSWindow
    private let map = MKMapView()
    private let search = NSSearchField()
    private let place = NSTextField(labelWithString: "Click the map to choose a place.")
    private let coordinates = NSTextField(labelWithString: "")
    private let use = NSButton(title: "Use This Location", target: nil, action: nil)
    private let here = NSButton(title: "Go to This Mac", target: nil, action: nil)
    private let pin = MKPointAnnotation()
    private let geocoder = CLGeocoder()
    private var searching: MKLocalSearch?
    private var results: [MKMapItem] = []
    private var chosen: CLLocationCoordinate2D?
    private let mac: () -> CLLocationCoordinate2D?
    private let done: (CLLocationCoordinate2D) -> Void

    private init(start: CLLocationCoordinate2D?, mac: @escaping () -> CLLocationCoordinate2D?,
                 done: @escaping (CLLocationCoordinate2D) -> Void) {
        self.mac = mac
        self.done = done
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Choose Location for iOS"
        window.minSize = NSSize(width: 520, height: 400)
        window.isReleasedWhenClosed = false
        window.delegate = self

        map.delegate = self
        map.showsZoomControls = true
        map.showsCompass = true
        map.showsScale = true
        map.pointOfInterestFilter = .includingAll
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
        click.delaysPrimaryMouseButtonEvents = false
        map.addGestureRecognizer(click)

        search.placeholderString = "Search for a place or address"
        search.sendsWholeSearchString = true
        search.target = self
        search.action = #selector(find)

        place.font = .systemFont(ofSize: 13, weight: .medium)
        place.lineBreakMode = .byTruncatingTail
        coordinates.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        coordinates.textColor = .secondaryLabelColor
        coordinates.isSelectable = true
        let text = NSStackView(views: [place, coordinates])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        here.target = self
        here.action = #selector(goToMac)
        here.toolTip = "Move the pin to where this Mac is"
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        use.target = self
        use.action = #selector(choose)
        use.bezelColor = .controlAccentColor
        use.isEnabled = false
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [text, spacer, here, cancel, use])
        bar.alignment = .centerY
        bar.spacing = 8

        let content = NSView()
        for view in [search, map, bar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            map.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            map.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            map.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.topAnchor.constraint(equalTo: map.bottomAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        window.contentView = content
        window.initialFirstResponder = search

        if let start {
            map.setRegion(MKCoordinateRegion(center: start, latitudinalMeters: 4000, longitudinalMeters: 4000),
                          animated: false)
            set(start)
        }
        refreshHere()
    }

    private func refreshHere() {
        here.isEnabled = mac() != nil
    }

    // The pin goes to coordinate; the bar names the place (Apple's reverse geocoding).
    private func set(_ coordinate: CLLocationCoordinate2D, name: String? = nil) {
        chosen = coordinate
        pin.coordinate = coordinate
        if map.annotations.isEmpty { map.addAnnotation(pin) }
        use.isEnabled = true
        coordinates.stringValue = String(format: "%.6f, %.6f", coordinate.latitude, coordinate.longitude)
        place.stringValue = name ?? "Looking up the place…"
        geocoder.cancelGeocode()
        guard name == nil else { return }
        let asked = coordinate
        geocoder.reverseGeocodeLocation(CLLocation(latitude: asked.latitude, longitude: asked.longitude)) {
            [weak self] marks, _ in
            DispatchQueue.main.async {
                guard let self, let chosen = self.chosen,
                      chosen.latitude == asked.latitude, chosen.longitude == asked.longitude else { return }
                self.place.stringValue = marks?.first.map(Self.describe) ?? "Unnamed place"
            }
        }
    }

    private static func describe(_ mark: CLPlacemark) -> String {
        let parts = [mark.name, mark.locality, mark.administrativeArea, mark.country]
            .compactMap { $0 }.filter { !$0.isEmpty }
        var seen = Set<String>()
        return parts.filter { seen.insert($0).inserted }.joined(separator: ", ")
    }

    @objc private func clicked(_ gesture: NSClickGestureRecognizer) {
        let point = gesture.location(in: map)
        // A click on the pin itself is the start of a drag, not a new place.
        if let view = map.view(for: pin), view.frame.contains(point) { return }
        set(map.convert(point, toCoordinateFrom: map))
    }

    @objc private func find() {
        let query = search.stringValue.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        searching?.cancel()
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = map.region
        let local = MKLocalSearch(request: request)
        searching = local
        local.start { [weak self] response, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let items = Array((response?.mapItems ?? []).prefix(10))
                self.results = items
                if items.isEmpty {
                    self.place.stringValue = "No place found for “\(query)”."
                } else if items.count == 1 {
                    self.go(items[0])
                } else {
                    self.offer(items)
                }
            }
        }
    }

    // Several places match: a menu under the search field to pick one.
    private func offer(_ items: [MKMapItem]) {
        let menu = NSMenu()
        for (index, item) in items.enumerated() {
            let detail = [item.placemark.locality, item.placemark.administrativeArea, item.placemark.country]
                .compactMap { $0 }.filter { !$0.isEmpty && $0 != item.name }.joined(separator: ", ")
            let entry = menu.addItem(withTitle: item.name ?? "Place", action: #selector(picked(_:)), keyEquivalent: "")
            entry.target = self
            entry.tag = index
            if !detail.isEmpty {
                let title = NSMutableAttributedString(string: (item.name ?? "Place"),
                                                      attributes: [.font: NSFont.menuFont(ofSize: 0)])
                title.append(NSAttributedString(string: "  " + detail, attributes: [
                    .font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.secondaryLabelColor]))
                entry.attributedTitle = title
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: search.bounds.height + 4), in: search)
    }

    @objc private func picked(_ sender: NSMenuItem) {
        guard results.indices.contains(sender.tag) else { return }
        go(results[sender.tag])
    }

    private func go(_ item: MKMapItem) {
        let coordinate = item.placemark.coordinate
        map.setRegion(MKCoordinateRegion(center: coordinate, latitudinalMeters: 2500, longitudinalMeters: 2500),
                      animated: true)
        set(coordinate, name: [item.name, item.placemark.locality, item.placemark.country]
            .compactMap { $0 }.filter { !$0.isEmpty }.reduce(into: [String]()) {
                if !$0.contains($1) { $0.append($1) }
            }.joined(separator: ", "))
    }

    @objc private func goToMac() {
        refreshHere()
        guard let coordinate = mac() else { return }
        map.setRegion(MKCoordinateRegion(center: coordinate, latitudinalMeters: 2500, longitudinalMeters: 2500),
                      animated: true)
        set(coordinate)
    }

    @objc private func choose() {
        guard let chosen else { return }
        done(chosen)
        window.close()
    }

    @objc private func cancel() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        geocoder.cancelGeocode()
        searching?.cancel()
        Self.shown = Self.shown.filter { $0.value !== self }
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard annotation === pin else { return nil }
        let view = mapView.dequeueReusableAnnotationView(withIdentifier: "pin") as? MKMarkerAnnotationView
            ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "pin")
        view.annotation = annotation
        view.isDraggable = true
        view.markerTintColor = .systemRed
        view.glyphImage = NSImage(systemSymbolName: "iphone", accessibilityDescription: "iOS")
        view.animatesWhenAdded = true
        return view
    }

    func mapView(_ mapView: MKMapView, annotationView view: MKAnnotationView,
                 didChange newState: MKAnnotationView.DragState, fromOldState oldState: MKAnnotationView.DragState) {
        if newState == .ending || newState == .canceling {
            view.dragState = .none
            set(pin.coordinate)
        }
    }
}
