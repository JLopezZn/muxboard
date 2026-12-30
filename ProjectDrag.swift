import AppKit
import SwiftUI

struct ProjectDragSource: NSViewRepresentable {
    let url: URL
    let select: () -> Void
    let remove: () -> Void

    func makeNSView(context: Context) -> ProjectDragView {
        ProjectDragView()
    }

    func updateNSView(_ view: ProjectDragView, context: Context) {
        view.projectURL = url
        view.selectProject = select
        view.removeProject = remove
        view.toolTip = url.path
        view.setAccessibilityLabel(url.lastPathComponent)
    }
}

class ProjectDragView: NSView, NSDraggingSource {
    var projectURL = URL(fileURLWithPath: "/")
    var selectProject: () -> Void = {}
    var removeProject: () -> Void = {}
    private var startPoint: NSPoint?
    private var didStartDrag = false

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        startPoint = event.locationInWindow
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startPoint, !didStartDrag else { return }
        let current = event.locationInWindow
        guard hypot(current.x - startPoint.x, current.y - startPoint.y) >= 3 else { return }
        didStartDrag = true
        startProjectDrag(with: event)
    }

    func startProjectDrag(with event: NSEvent) {
        let item = makeDraggingItem()
        let point = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32),
                              contents: NSWorkspace.shared.icon(forFile: projectURL.path))
        let dragging = beginDraggingSession(with: [item], event: event, source: self)
        dragging.animatesToStartingPositionsOnCancelOrFail = true
    }

    func makeDraggingItem() -> NSDraggingItem {
        NSDraggingItem(pasteboardWriter: projectURL as NSURL)
    }

    override func mouseUp(with event: NSEvent) {
        defer { startPoint = nil }
        guard startPoint != nil, !didStartDrag,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        selectProject()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 {
            selectProject()
        } else {
            super.keyDown(with: event)
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "Quitar de la lista", action: #selector(removeFromList), keyEquivalent: "")
        item.target = self
        return menu
    }

    @objc private func removeFromList() { removeProject() }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityHelp() -> String? { "Selecciona o arrastra el proyecto al grid." }
    override func accessibilityPerformPress() -> Bool {
        selectProject()
        return true
    }
}
