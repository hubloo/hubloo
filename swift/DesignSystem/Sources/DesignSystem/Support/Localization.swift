import Foundation

extension LocalizedStringResource {
    /// string writes the resource in the language of locale, English when the app lacks it.
    func string(in locale: Locale) -> String {
        var resource = self
        resource.locale = locale
        return String(localized: resource)
    }
}
