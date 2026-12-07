import SwiftUI

/// Sizes that differ between a 10-foot TV screen and a phone held in the hand.
enum Layout {
    #if os(tvOS)
    static let margin: CGFloat = 80
    static let sectionSpacing: CGFloat = 50
    static let posterWidth: CGFloat = 260
    static let relatedPosterWidth: CGFloat = 240
    static let shelfSpacing: CGFloat = 40
    static let shelfVerticalPadding: CGFloat = 20
    static let gridColumn = GridItem(.adaptive(minimum: 250, maximum: 280), spacing: 48, alignment: .top)
    static let gridRowSpacing: CGFloat = 60
    static let posterCorner: CGFloat = 12
    static let episodeMinWidth: CGFloat = 200
    static let sourceMinWidth: CGFloat = 220
    static let emptyIconSize: CGFloat = 90
    static let emptyTopPadding: CGFloat = 200
    #else
    static let margin: CGFloat = 16
    static let sectionSpacing: CGFloat = 28
    static let posterWidth: CGFloat = 112
    static let relatedPosterWidth: CGFloat = 112
    static let shelfSpacing: CGFloat = 12
    static let shelfVerticalPadding: CGFloat = 4
    static let gridColumn = GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 12, alignment: .top)
    static let gridRowSpacing: CGFloat = 20
    static let posterCorner: CGFloat = 8
    static let episodeMinWidth: CGFloat = 76
    static let sourceMinWidth: CGFloat = 120
    static let emptyIconSize: CGFloat = 54
    static let emptyTopPadding: CGFloat = 120
    #endif
}

extension View {
    /// tvOS buttons are already focusable cards; touch buttons need a visible shape.
    @ViewBuilder
    func touchButtonStyle(prominent: Bool = false) -> some View {
        #if os(tvOS)
        self
        #else
        if prominent {
            buttonStyle(.borderedProminent)
        } else {
            buttonStyle(.bordered)
        }
        #endif
    }
}
