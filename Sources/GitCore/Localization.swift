import Foundation

/// The text in the language of the app. English is the key; Resources/zh-Hant.lproj has the translation.
/// SwiftUI looks up the literals given to its own views by itself, everything else goes through here.
public func L(_ key: String.LocalizationValue) -> String { String(localized: key) }
