import Foundation

// Pruebas de la lógica pura de la cámara (Camara/EtiquetasVivo.swift,
// Cuadrilatero.swift, CalidadCuadro.swift). Corren en Linux o macOS con
// `npm run test:swift`, sin iPhone: lo que depende de AVFoundation o Vision
// no se prueba aquí.

var fallos = 0
func ok(_ c: Bool, _ msg: String) {
    print((c ? "✓ " : "✗ ") + msg)
    if !c { fallos += 1 }
}

/// Línea OCR en coordenadas de pantalla (origen arriba-izquierda).
func linea(_ t: String, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> LineaOCR {
    let c = Caja(x0: x0, y0: y0, x1: x1, y1: y1)
    let vr = CGRect(x: x0, y: 1 - y1, width: x1 - x0, height: y1 - y0)
    return LineaOCR(text: t, caja: c, visionRect: vr, palabras: [])
}

/// Marco (esquinas Vision: origen abajo-izquierda; tl, tr, br, bl) desde una caja de pantalla.
func marco(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [CGPoint] {
    [CGPoint(x: x0, y: 1 - y0), CGPoint(x: x1, y: 1 - y0), CGPoint(x: x1, y: 1 - y1), CGPoint(x: x0, y: 1 - y1)]
}

func region(_ precio: String, nombre: String, _ x0: Double, _ y0: Double) -> Region {
    EtiquetasVivo.construir([linea(nombre, x0, y0, x0 + 0.2, y0 + 0.02), linea(precio, x0, y0 + 0.03, x0 + 0.15, y0 + 0.08)])!
}

// MARK: Cuadrilatero
do {
    let m = marco(0.1, 0.1, 0.4, 0.3)
    ok(Cuadrilatero.contiene(m, CGPoint(x: 0.2, y: 0.8)), "un punto dentro del marco cae dentro")
    ok(!Cuadrilatero.contiene(m, CGPoint(x: 0.6, y: 0.8)), "un punto fuera del marco cae fuera")
    let z = CGRect(x: 0.1, y: 0.2, width: 0.8, height: 0.5)
    let r = Cuadrilatero.deZona(CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5), z)
    ok(abs(r.minX - 0.5) < 1e-9 && abs(r.minY - 0.45) < 1e-9 && abs(r.width - 0.4) < 1e-9, "un rect de la zona de lectura pasa a la imagen entera")
}

// MARK: El marco ayuda, no filtra
do {
    let lineas = [
        linea("ATUN REAL", 0.10, 0.20, 0.30, 0.23), linea("$1.89", 0.10, 0.24, 0.25, 0.30),
        // Etiqueta sin borde detectado (reflejo): antes se descartaba.
        linea("LECHE VITA", 0.60, 0.20, 0.85, 0.23), linea("$0.95", 0.60, 0.24, 0.75, 0.30),
    ]
    let conMarco = EtiquetasVivo.combinar(lineas, marcos: [marco(0.08, 0.18, 0.33, 0.32)])
    ok(conMarco.count == 2, "con un solo borde detectado se leen las dos etiquetas (\(conMarco.count))")
    ok(conMarco.first { $0.precio == 1.89 }?.marco != nil, "la etiqueta con borde conserva su marco")
    ok(conMarco.first { $0.precio == 0.95 }?.marco == nil, "la etiqueta sin borde sale por cercanía")
    let soloMarco = EtiquetasVivo.porMarcos(lineas, marcos: [marco(0.08, 0.18, 0.33, 0.32)])
    ok(soloMarco.count == 1, "porMarcos sigue leyendo solo dentro del borde")
    let sinMarcos = EtiquetasVivo.combinar(lineas, marcos: [])
    ok(sinMarcos.count == 2, "sin ningún borde se agrupa todo por cercanía")
    let ninguna = EtiquetasVivo.combinar([linea("OFERTA", 0.1, 0.1, 0.3, 0.15)], marcos: [])
    ok(ninguna.isEmpty, "texto sin precio no es una etiqueta")
}

// MARK: Códigos de barras
do {
    let a = region("$1.89", nombre: "ATUN", 0.1, 0.2), b = region("$0.95", nombre: "LECHE", 0.6, 0.2)
    let cerca = Caja(x0: 0.12, y0: 0.31, x1: 0.28, y1: 0.34)
    let lejos = Caja(x0: 0.4, y0: 0.9, x1: 0.5, y1: 0.95)
    let r = EtiquetasVivo.asignarCodigos([a, b], codigos: [("7861234567890", cerca), ("7860000000000", lejos)])
    ok(r[0].codigo == "7861234567890", "el código pegado a la etiqueta se le asigna")
    ok(r[1].codigo == nil, "un código lejano no se asigna a ninguna")
}

// MARK: Seguimiento: confirmar por precio repetido
do {
    let s = SeguimientoVivo(confirmarTras: 2, olvidar: 1.5)
    let (_, n1) = s.actualizar([region("$1.89", nombre: "ATUN REAL", 0.1, 0.2)], ahora: 0)
    let (_, n2) = s.actualizar([region("$1.89", nombre: "ATUM RFAL", 0.1, 0.2)], ahora: 0.1)
    ok(n1.isEmpty && n2.count == 1, "se confirma con el precio repetido aunque cambie la primera palabra")

    let t = SeguimientoVivo(confirmarTras: 2, olvidar: 1.5)
    _ = t.actualizar([region("$0.79", nombre: "GALLETAS", 0.1, 0.2)], ahora: 0)
    let (v, n) = t.actualizar([region("$0.78", nombre: "GALLETAS", 0.1, 0.2)], ahora: 0.1)
    ok(v.count == 1 && n.isEmpty, "un dígito mal leído en el mismo lugar sigue en la misma etiqueta sin confirmarla")
    let (_, n3) = t.actualizar([region("$0.79", nombre: "GALLETAS", 0.1, 0.2)], ahora: 0.2)
    ok(n3.count == 1 && n3.first?.precio == 0.79, "gana el precio leído dos veces (\(n3.first?.precio ?? -1))")

    let u = SeguimientoVivo(confirmarTras: 2, olvidar: 1.5)
    _ = u.actualizar([region("$2.10", nombre: "ARROZ", 0.1, 0.2)], ahora: 0)
    let (v2, n4) = u.actualizar([region("$2.10", nombre: "ARROZ", 0.25, 0.3)], ahora: 0.1)
    ok(v2.count == 1 && n4.count == 1, "si la cámara salta, se empareja por precio y cercanía")

    let w = SeguimientoVivo(confirmarTras: 2, olvidar: 1.5)
    _ = w.actualizar([region("$1.00", nombre: "SAL", 0.0, 0.1), region("$1.00", nombre: "AZUCAR", 0.7, 0.7)], ahora: 0)
    let (v3, _) = w.actualizar([region("$1.00", nombre: "SAL", 0.0, 0.1), region("$1.00", nombre: "AZUCAR", 0.7, 0.7)], ahora: 0.1)
    ok(v3.count == 2, "dos etiquetas lejanas con el mismo precio son dos pistas")

    let x = SeguimientoVivo(confirmarTras: 2, olvidar: 1.5)
    var conCodigo = region("$3.40", nombre: "ACEITE", 0.1, 0.2); conCodigo.codigo = "7861111111111"
    _ = x.actualizar([conCodigo], ahora: 0)
    let (_, n5) = x.actualizar([region("$3.40", nombre: "ACEITE", 0.1, 0.2)], ahora: 0.1)
    ok(n5.first?.codigo == "7861111111111", "la pista recuerda el código de barras visto antes")
}

// MARK: Nitidez, brillo y reflejo
do {
    let n = 64
    var nitida = [UInt8](repeating: 0, count: n * n), borrosa = nitida, gris = nitida, quemada = nitida
    for y in 0..<n { for x in 0..<n {
        let i = y * n + x
        nitida[i] = (x / 2 + y / 2) % 2 == 0 ? 20 : 230
        borrosa[i] = UInt8(125 + 40 * sin(Double(x) / 9))
        gris[i] = 40
        quemada[i] = x < 16 ? 255 : 180
    } }
    let mN = CalidadCuadro.medir(gris: nitida, ancho: n, alto: n)
    let mB = CalidadCuadro.medir(gris: borrosa, ancho: n, alto: n)
    ok(mN.nitidez > mB.nitidez * 20, "texto nítido mide mucho más nitidez que uno borroso (\(Int(mN.nitidez)) vs \(Int(mB.nitidez)))")
    let mG = CalidadCuadro.medir(gris: gris, ancho: n, alto: n)
    ok(mG.brillo < 0.2 && mG.nitidez < 1, "una imagen oscura y plana: poco brillo, sin nitidez")
    let mQ = CalidadCuadro.medir(gris: quemada, ancho: n, alto: n)
    ok(abs(mQ.reflejo - 0.25) < 0.01, "el reflejo es la fracción de píxeles quemados (\(mQ.reflejo))")
    ok(CalidadCuadro.puntaje(mN, movimiento: 0) > CalidadCuadro.puntaje(mN, movimiento: 1) * 5, "el movimiento castiga el puntaje")
    ok(CalidadCuadro.paso(lado: 1000) == 4 && CalidadCuadro.paso(lado: 100) == 1, "el muestreo deja unos 220 px")
}

// MARK: Mejor cuadro
do {
    let m = MejorCuadro<String>(espera: 0.6)
    var creados = 0
    m.ofrecer("t1", puntaje: 100, quieto: false) { creados += 1; return "a" }
    m.ofrecer("t1", puntaje: 50, quieto: true) { creados += 1; return "b" }
    m.ofrecer("t1", puntaje: 300, quieto: true) { creados += 1; return "c" }
    ok(creados == 2 && m.recorte("t1") == "c", "solo se recorta cuando el cuadro supera al mejor")

    m.esperar("t1", desde: 1.0)
    ok(m.listas(ahora: 1.1, actual: ["t1": (100, true)]).isEmpty, "un cuadro peor que el mejor no se entrega")
    ok(m.listas(ahora: 1.2, actual: ["t1": (290, false)]).isEmpty, "un cuadro movido no se entrega")
    ok(m.listas(ahora: 1.3, actual: ["t1": (295, true)]) == ["t1"], "un cuadro quieto y nítido se entrega enseguida")

    m.esperar("t2", desde: 2.0)
    ok(m.listas(ahora: 2.3, actual: [:]).isEmpty, "sin buen cuadro se sigue esperando")
    ok(m.listas(ahora: 2.61, actual: [:]) == ["t2"], "al agotar la espera se entrega el mejor visto")

    m.esperar("t3", desde: 3.0)
    ok(m.todasPendientes() == ["t3"] && !m.hayPendientes, "al pausar se entregan todas las pendientes")
    m.podar(vivas: [])
    ok(m.recorte("t1") == nil, "se olvidan los recortes de etiquetas que ya no se ven")
}

// MARK: Guía
do {
    let base = GuiaBarrido.Escena(medidas: .init(nitidez: 300, brillo: 0.5, reflejo: 0), movimiento: 0, lineas: 3, altoTexto: 0.05, etiquetas: 1, linterna: false)
    ok(GuiaBarrido.evaluar(base) == nil, "escena buena: sin consejo")
    var e = base; e.movimiento = 1.5
    ok(GuiaBarrido.evaluar(e) == .quieto, "mucho movimiento: quieto")
    e = base; e.medidas.brillo = 0.1
    ok(GuiaBarrido.evaluar(e) == .luz && GuiaBarrido.Consejo.luz.sugiereLinterna, "poca luz: ofrece la linterna")
    e.linterna = true
    ok(GuiaBarrido.evaluar(e) == nil, "con la linterna prendida ya no la ofrece")
    e = base; e.medidas.reflejo = 0.06
    ok(GuiaBarrido.evaluar(e) == .reflejo, "reflejo: inclinar")
    e = base; e.etiquetas = 0; e.altoTexto = 0.01
    ok(GuiaBarrido.evaluar(e) == .acercate, "texto diminuto sin etiqueta: acércate")
    e = base; e.etiquetas = 0; e.medidas.nitidez = 10
    ok(GuiaBarrido.evaluar(e) == .borroso, "texto borroso sin etiqueta: borroso")
    e = base; e.etiquetas = 0; e.lineas = 0; e.codigoSuelto = true
    ok(GuiaBarrido.evaluar(e) == .codigo, "código sin precio: enfoca el precio")

    let g = GuiaBarrido(aparecer: 0.35, minimo: 1.2)
    var r = base; r.movimiento = 1.5
    ok(g.actualizar(r, ahora: 0) == nil, "un consejo no aparece en el primer cuadro")
    ok(g.actualizar(r, ahora: 0.4) == .quieto, "aparece si se sostiene")
    ok(g.actualizar(base, ahora: 0.5) == .quieto && g.actualizar(base, ahora: 0.9) == .quieto, "no desaparece antes del mínimo")
    ok(g.actualizar(base, ahora: 1.7) == nil, "desaparece después del mínimo")
}

print(fallos == 0 ? "Todas las pruebas de la cámara (lógica pura) pasan" : "\(fallos) pruebas fallan")
exit(fallos == 0 ? 0 : 1)
