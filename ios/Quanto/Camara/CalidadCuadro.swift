import Foundation

/// Calidad de un cuadro del video y guía para quien escanea. Lógica pura
/// (sin AVFoundation ni Vision) para poder probarla fuera del iPhone.
enum CalidadCuadro {

    struct Medidas: Equatable {
        /// Varianza del Laplaciano (0-255²): alta = bordes marcados, nítido.
        var nitidez: Double
        /// Brillo medio, 0-1.
        var brillo: Double
        /// Fracción de píxeles quemados (casi blancos puros): reflejo de las luces.
        var reflejo: Double

        static let vacia = Medidas(nitidez: 0, brillo: 0.5, reflejo: 0)
    }

    /// Mide una imagen en escala de grises (un byte por píxel, fila a fila).
    static func medir(gris: [UInt8], ancho: Int, alto: Int) -> Medidas {
        guard ancho >= 3, alto >= 3, gris.count >= ancho * alto else { return .vacia }
        var suma = 0.0, quemados = 0
        for v in gris.prefix(ancho * alto) {
            suma += Double(v)
            if v >= 250 { quemados += 1 }
        }
        let n = Double(ancho * alto)
        var s = 0.0, s2 = 0.0, m = 0.0
        for y in 1..<(alto - 1) {
            let fila = y * ancho
            for x in 1..<(ancho - 1) {
                let i = fila + x
                let lap = Double(gris[i - 1]) + Double(gris[i + 1]) + Double(gris[i - ancho]) + Double(gris[i + ancho]) - 4 * Double(gris[i])
                s += lap; s2 += lap * lap; m += 1
            }
        }
        let media = s / m
        return Medidas(nitidez: max(0, s2 / m - media * media), brillo: suma / n / 255, reflejo: Double(quemados) / n)
    }

    /// Paso de muestreo para que un recorte de `lado` píxeles quede en unos
    /// `objetivo` píxeles: la nitidez se mide sobre esa muestra.
    static func paso(lado: Int, objetivo: Int = 220) -> Int {
        max(1, lado / max(1, objetivo))
    }

    /// Movimiento del teléfono (giroscopio, rad/s) por debajo del cual el cuadro se considera quieto.
    static let quieto = 0.35

    /// Puntaje de un cuadro para releer una etiqueta: nitidez, castigada por el movimiento y el reflejo.
    static func puntaje(_ m: Medidas, movimiento: Double) -> Double {
        let mov = movimiento / quieto
        return m.nitidez / (1 + mov * mov) * max(0.2, 1 - m.reflejo * 8)
    }
}

/// Guarda el mejor cuadro visto de cada etiqueta y decide cuándo entregarla:
/// al confirmarse se espera, como mucho `espera` segundos, un cuadro quieto
/// y tan nítido como el mejor que ya se vio; si no llega, se entrega el mejor.
final class MejorCuadro<Recorte> {

    struct Candidato {
        let puntaje: Double
        let quieto: Bool
        let recorte: Recorte
    }

    let espera: TimeInterval
    private(set) var mejores: [String: Candidato] = [:]
    private var pendientes: [String: TimeInterval] = [:]

    init(espera: TimeInterval = 0.6) {
        self.espera = espera
    }

    /// Ofrece el cuadro actual de una etiqueta. `crear` solo se llama si
    /// supera al mejor guardado (recortar cuesta, medir no).
    /// Devuelve true si el cuadro ofrecido quedó como el mejor.
    @discardableResult
    func ofrecer(_ id: String, puntaje: Double, quieto: Bool, crear: () -> Recorte?) -> Bool {
        if let m = mejores[id], m.puntaje >= puntaje { return false }
        guard let r = crear() else { return false }
        mejores[id] = Candidato(puntaje: puntaje, quieto: quieto, recorte: r)
        return true
    }

    /// La etiqueta se confirmó: desde ahora espera un buen cuadro.
    func esperar(_ id: String, desde ahora: TimeInterval) {
        if pendientes[id] == nil { pendientes[id] = ahora }
    }

    var hayPendientes: Bool { !pendientes.isEmpty }

    /// Etiquetas listas para entregar: las que en este cuadro se vieron
    /// quietas y como mínimo al 90 % del mejor puntaje, o las que agotaron la
    /// espera. `actual` es el puntaje y si estaba quieta en este cuadro.
    func listas(ahora: TimeInterval, actual: [String: (puntaje: Double, quieto: Bool)]) -> [String] {
        var out: [String] = []
        for (id, desde) in pendientes {
            let mejor = mejores[id]?.puntaje ?? 0
            if let a = actual[id], a.quieto, a.puntaje > 0, a.puntaje >= mejor * 0.9 {
                out.append(id)
            } else if ahora - desde >= espera {
                out.append(id)
            }
        }
        for id in out { pendientes[id] = nil }
        return out.sorted()
    }

    /// Entrega inmediata (toque, pausa): saca todas las pendientes.
    func todasPendientes() -> [String] {
        let out = pendientes.keys.sorted()
        pendientes.removeAll()
        return out
    }

    func recorte(_ id: String) -> Recorte? { mejores[id]?.recorte }

    /// Olvida lo de etiquetas que ya no se siguen ni esperan entrega.
    func podar(vivas: Set<String>) {
        mejores = mejores.filter { vivas.contains($0.key) || pendientes[$0.key] != nil }
    }

    func reiniciar() {
        mejores.removeAll()
        pendientes.removeAll()
    }
}

/// Mensajes para quien escanea: "quieto", "poca luz", "reflejo", "acércate",
/// "borroso". Con histéresis para que no parpadeen: un consejo aparece si se
/// sostiene un instante y se queda en pantalla al menos `minimo` segundos.
final class GuiaBarrido {

    enum Consejo: String, Equatable {
        case quieto, luz, reflejo, acercate, borroso, codigo

        var texto: String {
            switch self {
            case .quieto: return "Quieto un momento…"
            case .luz: return "Hay poca luz: prende la linterna."
            case .reflejo: return "Hay reflejo: inclina un poco el teléfono."
            case .acercate: return "Acércate a la etiqueta."
            case .borroso: return "Está borroso: acércate o aléjate un poco hasta que se vea nítido."
            case .codigo: return "Leí el código de barras; ahora enfoca el precio."
            }
        }

        var sugiereLinterna: Bool { self == .luz }
    }

    struct Escena {
        var medidas: CalidadCuadro.Medidas
        /// rad/s del giroscopio.
        var movimiento: Double
        /// Líneas de texto leídas en la zona.
        var lineas: Int
        /// Alto de la línea de texto más alta, como fracción del alto del cuadro.
        var altoTexto: Double
        /// Etiquetas con precio a la vista.
        var etiquetas: Int
        var linterna: Bool
        /// Se vio un código de barras sin etiqueta de precio al lado.
        var codigoSuelto: Bool = false
    }

    let aparecer: TimeInterval
    let minimo: TimeInterval
    private(set) var actual: Consejo?
    private var candidato: Consejo?
    private var candidatoDesde: TimeInterval = 0
    private var mostradoDesde: TimeInterval = 0

    init(aparecer: TimeInterval = 0.35, minimo: TimeInterval = 1.2) {
        self.aparecer = aparecer
        self.minimo = minimo
    }

    /// El consejo que tocaría en esta escena, sin histéresis.
    static func evaluar(_ e: Escena) -> Consejo? {
        if e.movimiento > 0.9 { return .quieto }
        if e.medidas.brillo < 0.2 && !e.linterna { return .luz }
        if e.medidas.reflejo > 0.03 { return .reflejo }
        if e.etiquetas == 0 {
            if e.codigoSuelto { return .codigo }
            if e.lineas > 0 && e.altoTexto < 0.018 { return .acercate }
            if e.lineas > 0 && e.medidas.nitidez < 40 { return .borroso }
        }
        return nil
    }

    /// Consejo a mostrar ahora, con histéresis.
    func actualizar(_ e: Escena, ahora: TimeInterval) -> Consejo? {
        let nuevo = GuiaBarrido.evaluar(e)
        if nuevo != candidato {
            candidato = nuevo
            candidatoDesde = ahora
        }
        if nuevo == actual { return actual }
        let sostenido = ahora - candidatoDesde >= aparecer
        let puedeCambiar = actual == nil || ahora - mostradoDesde >= minimo
        if sostenido && puedeCambiar {
            actual = nuevo
            mostradoDesde = ahora
        }
        return actual
    }

    func reiniciar() {
        actual = nil
        candidato = nil
    }
}
