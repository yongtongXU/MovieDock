import Foundation

let allSites = "全部适用站点"
let family = [
    "1pondo": "1pondo.tv", "10Musume": "10musume.com", "MuraMura": "muramura.tv",
    "Pacopacomama": "pacopacomama.com",
]
let sites =
    [
        allSites, MissAV.name, "7mmtv", "JavMenu", "JVID", "madouqu.com", "madou.club", "JAV Database", "DMM 封面",
        "IdeaPocket", "S1", "HEYZO", "Tokyo-Hot", "Caribbeancom", "FC2",
    ] + family.keys.sorted()
let siteHosts =
    [
        "madouqu.com", "madou.club", "jvid.com", "javmenu.com", "7mmtv.sx", "javdatabase.com", "heyzo.com",
        "caribbeancom.com", "tokyo-hot.com", "adult.contents.fc2.com", "ideapocket.com", "s1s1s1.com",
    ] + Array(family.values)
let imageHosts =
    siteHosts + [
        "cdn.up-timely.com", "contents.fc2.com", "dmm.co.jp", "jdbstatic.com", "sex8sex844.com",
        "sl2025p.com", "1024cdn.sx", "1025cdn.sx", "1026cdn.sx", "1027cdn.sx", "1028cdn.sx",
    ]
func allowed(_ text: String, _ image: Bool) -> Bool {
    guard let u = URL(string: text), let host = u.host?.lowercased(), u.scheme == "https", u.user == nil,
        u.password == nil, u.port == nil || u.port == 443, !text.has(#"[\s\\\x00-\x1f{}]"#)
    else { return false }
    if MissAV.page(text) { return true }
    if image && ["fourhoi.com","www.fourhoi.com"].contains(host) { return true }
    return (image ? imageHosts : siteHosts).contains { host == $0 || host.hasSuffix("." + $0) }
}
func fetch(_ link: String, _ image: Bool, _ token: Token) throws -> Data {
    if !image && MissAV.page(link) { return try MissAV.loadPage(link, token) }
    var url = link
    for _ in 0..<4 {
        try check(allowed(url, image), "不支持的域名")
        let result = try run(
            "/usr/bin/curl".url,
            [
                "-q", "-g", "--proto", "=https", "-sS", "--max-filesize", String((image ? 12 : 4) * MiB),
                "--max-time", "13", "--connect-timeout", "5", "-w", "\n%{http_code}\t%{redirect_url}", "--",
                url,
            ], limit: 16, token: token)
        guard let sep = result.lastIndex(of: 10) else { throw Failure("无响应") }
        let parts = Data(result[(sep + 1)...]).string.components(separatedBy: "\t")
        if parts[0].hasPrefix("3"), parts.count == 2 {
            if !image && MissAV.page(parts[1]) { throw Failure("不允许转到 MissAV 登录会话") }
            url = parts[1]
            continue
        }
        try check(parts[0] == "200", parts[0] == "404" ? "未收录" : "HTTP " + parts[0])
        return Data(result[..<sep])
    }
    throw Failure("重定向过多")
}
extension String {
    var htmlText: String {
        var s = replace(#"(?s)<[^>]+>"#, " ")
        for (key, v) in [
            ("&quot;", "\""), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&"),
        ] { s = s.replacingOccurrences(of: key, with: v) }
        for m in s.matches(#"&#(x?)([a-fA-F0-9]{1,7});"#) {
            if let n = UInt32(m[2], radix: m[1].isEmpty ? 10 : 16), let c = UnicodeScalar(n) {
                s = s.replacingOccurrences(of: m[0], with: String(c))
            }
        }
        return s.replace(#"\s+"#, " ").trim
    }
    func attr(_ k: String) -> String { first("(?is)\\b" + k + #"\s*=\s*(['"])(.*?)\1"#, 2).htmlText }
    func meta(_ key: String = "og:image") -> String {
        for tag in matches(#"(?i)<meta\b[^>]*>"#)
        where tag[0].attr("property") == key || tag[0].attr("name") == key { return tag[0].attr("content") }
        return ""
    }
    var heading: String {
        [first("(?is)<h1\\b[^>]*>(.*?)</h1>"), meta("og:title"), first("(?is)<title[^>]*>(.*?)</title>")]
            .first { !$0.isEmpty }?.htmlText ?? ""
    }
    var dateValue: String {
        guard let a = matches(#"((?:19|20)\d\d)[年/-](\d\d?)[月/-](\d\d?)"#).first else { return "" }
        let d = String(format: "%04d-%02d-%02d", Int(a[1]) ?? 0, Int(a[2]) ?? 0, Int(a[3]) ?? 0)
        return validDate(d) ? d : ""
    }
    func after(_ s: String, _ limit: Int = 8000) -> String {
        guard let i = range(of: s) else { return "" }
        return String(self[i.upperBound...].prefix(limit))
    }
    func joinedTo(_ base: String) -> String {
        isEmpty ? "" : URL(string: self, relativeTo: URL(string: base))?.absoluteURL.absoluteString ?? ""
    }
    var titleKey: String {
        precomposedStringWithCompatibilityMapping.lowercased().replace(#"[^\p{L}\p{N}]"#, "")
    }
}
struct Hit: Identifiable {
    let id = UUID()
    let site: String, code: String
    var studio: String, title: String, link: String, actor = "", date = "", images = [String](),
        art: Picture? = nil, note = ""
}
func parseHit(_ input: String, _ key: String, _ group: String, _ query: String) -> (String, String)? {
    let text = input.htmlText
    if key.isEmpty && (query.titleKey.isEmpty || !text.titleKey.contains(query.titleKey)) { return nil }
    for m in text.matches(
        #"(?i)(?<![a-z0-9])(?:\d{6}[-_]\d{3}|n\d{4,5}|(?:91cm|fc2(?:[-_. ]*ppv)?|[a-z]{2,9})[-_. ]?\d{2,9}(?:-\d{1,2})?)(?![0-9a-z])"#
    ) {
        let k = canonical(m[0])
        if k.isEmpty || (!key.isEmpty && !matchesSearchCode(k, key)) || ![group, "未识别"].contains(region(k)) { continue }
        let parts = text.components(separatedBy: m[0])
        let set = CharacterSet(charactersIn: " -_#】》〕)]）:：|【《〔([（")
        var title = parts.dropFirst().joined(separator: m[0]).trimmingCharacters(in: set)
        if title.count < 2 { title = parts[0].trimmingCharacters(in: set) }
        return (k, title)
    }
    return nil
}
struct Search {
    let query: String, key: String, studio: String, group: String, providers: [String]
    var lookupCodes: [String] {
        guard let fc2 = FC2Code(key) else { return [key] }
        return [key, fc2.alternative]
    }
    init(_ text: String, _ group: String, _ brand: String, _ keyword: Bool, _ site: String) throws {
        let k = keyword ? "" : canonical(text)
        if keyword {
            try check(
                group != "FC2" && text.titleKey.count >= 2 && text.count <= 65
                    && !text.has(#"(?i)[/\\]|https?:"#), "请输入 2 至 65 字的片名，FC2 请用番号")
        } else {
            try check(
                !k.isEmpty && [group, "未识别"].contains(region(k)) && (group == "FC2") == k.hasPrefix("FC2-"),
                "请核对番号与片库")
        }
        let detected = identify(k).1
        let g = detected.isEmpty ? brand : detected
        var list = [String]()
        if group == "国产" {
            list = ["7mmtv", "JVID", "madouqu.com", "madou.club"] + (keyword ? [] : ["JavMenu"])
        }
        if group == "FC2" { list = ["FC2", "JavMenu"] }
        if group == "日本" {
            if k.has(#"^\d{6}_\d{3}$"#) {
                list = family[g] != nil ? [g] : family.keys.sorted()
            } else {
                list = ["7mmtv"]
                if !keyword {
                    list.append("JavMenu")
                    if ["IPX", "IPZ", "IPZZ"].contains(g) { list.append("IdeaPocket") }
                    if ["S1", "Tokyo-Hot", "Caribbeancom", "HEYZO"].contains(g) { list.append(g) }
                    if k.has("^[A-Z]{2,8}-[0-9]{2,6}$") && g != "HEYZO" { list.append("JAV Database") }
                    if ["S1", "IPX", "IPZ", "IPZZ", "MOODYZ", "Madonna", "Attackers"].contains(g) {
                        list.append("DMM 封面")
                    }
                }
            }
        }
        if ["日本", "国产", "FC2"].contains(group) { list.append(MissAV.name) }
        providers = list.filter { site == allSites || site == $0 }
        try check(!providers.isEmpty, "该站点不适用于所选片库或查询方式")
        self.group = group
        studio = g
        key = k
        query = keyword ? text.trim : k
    }
    func lookup(_ site: String, _ token: Token, load: (String, Bool, Token) throws -> Data = fetch) throws
        -> [Hit]
    {
        let k = key
        let slug = k.lowercased().replacingOccurrences(of: "-", with: "")
        let q = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        func page(_ url: String) throws -> String { try load(url, false, token).string }
        func hit(_ u: String, _ title: String, _ pics: [String], _ actor: String = "", _ date: String = "")
            -> Hit
        {
            Hit(
                site: site, code: k, studio: studio, title: title.htmlText, link: u, actor: actor,
                date: date.dateValue, images: pics)
        }
        func names(_ re: String, _ s: String) -> String {
            s.matches(re).prefix(10).map { $0[1].htmlText }.joined(separator: "、")
        }
        if let host = family[site] {
            let u = "https://www." + host + "/dyn/phpauto/movie_details/movie_id/" + k + ".json"
            let doc = try json(load(u, false, token))
            guard doc["MovieID"] as? String == k, let title = doc["Title"] as? String else { return [] }
            let a = doc["ActressesJa"] as? [String] ?? []
            let tail = " " + a.joined(separator: " ")
            var h = hit(
                u, title.hasSuffix(tail) ? String(title.dropLast(tail.count)) : title,
                [doc["ThumbHigh"] as? String ?? "", doc["ThumbUltra"] as? String ?? ""],
                a.joined(separator: "、"), doc["Release"] as? String ?? "")
            h.studio = site
            return [h]
        }
        switch site {
        case MissAV.name: return try missLookup(token, load)
        case "DMM 封面":
            let u = "https://pics.dmm.co.jp/mono/movie/adult/" + slug + "/" + slug + "pl.jpg"
            return [hit(u, "", [u])]
        case "FC2":
            guard let fc2 = FC2Code(k) else { return [] }
            let u = "https://adult.contents.fc2.com/article/" + fc2.number + "/"
            let s = try page(u)
            let title = s.first("(?is)<title[^>]*>(.*?)</title>").htmlText.components(separatedBy: " | ")[0]
            guard let prefix = FC2Code(title, prefix: true), prefix.number == fc2.number,
                  title.dropFirst(prefix.length).first == " " else { return [] }
            return [hit(u, String(title.dropFirst(prefix.length + 1)), [s.meta()], "", s.after("販売日", 500))]
        case "JavMenu":
            for code in lookupCodes {
                try token.test()
                let u = "https://www.javmenu.com/zh/" + code
                let s: String
                do { s = try page(u) }
                catch let error as Failure where group == "FC2" && error.text == "未收录" { continue }
                let area = s.after("<h1 class=\"display-5\">", 10000)
                let plain = area.htmlText
                let id = plain.first(#"番号[:：]\s*([^:：]{1,45}?)(?=\s+(?:发|更|时|类|女|制|导演|系列)|$)"#)
                    .replace(#"\s+"#, "")
                guard matchesSearchCode(canonical(id), k) else { continue }
                let t = s.heading.replace(#"\s*免费AV在线看\s*$"#, "")
                let actor = group == "国产" ? "" : names(
                    #"(?is)<a [^>]*?/actor/[^>]*>(.*?)</a>"#, area.components(separatedBy: "</section>")[0])
                return [hit(u, parseHit(t, k, group, k)?.1 ?? t, [s.meta()], actor,
                    group == "日本" ? plain.first(#"发[佈布]于[:：]\s*(\d+-\d+-\d+)"#) : "")]
            }
            return []
        case "JAV Database":
            let u = "https://www.javdatabase.com/movies/" + k.lowercased() + "/"
            let s = try page(u)
            guard canonical(s.meta("og:title")) == k else { return [] }
            let a = names(
                "<a[^>]+/idols/[^>]*>([^<>]+)</a>",
                s.after("Idol(s)/Actress(es):").components(separatedBy: "</p>")[0])
            return [
                hit(
                    u, parseHit(s.heading, k, group, k)?.1 ?? s.heading,
                    [s.meta(), s.first(#"<video[^>]*poster="([^"]+)""#)], a, s.after("Release Date:", 50))
            ]
        case "IdeaPocket", "S1":
            let u = "https://" + (site == "S1" ? "s1s1s1.com" : "ideapocket.com") + "/works/detail/" + slug
            let s = try page(u)
            let t = s.first("(?is)<h2[^>]*p-workPage__title[^>]*>(.*?)</h2>")
            guard !t.isEmpty, s.after(">品番</div>", 1300).has("(?i)(?<![A-Z0-9])" + slug + "(?![0-9])") else {
                return []
            }
            return [
                hit(
                    u, t, [s.meta()],
                    names(
                        "<a [^>]*?/actress/[^>]*>([^<]+)</a>",
                        s.after(">女優</div>").components(separatedBy: ">発売日</div>")[0]),
                    s.after(">発売日</div>", 650).htmlText)
            ]
        case "HEYZO", "Caribbeancom":
            let car = site == "Caribbeancom"
            let id = car ? k : String(k.dropFirst(6))
            let u =
                "https://www." + (car ? "caribbeancom.com" : "heyzo.com") + "/moviepages/" + id
                + "/index.html"
            let bytes = try load(u, false, token)
            let s = car ? (String(data: bytes, encoding: .japaneseEUC) ?? bytes.string) : bytes.string
            let t = s.first("(?is)<title[^>]*>(.*?)</title>").htmlText.components(separatedBy: " | ")[0]
            guard
                car
                    ? (s.contains("/moviepages/" + k + "/images/l_l.jpg")
                        && s.contains("itemprop=\"duration\"")) : (s.contains(id) && t.contains("HEYZO"))
            else { return [] }
            let actor = car ? s.after("出演", 500).htmlText.components(separatedBy: "再生時間")[0].trim : ""
            return [
                hit(
                    u, actor.isEmpty || !t.hasSuffix(actor) ? t : String(t.dropLast(actor.count)),
                    car ? ["images/l_l.jpg".joinedTo(u)] : [s.meta()],
                    !actor.isEmpty && t.hasSuffix(actor) ? actor.replace(" ", "、") : "")
            ]
        case "Tokyo-Hot":
            let base = "https://www.tokyo-hot.com/product/?q=" + k
            let page1 = try page(base)
            let path = page1.first(#"<a href="(/product/\d+/)"[^>]*>\s*<img [^>]*alt=""# + k + "\"")
            guard !path.isEmpty else { return [] }
            let u = path.joinedTo(base)
            let s = try page(u)
            let img = s.first(#"href="(https://[^"]+/jacket/"# + k + #"\.jpg)""#)
            guard !img.isEmpty else { return [] }
            return [
                hit(
                    u, s.first("(?is)<title[^>]*>(.*?)</title>").components(separatedBy: " | ")[0], [img],
                    names("<a [^>]+>([^<>]+)</a>", s.first(#"(?s)<dt>Model</dt>\s*<dd>(.*?)</dd>"#)),
                    s.after("<dt>Release Date</dt>", 120))
            ]
        default: break
        }
        let cat = group == "国产" ? "amateur" : k.has("^(HEYZO|n[0-9]|[0-9]{6})") ? "uncensored" : "censored"
        let base =
            site == "7mmtv"
            ? "https://7mmtv.sx/zh/" + cat + "_search/all/" + q + "/1.html"
            : site == "JVID"
                ? "https://www.jvid.com/search?name=All&keyword=" + q : "https://" + site + "/?s=" + q
        let s = try page(base)
        var candidates = [(String, String)]()
        if site == "7mmtv" {
            for m in s.matches(
                #"(?is)<h3[^>]+video-title[^>]*>\s*<a[^>]*?href=["']([^"']+)["'][^>]*>(.*?)</a>"#)
            where m[1].contains("/" + cat + "_content/") { candidates.append((m[1], m[2])) }
        } else if site == "JVID" {
            for m in s.matches(#"<a\b[^>]*?href="/v/[^>]+>"#) {
                candidates.append((m[0].attr("href"), m[0].attr("aria-label")))
            }
        } else {
            for m in s.matches(#"(?is)<article\b.*?</article>"#) {
                let h = m[0].first(#"(?is)<h[1-5]\b[^>]*>(.*?)</h[1-5]>"#)
                candidates.append((h.attr("href").isEmpty ? m[0].attr("href") : h.attr("href"), h))
            }
        }
        var hits = [Hit]()
        for (link, title) in candidates {
            guard let (code, label) = parseHit(title, k, group, query) else { continue }
            let url = link.joinedTo(base)
            guard allowed(url, false), URL(string: url)?.host == URL(string: base)?.host else { continue }
            let doc = try page(url)
            let heading = site == "7mmtv" || doc.meta("og:title").isEmpty ? doc.heading : doc.meta("og:title")
            guard parseHit(heading, code, group, query) != nil else { continue }
            var h = Hit(site: site, code: code, studio: identify(code).1, title: label, link: url)
            if site == "7mmtv" {
                let pic = doc.first(#""thumbnailUrl"\s*:\s*"([^"]+)""#).replacingOccurrences(
                    of: "\\/", with: "/")
                if pic.contains("/b/") { h.images = [pic] }
                if group == "日本" {
                    let area = doc.after("<h1", 5000)
                    h.date = area.after("</h1>", 800).htmlText.dateValue
                    h.actor = area.htmlText.first(#"女優\s+(.{1,100}?)\s+(?:發行商|製作商|導演)"#).replace(" ", "、")
                }
            } else {
                h.images = [doc.meta()]
                for m in doc.matches(#"(?i)<img\b[^>]+>"#) {
                    let src = m[0].attr("data-src").isEmpty ? m[0].attr("src") : m[0].attr("data-src")
                    if src.contains("/covers/") || src.contains("/wp-content/uploads/") {
                        h.images.append(src.joinedTo(url))
                        break
                    }
                }
            }
            if group == "国产" && ["7mmtv", "JVID"].contains(site) {
                let name = label.first(
                    site == "JVID" ? #"-([\p{Han}A-Za-z]{2,12})$"# : #"[-－]([\p{Han}]{2,4})$"#)
                if !name.isEmpty {
                    h.actor = name
                    h.title = String(label.dropLast(name.count + 1)).trim
                }
            }
            hits.append(h)
            if hits.count >= 4 { break }
        }
        return hits
    }
    func results(_ site: String, _ token: Token) throws -> [Hit] {
        try withPictures(lookup(site, token), token)
    }
    func withPictures(_ source: [Hit], _ token: Token, load: (String, Bool, Token) throws -> Data = fetch) throws -> [Hit] {
        var hits = source
        for i in hits.indices where hits[i].art == nil {
            for url in hits[i].images
            where allowed(url, true)
                && !url.has(
                    #"(?i)/logo|placeholder|no_preview|/social\.|/preview/|/screenshots/|/sample_video"#)
            {
                try token.test()
                if let pic = try? Picture.temporary(load(url, true, token), remote: true) {
                    hits[i].art = pic
                    break
                }
            }
            if hits[i].art == nil { hits[i].note = "无可用封面" }
        }
        return hits.filter { !$0.title.isEmpty || $0.art != nil }
    }
}
