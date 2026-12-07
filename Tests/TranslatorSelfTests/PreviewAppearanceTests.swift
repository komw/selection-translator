import Foundation
import TranslatorCore
import TranslatorMac

@MainActor func runPreviewAppearanceTests(_ suite: TestSuite) {
    suite.test("preview color roles use the saved theme's exact palette") {
        for theme in ApplicationTheme.allCases {
            let style = PreviewAppearance(increaseContrast: false, theme: theme)
            let palette = theme.palette
            try expect(style.palette == palette && style.outline == palette.border)
            try expect(style.cardFill(highlighted: false) == palette.surface)
            try expect(style.cardFill(highlighted: true) == palette.raised)
            try expect(style.secondaryText == palette.secondary && style.cardCaption(highlighted: false) == palette.secondary)
            try expect(style.cardCaption(highlighted: true) == palette.accent)
        }
    }
    suite.test("Increase Contrast strengthens edges and labels without changing theme fills or accents") {
        for theme in ApplicationTheme.allCases {
            let standard = PreviewAppearance(increaseContrast: false, theme: theme)
            let accessible = PreviewAppearance(increaseContrast: true, theme: theme)
            try expect(accessible != standard && accessible.palette == standard.palette)
            try expect(accessible.outline == theme.palette.secondary && accessible.outlineWidth > standard.outlineWidth)
            try expect(accessible.secondaryText == theme.palette.text)
            for highlighted in [false, true] {
                try expect(accessible.cardFill(highlighted: highlighted) == standard.cardFill(highlighted: highlighted))
            }
            try expect(accessible.cardCaption(highlighted: true) == standard.cardCaption(highlighted: true))
        }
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
