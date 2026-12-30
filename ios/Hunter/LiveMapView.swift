#if os(iOS) && canImport(SwiftUI) && canImport(MapKit) && canImport(CryptoKit)
import SwiftUI
import UIKit
import MapKit
import Foundation

// Keep relay keys and message history out of the map and its annotations.
private struct MapPerson: Identifiable {
    let id: String
    let name: String
    let topic: String
    var profile: String { String(id.prefix(10)) }
}

// A local control. Stopping never requires opening MapKit or authorizing a new session.
@MainActor
struct BackgroundSharingBar: View {
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var sender = BackgroundSharing.shared
    @State private var recipients: [MapPerson] = []
    @State private var chooseRecipient = false
    private let storage: ChatArchive

    init(storage: ChatArchive) { self.storage = storage }

    private func showRecipients() {
        guard phase == .active else { return }
        recipients = sender.sharing.keys.sorted().map { id in
            let contact = try? storage.book.find(id)
            return MapPerson(id: id, name: contact?.name ?? "Контакт", topic: "")
        }
        chooseRecipient = !recipients.isEmpty
    }

    var body: some View {
        if !sender.sharing.isEmpty {
            HStack(spacing: 10) {
                Button(action: showRecipients) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: "location.fill")
                            Text("Передаю в фоне · \(sender.sharing.count)")
                            Image(systemName: "chevron.down")
                        }.font(.footnote.bold()).foregroundColor(HunterStyle.amber)
                        Text(sender.gpsStatus).font(.caption).foregroundColor(HunterStyle.muted)
                            .multilineTextAlignment(.leading).lineLimit(2)
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.buttonStyle(.plain)
                    .accessibilityHint("Выбрать получателя и остановить показ")
                    .confirmationDialog("Кому прекратить показ места?", isPresented: $chooseRecipient,
                                        titleVisibility: .visible) {
                        ForEach(recipients) { person in
                            Button("Остановить · \(person.name) · \(person.profile)", role: .destructive) {
                                sender.stopSharing(person.id)
                            }
                        }
                        Button("Отмена", role: .cancel) {}
                    }
                Button("Стоп всем", role: .destructive) { sender.stopAllSharing() }
                    .buttonStyle(.bordered).font(.footnote.bold())
            }.padding(.horizontal, 14).padding(.vertical, 4)
                .background(HunterStyle.night)
                .opacity(phase == .active ? 1 : 0)
                .onChange(of: phase) { value in
                    if value != .active { chooseRecipient = false; recipients = [] }
                }
        }
    }
}

private struct ContactPin {
    let person: MapPerson
    let spot: LiveSpot
    let age: Int64
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: spot.latitude, longitude: spot.longitude)
    }
    var detail: String {
        String(format: "±%.0f м", spot.accuracy) + " · \(age) с назад"
    }
}

private struct CameraRequest {
    enum Action { case overview, focus(String), zoom(Double) }
    let id = UUID()
    let action: Action
}

@MainActor
struct LiveMapView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var session: LiveMapSession
    @State private var people: [MapPerson] = []
    @State private var pendingShare: MapPerson?
    @State private var showingTraccar = false
    @State private var camera = CameraRequest(action: .overview)
    @State private var problem = ""
    @State private var closed = false
    private let storage: ChatArchive

    init(storage: ChatArchive) {
        self.storage = storage
        _session = StateObject(wrappedValue: LiveMapSession(storage: storage))
    }

    private func load() {
        guard phase == .active, !closed else { return }
        do {
            people = try storage.book.contacts().filter { !$0.secret.isEmpty && !storage.blocked($0.peer) }.map {
                MapPerson(id: $0.peer, name: $0.name, topic: $0.topic)
            }
            problem = ""
        } catch {
            people = []
            problem = "Не удалось открыть список контактов. Закройте карту и повторите попытку."
        }
        let available = Set(people.map(\.id))
        for id in session.listening.subtracting(available) { session.listen(id, enabled: false) }
        // The sender validates active recipients independently, even when the map is closed.
    }

    private func shutDown() {
        guard !closed else { return }
        closed = true
        pendingShare = nil
        session.close()
    }

    private func finish() {
        shutDown()
        dismiss()
    }

    private func confirmShare(_ person: MapPerson) {
        guard phase == .active, !closed, session.sharing.count < 3,
              session.sharing[person.id] == nil else { return }
        do {
            guard !storage.blocked(person.id), let contact = try storage.book.find(person.id),
                  contact.name == person.name else {
                load()
                problem = "Контакт изменился. Проверьте получателя ещё раз."
                return
            }
            problem = ""
            session.share(person.id)
        } catch { problem = "Не удалось проверить получателя. Передача не началась." }
    }

    private func pin(for person: MapPerson) -> ContactPin? {
        guard session.listening.contains(person.id), let spot = session.spots[person.id] else { return nil }
        let age = max(0, session.now - spot.at)
        guard age < 50 else { return nil }
        return ContactPin(person: person, spot: spot, age: age)
    }

    private func listening(_ id: String) -> Binding<Bool> {
        Binding(get: { session.listening.contains(id) }, set: { enabled in
            guard !closed, phase == .active, !enabled || session.listening.count < 10 else { return }
            session.listen(id, enabled: enabled)
        })
    }

    private func since(_ start: Int64) -> String {
        let time = Date(timeIntervalSince1970: TimeInterval(start)).formatted(date: .omitted, time: .shortened)
        return "с \(time)"
    }

    private var canvas: some View {
        VStack(spacing: 0) {
            ContactMapCanvas(pins: people.compactMap { pin(for: $0) }, camera: camera)
            HStack(spacing: 18) {
                Button { camera = CameraRequest(action: .overview) } label: {
                    Label("Обзор", systemImage: "globe.europe.africa.fill")
                }
                Spacer()
                Button { camera = CameraRequest(action: .zoom(2)) } label: {
                    Image(systemName: "minus.circle.fill").font(.title2).frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel("Отдалить")
                Button { camera = CameraRequest(action: .zoom(0.5)) } label: {
                    Image(systemName: "plus.circle.fill").font(.title2).frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel("Приблизить")
            }.padding(.horizontal, 14).background(HunterStyle.night)
        }
    }

    @ViewBuilder private var transmitting: some View {
        if !session.sharing.isEmpty {
            Section {
                ForEach(people.filter { session.sharing[$0.id] != nil }) { person in
                    if let start = session.sharing[person.id] {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(person.name).font(.headline)
                                Text("\(person.profile) · \(since(start))")
                                    .monospacedDigit().foregroundColor(HunterStyle.amber)
                            }
                            Spacer()
                            Button("Остановить", role: .destructive) { session.stopSharing(person.id) }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            } header: { Text("Передаю в фоне до отключения") }
            footer: { Text("Закрытие карты и блокировка экрана не выключают показ. Его можно остановить и на главном экране.") }
        }
    }

    private func contactRow(_ person: MapPerson) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: "person.fill").foregroundColor(HunterStyle.night)
                    .frame(width: 38, height: 38).background(HunterStyle.shine, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name).font(.headline)
                    Text("\(person.profile) · \(person.topic)").font(.caption)
                        .foregroundColor(HunterStyle.muted).lineLimit(2)
                }
            }
            Toggle("Принимать метку", isOn: listening(person.id))
                .disabled(!session.listening.contains(person.id) && session.listening.count >= 10)
                .tint(HunterStyle.teal)
            if let point = pin(for: person) {
                Button { camera = CameraRequest(action: .focus(person.id)) } label: {
                    Label("На карте · \(point.detail)", systemImage: "scope")
                }.buttonStyle(.borderless)
            } else if session.listening.contains(person.id) {
                Text("Нет свежей метки. Контакт должен включить показ для вас.")
                    .font(.footnote).foregroundColor(HunterStyle.muted)
            }
            Divider()
            if let start = session.sharing[person.id] {
                Button(role: .destructive) { session.stopSharing(person.id) } label: {
                    Label("Остановить показ · \(since(start))", systemImage: "stop.circle.fill")
                        .monospacedDigit()
                }.buttonStyle(.borderless)
            } else {
                Button { pendingShare = person } label: {
                    Label("Делиться до отключения", systemImage: "location.fill")
                }.buttonStyle(.borderless).disabled(session.sharing.count >= 3)
            }
        }.font(.subheadline).padding(.vertical, 6)
    }

    private var contactList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Приём \(session.listening.count)/10 · Показ \(session.sharing.count)/3")
                    .font(.footnote.bold()).foregroundColor(HunterStyle.muted)
                Spacer()
                if !session.sharing.isEmpty {
                    Button("Остановить всем", role: .destructive) { session.stopAllSharing() }
                        .buttonStyle(.bordered).font(.footnote.bold())
                }
            }.padding(.horizontal, 16).padding(.vertical, 6)
            List {
                if !problem.isEmpty { Text(problem).foregroundColor(HunterStyle.amber) }
                transmitting
                Button { showingTraccar = true } label: {
                    Label("Моя точка в Traccar",systemImage:"location.circle")
                }
                Section {
                    if !session.gpsStatus.isEmpty {
                        Text(session.gpsStatus).font(.footnote).foregroundColor(HunterStyle.amber)
                    }
                    if !session.status.isEmpty { Text(session.status).font(.footnote) }
                    if people.isEmpty && problem.isEmpty {
                        Text("Сначала сохраните друг друга в записной книге после сверки кода и согласия на чат.")
                    }
                    ForEach(people) { person in contactRow(person) }
                } header: { Text("Выберите, чьи метки принимать") }
                footer: {
                    Text("Приём работает на открытой карте и не передаёт ваше место. Примерно раз в 25 секунд приходит новая точка. Через 50 секунд без свежих данных метка исчезает. Закрытие карты не выключает ваш показ другим людям.")
                }
            }.scrollContentBackground(.hidden)
        }.background(HunterBackdrop())
    }

    var body: some View {
        NavigationStack {
            GeometryReader { area in
                if area.size.width > area.size.height * 1.3 {
                    HStack(spacing: 0) {
                        canvas.frame(width: area.size.width * 0.48)
                        contactList
                    }
                } else {
                    VStack(spacing: 0) {
                        canvas.frame(height: min(390, area.size.height * 0.44))
                        contactList
                    }
                }
            }
            .navigationTitle("Карта контактов")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { finish() } } }
        }
        .tint(HunterStyle.cyan)
        .opacity(phase == .active && !closed ? 1 : 0)
        .background(HunterStyle.night.ignoresSafeArea())
        .allowsHitTesting(phase == .active && !closed)
        .onAppear { load() }
        .onDisappear { shutDown() }
        .sheet(isPresented:$showingTraccar) { TraccarExport() }
        .onChange(of: phase) { value in
            if value == .background { finish() }
            else if value == .active { load() }
        }
        .alert(item: $pendingShare) { person in
            Alert(title: Text("Делиться до отключения?"),
                  message: Text("Получатель — \(person.name) · \(person.profile).\n\nДо остановки iPhone определяет ваше место и показывает системный индикатор. Даже при закрытой карте, свёрнутом приложении и заблокированном экране зашифрованные координаты, точность и время уходят примерно каждые 25 секунд, в том числе когда получатель не смотрит карту.\n\nrouter.metapage.io видит IP-адрес, время и канал. Получатель может сохранить метку. Расход батареи вырастет. Возможны паузы из-за iOS и сети.\n\nОстановите показ на карте или главном экране. Последняя точка может быть видна ещё до 50 секунд. После завершения приложения включите показ заново."),
                  primaryButton: .default(Text("Делиться до отключения")) { confirmShare(person) },
                  secondaryButton: .cancel(Text("Отмена")))
        }
    }
}

// Update points in place. The one-second age tick must not undo a pan or pinch.
@MainActor
private struct ContactMapCanvas: UIViewRepresentable {
    let pins: [ContactPin]
    let camera: CameraRequest

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var annotations: [String: MKPointAnnotation] = [:]
        var applied: UUID?

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard annotation is MKPointAnnotation else { return nil }
            let key = "hunter.contact"
            let marker = (mapView.dequeueReusableAnnotationView(withIdentifier: key) as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: key)
            marker.annotation = annotation
            marker.markerTintColor = UIColor(red: 0.03, green: 0.55, blue: 0.57, alpha: 1)
            marker.glyphTintColor = .white
            marker.glyphImage = UIImage(systemName: "person.fill")
            marker.titleVisibility = .visible
            marker.subtitleVisibility = .visible
            marker.displayPriority = .required
            marker.canShowCallout = true
            return marker
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.showsUserLocation = false
        map.isPitchEnabled = false
        map.showsScale = true
        map.pointOfInterestFilter = .excludingAll
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        let ids = Set(pins.map { $0.person.id })
        let existing = Set(coordinator.annotations.keys)
        for id in existing.subtracting(ids) {
            if let prior = coordinator.annotations.removeValue(forKey: id) { map.removeAnnotation(prior) }
        }
        for pin in pins {
            let id = pin.person.id
            let previous = coordinator.annotations[id]
            let annotation = previous ?? MKPointAnnotation()
            if previous == nil || annotation.coordinate.latitude != pin.spot.latitude ||
                annotation.coordinate.longitude != pin.spot.longitude {
                annotation.coordinate = pin.coordinate
            }
            if annotation.title != pin.person.name { annotation.title = pin.person.name }
            if annotation.subtitle != pin.detail { annotation.subtitle = pin.detail }
            if previous == nil {
                coordinator.annotations[id] = annotation
                map.addAnnotation(annotation)
            }
        }
        let requested = coordinator.applied != camera.id
        guard requested || !ids.isSubset(of: existing) else { return }
        coordinator.applied = camera.id
        let action: CameraRequest.Action = requested ? camera.action : .overview
        let animate = map.window != nil && !UIAccessibility.isReduceMotionEnabled
        switch action {
        case .overview:
            if pins.count == 1, let pin = pins.first {
                center(map, on: pin, animated: animate)
            } else if pins.isEmpty {
                map.setVisibleMapRect(.world, animated: false)
            } else {
                map.showAnnotations(Array(coordinator.annotations.values), animated: animate)
            }
        case .focus(let id):
            guard let pin = pins.first(where: { $0.person.id == id }) else { return }
            center(map, on: pin, animated: animate)
            if let marker = coordinator.annotations[id] { map.selectAnnotation(marker, animated: animate) }
        case .zoom(let factor):
            var region = map.region
            region.span.latitudeDelta = max(0.0005, min(170, region.span.latitudeDelta * factor))
            region.span.longitudeDelta = max(0.0005, min(359, region.span.longitudeDelta * factor))
            map.setRegion(region, animated: animate)
        }
    }

    private func center(_ map: MKMapView, on pin: ContactPin, animated: Bool) {
        let extent = max(450, pin.spot.accuracy * 6)
        let region = MKCoordinateRegion(center: pin.coordinate, latitudinalMeters: extent, longitudinalMeters: extent)
        map.setRegion(region, animated: animated)
    }
}
#endif
