//
//  Fonts.swift
//  Overload
//
//  Created by Eric Schulte on 10/26/20.
//

import Foundation
import SwiftUI
import UIKit

extension View {
    func sfCompactDisplay(_ variation: Theme.Font.SFCompactDisplay.Variation, size: CGFloat) -> some View {
        modifier(Theme.Font.SFCompactDisplay(variation: variation, size: UIFontMetrics.default.scaledValue(for: size)))
    }
    func sfDisplay(_ variation: Theme.Font.SFDisplay.Variation, size: CGFloat) -> some View {
        modifier(Theme.Font.SFDisplay(variation: variation, size: UIFontMetrics.default.scaledValue(for: size)))
    }
}

extension UIFont {
    /// The system font at the given weight, scaled for the user's Dynamic Type setting.
    static func sfDisplay(variation: Theme.Font.SFCompactDisplay.Variation, size: CGFloat) -> UIFont {
        .systemFont(ofSize: UIFontMetrics.default.scaledValue(for: size), weight: variation.uiFontWeight)
    }
}

class Theme {
    enum Spacing {
        static let small: CGFloat = 4.0
        static let smallPlus: CGFloat = 8.0
        static let medium: CGFloat = 12.0
        static let mediumPlus: CGFloat = 18.0
        static let large: CGFloat = 20.0
        static let giga: CGFloat = 24.0
        static let edgesDefault: CGFloat = 20.0
    }
    
    enum Font {
        
        enum Size {
            static let small: CGFloat = 8.0
            static let medium: CGFloat = 12.0
            static let mediumPlus: CGFloat = 18.0
            static let large: CGFloat = 24.0
            static let giga: CGFloat = 54.0
        }

        /// Display text in the system font at the given weight.
        struct SFDisplay: ViewModifier {
            enum Variation {
                case regular
                case medium
                case bold
                case black

                /// SwiftUI weight for this variation.
                var weight: SwiftUI.Font.Weight {
                    switch self {
                    case .regular: return .regular
                    case .medium: return .medium
                    case .bold: return .bold
                    case .black: return .black
                    }
                }

                /// UIKit weight for this variation.
                var uiFontWeight: UIFont.Weight {
                    switch self {
                    case .regular: return .regular
                    case .medium: return .medium
                    case .bold: return .bold
                    case .black: return .black
                    }
                }
                
                var textStyle: UIFont.TextStyle {
                    #if APPCLIP
                    switch self {
                    case .regular:
                        return .body
                    case .bold:
                        return .callout
                    default:
                        return .body
                    }
                    #else
                    switch self {
                    case .regular:
                        return .body
                    case .black:
                        return .headline
                    case .bold:
                        return .callout
                    case .medium:
                        return .subheadline
                    }
                    #endif
                }
            }
            let variation: Variation
            let size: CGFloat
            
            func body(content: Content) -> some View {
                content
                    .font(.system(size: size, weight: variation.weight))
            }
        }
        
        /// Display text in the system font.
        ///
        /// The app used to bundle SF Compact Display, but Apple no longer allows
        /// apps to embed Apple-provided fonts (ITMS-91182, TN3214), so this now
        /// renders with the system font at the matching weight.
        struct SFCompactDisplay: ViewModifier {
            enum Variation {
                case regular
                case medium
                case bold
                case black

                /// SwiftUI weight for this variation.
                var weight: SwiftUI.Font.Weight {
                    switch self {
                    case .regular: return .regular
                    case .medium: return .medium
                    case .bold: return .bold
                    case .black: return .black
                    }
                }

                /// UIKit weight for this variation.
                var uiFontWeight: UIFont.Weight {
                    switch self {
                    case .regular: return .regular
                    case .medium: return .medium
                    case .bold: return .bold
                    case .black: return .black
                    }
                }
                
                var textStyle: UIFont.TextStyle {
                    #if APPCLIP
                    switch self {
                    case .regular:
                        return .body
                    case .bold:
                        return .callout
                    default:
                        return .body
                    }
                    #else
                    switch self {
                    case .regular:
                        return .body
                    case .black:
                        return .headline
                    case .bold:
                        return .callout
                    case .medium:
                        return .subheadline
                    }
                    #endif
                }
            }
            let variation: Variation
            let size: CGFloat
            
            func body(content: Content) -> some View {
                content
                    .font(.system(size: size, weight: variation.weight))
            }            
        }
    }
}

struct Font_Previews: PreviewProvider {
    @State static var text = ""
    static var previews: some View {
        VStack(alignment: .leading) {
            Text("A Quick Brown Fox Jumps Over the Lazy Dog (Regular)")
                .sfCompactDisplay(.regular, size: 30.0)
                .padding([.bottom], 20.0)
            Text("A Quick Brown Fox Jumps Over the Lazy Dog (Medium)")
                .sfCompactDisplay(.medium, size: 30.0)
                .padding([.bottom], 20.0)
            Text("A Quick Brown Fox Jumps Over the Lazy Dog (Bold)")
                .sfCompactDisplay(.bold, size: 30.0)
                .padding([.bottom], 20.0)
            Text("A Quick Brown Fox Jumps Over the Lazy Dog (Black)")
                .sfCompactDisplay(.black, size: 30.0)
                .padding([.bottom], 20.0)
        }
    }
}
