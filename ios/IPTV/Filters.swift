import SwiftUI

/// Countries and languages of a channel: from the playlist's own attributes, else from a group prefix (`FR|`, `|FR|`).
/// Same rules as the PC server (Group-Info, Values-Of, Region-Name, Language-Name). Everything is untrusted text.
enum Geo {
    /// A prefix that is not a country: a continent, a kind of channel, or a code providers use for something else
    /// ("AR" is Arabic, "SA" South America, ...). "UK" is not an ISO code: it is Great Britain.
    static let notCountryPrefix: Set<String> = ["EU", "NA", "AS", "AF", "AM", "AR", "SA", "SD", "LA", "ME", "CC", "TV"]

    /// A language is deduced from a prefix only when it is sure: one main language for everything filed under it.
    static let prefixLanguage: [String: String] = [
        "FR": "fr", "DE": "de", "AT": "de", "ES": "es", "PT": "pt", "IT": "it", "NL": "nl", "PL": "pl", "GR": "el",
        "ALB": "sq", "TR": "tr", "TH": "th", "RU": "ru", "UK": "en", "IE": "en", "AU": "en", "NZ": "en", "AR": "ar",
    ]

    private static let english = Locale(identifier: "en_US")
    private static let validRegions: Set<String> = Set(Locale.Region.isoRegions.map { $0.identifier })
    private static let validLanguages: Set<String> = Set(Locale.LanguageCode.isoLanguageCodes.map { $0.identifier })

    /// The three-letter ISO code of a country and its two-letter one ("ALB" is Albania).
    private static let alpha3: [String: String] = {
        var out: [String: String] = [:]
        for pair in alpha3Table.split(separator: " ") {
            let p = pair.split(separator: ":")
            if p.count == 2 { out[String(p[0])] = String(p[1]) }
        }
        return out
    }()

    private static let alpha3Table = """
    AFG:AF ALA:AX ALB:AL DZA:DZ ASM:AS AND:AD AGO:AO AIA:AI ATA:AQ ATG:AG ARG:AR ARM:AM ABW:AW AUS:AU AUT:AT AZE:AZ \
    BHS:BS BHR:BH BGD:BD BRB:BB BLR:BY BEL:BE BLZ:BZ BEN:BJ BMU:BM BTN:BT BOL:BO BES:BQ BIH:BA BWA:BW BVT:BV BRA:BR \
    IOT:IO BRN:BN BGR:BG BFA:BF BDI:BI CPV:CV KHM:KH CMR:CM CAN:CA CYM:KY CAF:CF TCD:TD CHL:CL CHN:CN CXR:CX CCK:CC \
    COL:CO COM:KM COG:CG COD:CD COK:CK CRI:CR CIV:CI HRV:HR CUB:CU CUW:CW CYP:CY CZE:CZ DNK:DK DJI:DJ DMA:DM DOM:DO \
    ECU:EC EGY:EG SLV:SV GNQ:GQ ERI:ER EST:EE SWZ:SZ ETH:ET FLK:FK FRO:FO FJI:FJ FIN:FI FRA:FR GUF:GF PYF:PF ATF:TF \
    GAB:GA GMB:GM GEO:GE DEU:DE GHA:GH GIB:GI GRC:GR GRL:GL GRD:GD GLP:GP GUM:GU GTM:GT GGY:GG GIN:GN GNB:GW GUY:GY \
    HTI:HT HMD:HM VAT:VA HND:HN HKG:HK HUN:HU ISL:IS IND:IN IDN:ID IRN:IR IRQ:IQ IRL:IE IMN:IM ISR:IL ITA:IT JAM:JM \
    JPN:JP JEY:JE JOR:JO KAZ:KZ KEN:KE KIR:KI PRK:KP KOR:KR KWT:KW KGZ:KG LAO:LA LVA:LV LBN:LB LSO:LS LBR:LR LBY:LY \
    LIE:LI LTU:LT LUX:LU MAC:MO MDG:MG MWI:MW MYS:MY MDV:MV MLI:ML MLT:MT MHL:MH MTQ:MQ MRT:MR MUS:MU MYT:YT MEX:MX \
    FSM:FM MDA:MD MCO:MC MNG:MN MNE:ME MSR:MS MAR:MA MOZ:MZ MMR:MM NAM:NA NRU:NR NPL:NP NLD:NL NCL:NC NZL:NZ NIC:NI \
    NER:NE NGA:NG NIU:NU NFK:NF MKD:MK MNP:MP NOR:NO OMN:OM PAK:PK PLW:PW PSE:PS PAN:PA PNG:PG PRY:PY PER:PE PHL:PH \
    PCN:PN POL:PL PRT:PT PRI:PR QAT:QA REU:RE ROU:RO RUS:RU RWA:RW BLM:BL SHN:SH KNA:KN LCA:LC MAF:MF SPM:PM VCT:VC \
    WSM:WS SMR:SM STP:ST SAU:SA SEN:SN SRB:RS SYC:SC SLE:SL SGP:SG SXM:SX SVK:SK SVN:SI SLB:SB SOM:SO ZAF:ZA SGS:GS \
    SSD:SS ESP:ES LKA:LK SDN:SD SUR:SR SJM:SJ SWE:SE CHE:CH SYR:SY TWN:TW TJK:TJ TZA:TZ THA:TH TLS:TL TGO:TG TKL:TK \
    TON:TO TTO:TT TUN:TN TUR:TR TKM:TM TCA:TC TUV:TV UGA:UG UKR:UA ARE:AE GBR:GB USA:US UMI:UM URY:UY UZB:UZ VUT:VU \
    VEN:VE VNM:VN VGB:VG VIR:VI WLF:WF ESH:EH YEM:YE ZMB:ZM ZWE:ZW
    """

    private static let prefixRegex: NSRegularExpression = {
        // case-sensitive: "FR|", "|FR|", " | FR |"
        try! NSRegularExpression(pattern: "^\\s*\\|?\\s*([A-Z]{2,3})\\s*\\|")
    }()

    /// "US" -> "United States", "UK" -> "United Kingdom", "ALB" -> "Albania"; "" when it is not a real ISO country.
    static func regionName(_ code: String) -> String {
        var k = code.uppercased()
        if k == "UK" { k = "GB" }
        if k.count == 3 { k = alpha3[k] ?? "" }
        guard k.count == 2, k.allSatisfy({ $0.isASCII && $0.isLetter }), validRegions.contains(k) else { return "" }
        return english.localizedString(forRegionCode: k) ?? ""
    }

    /// "en" -> "English"; "" when it is not a language code.
    static func languageName(_ code: String) -> String {
        let k = code.lowercased()
        guard (2...3).contains(k.count), k.allSatisfy({ $0.isASCII && $0.isLetter }), validLanguages.contains(k) else { return "" }
        let n = english.localizedString(forLanguageCode: k) ?? ""
        return n.lowercased() == k ? "" : n
    }

    /// The values of one playlist attribute as one string joined by ";" ("" when none): "en;fr" -> "English;French".
    /// A value of up to 3 letters is a code and is turned into its name when it is one.
    static func values(of raw: String, country: Bool) -> String {
        var out: [String] = []
        for part in raw.split(whereSeparator: { ";,|".contains($0) }) {
            var v = Feed.clean(String(part), max: 1000)
            if v.isEmpty { continue }
            if v.count <= 3 {
                let n = country ? regionName(v) : languageName(v)
                if !n.isEmpty { v = n }
            }
            if v.count > 40 { v = String(v.prefix(40)) }
            out.append(v)
        }
        return out.joined(separator: ";")
    }

    /// Country and language of a group name ("" when it does not say): `FR| Sport` and `|FR| Sport` give France and French.
    static func info(group: String) -> (country: String, language: String) {
        let range = NSRange(group.startIndex..., in: group)
        guard let m = prefixRegex.firstMatch(in: group, options: [], range: range), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: group) else { return ("", "") }
        let code = String(group[r])
        var country = ""
        var language = ""
        if !notCountryPrefix.contains(code) { country = regionName(code) }
        if let l = prefixLanguage[code] { language = languageName(l) }
        return (country, language)
    }

    /// A cache file written before countries existed: fill what the group says, keep what is there.
    static func fill(_ list: [Channel]) -> [Channel] {
        var out = list
        var infos: [String: (country: String, language: String)] = [:]
        for i in out.indices where out[i].country.isEmpty || out[i].language.isEmpty {
            let g = out[i].group
            let info = infos[g] ?? Geo.info(group: g)
            infos[g] = info
            if out[i].country.isEmpty { out[i].country = info.country }
            if out[i].language.isEmpty { out[i].language = info.language }
        }
        return out
    }
}

enum FilterKind: String, CaseIterable, Identifiable {
    case country, language, category
    var id: String { rawValue }
    var title: String {
        switch self {
        case .country: return String(localized: "Country")
        case .language: return String(localized: "Language")
        case .category: return String(localized: "Category")
        }
    }
}

extension Library {
    private static func has(_ joined: String, _ value: String) -> Bool {
        joined.split(separator: ";").contains { $0.caseInsensitiveCompare(value) == .orderedSame }
    }

    /// Does a channel pass the three picks? Channel numbers do not depend on them.
    func matches(_ c: Channel) -> Bool {
        if !filterCountry.isEmpty && !Library.has(c.country, filterCountry) { return false }
        if !filterLanguage.isEmpty && !Library.has(c.language, filterLanguage) { return false }
        if !filterCategory.isEmpty && c.group != filterCategory { return false }
        return true
    }

    /// The values a menu offers, sorted by name; empty when the playlist has none.
    func values(_ kind: FilterKind) -> [String] {
        switch kind {
        case .country: return countries
        case .language: return languages
        case .category: return categoryNames
        }
    }

    func picked(_ kind: FilterKind) -> String {
        switch kind {
        case .country: return filterCountry
        case .language: return filterLanguage
        case .category: return filterCategory
        }
    }

    var anyFilter: Bool { !filterCountry.isEmpty || !filterLanguage.isEmpty || !filterCategory.isEmpty }

    /// "" is `All`. The pick is kept by value name.
    func pick(_ kind: FilterKind, _ value: String) {
        switch kind {
        case .country: filterCountry = value
        case .language: filterLanguage = value
        case .category: filterCategory = value
        }
        UserDefaults.standard.set(value, forKey: Library.filterKey(kind))
        refilter()
    }

    static func filterKey(_ kind: FilterKind) -> String { "iptv.filter." + kind.rawValue }

    /// The countries, languages and categories that exist (one spelling each, sorted by name). A saved pick that the
    /// playlist no longer has falls back to All.
    func refreshFilterValues() {
        var c: [String: String] = [:]
        var l: [String: String] = [:]
        for ch in channels {
            for v in ch.country.split(separator: ";") { let k = v.lowercased(); if c[k] == nil { c[k] = String(v) } }
            for v in ch.language.split(separator: ";") { let k = v.lowercased(); if l[k] == nil { l[k] = String(v) } }
        }
        let order: (String, String) -> Bool = { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        countries = c.values.sorted(by: order)
        languages = l.values.sorted(by: order)
        categoryNames = groups.map { $0.name }.filter { !$0.isEmpty }.sorted(by: order)
        if categoryNames.count < 2 { categoryNames = [] }
        for kind in FilterKind.allCases {
            let current = picked(kind)
            if !current.isEmpty, !values(kind).contains(where: { $0.caseInsensitiveCompare(current) == .orderedSame }) {
                switch kind {
                case .country: filterCountry = ""
                case .language: filterLanguage = ""
                case .category: filterCategory = ""
                }
                UserDefaults.standard.set("", forKey: Library.filterKey(kind))
            }
        }
        refilter()
    }

    /// Recomputes what the screens show: the rows, the grid of one category, favorites and recent, the search.
    func refilter() {
        let shown = channels.filter { !$0.name.hasPrefix("#####") && matches($0) }
        visibleChannels = shown
        var out: [(name: String, channels: [Channel])] = []
        for g in groups where filterCategory.isEmpty || g.name == filterCategory {
            let list = anyFilter ? g.channels.filter { matches($0) } : g.channels
            if !list.isEmpty { out.append((g.name, list)) }
        }
        visibleGroups = out
    }

    var visibleFavorites: [Channel] { favoriteChannels.filter { matches($0) } }
    var visibleRecents: [Channel] { recentChannels.filter { matches($0) } }
}

/// Country, Language and Category: three menus on a wide window, one menu with three submenus on a compact one.
/// A menu is hidden when the playlist has no value for it.
struct FilterMenus: View {
    @Environment(Library.self) private var library
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var available: [FilterKind] { FilterKind.allCases.filter { !library.values($0).isEmpty } }

    var body: some View {
        if !available.isEmpty {
            if sizeClass == .regular {
                HStack(spacing: 14) {
                    ForEach(available) { kind in
                        Menu { items(kind) } label: { title(kind) }
                    }
                }
            } else {
                Menu {
                    ForEach(available) { kind in
                        Menu(kind.title) { items(kind) }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .foregroundStyle(library.anyFilter ? Color.brand : Color.white)
                }
                .accessibilityLabel("Filters")
            }
        }
    }

    private func title(_ kind: FilterKind) -> some View {
        let value = library.picked(kind)
        return Text(value.isEmpty ? kind.title : value)
            .font(.subheadline)
            .underline(!value.isEmpty, color: Color.brand)
            .foregroundColor(value.isEmpty ? Color.white : Color.brand)
            .lineLimit(1)
            .frame(maxWidth: 140)
    }

    @ViewBuilder
    private func items(_ kind: FilterKind) -> some View {
        let current = library.picked(kind)
        Button { library.pick(kind, "") } label: { check(String(localized: "All"), on: current.isEmpty) }
        ForEach(library.values(kind), id: \.self) { v in
            Button { library.pick(kind, v) } label: { check(v, on: v.caseInsensitiveCompare(current) == .orderedSame) }
        }
    }

    @ViewBuilder
    private func check(_ text: String, on: Bool) -> some View {
        if on { Label(text, systemImage: "checkmark") } else { Text(text) }
    }
}
