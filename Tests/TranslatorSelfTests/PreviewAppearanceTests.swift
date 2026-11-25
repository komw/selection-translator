import Foundation
import TranslatorMac

@MainActor func runPreviewAppearanceTests(_ suite: TestSuite) {
    suite.test("dark preview uses background-only subtle transparency") {
        let style = PreviewAppearance(reduceTransparency: false, increaseContrast: false)
        try expect(style.usesTransparency && style.backgroundOpacity > 0.9 && style.backgroundOpacity < 1)
        try expect(style.cornerRadius == 24 && style.sourceTextOpacity >= 0.75)
    }
    suite.test("Reduce Transparency removes desktop transparency") {
        let style = PreviewAppearance(reduceTransparency: true, increaseContrast: false)
        try expect(!style.usesTransparency && style.backgroundOpacity == 1)
    }
    suite.test("Increase Contrast makes background opaque and text/edges stronger") {
        let standard = PreviewAppearance(reduceTransparency: false, increaseContrast: false)
        let accessible = PreviewAppearance(reduceTransparency: false, increaseContrast: true)
        try expect(!accessible.usesTransparency && accessible.backgroundOpacity == 1)
        try expect(accessible.borderOpacity > standard.borderOpacity && accessible.sourceTextOpacity > standard.sourceTextOpacity)
    }
    suite.test("manual preview frames fit normal and compact windows without overlapping cards or badge") {
        for size in [CGSize(width: 700, height: 500), CGSize(width: 400, height: 400), CGSize(width: 320, height: 340)] {
            let layout = PreviewLayout(size: size), bounds = CGRect(origin: .zero, size: size)
            for frame in [layout.icon, layout.title, layout.subtitle, layout.badge, layout.sourceCard, layout.resultCard, layout.footer] {
                try expect(!frame.isEmpty && bounds.contains(frame))
            }
            try expect(!layout.sourceCard.intersects(layout.resultCard))
            try expect(layout.sourceCard.minY - layout.resultCard.maxY >= 13.5)
            try expect(!layout.title.intersects(layout.badge) && !layout.subtitle.intersects(layout.badge))
            for card in [layout.sourceCard, layout.resultCard] {
                let local = CGRect(origin: .zero, size: card.size)
                let text = PreviewLayout.text(in: local), caption = PreviewLayout.caption(in: local), glyph = PreviewLayout.glyph(in: local)
                try expect(local.contains(text) && local.contains(caption) && local.contains(glyph))
                try expect(!text.intersects(caption) && !caption.intersects(glyph))
            }
        }
    }
    suite.test("preview sizes stay bounded on large and smaller displays") {
        try expect(PreviewLayout.preferredSize(available: CGSize(width: 1440, height: 900)) == CGSize(width: 700, height: 500))
        let small = CGSize(width: 400, height: 420)
        let size = PreviewLayout.preferredSize(available: small)
        try expect(size.width < small.width && size.height < small.height)
        try expect(size.width >= 320 && size.height >= 340)
    }
}
