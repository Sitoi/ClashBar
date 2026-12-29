import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case zhHans = "zh-Hans"
    case en

    var id: String {
        rawValue
    }

    private static let chinese = Locale(identifier: "zh_Hans_CN")
    private static let english = Locale(identifier: "en_US_POSIX")

    var locale: Locale {
        switch self {
        case .zhHans: Self.chinese
        case .en: Self.english
        }
    }
}

enum L10n {
    static func t(_ key: String, language: AppLanguage, _ args: CVarArg...) -> String {
        self.t(key, language: language, args: args)
    }

    static func t(_ key: String, language: AppLanguage, args: [CVarArg]) -> String {
        let format = self.localizedString(for: key, language: language)
        guard !args.isEmpty else { return format }
        return String(format: format, locale: language.locale, arguments: args)
    }

    private static let localizedBundles: [AppLanguage: [Bundle]] = {
        let candidates = AppResourceBundleLocator.candidateBundles()
        return Dictionary(uniqueKeysWithValues: AppLanguage.allCases.map { language in
            (language, candidates.compactMap { localizationBundle(in: $0, language: language) })
        })
    }()

    private static func localizedString(for key: String, language: AppLanguage) -> String {
        for bundle in self.localizedBundles[language] ?? [] {
            let value = bundle.localizedString(forKey: key, value: key, table: nil)
            if value != key { return value }
        }
        return language == .zhHans ? key : self.localizedString(for: key, language: .zhHans)
    }

    private static func localizationBundle(in bundle: Bundle, language: AppLanguage) -> Bundle? {
        let candidateLocalizationNames = self.localizationNames(in: bundle, for: language)
        let candidatePaths: [String?] = candidateLocalizationNames.flatMap { localizationName in
            [
                bundle.path(forResource: localizationName, ofType: "lproj"),
                bundle.path(forResource: localizationName, ofType: "lproj", inDirectory: "Localization"),
                bundle.resourceURL?
                    .appendingPathComponent("Localization", isDirectory: true)
                    .appendingPathComponent("\(localizationName).lproj", isDirectory: true)
                    .path,
            ]
        }

        for path in candidatePaths.compactMap(\.self) {
            if let localizedBundle = Bundle(path: path) {
                return localizedBundle
            }
        }

        return nil
    }

    private static func localizationNames(in bundle: Bundle, for language: AppLanguage) -> [String] {
        let requestedName = language.rawValue
        let normalizedRequestedName = self.normalizedLocalizationName(requestedName)

        var names: [String] = [requestedName]
        for localization in bundle.localizations where
            self.normalizedLocalizationName(localization) == normalizedRequestedName
        {
            names.append(localization)
        }

        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    private static func normalizedLocalizationName(_ name: String) -> String {
        name
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
    }
}
