import UIKit

/// Desenha o card flutuante do PiP usando UIKit/CoreGraphics (funciona em segundo plano atrás da Uber).
enum PiPCardRenderer {

    static let canvasSize = CGSize(width: 420, height: 250)

    struct Input {
        let verdict: RideVerdict
        let custoPorKm: Double
        let metaKmVerde: Double
        let metaHoraVerde: Double
        let lucroHoje: Double
        let metaDiaria: Double
        let usarAppleMaps: Bool
    }

    static func render(_ input: Input) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)

        return renderer.image { ctx in
            draw(input, in: ctx.cgContext)
        }
    }

    private static func draw(_ input: Input, in cg: CGContext) {
        let verdict = input.verdict
        let w = canvasSize.width
        let h = canvasSize.height
        let statusColor = color(for: verdict.status)

        // Fundo escuro automotivo
        UIColor(red: 0.07, green: 0.09, blue: 0.12, alpha: 1).setFill()
        cg.fill(CGRect(origin: .zero, size: canvasSize))

        // 1. FAIXA DO TOPO (semáforo + veredito + badge)
        let headerH: CGFloat = 50
        statusColor.setFill()
        cg.fill(CGRect(x: 0, y: 0, width: w, height: headerH))

        var rightBadge: String
        if let badge = verdict.passengerBadge {
            rightBadge = badge
        } else {
            rightBadge = input.usarAppleMaps ? "🗺️ MAPS ON" : "MAPS OFF"
        }
        if let dyn = verdict.dynamicBadge, verdict.status != .waiting {
            rightBadge = "⚡\(dyn) " + rightBadge
        }

        let badgeFont = roundedFont(14, .black)
        let badgeTextW = min(195, (rightBadge as NSString).size(withAttributes: [.font: badgeFont]).width + 16)
        let badgeRect = CGRect(x: w - badgeTextW - 10, y: 11, width: badgeTextW, height: 28)
        UIColor.black.withAlphaComponent(0.35).setFill()
        UIBezierPath(roundedRect: badgeRect, cornerRadius: 7).fill()
        drawFitted(rightBadge, in: badgeRect.insetBy(dx: 6, dy: 0), size: 14, minSize: 9, weight: .black, color: .white, align: .center)

        drawFitted(
            verdict.title,
            in: CGRect(x: 14, y: 0, width: badgeRect.minX - 22, height: headerH),
            size: 20, minSize: 12, weight: .black, color: .white, align: .left
        )

        // 2. OS 3 BLOCOS CENTRAIS (R$/KM | R$/HORA | LUCRO LÍQ.)
        let footerH: CGFloat = 40
        let boxTop = headerH + 10
        let boxH = h - headerH - footerH - 20
        let gap: CGFloat = 10
        let side: CGFloat = 12
        let boxW = (w - side * 2 - gap * 2) / 3

        let boxes: [(title: String, main: String, sub: String)]
        let boxColor: UIColor
        if verdict.status == .waiting {
            boxColor = UIColor(red: 0.25, green: 0.32, blue: 0.40, alpha: 1)
            boxes = [
                ("CUSTO / KM", "R$ " + brl(input.custoPorKm), "seu veículo"),
                ("META VERDE", "R$ " + brl(input.metaKmVerde), "R$ \(Int(input.metaHoraVerde))/h"),
                ("HOJE LÍQ.", "R$ \(Int(input.lucroHoje))", "Meta R$ \(Int(input.metaDiaria))")
            ]
        } else {
            boxColor = statusColor
            boxes = [
                ("R$ / KM", "\(verdict.ganhoPorKmText)/km", "Líq \(verdict.lucroPorKmText)"),
                ("R$ / HORA", verdict.ganhoPorHoraText, "Líq \(verdict.lucroPorHoraText)"),
                ("LUCRO LÍQ.", "Líq \(verdict.lucroLiquidoText)", "Bruto: \(verdict.valorBrutoText.replacingOccurrences(of: "R$ ", with: ""))")
            ]
        }

        for (i, box) in boxes.enumerated() {
            let rect = CGRect(x: side + CGFloat(i) * (boxW + gap), y: boxTop, width: boxW, height: boxH)
            let isNegativeProfit = (verdict.status != .waiting && i == 2 && verdict.lucroLiquidoText.hasPrefix("-"))
            let currentBoxColor = isNegativeProfit ? UIColor(red: 0.90, green: 0.12, blue: 0.14, alpha: 1) : boxColor

            let path = UIBezierPath(roundedRect: rect, cornerRadius: 12)
            currentBoxColor.withAlphaComponent(isNegativeProfit ? 0.42 : 0.24).setFill()
            path.fill()
            currentBoxColor.setStroke()
            path.lineWidth = 2.5
            path.stroke()

            drawFitted(box.title, in: CGRect(x: rect.minX + 4, y: rect.minY + 10, width: rect.width - 8, height: 18),
                       size: 12, minSize: 9, weight: .heavy, color: UIColor.white.withAlphaComponent(0.80), align: .center)
            drawFitted(box.main, in: CGRect(x: rect.minX + 4, y: rect.minY + 32, width: rect.width - 8, height: rect.height - 62),
                       size: 28, minSize: 13, weight: .black, color: .white, align: .center)
            drawFitted(box.sub, in: CGRect(x: rect.minX + 4, y: rect.maxY - 26, width: rect.width - 8, height: 18),
                       size: 11, minSize: 8, weight: .bold, color: UIColor.white.withAlphaComponent(0.82), align: .center)
        }

        // 3. RODAPÉ (tempo/distância/busca + destino)
        let footerRect = CGRect(x: 0, y: h - footerH, width: w, height: footerH)
        UIColor.black.withAlphaComponent(0.6).setFill()
        cg.fill(footerRect)
        drawFitted(verdict.tempoEDistanciaText,
                   in: CGRect(x: 12, y: footerRect.minY, width: w * 0.58 - 12, height: footerH),
                   size: 14, minSize: 9, weight: .heavy, color: .white, align: .left)
        drawFitted(verdict.destinoText,
                   in: CGRect(x: w * 0.58 + 4, y: footerRect.minY, width: w * 0.42 - 16, height: footerH),
                   size: 14, minSize: 9, weight: .bold, color: UIColor.cyan, align: .right)

        // Borda grossa na cor do semáforo
        statusColor.setStroke()
        let border = UIBezierPath(rect: CGRect(origin: .zero, size: canvasSize).insetBy(dx: 3, dy: 3))
        border.lineWidth = 6
        border.stroke()
    }

    static func color(for status: VerdictStatus) -> UIColor {
        switch status {
        case .approved: return UIColor(red: 0.06, green: 0.68, blue: 0.28, alpha: 1)
        case .warning:  return UIColor(red: 0.88, green: 0.52, blue: 0.04, alpha: 1)
        case .rejected: return UIColor(red: 0.86, green: 0.14, blue: 0.16, alpha: 1)
        case .waiting:  return UIColor(red: 0.14, green: 0.18, blue: 0.24, alpha: 1)
        }
    }

    private static func brl(_ v: Double) -> String {
        String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",")
    }

    private static func roundedFont(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        if let desc = base.fontDescriptor.withDesign(.rounded) {
            return UIFont(descriptor: desc, size: size)
        }
        return base
    }

    private static func drawFitted(
        _ text: String,
        in rect: CGRect,
        size: CGFloat,
        minSize: CGFloat,
        weight: UIFont.Weight,
        color: UIColor,
        align: NSTextAlignment
    ) {
        guard !text.isEmpty, rect.width > 0 else { return }
        var fontSize = size
        var font = roundedFont(fontSize, weight)
        var textSize = (text as NSString).size(withAttributes: [.font: font])
        while (textSize.width > rect.width || textSize.height > rect.height) && fontSize > minSize {
            fontSize -= 1
            font = roundedFont(fontSize, weight)
            textSize = (text as NSString).size(withAttributes: [.font: font])
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = align
        paragraph.lineBreakMode = .byTruncatingTail

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        let drawRect = CGRect(
            x: rect.minX,
            y: rect.midY - textSize.height / 2,
            width: rect.width,
            height: textSize.height
        )
        (text as NSString).draw(with: drawRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs, context: nil)
    }
}
