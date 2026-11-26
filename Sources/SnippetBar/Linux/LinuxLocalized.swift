import Foundation

/// Linux has no app bundle or theme kit: messages are the English keys
/// themselves, with each `%@` replaced by the next argument in order. (The
/// macOS `L` in Localized.swift reads the app's Localizable.strings.)
func L(_ key: String, _ arguments: Any...) -> String {
    var result = ""
    var remaining = arguments[...]
    var rest = key[...]
    while let marker = rest.range(of: "%@") {
        result += rest[..<marker.lowerBound]
        if let argument = remaining.popFirst() {
            result += String(describing: argument)
        } else {
            result += "%@"
        }
        rest = rest[marker.upperBound...]
    }
    return result + rest
}
