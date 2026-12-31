import AppKit
import ScreenCaptureKit

/// «Прокрутка захвата»: длинный снимок прокручиваемого окна. Прокручивает окно
/// синтетическими событиями, снимает кадры и склеивает их в одно высокое изображение,
/// определяя вертикальный сдвиг между кадрами (склейка без дублей).
///
/// Требует доступ «Универсальный доступ» (Accessibility) — без него синтетический скролл
/// не доходит до других приложений.
enum ScrollingCapture {

    static func isTrusted() -> Bool { AXIsProcessTrusted() }

    /// Показать системный запрос доступа Accessibility.
    static func requestTrust() {
        let opt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opt)
    }

    /// Снять прокручиваемое окно целиком.
    static func capture(windowID: CGWindowID, cocoaFrame: CGRect, scale: CGFloat) async throws -> CGImage {
        // Курсор в центр окна — туда уйдут события скролла.
        let center = CGPoint(x: cocoaFrame.midX, y: cocoaFrame.midY)
        warpCursor(toCocoa: center)
        try await Task.sleep(nanoseconds: 150_000_000)

        var frames: [CGImage] = [try await ScreenCapturer.capture(windowID: windowID, scale: scale, includeShadow: false)]
        var previous = GrayBuf(frames[0])
        var matches: [ScrollMatch] = []
        let H = frames[0].height
        // Оставляем запас для неподвижных панелей браузера и подвала страницы.
        let scrollPoints = max(6, Int(cocoaFrame.height * 0.60))
        let maxFrames = 60
        var dryRounds = 0

        for _ in 0..<maxFrames {
            postScrollDown(points: scrollPoints, atCocoa: center)
            try await Task.sleep(nanoseconds: 230_000_000)
            let img = try await ScreenCapturer.capture(windowID: windowID, scale: scale, includeShadow: false)
            guard img.width == frames[0].width, img.height == H else { break }
            let g = GrayBuf(img)
            let match = previous.match(to: g)
            if match.shift == 0 {
                dryRounds += 1
                if dryRounds >= 2 { break }
                continue
            }
            dryRounds = 0
            frames.append(img)
            matches.append(match)
            previous = g
        }
        guard frames.count > 1 else { return frames[0] }

        return stitch(frames, matches: matches)
    }

    // MARK: - Склейка

    static func stitch(_ frames: [CGImage], matches: [ScrollMatch]) -> CGImage {
        let W = frames[0].width, H = frames[0].height
        let totalH = H + matches.reduce(0) { $0 + $1.shift }
        let cs = frames[0].colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: W, height: totalH, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return frames[0]
        }
        // CGContext: origin внизу-слева. Кладём первый кадр сверху, затем нижние полосы.
        var topY = totalH                       // верхняя граница заполненного (в коорд. контекста)
        ctx.draw(frames[0], in: CGRect(x: 0, y: topY - H, width: W, height: H))
        topY -= H
        for i in 1..<frames.count {
            let match = matches[i - 1]
            // Подменяем неподвижный подвал прошлой страницы новыми строками
            // и рисуем его единожды в самом низу текущего результата.
            let stripHeight = match.shift + match.footer
            guard let strip = frames[i].cropping(to: CGRect(x: 0, y: H - stripHeight,
                                                            width: W, height: stripHeight)) else { return frames[0] }
            topY -= match.shift
            ctx.setBlendMode(.copy)
            ctx.draw(strip, in: CGRect(x: 0, y: topY, width: W, height: stripHeight))
        }
        return ctx.makeImage() ?? frames[0]
    }

    // MARK: - Скролл / курсор

    private static func warpCursor(toCocoa p: CGPoint) {
        // Cocoa (origin внизу-слева, глобально) → CG глобальные (origin сверху-слева).
        // Флип считаем от высоты ОСНОВНОГО экрана (screens.first — тот, что в (0,0)):
        // CG-origin привязан именно к нему. Брать max maxY по всем мониторам нельзя —
        // если второй дисплей стоит ВЫШЕ основного, курсор уезжал на его высоту вниз,
        // и скролл-события уходили мимо окна (длинный снимок молча не работал).
        let primaryH = NSScreen.screens.first?.frame.maxY ?? 0
        CGWarpMouseCursorPosition(CGPoint(x: p.x, y: primaryH - p.y))
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    private static func postScrollDown(points: Int, atCocoa p: CGPoint) {
        // Дробим на шаги, чтобы скролл шёл плавно и приложение успевало рендерить.
        let steps = 6
        let per = Int32(-(points / steps))   // минус — вниз
        for _ in 0..<steps {
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                  wheelCount: 1, wheel1: per, wheel2: 0, wheel3: 0) else { continue }
            e.post(tap: .cghidEventTap)
            usleep(8000)
        }
    }
}

/// Уменьшенный по ширине grayscale-буфер кадра (полная высота) для матчинга сдвига.
struct GrayBuf {
    let w: Int, h: Int
    let px: [UInt8]

    init(_ cg: CGImage) {
        let sw = min(cg.width, 220)
        let sh = cg.height
        var buf = [UInt8](repeating: 0, count: max(1, sw * sh))
        let cs = CGColorSpaceCreateDeviceGray()
        buf.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(data: ptr.baseAddress, width: sw, height: sh, bitsPerComponent: 8,
                                   bytesPerRow: sw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                // Память bitmap-контекста хранится сверху-вниз: row 0 = визуальный ВЕРХ (проверено).
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sw, height: sh))
            }
        }
        self.w = sw; self.h = sh; self.px = buf
    }

    /// Сопоставляем перекрывающиеся части документа. Неподвижные панели и
    /// узкие края окна со скроллбаром не должны определять сдвиг страницы.
    func match(to next: GrayBuf) -> ScrollMatch {
        guard w == next.w, h == next.h else { return .stationary }
        let margin = w / 32
        let columns = margin..<(w - margin)
        func unchanged(_ y: Int) -> Bool {
            let row = (y * w + columns.lowerBound)..<(y * w + columns.upperBound)
            return px[row].elementsEqual(next.px[row])
        }
        var end = h
        while end > 0 && unchanged(end - 1) { end -= 1 }
        var start = 0
        while start < end && unchanged(start) { start += 1 }
        let movingHeight = end - start
        let minOverlap = max(3, min(16, movingHeight / 10))
        guard movingHeight > minOverlap else { return .stationary }

        // Суммируем яркость в полосках по 16 столбцов, сохраняя все строки.
        // Так поиск по 4К-кадру не пропускает даже сдвиг на один пиксель.
        let bins = (columns.count + 15) / 16
        func rowProfile(_ pixels: [UInt8]) -> [Int] {
            var profile = [Int](repeating: 0, count: movingHeight * bins)
            for y in 0..<movingHeight {
                for x in columns {
                    profile[y * bins + (x - margin) / 16] += Int(pixels[(start + y) * w + x])
                }
            }
            return profile
        }
        let previous = rowProfile(px), current = rowProfile(next.px)
        var best = 0
        var bestError = Double.infinity
        for shift in 0...(movingHeight - minOverlap) {
            let count = (movingHeight - shift) * bins
            let limit = bestError * Double(count)
            let offset = shift * bins
            var sum = 0
            for index in 0..<count {
                sum += abs(previous[index + offset] - current[index])
                if Double(sum) >= limit { break }
            }
            let error = Double(sum) / Double(count)
            if error < bestError {
                best = shift
                bestError = error
                if sum == 0 { break }
            }
        }
        guard best > 0 else { return .stationary }

        // Проверяем выбранный сдвиг по всем пикселям, включая тонкие линии.
        var difference = 0, stationary = 0
        for y in start..<(end - best) {
            for x in columns {
                let i = y * w + x
                let value = Int(next.px[i])
                difference += abs(Int(px[i + best * w]) - value)
                stationary += abs(Int(px[i]) - value)
            }
        }
        guard difference < stationary, difference < 26 * columns.count * (movingHeight - best) else {
            return .stationary
        }
        return ScrollMatch(shift: best, footer: h - end)
    }
}

struct ScrollMatch {
    let shift: Int
    let footer: Int
    static let stationary = ScrollMatch(shift: 0, footer: 0)
}
