import AppKit

/// A second dog that trails the main pet: walks to stay a step behind it, sits when it sits,
/// sleeps when it sleeps and bounces when it celebrates. Click it to make it hop.
final class Buddy {
    let window: NSWindow
    let sprite = NSImageView()
    var frames: [Pose: [(left: NSImage, right: NSImage)]] = [:]
    var facingRight = false
    var hop: CGFloat = 0, hopVelocity: CGFloat = 0
    var clock: TimeInterval = 0
    let floorPad: CGFloat = 56   // same as the main pet, so both sets of feet sit on one line
    let height: CGFloat = Stage.adult.height * 0.9   // a little smaller, so it reads as the friend

    init?(skin: String?) {
        guard let skin else { return nil }
        for pose in [Pose.idle, .walk, .sleep] {
            var list: [(left: NSImage, right: NSImage)] = []
            var i = 0
            while let url = petFrameURL("adult_\(pose.rawValue)_\(i)", skin: skin), let img = NSImage(contentsOf: url) {
                list.append(pose.fromGif ? (flipped(img), img) : (img, flipped(img))); i += 1
            }
            if !list.isEmpty { frames[pose] = list }
        }
        guard frames[.idle] != nil else { return nil }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: floorPad + height * 1.2 + 60),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        let click = ClickView(frame: window.contentLayoutRect)
        click.onClick = { [weak self] in if self?.hop == 0 { self?.hopVelocity = 7 } }
        window.contentView = click
        click.addSubview(sprite)
        sprite.imageScaling = .scaleProportionallyUpOrDown
        window.orderFrontRegardless()
    }

    func follow(_ leader: PetController) {
        clock += 1.0 / 30.0
        let gap: CGFloat = 120
        let target = leader.window.frame.midX + (leader.facingRight ? -gap : gap) - window.frame.width / 2
        var o = window.frame.origin
        if window.frame.width == 0 || abs(o.x - target) > 900 { o.x = target }   // first frame or a different screen: just appear there
        let dx = target - o.x

        var pose = Pose.idle
        if abs(dx) > 6 && !leader.dragging {
            let speed = min(max(abs(dx) * 0.06, 1.4), 4)
            o.x += dx > 0 ? speed : -speed
            facingRight = dx > 0
            if frames[.walk] != nil { pose = .walk }
        } else {
            facingRight = leader.window.frame.midX > window.frame.midX   // look at the friend
            if leader.mood == .sleeping, frames[.sleep] != nil { pose = .sleep }
            if leader.mood == .celebrating, hop == 0, Int(clock * 30) % 25 == 0 { hopVelocity = 5 }
        }

        if hop > 0 || hopVelocity != 0 {
            hop += hopVelocity; hopVelocity -= 0.6
            if hop <= 0 { hop = 0; hopVelocity = 0 }
        }

        let list = frames[pose] ?? frames[.idle]!
        let pair = list[Int(clock / pose.frameRate) % list.count]
        let img = facingRight ? pair.right : pair.left
        if sprite.image !== img { sprite.image = img }
        let h = height * pose.heightFactor
        let w = h * img.size.width / img.size.height
        let bob = pose == .idle ? sin(clock * 2.2 + 1) * 1.5 : 0
        sprite.frame = NSRect(x: (window.frame.width - w) / 2, y: floorPad + hop + bob, width: w, height: h)

        let vf = leader.screen.visibleFrame
        o.x = min(max(o.x, vf.minX), vf.maxX - window.frame.width)
        o.y = leader.floorY
        if o != window.frame.origin { window.setFrameOrigin(o) }
    }
}

final class ClickView: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
}
