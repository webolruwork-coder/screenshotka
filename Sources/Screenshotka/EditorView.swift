import AppKit
import Carbon.HIToolbox
import CoreImage

/// Холст редактора: базовое изображение + аннотации поверх.
final class EditorView: NSView, NSTextFieldDelegate {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    var tool: ToolKind = .arrow { willSet { if newValue != tool { commitTextEditing() } } }
    var strokeColor: NSColor = Theme.accent { didSet { editingField?.textColor = strokeColor } }
    var lineWidth: CGFloat = 6

    private let base: CGImage
    private let imageSize: CGSize
    private lazy var baseNSImage = NSImage(cgImage: base, size: imageSize)
    private lazy var pixelatedImage: NSImage? = makePixelated()

    private var annotations: [Annotation] = []
    private var current: Annotation?

    /// История правок холста — системный UndoManager (⌘Z / ⌘⇧Z, «Правка → Отменить»,
    /// кнопки тулбара). Свой, а не оконный: у поля ввода текста своя отмена набора.
    private let history: UndoManager = {
        let m = UndoManager()
        // Группируем правки сами: одно действие пользователя — один шаг отмены,
        // независимо от того, в какой такт цикла событий оно попало.
        m.groupsByEvent = false
        return m
    }()

    // Геометрия отрисовки.
    private var drawScale: CGFloat = 1
    private var drawOrigin: CGPoint = .zero

    // Инлайновый ввод текста.
    private var editingField: NSTextField?
    private var editingAnnotation: Annotation?
    private var editingPointImage: CGPoint = .zero

    var onChange: (() -> Void)?
    // Действия тулбара и хоткеи редактора.
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onDone: (() -> Void)?

    init(image: CGImage) {
        self.base = image
        self.imageSize = CGSize(width: image.width, height: image.height)
        super.init(frame: NSRect(origin: .zero, size: imageSize))
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// Холст держит фокус клавиатуры: пункты меню «Правка» ищут обработчика
    /// с первого ответчика, иначе ⌘Z достаётся окну и не делает ничего.
    override var acceptsFirstResponder: Bool { true }

    // MARK: - Layout

    private var didInitLayout = false
    private var minScale: CGFloat = 0.05
    private let maxScale: CGFloat = 16

    /// Вписывание ВПРИТЫК (без полей): по ограничивающей стороне изображение заполняет
    /// окно целиком. Иначе у длинного скролл-скриншота (вписан по ширине) по бокам
    /// оставались тёмные поля фона — при вертикальном скролле картинка «уезжала под фон».
    private func fitScales() -> (w: CGFloat, h: CGFloat) {
        (bounds.width / imageSize.width, bounds.height / imageSize.height)
    }

    private func recomputeLayout() {
        let (fitW, fitH) = fitScales()
        minScale = min(fitW, fitH)        // не мельче, чем «всё изображение в окне»
        guard !didInitLayout else { clampOrigin(); return }
        guard bounds.width > 50, bounds.height > 50 else { return }   // ждём реальный размер
        // Высокий «скролл-скриншот» (аспект выше окна) — вписываем по ШИРИНЕ и листаем
        // вертикально; обычный снимок — вписываем целиком.
        let imgAspect = imageSize.height / imageSize.width
        let viewAspect = bounds.height / max(1, bounds.width)
        drawScale = (imgAspect > viewAspect) ? fitW : min(fitW, fitH)
        let dw = imageSize.width * drawScale, dh = imageSize.height * drawScale
        drawOrigin = CGPoint(x: (bounds.width - dw) / 2,
                             y: dh <= bounds.height ? (bounds.height - dh) / 2 : 0)   // длинный скриншот открываем сверху
        didInitLayout = true
        clampOrigin()
    }

    /// Держим изображение в разумных пределах: меньше окна — по центру, больше — без «улёта» за край.
    private func clampOrigin() {
        let dw = imageSize.width * drawScale, dh = imageSize.height * drawScale
        // Допуск 0.5pt: при вписывании впритык dw/dh из-за округления могут быть на доли
        // пикселя больше bounds → иначе разрешался бы микро-пан с полоской фона.
        if dw <= bounds.width + 0.5 { drawOrigin.x = (bounds.width - dw) / 2 }
        else { drawOrigin.x = min(0, max(bounds.width - dw, drawOrigin.x)) }
        if dh <= bounds.height + 0.5 { drawOrigin.y = (bounds.height - dh) / 2 }
        else { drawOrigin.y = min(0, max(bounds.height - dh, drawOrigin.y)) }
    }

    override func layout() {
        super.layout()
        recomputeLayout()
        updateTextFrame()
    }

    private func captionOrigin(for size: CGSize) -> CGPoint {
        // У правой и нижней границ сдвигаем только настолько, чтобы надпись вошла в снимок.
        CGPoint(x: min(editingPointImage.x, max(0, imageSize.width - size.width)),
                y: min(editingPointImage.y, max(0, imageSize.height - size.height)))
    }

    private func updateTextFrame() {
        guard let field = editingField, let font = field.font else { return }
        let text = field.currentEditor()?.string ?? field.stringValue
        let label = text.isEmpty ? (field.placeholderString ?? "") : text
        let unscaled = NSFont.boldSystemFont(ofSize: editingAnnotation?.fontSize ?? 28)
        let size = (label as NSString).size(withAttributes: [.font: unscaled])
        let origin = captionOrigin(for: size)
        let visibleSize = (label as NSString).size(withAttributes: [.font: font])
        let width = min(bounds.width, max(28, ceil(visibleSize.width) + 10))
        let height = min(bounds.height, ceil(visibleSize.height) + 4)
        let x = drawOrigin.x + origin.x * drawScale
        let y = drawOrigin.y + origin.y * drawScale
        let frame = CGRect(x: max(0, min(x, bounds.width - width)),
                           y: max(0, min(y, bounds.height - height)),
                           width: width, height: height)
        if field.frame != frame { field.frame = frame }
    }

    private func toImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - drawOrigin.x) / drawScale, y: (p.y - drawOrigin.y) / drawScale)
    }

    // MARK: - Zoom & scroll

    override func scrollWheel(with event: NSEvent) {
        guard didInitLayout else { return }
        commitTextEditing()   // поле ввода привязано к view-координатам — фиксируем текст до сдвига холста
        drawOrigin.x += event.scrollingDeltaX
        drawOrigin.y += event.scrollingDeltaY
        clampOrigin()
        needsDisplay = true
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    /// Зум вокруг точки (курсора), сохраняя её положение на изображении.
    func zoom(by factor: CGFloat, around viewPoint: CGPoint) {
        let newScale = max(minScale, min(maxScale, drawScale * factor))
        guard newScale != drawScale else { return }
        commitTextEditing()
        let imgPt = toImage(viewPoint)
        drawScale = newScale
        drawOrigin = CGPoint(x: viewPoint.x - imgPt.x * drawScale,
                             y: viewPoint.y - imgPt.y * drawScale)
        clampOrigin()
        needsDisplay = true
    }

    /// Сбросить к вписыванию (⌘0).
    func resetZoom() {
        commitTextEditing()
        didInitLayout = false
        recomputeLayout()
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.10, alpha: 1).setFill()
        bounds.fill()

        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform()
        t.translateX(by: drawOrigin.x, yBy: drawOrigin.y)
        t.scaleX(by: drawScale, yBy: drawScale)
        t.concat()

        let imageRect = CGRect(origin: .zero, size: imageSize)
        NSBezierPath(rect: imageRect).addClip()
        baseNSImage.draw(in: imageRect)
        for a in annotations where a !== editingAnnotation { a.draw(pixelated: { self.pixelatedImage }) }
        current?.draw(pixelated: { self.pixelatedImage })

        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        commitTextEditing()
        let p = toImage(convert(event.locationInWindow, from: nil))

        guard CGRect(origin: .zero, size: imageSize).contains(p) else { return }
        if tool == .text {
            beginTextEditing(atImagePoint: p)
            return
        }
        let a = Annotation(kind: tool, color: strokeColor, lineWidth: lineWidth)
        a.start = p; a.end = p
        if tool == .pen { a.points = [p] }
        current = a
    }

    override func mouseDragged(with event: NSEvent) {
        guard let a = current else { return }
        updateStroke(a, with: event)
        needsDisplay = true
    }

    private func updateStroke(_ a: Annotation, with event: NSEvent) {
        let raw = toImage(convert(event.locationInWindow, from: nil))
        let shift = event.modifierFlags.contains(.shift)
        a.end = constrain(start: a.start, point: raw, kind: a.kind, shift: shift)
        if a.kind == .pen, a.points.last != raw { a.points.append(raw) }
    }

    /// Shift: линия/стрелка — углы кратно 45°; прямоугольник/овал/маркер/блюр — квадрат.
    private func constrain(start: CGPoint, point p: CGPoint, kind: ToolKind, shift: Bool) -> CGPoint {
        guard shift else { return p }
        let dx = p.x - start.x, dy = p.y - start.y
        switch kind {
        case .line, .arrow:
            let step = CGFloat.pi / 4
            let snapped = (atan2(dy, dx) / step).rounded() * step
            let len = hypot(dx, dy)
            return CGPoint(x: start.x + cos(snapped) * len, y: start.y + sin(snapped) * len)
        case .rect, .ellipse, .highlight, .blur:
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: start.x + (dx < 0 ? -side : side),
                           y: start.y + (dy < 0 ? -side : side))
        case .pen, .text:
            return p
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let a = current else { return }
        updateStroke(a, with: event)
        current = nil
        // Отбрасываем «пустые» фигуры.
        let dist = hypot(a.end.x - a.start.x, a.end.y - a.start.y)
        if a.kind != .pen && dist < 3 { needsDisplay = true; return }
        apply(annotations + [a], actionName: NSLocalizedString("рисование", comment: "имя действия для «Отменить …»"))
    }

    // MARK: - Text editing

    private func beginTextEditing(atImagePoint p: CGPoint) {
        let existing = annotations.last { $0.kind == .text && $0.textBounds.contains(p) }
        editingAnnotation = existing
        editingPointImage = existing?.start ?? p
        let fontSize = existing?.fontSize ?? 28
        let field = NSTextField(frame: .zero)
        field.usesSingleLineMode = true
        field.font = NSFont.boldSystemFont(ofSize: fontSize * drawScale)
        field.stringValue = existing?.text ?? ""
        field.textColor = existing?.color ?? strokeColor
        field.backgroundColor = NSColor(white: 0, alpha: 0.25)
        field.isBordered = false
        field.focusRingType = .none
        field.placeholderString = NSLocalizedString("Текст…", comment: "")
        field.delegate = self
        editingField = field
        updateTextFrame()
        addSubview(field)
        window?.makeFirstResponder(field)
        needsDisplay = true
        onChange?()
    }

    private func commitTextEditing() {
        guard let field = editingField else { return }
        let str = field.currentEditor()?.string ?? field.stringValue
        let color = field.textColor ?? strokeColor
        let existing = editingAnnotation
        closeTextField(field)

        var updated = annotations
        if let existing, existing.text == str && existing.color == color { return }
        let index = existing.flatMap { target in updated.firstIndex { $0 === target } } ?? updated.endIndex
        if index < updated.endIndex { updated.remove(at: index) }
        if !str.isEmpty {
            let a = Annotation(kind: .text, color: color, lineWidth: existing?.lineWidth ?? lineWidth)
            a.text = str
            a.fontSize = existing?.fontSize ?? 28
            a.start = captionOrigin(for: a.textBounds.size)
            updated.insert(a, at: index)
        } else if existing == nil { return }
        apply(updated, actionName: NSLocalizedString("ввод текста", comment: "имя действия для «Отменить …»"))
    }

    private func closeTextField(_ field: NSTextField) {
        editingAnnotation = nil
        editingField = nil
        field.removeFromSuperview()
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        needsDisplay = true
        onChange?()
    }

    func controlTextDidChange(_ notification: Notification) {
        updateTextFrame()
        onChange?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)), let field = editingField {
            closeTextField(field)
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            commitTextEditing()
            return true
        }
        return false
    }

    // MARK: - Keyboard

    /// Хоткеи, которых нет в главном меню (⌘S, ⌘↩, зум). Важно: пункт меню
    /// с таким же сочетанием всегда перехватывает событие раньше вью — даже если
    /// его некому обработать. Поэтому ⌘Z / ⌘⇧Z / ⌘C / ⌘W живут не здесь,
    /// а в стандартных действиях undo:/redo:/copy: (см. ниже) и performClose:.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        let code = Int(event.keyCode)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if code == kVK_ANSI_S || key == "s" {
            onSave?()
            return true
        }
        if code == kVK_Return || code == kVK_ANSI_KeypadEnter {
            onDone?()
            return true
        }
        // Копирование и отмена набора принадлежат активному текстовому полю.
        if editingField != nil { return super.performKeyEquivalent(with: event) }
        // Проверяем физический keyCode (чтобы ⌘S / ⌘Y / ⌘Z работали и на русской раскладке).
        if code == kVK_ANSI_Z || key == "z" {
            if event.modifierFlags.contains(.shift) { redo(nil) } else { undo(nil) }
            return true
        }
        if code == kVK_ANSI_Y || key == "y" {
            redo(nil); return true
        }
        switch key {
        case "=", "+":      // ⌘+ — приблизить
            zoom(by: 1.25, around: CGPoint(x: bounds.midX, y: bounds.midY)); return true
        case "-", "_":      // ⌘− — отдалить
            zoom(by: 0.8, around: CGPoint(x: bounds.midX, y: bounds.midY)); return true
        case "0":           // ⌘0 — вписать в окно
            resetZoom(); return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: - Commands

    /// Единственная точка изменения набора аннотаций: снимок «до» уходит
    /// в UndoManager, поэтому отмена и повтор работают для любого действия.
    private func apply(_ new: [Annotation], actionName: String) {
        let old = annotations
        history.beginUndoGrouping()
        history.registerUndo(withTarget: self) { $0.apply(old, actionName: actionName) }
        history.setActionName(actionName)
        history.endUndoGrouping()
        annotations = new
        needsDisplay = true
        onChange?()
    }

    /// Отмена набора в поле текстовой аннотации — её собственная, как у любого
    /// текстового поля macOS; пока идёт ввод, ⌘Z откатывает буквы, а не фигуры.
    private var textUndoManager: UndoManager? { editingField?.currentEditor()?.undoManager }

    var canUndo: Bool { editingField == nil ? history.canUndo : textUndoManager?.canUndo == true }
    var canRedo: Bool { editingField == nil ? history.canRedo : textUndoManager?.canRedo == true }

    /// Стандартное действие «Правка → Отменить» (⌘Z) и кнопка тулбара.
    @objc func undo(_ sender: Any?) {
        if editingField != nil {
            if let manager = textUndoManager, manager.canUndo { manager.undo() }
        } else {
            history.undo()
        }
        onChange?()
    }
    /// «Правка → Повторить» (⌘⇧Z, ⌘Y).
    @objc func redo(_ sender: Any?) {
        if editingField != nil {
            if let manager = textUndoManager, manager.canRedo { manager.redo() }
        } else {
            history.redo()
        }
        onChange?()
    }
    /// «Правка → Копировать» (⌘C): в редакторе это копия готового снимка.
    /// Пока редактируется текст, ⌘C достаётся полю — оно выше в цепочке ответчиков.
    @objc func copy(_ sender: Any?) { onCopy?() }

    func clearAll() {
        commitTextEditing()
        guard !annotations.isEmpty else { return }
        apply([], actionName: NSLocalizedString("очистку", comment: "имя действия для «Отменить …»"))
    }

    /// При закрытии окна чистим историю: в её замыканиях лежат снимки
    /// аннотаций и ссылка на сам холст с картинкой.
    func discardHistory() { history.removeAllActions() }

    // MARK: - Export

    /// Экспорт в нативном разрешении (1:1) с сохранением цветового профиля исходного кадра
    /// (Display P3 / sRGB). Без аннотаций возвращаем оригинал напрямую без перекодирования.
    func render() -> CGImage? {
        commitTextEditing()
        if annotations.isEmpty { return base }
        let w = Int(imageSize.width.rounded()), h = Int(imageSize.height.rounded())
        guard w > 0, h > 0 else { return nil }
        let cs: CGColorSpace = {
            if let s = base.colorSpace, s.model == .rgb { return s }
            return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        }()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Переворачиваем контекст, чтобы координаты (origin сверху-слева) и шрифты
        // полностью совпадали с flipped EditorView.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        baseNSImage.draw(in: CGRect(origin: .zero, size: imageSize))
        for a in annotations { a.draw(pixelated: { self.pixelatedImage }) }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    // MARK: - Helpers

    private func makePixelated() -> NSImage? {
        let ci = CIImage(cgImage: base)
        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        filter.setValue(ci, forKey: kCIInputImageKey)
        filter.setValue(max(8, max(imageSize.width, imageSize.height) / 50), forKey: kCIInputScaleKey)
        guard let output = filter.outputImage else { return nil }
        guard let cg = Self.ciContext.createCGImage(output, from: ci.extent) else { return nil }
        return NSImage(cgImage: cg, size: imageSize)
    }
}

/// Гашение пунктов «Правки», когда отменять/повторять нечего.
extension EditorView: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): return canUndo
        case #selector(redo(_:)): return canRedo
        default: return true
        }
    }
}
