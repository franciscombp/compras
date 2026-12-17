import Foundation
import AVFoundation
import Vision
import CoreImage
import CoreMotion
import UIKit
import Combine

/// Cámara nativa del barrido: AVCaptureSession -> Vision por fotograma ->
/// EtiquetasVivo/SeguimientoVivo -> estado publicado para el overlay SwiftUI.
///
/// Pensado para la tienda real: lee solo una zona central (con algo de zoom y
/// enfoque de cerca), el borde de la etiqueta ayuda pero no es obligatorio,
/// una etiqueta se confirma con el precio leído dos veces y se relee del
/// cuadro más nítido y quieto que se vio de ella. También busca códigos de
/// barras y da consejos ("quieto", "acércate", "hay reflejo", linterna).
///
/// Cada etiqueta confirmada se entrega a la sesión del escáner (texto,
/// palabras con caja, código, miniatura); la sesión la parsea con el parser
/// de la web, calcula el precio por 100 g y devuelve los chips para pintar.
final class BarridoModelo: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {

    struct Vista: Identifiable {
        let id: String
        let caja: Caja
        let precio: Double
        let confirmada: Bool
        /// Esquinas del marco en pantalla normalizada (origen arriba-izquierda), si lo hay.
        let marco: [CGPoint]?
    }

    struct Chip: Equatable {
        let texto: String
        let estado: String // "mejor" | "ok" | "sinGramaje"
    }

    /// Una etiqueta confirmada, lista para parsear.
    struct Confirmada {
        let id: String
        let texto: String
        let precio: Double
        /// Palabras con su caja en píxeles ({ text, bbox: { x0, y0, x1, y1 } }), como Tesseract.
        let palabras: [[String: Any]]
        /// Código de barras (EAN/UPC) visto en el video junto a la etiqueta.
        let codigo: String?
        let miniatura: UIImage?
    }

    /// El mejor recorte de una etiqueta: enderezado si tenía borde.
    struct Recorte {
        let imagen: CGImage
        let conMarco: Bool
    }

    /// Zona de lectura en coordenadas de Vision (normalizadas, origen
    /// abajo-izquierda): la franja central. Leer menos imagen es más rápido y
    /// deja fuera el texto de las cajas de arriba y abajo.
    static let zona = CGRect(x: 0.04, y: 0.2, width: 0.92, height: 0.6)
    /// La misma zona en pantalla normalizada (origen arriba-izquierda).
    static let zonaPantalla = Caja(vision: zona)

    @Published var vistas: [Vista] = []
    @Published var chips: [String: Chip] = [:]
    @Published var pausado = false
    @Published var linterna = false
    @Published var estado = "Buscando etiquetas de precio…"
    /// Consejo para quien escanea (quieto, acércate, reflejo…), o nil.
    @Published var consejo: String?
    @Published var ofrecerLinterna = false
    @Published var contador = 0
    @Published var sinPermiso = false
    /// Con marco, el borde de cada etiqueta ayuda a separarlas y a enderezarlas;
    /// el texto sin borde se agrupa por cercanía. Apagado, se ignoran los bordes.
    @Published var soloMarco = true

    var alConfirmar: ((Confirmada) -> Void)?
    var alTocar: ((String) -> Void)?
    var alCerrar: (() -> Void)?

    let sesion = AVCaptureSession()
    let capaPreview: AVCaptureVideoPreviewLayer
    private let colaVideo = DispatchQueue(label: "quanto.barrido.video", qos: .userInitiated)
    private let colaSesion = DispatchQueue(label: "quanto.barrido.sesion")
    private let seguimiento = SeguimientoVivo(confirmarTras: 2, olvidar: 1.5)
    private let mejores = MejorCuadro<Recorte>(espera: 0.6)
    private let guia = GuiaBarrido()
    private let movimiento = CMMotionManager()
    private let contextoCI = CIContext(options: [.useSoftwareRenderer: false])
    private var dispositivo: AVCaptureDevice?
    private var ocupado = false
    private var nivelRapido = false
    private var rapidoDesde: TimeInterval = 0
    private var lentos = 0
    private var cuadro = 0
    private var dimensiones = CGSize(width: 1080, height: 1920)
    private var ultimaPublicacion: TimeInterval = 0
    private var ultimoBuffer: CVPixelBuffer?
    /// Etiquetas confirmadas que esperan un cuadro nítido para entregarse.
    private var porEntregar: [String: SeguimientoVivo.Pista] = [:]

    override init() {
        capaPreview = AVCaptureVideoPreviewLayer(session: sesion)
        capaPreview.videoGravity = .resizeAspectFill
        super.init()
    }

    // MARK: - Ciclo de vida

    func iniciar() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
            guard let self = self else { return }
            if !ok { DispatchQueue.main.async { self.sinPermiso = true }; return }
            self.colaSesion.async {
                self.configurar()
                self.sesion.startRunning()
            }
            DispatchQueue.main.async {
                UIApplication.shared.isIdleTimerDisabled = true
                if self.movimiento.isGyroAvailable && !self.movimiento.isGyroActive {
                    self.movimiento.gyroUpdateInterval = 1.0 / 30
                    self.movimiento.startGyroUpdates()
                }
            }
        }
    }

    func detener() {
        colaSesion.async { [sesion] in if sesion.isRunning { sesion.stopRunning() } }
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = false
            self.movimiento.stopGyroUpdates()
        }
        apagarLinterna()
    }

    /// Cámara trasera para leer de cerca: la virtual (triple o doble con gran
    /// angular) cambia sola a macro cuando la etiqueta está muy cerca; si el
    /// iPhone no la tiene, la gran angular normal.
    private static func camara() -> AVCaptureDevice? {
        let tipos: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera]
        let encontradas = AVCaptureDevice.DiscoverySession(deviceTypes: tipos, mediaType: .video, position: .back).devices
        for t in tipos {
            if let d = encontradas.first(where: { $0.deviceType == t }) { return d }
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    private func configurar() {
        sesion.beginConfiguration()
        sesion.sessionPreset = sesion.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
        guard let dev = BarridoModelo.camara(),
              let input = try? AVCaptureDeviceInput(device: dev), sesion.canAddInput(input) else {
            sesion.commitConfiguration()
            return
        }
        dispositivo = dev
        sesion.addInput(input)
        let salida = AVCaptureVideoDataOutput()
        salida.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        salida.alwaysDiscardsLateVideoFrames = true
        salida.setSampleBufferDelegate(self, queue: colaVideo)
        if sesion.canAddOutput(salida) { sesion.addOutput(salida) }
        // Buffers ya en vertical: Vision trabaja con .up y el mapeo al overlay es directo.
        if let c = salida.connection(with: .video), c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        if let c = capaPreview.connection, c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        sesion.commitConfiguration()
        ajustarParaEtiquetas(dev)
    }

    /// Enfoque de cerca, macro automático y un poco de zoom: la letra chica de
    /// la etiqueta ocupa más píxeles sin tener que pegar el teléfono.
    private func ajustarParaEtiquetas(_ dev: AVCaptureDevice) {
        guard (try? dev.lockForConfiguration()) != nil else { return }
        defer { dev.unlockForConfiguration() }
        if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
        if dev.isAutoFocusRangeRestrictionSupported { dev.autoFocusRangeRestriction = .near }
        if dev.isSmoothAutoFocusSupported { dev.isSmoothAutoFocusEnabled = false }
        if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
        if dev.isVirtualDevice {
            dev.setPrimaryConstituentDeviceSwitchingBehavior(.auto, restrictedSwitchingBehaviorConditions: [])
        }
        // En la cámara virtual el factor 1 es el ultra gran angular; el "1x"
        // de la app Cámara es el primer cambio de lente.
        let base = dev.isVirtualDevice ? (dev.virtualDeviceSwitchOverVideoZoomFactors.first.map { CGFloat(truncating: $0) } ?? 1) : 1
        let zoom = base * BarridoModelo.zoomRecomendado(dev, base: base)
        let maximo = min(dev.maxAvailableVideoZoomFactor, dev.activeFormat.videoMaxZoomFactor)
        dev.videoZoomFactor = max(dev.minAvailableVideoZoomFactor, min(zoom, maximo))
    }

    /// Entre 1.5x y 2x. Como el ejemplo de códigos de barras de Apple: si la
    /// distancia mínima de enfoque obliga a alejarse para que una etiqueta de
    /// unos 7 cm llene media pantalla, se acerca con zoom en vez de con la mano.
    private static func zoomRecomendado(_ dev: AVCaptureDevice, base: CGFloat) -> CGFloat {
        let minimoEnfoque = Double(dev.minimumFocusDistance) // mm, -1 si no se sabe
        let fov = Double(dev.activeFormat.videoFieldOfView) * .pi / 180
        guard minimoEnfoque > 0, fov > 0 else { return 1.6 }
        let fovBase = 2 * atan(tan(fov / 2) / Double(base))
        let distanciaParaLlenar = 35 / tan(fovBase / 2) / 0.5
        let z = minimoEnfoque / distanciaParaLlenar
        return CGFloat(min(2, max(1.5, z)))
    }

    // MARK: - Controles

    func alternarMarco() {
        soloMarco.toggle()
        colaVideo.async { [weak self] in self?.seguimiento.reiniciarPistas() }
        estado = soloMarco ? "Uso el borde de cada etiqueta cuando lo veo." : "Modo libre: agrupo el texto por cercanía."
    }

    func alternarPausa() {
        pausado.toggle()
        estado = pausado ? "En pausa: toca una etiqueta para agregarla o revisarla." : resumen()
        if pausado { consejo = nil; ofrecerLinterna = false }
    }

    func alternarLinterna() {
        guard let d = dispositivo, d.hasTorch else { return }
        do {
            try d.lockForConfiguration()
            d.torchMode = d.torchMode == .on ? .off : .on
            linterna = d.torchMode == .on
            d.unlockForConfiguration()
            if linterna { ofrecerLinterna = false }
        } catch { }
    }

    private func apagarLinterna() {
        guard let d = dispositivo, d.hasTorch, d.torchMode == .on, (try? d.lockForConfiguration()) != nil else { return }
        d.torchMode = .off
        d.unlockForConfiguration()
    }

    /// Enfoque por toque: el punto llega en coordenadas de la capa de preview.
    /// Sigue en enfoque continuo para no quedarse trabado en un punto.
    func enfocar(en punto: CGPoint) {
        guard let d = dispositivo, d.isFocusPointOfInterestSupported else { return }
        let p = capaPreview.captureDevicePointConverted(fromLayerPoint: punto)
        guard (try? d.lockForConfiguration()) != nil else { return }
        d.focusPointOfInterest = p
        if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
        if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = p; d.exposureMode = .continuousAutoExposure }
        d.unlockForConfiguration()
    }

    /// Toque sobre el overlay: confirma una etiqueta aún no confirmada o abre la ficha de una confirmada.
    func tocar(_ punto: CGPoint, tamano: CGSize) {
        let candidata = vistas.first { v in
            let r = rectEnPantalla(v.caja, tamano: tamano).insetBy(dx: -8, dy: -30)
            return r.contains(punto)
        }
        guard let v = candidata else { enfocar(en: punto); return }
        if v.confirmada {
            alTocar?(v.id)
            return
        }
        colaVideo.async { [weak self] in
            guard let self = self, let p = self.seguimiento.confirmar(id: v.id) else { return }
            self.entregar(p, recorte: self.mejores.recorte(p.id), buffer: self.ultimoBuffer)
        }
    }

    /// Punto normalizado (origen arriba-izquierda) a coordenadas de pantalla, con el video en aspect-fill.
    func puntoEnPantalla(_ p: CGPoint, tamano: CGSize) -> CGPoint {
        let escala = max(tamano.width / dimensiones.width, tamano.height / dimensiones.height)
        let w = dimensiones.width * escala, h = dimensiones.height * escala
        return CGPoint(x: (tamano.width - w) / 2 + p.x * w, y: (tamano.height - h) / 2 + p.y * h)
    }

    func rectEnPantalla(_ c: Caja, tamano: CGSize) -> CGRect {
        let escala = max(tamano.width / dimensiones.width, tamano.height / dimensiones.height)
        let w = dimensiones.width * escala, h = dimensiones.height * escala
        let offX = (tamano.width - w) / 2, offY = (tamano.height - h) / 2
        return CGRect(x: offX + c.x0 * w, y: offY + c.y0 * h, width: c.ancho * w, height: c.alto * h)
    }

    func actualizarChips(_ nuevos: [String: Chip]) {
        chips = nuevos
        estado = resumen()
    }

    private func resumen() -> String {
        let mejor = chips.values.first { $0.estado == "mejor" }
        if let m = mejor { return "\(contador) etiquetas · conviene \(m.texto)" }
        if contador == 1 { return "1 etiqueta · sigue hasta la siguiente para comparar" }
        if contador > 1 { return "\(contador) etiquetas · falta el gramaje de alguna: tócala" }
        return vistas.isEmpty ? "Apunta a una etiqueta de precio dentro del recuadro" : "Etiqueta a la vista… mantén un instante"
    }

    // MARK: - Fotogramas

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !ocupado, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if pausado {
            // Lo que esperaba un cuadro mejor se entrega con el mejor que hubo.
            for id in mejores.todasPendientes() { entregarPendiente(id, buffer: nil) }
            return
        }
        ocupado = true
        defer { ocupado = false }

        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        if dimensiones.width != CGFloat(w) || dimensiones.height != CGFloat(h) {
            let d = CGSize(width: w, height: h)
            DispatchQueue.main.async { self.dimensiones = d }
            dimensiones = d
        }

        ultimoBuffer = pb
        cuadro += 1
        let zona = BarridoModelo.zona
        let t0 = CACurrentMediaTime()
        if nivelRapido && t0 - rapidoDesde > 10 { nivelRapido = false; lentos = 0 }

        let req = VNRecognizeTextRequest()
        req.recognitionLevel = nivelRapido ? .fast : .accurate
        req.recognitionLanguages = ["es-ES", "en-US"]
        req.usesLanguageCorrection = true
        req.regionOfInterest = zona
        let rectReq = MarcoEtiqueta.peticion(maximo: 10)
        rectReq.regionOfInterest = zona
        let barrasReq = VNDetectBarcodesRequest()
        barrasReq.symbologies = [.ean13, .ean8, .upce, .code128]
        barrasReq.regionOfInterest = zona
        let usarMarco = soloMarco
        // El código de barras se busca cuadro por medio: cambia poco y así cuesta la mitad.
        let buscarCodigo = cuadro % 2 == 0
        var peticiones: [VNRequest] = [req]
        if usarMarco { peticiones.append(rectReq) }
        if buscarCodigo { peticiones.append(barrasReq) }
        let handler = VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up, options: [:])
        guard (try? handler.perform(peticiones)) != nil else { return }
        let duracion = CACurrentMediaTime() - t0
        if duracion > 1.2 && !nivelRapido {
            lentos += 1
            if lentos >= 2 { nivelRapido = true; rapidoDesde = CACurrentMediaTime() }
        }

        // Vision devuelve las cajas relativas a la zona de lectura: se pasan a la imagen entera.
        let lineas: [LineaOCR] = (req.results ?? []).compactMap { obs in
            guard let cand = obs.topCandidates(1).first else { return nil }
            let texto = cand.string
            let rect = Cuadrilatero.deZona(obs.boundingBox, zona)
            var palabras: [PalabraOCR] = []
            var inicio = texto.startIndex
            for palabra in texto.split(separator: " ") {
                guard let rango = texto.range(of: String(palabra), range: inicio..<texto.endIndex) else { continue }
                inicio = rango.upperBound
                let r = (try? cand.boundingBox(for: rango)).map { Cuadrilatero.deZona($0.boundingBox, zona) } ?? rect
                palabras.append(PalabraOCR(text: String(palabra), caja: Caja(vision: r)))
            }
            return LineaOCR(text: texto, caja: Caja(vision: rect), visionRect: rect, palabras: palabras)
        }
        var codigos: [(codigo: String, caja: Caja)] = []
        if buscarCodigo {
            for o in barrasReq.results ?? [] {
                guard let p = o.payloadStringValue, LectorEtiqueta.esEAN(p) else { continue }
                codigos.append((codigo: p, caja: Caja(vision: Cuadrilatero.deZona(o.boundingBox, zona))))
            }
        }

        let ahora = CACurrentMediaTime()
        var regiones: [Region]
        if usarMarco {
            let marcos = (rectReq.results ?? []).map { o in MarcoEtiqueta.esquinas(o).map { Cuadrilatero.deZona($0, zona) } }
            regiones = EtiquetasVivo.combinar(lineas, marcos: marcos)
        } else {
            regiones = EtiquetasVivo.agrupar(lineas)
        }
        if !codigos.isEmpty { regiones = EtiquetasVivo.asignarCodigos(regiones, codigos: codigos) }

        let (visibles, nuevas) = seguimiento.actualizar(regiones, ahora: ahora)

        // Mejor cuadro de cada etiqueta a la vista: medir es barato; recortar
        // solo cuando este cuadro supera al mejor que se guardó.
        let giro = movimiento.gyroData.map { r in sqrt(r.rotationRate.x * r.rotationRate.x + r.rotationRate.y * r.rotationRate.y + r.rotationRate.z * r.rotationRate.z) } ?? 0
        let quieto = giro < CalidadCuadro.quieto
        var actual: [String: (puntaje: Double, quieto: Bool)] = [:]
        for p in visibles where p.ultimaVez == ahora {
            let m = medir(pb, visionRect: rectDe(p.region))
            let puntaje = CalidadCuadro.puntaje(m, movimiento: giro)
            actual[p.id] = (puntaje, quieto)
            let region = p.region
            mejores.ofrecer(p.id, puntaje: puntaje, quieto: quieto) { self.recortar(pb, region) }
        }
        for p in nuevas {
            porEntregar[p.id] = p
            mejores.esperar(p.id, desde: ahora)
        }
        for id in mejores.listas(ahora: ahora, actual: actual) { entregarPendiente(id, buffer: pb) }
        mejores.podar(vivas: Set(visibles.map(\.id)).union(porEntregar.keys))

        // Guía: se mide la zona de lectura entera (muestreada).
        let escena = GuiaBarrido.Escena(
            medidas: medir(pb, visionRect: zona),
            movimiento: giro,
            lineas: lineas.count,
            altoTexto: lineas.map(\.caja.alto).max() ?? 0,
            etiquetas: regiones.count,
            linterna: dispositivo?.torchMode == .on,
            codigoSuelto: !codigos.isEmpty && regiones.isEmpty)
        let c = guia.actualizar(escena, ahora: ahora)
        let textoConsejo = c?.texto
        let linternaSugerida = (c?.sugiereLinterna ?? false) && (dispositivo?.hasTorch ?? false)

        let lista = visibles.map {
            Vista(id: $0.id, caja: $0.caja, precio: $0.precio, confirmada: $0.confirmada,
                  marco: $0.region.marco.map(MarcoEtiqueta.esquinasPantalla))
        }
        if ahora - ultimaPublicacion > 0.05 || !nuevas.isEmpty {
            ultimaPublicacion = ahora
            DispatchQueue.main.async {
                self.vistas = lista
                if self.consejo != textoConsejo { self.consejo = textoConsejo }
                if self.ofrecerLinterna != linternaSugerida { self.ofrecerLinterna = linternaSugerida }
                if self.chips.isEmpty && self.contador == 0 { self.estado = self.resumen() }
            }
        }
    }

    /// Rect (Vision) de una región: el del borde si lo tiene.
    private func rectDe(_ r: Region) -> CGRect {
        r.marco.map(Cuadrilatero.caja) ?? r.visionRect
    }

    /// Nitidez, brillo y reflejo de un rect del buffer (BGRA), muestreado a unos 220 px.
    private func medir(_ pb: CVPixelBuffer, visionRect r: CGRect) -> CalidadCuadro.Medidas {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return .vacia }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let x0 = max(0, min(w - 1, Int(r.minX * CGFloat(w)))), x1 = max(0, min(w, Int(r.maxX * CGFloat(w))))
        let y0 = max(0, min(h - 1, Int((1 - r.maxY) * CGFloat(h)))), y1 = max(0, min(h, Int((1 - r.minY) * CGFloat(h))))
        guard x1 - x0 >= 8, y1 - y0 >= 8 else { return .vacia }
        let paso = CalidadCuadro.paso(lado: max(x1 - x0, y1 - y0))
        let p = base.assumingMemoryBound(to: UInt8.self)
        var gris: [UInt8] = []
        var ancho = 0, alto = 0
        gris.reserveCapacity(((x1 - x0) / paso + 1) * ((y1 - y0) / paso + 1))
        for y in stride(from: y0, to: y1, by: paso) {
            let fila = p + y * bpr
            var n = 0
            for x in stride(from: x0, to: x1, by: paso) {
                let o = x * 4
                let b = Int(fila[o]), g = Int(fila[o + 1]), rr = Int(fila[o + 2])
                gris.append(UInt8((rr * 77 + g * 150 + b * 29) >> 8))
                n += 1
            }
            ancho = n
            alto += 1
        }
        return CalidadCuadro.medir(gris: gris, ancho: ancho, alto: alto)
    }

    /// Recorte de la etiqueta en resolución completa: enderezado si tiene borde.
    private func recortar(_ pb: CVPixelBuffer, _ r: Region) -> Recorte? {
        let ci = CIImage(cvPixelBuffer: pb)
        if let e = r.marco, let recto = MarcoEtiqueta.enderezar(ci, esquinas: e),
           let cg = contextoCI.createCGImage(recto, from: recto.extent) {
            return Recorte(imagen: cg, conMarco: true)
        }
        let ext = ci.extent
        let v = r.visionRect
        var rect = CGRect(x: v.minX * ext.width, y: v.minY * ext.height, width: v.width * ext.width, height: v.height * ext.height)
        let pad = max(8, rect.height * 0.25)
        rect = rect.insetBy(dx: -pad, dy: -pad).intersection(ext)
        guard !rect.isEmpty, let cg = contextoCI.createCGImage(ci.cropped(to: rect), from: rect) else { return nil }
        return Recorte(imagen: cg, conMarco: false)
    }

    private func entregarPendiente(_ id: String, buffer: CVPixelBuffer?) {
        guard let p = porEntregar.removeValue(forKey: id) else { return }
        entregar(p, recorte: mejores.recorte(id), buffer: buffer)
    }

    /// Entrega una etiqueta confirmada: se relee con precisión su mejor recorte.
    private func entregar(_ p: SeguimientoVivo.Pista, recorte: Recorte?, buffer: CVPixelBuffer?) {
        let r = p.region
        let w = Double(dimensiones.width), h = Double(dimensiones.height)
        var palabras: [[String: Any]] = r.palabras.map {
            ["text": $0.text, "bbox": ["x0": $0.caja.x0 * w, "y0": $0.caja.y0 * h, "x1": $0.caja.x1 * w, "y1": $0.caja.y1 * h]]
        }
        var texto = r.texto
        var codigo = p.codigo
        var mini: UIImage? = nil

        var elegido = recorte
        if elegido == nil, let pb = buffer { elegido = self.recortar(pb, r) }
        if let rec = elegido {
            if let lectura = try? LectorEtiqueta.reconocer(rec.imagen, rapido: false),
               lectura.texto.rangeOfCharacter(from: .decimalDigits) != nil {
                texto = lectura.texto
                palabras = lectura.palabras
            }
            if codigo == nil { codigo = LectorEtiqueta.codigo(en: rec.imagen) }
            mini = reducida(UIImage(cgImage: rec.imagen))
        }

        let precio = p.precio
        let datos = Confirmada(id: p.id, texto: texto, precio: precio, palabras: palabras, codigo: codigo, miniatura: mini)
        DispatchQueue.main.async {
            self.contador += 1
            self.estado = "Agregada: $\(String(format: "%.2f", precio))"
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.alConfirmar?(datos)
        }
    }

    private func reducida(_ img: UIImage) -> UIImage? {
        let lado: CGFloat = 320
        let escala = min(1, lado / max(img.size.width, 1))
        let tam = CGSize(width: img.size.width * escala, height: img.size.height * escala)
        let render = UIGraphicsImageRenderer(size: tam)
        return render.image { _ in img.draw(in: CGRect(origin: .zero, size: tam)) }
    }
}
