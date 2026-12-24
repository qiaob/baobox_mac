import AppKit
import SceneKit

/// 宠物窗装不下的动作（挥剑、舞枪、高举双手）用的大画布（docs/desktop-pet/MOTIONS.md §4）。
/// 一块临时的透明窗口垫在宠物窗下面，用同一个场景、同一个机位多画外面一圈，人的大小和位置一个像素都不变；
/// 它画出第一帧后宠物窗里那份变透明，演完换回来再收掉。鼠标还是宠物窗接。
@MainActor
final class PetActStage: NSObject {
    /// 宠物窗四周各多画多少（点）。
    struct Margins: Equatable {
        var side: CGFloat = 0
        var top: CGFloat = 0
        var bottom: CGFloat = 0

        func covers(_ other: Margins) -> Bool {
            side >= other.side && top >= other.top && bottom >= other.bottom
        }
    }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        /// 顶到菜单栏、伸出屏幕也不许系统把它挪开：挪了就和宠物对不上。
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    /// 第一帧画出来了（SceneKit 在渲染线程上回调）。
    private final class FirstFrame: NSObject, SCNSceneRendererDelegate {
        private let lock = NSLock()
        private var pending: (@Sendable () -> Void)?

        init(_ action: @escaping @Sendable () -> Void) { pending = action }

        func renderer(_ renderer: SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
            lock.lock()
            let action = pending
            pending = nil
            lock.unlock()
            if let action { DispatchQueue.main.async(execute: action) }
        }
    }

    let margins: Margins
    private let source: SCNView
    private let panel: Panel
    private let camera = SCNNode()
    private var firstFrame: FirstFrame?
    private var closed = false

    init?(of source: SCNView, camera original: SCNNode, margins: Margins) {
        guard let scene = source.scene, let lens = original.camera, let parent = source.window, parent.isVisible,
              source.bounds.height > 1 else { return nil }
        self.source = source
        self.margins = margins
        let home = parent.convertToScreen(source.convert(source.bounds, to: nil))
        let frame = NSRect(x: home.minX - margins.side, y: home.minY - margins.bottom,
                           width: home.width + margins.side * 2, height: home.height + margins.bottom + margins.top)
        panel = Panel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.level = parent.level
        panel.collectionBehavior = parent.collectionBehavior
        panel.sharingType = parent.sharingType

        let near = CGFloat(lens.zNear), far = CGFloat(lens.zFar)
        // 原来的画面高 = 视场角；同样的焦距往外多画，视锥上下左右不对称。
        let unit = near * tan(lens.fieldOfView / 2 * .pi / 180) / (home.height / 2)
        let right = (home.width / 2 + margins.side) * unit
        let top = (home.height / 2 + margins.top) * unit, bottom = -(home.height / 2 + margins.bottom) * unit
        var projection = SCNMatrix4()
        projection.m11 = near / right
        projection.m22 = 2 * near / (top - bottom)
        projection.m32 = (top + bottom) / (top - bottom)
        projection.m33 = -(far + near) / (far - near)
        projection.m34 = -1
        projection.m43 = -2 * far * near / (far - near)
        let wide = SCNCamera()
        wide.zNear = lens.zNear
        wide.zFar = lens.zFar
        wide.projectionTransform = projection
        camera.camera = wide
        camera.simdTransform = original.simdWorldTransform
        scene.rootNode.addChildNode(camera)

        let view = SCNView(frame: NSRect(origin: .zero, size: frame.size), options: nil)
        view.backgroundColor = .clear
        view.antialiasingMode = source.antialiasingMode
        view.preferredFramesPerSecond = 30
        view.scene = scene
        view.pointOfView = camera
        let firstFrame = FirstFrame { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                self.source.alphaValue = 0
            }
        }
        self.firstFrame = firstFrame
        view.delegate = firstFrame
        view.isPlaying = true
        panel.contentView = view
        parent.addChildWindow(panel, ordered: .below)
    }

    /// 换回宠物窗自己画。`now` = 立刻收掉（宠物要藏起来 / 换窗口）；否则等宠物窗那份露出来再收，不闪。
    func close(now: Bool) {
        guard !closed else { return }
        closed = true
        source.alphaValue = 1
        let finish = { [panel, camera] in
            MainActor.assumeIsolated {
                panel.parent?.removeChildWindow(panel)
                panel.orderOut(nil)
                (panel.contentView as? SCNView)?.scene = nil
                panel.contentView = nil
                camera.removeFromParentNode()
            }
        }
        if now { finish() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: finish) }
    }
}
