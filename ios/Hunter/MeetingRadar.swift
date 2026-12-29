import Foundation
import CoreBluetooth
import CoreLocation

final class MeetingRadar: NSObject, CBCentralManagerDelegate, CBPeripheralManagerDelegate {
    private var link=RadarLink()
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var next=0.0, refresh=0.0
    private var token=""
    private var central:CBCentralManager?
    private var beacon:CBPeripheralManager?

    private var peerBLE:UUID?
    private var warning=""
    private var tune=""
    var changed: () -> Void = {}
    var send: (Data) -> Void = { _ in }
    var enabled:Bool { link.enabled }
    private var autoMotion=AutoMotion()
    private let sensors=WalkSensors()
    private var visible=false, sampling=false, attempted=false
    private var usesStreet = false
    private var motionRefresh=0.0
    private func localKind(_ t:Double)->String {
        guard let r=link.reading(t), !r.relayed, ["B","C","W"].contains(r.source), t-r.at<1.6 else { return "" }
        return r.source
    }
    private var geo = GeoTrack()
    private let geoSensors = GeoSensors()
    private let access = CLLocationManager()
    private var geoTimer: Timer?
    private var collecting = false
    private var geoNote = ""
    private var weakPosition = false
    private var weakCourse = false
    private(set) var geoAllowed = false
    private var geoPermissionIssue: String? {
        switch access.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            return access.accuracyAuthorization == .fullAccuracy ? nil :
                "Включите «Точная геопозиция» в настройках приложения."
        case .notDetermined: return "Разрешите доступ к точной геопозиции."
        default: return "Проверьте доступ к геопозиции в настройках iPhone."
        }
    }
    private func geoLive(_ t: Double) -> Bool {
        geoAllowed && visible && link.live(t) && geoPermissionIssue == nil
    }
    private func collectingNow(_ t: Double) -> Bool {
        collecting && geoLive(t) && geo.paired(t)
    }
    private func sendGeo(_ text: String, _ t: Double) {
        if let packet = link.packet("G6", Data(text.utf8), t) { send(packet) }
    }
    private func pauseGeo(_ t: Double) {
        guard collecting else { return }
        collecting = false
        geoSensors.stop()
        weakPosition = false
        weakCourse = false
        geo.position(0, 0, -1, t)
        geo.course(0, -1, t)
        geoNote = ""
    }
    private func closeGeo(_ t: Double) {
        pauseGeo(t)
        if geoTimer != nil {
            geoTimer?.invalidate()
            geoTimer = nil
            sendGeo(geo.close(), t)
        }
        geo.reset()
        geoNote = ""
    }
    private func syncGeo(_ t: Double) {
        guard geoLive(t) else {
            if geoTimer != nil { closeGeo(t) }
            return
        }
        if geoTimer == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
                guard let self, self.geoTimer === timer else { timer.invalidate(); return }
                self.syncGeo(self.now)
                self.notify()
            }
            geoTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        if !geo.paired(t) {
            pauseGeo(t)
        } else if !collecting {
            collecting = true
            geoSensors.start({ [weak self] lat, lon, accuracy, stamp in
                guard let self, self.collectingNow(self.now) else { return }
                self.weakPosition = accuracy > 20
                self.geo.position(lat, lon, accuracy, stamp)
                self.notify()
            }, { [weak self] degrees, error, stamp in
                guard let self, self.collectingNow(self.now) else { return }
                self.weakCourse = error > 20
                self.geo.course(degrees, error, stamp)
                self.notify()
            }, { [weak self] note in
                guard let self, self.collecting else { return }
                self.geoNote = note
                self.changed()
            })
        }
        if geoLive(t), let frame = geo.frame(t) { sendGeo(frame, t) }
    }
    var reading: RadarReading? {
        let t = now
        guard link.live(t) else { return nil }
        if geoAllowed {
            guard collectingNow(t), let fix = geo.fix(t) else { return nil }
            return RadarReading(source: "G", meters: fix.distance, angle: fix.angle, at: t)
        }
        guard var fix = link.reading(t) else { return nil }
        if visible && !fix.relayed && fix.angle==nil && localKind(t)==fix.source {
            fix.sector=autoMotion.sector(fix.source,t)
            if fix.sector==nil,let last=autoMotion.retained(fix.source,t) {
                fix.sector=last;fix.held=true
            }
        }
        return fix
    }
    var myMotion:Bool { visible && autoMotion.moving(now) }
    var peerMotion:Bool { visible && autoMotion.otherMoving(now) }
    var hasSector:Bool { reading?.sector != nil }
    var autoTitle:String? {
        let t=now
        guard visible,link.live(t), !geoAllowed else { return nil }
        if reading?.held==true { return "Авто · Последняя оценка" }
        if hasSector { return "Авто · Сектор найден" }
        if !autoMotion.compass(t) || localKind(t).isEmpty { return "Авто · Сторона неясна" }
        if !autoMotion.measured(t) { return "Авто · Ждём второй телефон" }
        return autoMotion.samples<9 ? "Авто · Сравниваем движение" : "Авто · Сторона неясна"
    }
    private func autoHint(_ t:Double)->String {

        if reading?.held==true { return "Сторона по прошлому замеру. При стабильном расстоянии она видна до 12 секунд." }
        if hasSector { return "Жёлтый сектор показывает примерную сторону. Он меняется при движении обоих участников." }
        if !autoMotion.compass(t) { return "Нет надёжного курса. Держите телефон перед собой. Магнитные помехи мешают оценке." }
        if localKind(t).isEmpty { return "Для оценки нужен устойчивый сигнал на вашем телефоне." }
        if !autoMotion.measured(t) { return "Оба участника должны открыть радар версии 0.18 или новее. Ждём данные движения." }
        if autoMotion.samples<9 { return "Идите как обычно, держа телефон перед собой. Радар сравнивает движение обоих участников." }
        if usesStreet { return "При постоянной дальности определить сторону только по Bluetooth не получится." }
        return "По одной дальности сторона неизвестна. На улице можно выбрать режим 360° на обоих телефонах."
    }
    func setRadarVisible(_ value:Bool) {
        guard visible != value else { return }
        visible = value
        if geoAllowed { syncGeo(now) } else { syncMotion(now) }
    }
    private func pauseMotion(_ t:Double) {
        if sampling { sensors.stop() }
        if attempted,let line=autoMotion.frame(t,true),let data=link.packet("M2",Data(line.utf8),t) { send(data) }
        sampling=false; attempted=false; autoMotion.clear()
    }
    private func syncMotion(_ t:Double) {
        guard !geoAllowed,visible,link.live(t) else {
            if attempted { pauseMotion(t) }
            return
        }
        if !attempted {
            attempted=true
            sampling=sensors.start { [weak self] heading,acceleration,quality,at in
                guard let self, self.sampling,self.visible else { return }
                let time=self.now
                if !self.link.live(time) { self.pauseMotion(time); return }
                self.autoMotion.motion(heading,acceleration,quality,at)
                if time>=self.motionRefresh {
                    self.motionRefresh=time+0.12
                    self.syncMotion(time); self.changed()
                }
            }
        }
        if sampling, let line=autoMotion.frame(t),let data=link.packet("M2",Data(line.utf8),t) { send(data) }
    }
    var canTune:Bool { reading?.source=="B" && reading?.relayed==false }
    var message:String {
        if enabled {
            if geoAllowed {
                let t = now
                let title = "360° с геопозицией · \(link.seconds(t)) с\n"
                if let issue = geoPermissionIssue { return title + issue }
                if !link.live(t) || !geo.paired(t) {
                    return title + "Оба участника должны выбрать «360° с геопозицией» и оставить радар открытым."
                }
                if !geoNote.isEmpty { return title + geoNote }
                if weakPosition { return title + "Точности геопозиции не хватает. Выйдите на открытое место." }
                if weakCourse { return title + "Низкая точность компаса. Отойдите от металла и держите телефон экраном вверх." }
                if geo.fix(t) == nil { return title + geo.status(t) }
                return title + "Держите телефон горизонтально, экраном вверх. Угол отсчитывается вправо от верхнего края."
            }
            let time="Радар без GPS · \(link.seconds(now)) с"
            if !link.live(now) { return time+"\nЖдём согласия собеседника. Нужна версия 0.13 или новее." }
            if reading==nil { return time+"\n"+(warning.isEmpty ? "Ищем радиосигнал. Оставьте оба экрана открытыми." : warning) }
            if canTune && !tune.isEmpty { return time+"\n"+tune }
            if autoTitle != nil { return time+"\n"+autoHint(now) }
            if reading?.source=="B" { return time+"\nПрепятствия и люди меняют силу сигнала. По Bluetooth угол неизвестен." }
            return time+"\nДержите телефон вертикально и направьте задней стороной к участнику."
        }
        if link.offered(now) { return "Собеседник включил радар. Выберите тот же режим." }
        return link.ended.isEmpty ? "Выберите одинаковый режим на обоих телефонах." : link.ended
    }
    func calibrate() {
        guard canTune else { return }
        autoMotion.resetRange()
        tune=link.filter.calibrate(now) ? "Сигнал на 1 м сохранён до конца сеанса" : "Подождите 5 секунд на расстоянии 1 м и повторите"
        changed()
    }
    func begin(geoEnabled: Bool = false, street: Bool = false) {
        guard !enabled, !(street && geoEnabled) else { return }
        usesStreet = street
        geo = GeoTrack()
        geoAllowed = geoEnabled
        if geoEnabled { geoSensors.requestAccess() }
        link.begin(now, "I")
        next=0; tick(); changed()
    }
    func stop(_ message:String="Измерение остановлено") {
        let signal=enabled
        endRadios()
        geoAllowed=false
        link.disable(message)
        if signal { send(Data(link.frame(now).utf8)) }
        changed()
    }
    func reset(){
        endRadios()
        geo = GeoTrack()
        usesStreet = false
        geoAllowed=false; visible=false
        link=RadarLink();next=0
    }
    func receive(_ data:Data) {
        guard data.count<=11100,let line=String(data:data,encoding:.utf8) else { return }
        let t=now
        if line.hasPrefix("WHI2|") {
            link.receive(line,t)
            reconcile(t);changed()
        } else if let (kind,payload)=link.decode(line,t) {
            if kind == "G6", geoLive(t), let text = String(data: payload, encoding: .utf8) {
                geo.receive(text, t)
                syncGeo(t)
                notify()
            } else if kind == "M2", !geoAllowed, visible, sampling, payload.count <= 75,
                      let text = String(data: payload, encoding: .utf8) {
                autoMotion.receive(text, localKind(t), t)
                notify()
            }
        }
    }
    func tick() {
        let t=now,was=enabled
        link.expire(t)
        syncMotion(t)
        if was && !enabled { send(Data(link.frame(t).utf8)) }
        if enabled && t>=next { send(Data(link.frame(t).utf8));next=t+1.6 }
        reconcile(t)
    }
    private func reconcile(_ t:Double) {
        guard link.live(t) else {
            if !token.isEmpty || geoTimer != nil { endRadios() }
            if !enabled { geoAllowed = false }
            return
        }
        if token != link.mine {
            endRadios()
            token = link.mine
            send(Data(link.frame(t).utf8)); next=t+1.6
            if !geoAllowed {
                syncMotion(t)
                // The Android GATT central already measures this connection's RSSI.
                // Do not open a second advertiser or scanner in Bluetooth-only mode.
                if usesStreet { return }
                central=CBCentralManager(delegate:self,queue:.main,options:[CBCentralManagerOptionShowPowerAlertKey:false])
                beacon=CBPeripheralManager(delegate:self,queue:.main,options:[CBPeripheralManagerOptionShowPowerAlertKey:false])
            }
        }
        if geoAllowed { syncGeo(t) }
    }
    private func endRadios(){
        closeGeo(now)
        pauseMotion(now);autoMotion=AutoMotion()
        token="";peerBLE=nil;warning="";tune=""
        if central?.state == .poweredOn { central?.stopScan() }
        central?.delegate=nil; central=nil
        if beacon?.state == .poweredOn { beacon?.stopAdvertising() }
        beacon?.delegate=nil; beacon=nil
    }
    func peripheralManagerDidUpdateState(_ peripheral:CBPeripheralManager) {
        guard peripheral===beacon,link.live(now) else { return }
        if peripheral.state == .poweredOn {
            peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey:[CBUUID(string:link.beacon)]])
        }
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager) {
        guard central===self.central,link.live(now) else { return }
        if central.state == .poweredOn {
            central.scanForPeripherals(withServices:[CBUUID(string:link.remoteBeacon)],
                options:[CBCentralManagerScanOptionAllowDuplicatesKey:true])
        } else { warning="Проверьте доступ к Bluetooth на обоих телефонах." }
    }
    func centralManager(_ central:CBCentralManager,didDiscover peripheral:CBPeripheral,advertisementData:[String:Any],rssi RSSI:NSNumber) {
        guard central===self.central,link.live(now),
              let ids=advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] else {return}
        guard peerBLE==nil || peerBLE==peripheral.identifier,ids.contains(CBUUID(string:link.remoteBeacon)) else {return}
        peerBLE=peripheral.identifier
        let t=now
        observeBluetooth(RSSI.intValue, t)
    }
    func streetSignal(_ db: Int, _ t: Double) {
        guard usesStreet, !geoAllowed, link.live(t), (-103 ... -1).contains(db) else { return }
        observeBluetooth(db, t)
    }
    private func observeBluetooth(_ db: Int, _ t: Double) {
        link.filter.signal(db, t)
        if sampling, let m = link.filter.rawRange(db) { autoMotion.range("B", m, t) }
        notify()
    }
    private func notify() {
        if now>=refresh { refresh=now+0.15;changed() }
    }
}
final class SearchBeacon: NSObject, CBCentralManagerDelegate, CBPeripheralManagerDelegate {
    private(set) var signal=SearchSignal()
    var changed: () -> Void = {}
    private var nextUpdate = 0.0
    private var scanner:CBCentralManager?
    private var transmitter:CBPeripheralManager?
    private var service:CBUUID?
    var running: Bool { service != nil }
    func start(_ nonce:Int64) {
        stop(); service=CBUUID(string:SearchSignal.name(nonce))
        scanner=CBCentralManager(delegate:self,queue:.main,options:[CBCentralManagerOptionShowPowerAlertKey:false])
        transmitter=CBPeripheralManager(delegate:self,queue:.main,options:[CBPeripheralManagerOptionShowPowerAlertKey:false])
    }
    func stop() {
        if scanner?.state == .poweredOn {scanner?.stopScan()}
        if transmitter?.state == .poweredOn {transmitter?.stopAdvertising()}
        scanner?.delegate=nil;transmitter?.delegate=nil
        scanner=nil;transmitter=nil;service=nil;signal=SearchSignal()
    }
    func peripheralManagerDidUpdateState(_ peripheral:CBPeripheralManager) {
        guard peripheral===transmitter,peripheral.state == .poweredOn,let service else {return}
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey:[service]])
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager) {
        guard central===scanner,central.state == .poweredOn else {return}
        central.scanForPeripherals(withServices:nil,options:[CBCentralManagerScanOptionAllowDuplicatesKey:true])
    }
    func centralManager(_ central:CBCentralManager,didDiscover peripheral:CBPeripheral,advertisementData:[String:Any],rssi RSSI:NSNumber) {
        guard central===scanner,let ids=advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] else {return}
        let t=ProcessInfo.processInfo.systemUptime
        for id in ids {
            let key=id.uuidString.lowercased()
            guard key.hasPrefix("eddb985c-da2e-40be-") else { continue }
            signal.record(key,RSSI.intValue,t)
            if t>=nextUpdate { nextUpdate=t+0.28; changed() }
        }
    }
}
