import Foundation

/// Geometría de los bordes de etiqueta (cuadriláteros de 4 esquinas en
/// coordenadas normalizadas de Vision: origen abajo-izquierda; tl, tr, br, bl).
/// Lógica pura, sin Vision, para poder probarla fuera del iPhone.
enum Cuadrilatero {

    /// ¿El punto cae dentro del cuadrilátero convexo?
    static func contiene(_ e: [CGPoint], _ p: CGPoint) -> Bool {
        guard e.count == 4 else { return false }
        var signo: CGFloat = 0
        for i in 0..<4 {
            let a = e[i], b = e[(i + 1) % 4]
            let cruz = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
            if abs(cruz) < 1e-9 { continue }
            let s: CGFloat = cruz > 0 ? 1 : -1
            if signo == 0 { signo = s } else if s != signo { return false }
        }
        return true
    }

    static func area(_ e: [CGPoint]) -> CGFloat {
        guard e.count == 4 else { return 0 }
        var a: CGFloat = 0
        for i in 0..<4 { let p = e[i], q = e[(i + 1) % 4]; a += p.x * q.y - q.x * p.y }
        return abs(a) / 2
    }

    static func caja(_ e: [CGPoint]) -> CGRect {
        let xs = e.map(\.x), ys = e.map(\.y)
        return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
    }

    /// ¿El rectángulo `b` está dentro de `a`?
    static func dentro(_ b: [CGPoint], de a: [CGPoint], holgura: CGFloat = 0.01) -> Bool {
        let ca = caja(a), cb = caja(b)
        return cb.minX >= ca.minX - holgura && cb.minY >= ca.minY - holgura &&
               cb.maxX <= ca.maxX + holgura && cb.maxY <= ca.maxY + holgura && area(b) < area(a)
    }

    /// Un rect relativo a la zona de lectura (como lo devuelve Vision con
    /// `regionOfInterest`) pasado a coordenadas de la imagen entera.
    static func deZona(_ r: CGRect, _ zona: CGRect) -> CGRect {
        CGRect(x: zona.minX + r.minX * zona.width, y: zona.minY + r.minY * zona.height,
               width: r.width * zona.width, height: r.height * zona.height)
    }

    static func deZona(_ p: CGPoint, _ zona: CGRect) -> CGPoint {
        CGPoint(x: zona.minX + p.x * zona.width, y: zona.minY + p.y * zona.height)
    }
}
