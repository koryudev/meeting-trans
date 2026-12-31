import Foundation

enum InterfaceLanguage: String, CaseIterable {
    case english = "en"
    case vietnamese = "vi"

    static let key = "interfaceLanguage"
    static var current: Self {
        UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .english
    }
    var locale: Locale { Locale(identifier: self == .english ? "en_US" : "vi_VN") }
}

func ui(_ english: String, _ vietnamese: String) -> String {
    InterfaceLanguage.current == .vietnamese ? vietnamese : english
}
