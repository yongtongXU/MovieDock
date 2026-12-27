import Foundation

// MissAV is a metadata source. Keep its page and artwork hosts separate.
enum MissAV {
    static let name = "MissAV"
    static let base = "https://missav.ws/cn/"
    private static let hosts: Set<String> = ["missav.ws", "www.missav.ws", "missav.ai", "www.missav.ai"]
    static func page(_ text: String) -> Bool {
        guard let url = URL(string: text), url.scheme == "https", let host = url.host?.lowercased(),
            hosts.contains(host), url.port == nil || url.port == 443, url.user == nil, url.password == nil,
            !text.has(#"[\s\\\x00-\x1f{}]"#)
        else { return false }
        return true
    }
    static func challenge(_ html: String) -> Bool {
        html.has(#"(?i)<title[^>]*>\s*(just a moment|attention required|请稍候|正在验证)|/cdn-cgi/challenge-platform/[^"']*orchestrate|_cf_chl_opt\s*="#)
    }
    static let blocked = "需要登录或验证，请点「验证并继续」"
    static func slug(_ key: String, _ studio: String) -> String {
        if key.has(#"^\d{6}_\d{3}$"#), family[studio] != nil { return studio.lowercased() + "-" + key }
        if key.has(#"^\d{6}-\d{3}$"#) { return "caribbeancom-" + key }
        if key.has(#"^n\d+$"#) { return "tokyo-hot-" + key }
        return key.lowercased()
    }
    // Accept only an entire catalogue identifier, with an optional site edition suffix.
    static func key(_ text: String) -> String {
        let clean = text.trim.replace(#"(?i)-(?:uncensored-leak|uncensored|chinese-subtitle|english-subtitle|leak|sub|c)$"#, "")
        return canonical(clean.replace(#"(?i)^tokyo-hot-"#, ""))
    }
    static func cleanLink(_ text: String) -> String? {
        guard page(text), var url = URLComponents(string: text),
            !url.path.has(#"(?i)/(?:search|actresses?|makers?|genres?|labels?|series|directors?)(/|$)"#),
            !url.path.contains("..") else { return nil }
        url.query = nil
        url.fragment = nil
        return url.string
    }
    static func videoObject(_ doc: String) -> Map {
        for tag in doc.matches(#"(?is)<script\b[^>]*type\s*=\s*["']application/ld\+json["'][^>]*>(.*?)</script>"#).prefix(8) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(tag[1].utf8)) else { continue }
            let list = (object as? Map)?["@graph"] as? [Map] ?? (object as? [Map]) ?? [object as? Map ?? [:]]
            if let item = list.first(where: { ["VideoObject","Movie"].contains($0["@type"] as? String ?? "") }) {
                return item
            }
        }
        return [:]
    }
    static func artwork(_ html: String, _ video: Map, _ link: String, _ code: String) -> [String] {
        var raw = [html.meta(), html.meta("og:image:secure_url"), html.meta("twitter:image")]
        for prop in ["thumbnailUrl", "image"] {
            if let value = video[prop] as? String { raw.append(value) }
            if let list = video[prop] as? [String] { raw += list }
            if let url = (video[prop] as? Map)?["url"] as? String { raw.append(url) }
        }
        if let tag = html.matches(#"(?i)<video\b[^>]*>"#).first { raw.append(tag[0].attr("poster")) }
        var result = [String]()
        for item in raw where !item.isEmpty {
            let url = item.joinedTo(link)
            guard allowed(url, true), let path = URL(string: url)?.path,
                !path.has(#"(?i)(?:/logo|placeholder|no_preview|/social\.|preview|screenshot|sample_video|/thumbs?/|/avatar)"#),
                !result.contains(url) else { continue }
            let identifiers = path.split(separator: "/").dropLast().map { key(String($0)) }.filter { !$0.isEmpty }
            if !identifiers.isEmpty && !identifiers.contains(where: { matchesSearchCode($0, code) }) { continue }
            result.append(url)
        }
        return result
    }
}

extension Search {
    var missSearch: String {
        MissAV.base + "search/" + (query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
    }
    var missDirect: String {
        MissAV.base + MissAV.slug(key,studio)
    }
    func missDetail(_ html: String, url: String) throws -> Hit? {
        guard let link = MissAV.cleanLink(url), let page = URL(string: link) else { return nil }
        if MissAV.challenge(html) { throw Failure(MissAV.blocked) }
        let video = MissAV.videoObject(html)
        let headline = html.first(#"(?is)<h1\b[^>]*>(.*?)</h1>"#).htmlText
        let subject = [headline, video["name"] as? String ?? "", html.meta("og:title"), html.heading]
            .first { !$0.trim.isEmpty }?.replace(#"(?i)\s*[-|｜–]\s*MissAV.*$"#, "").trim ?? ""
        guard !subject.isEmpty else { return nil }
        let part = html.after("</h1>", 18000)
        let section = part.first(#"(?is)^(.*?)(?:<h[23]\b|<section\b|<footer\b|</main>|$)"#)
        let text = section.htmlText
        let declared = text.first(#"(?i)(?:番号|番號|品番|DVD\s*ID|识别码|識別碼)\s*[:：]\s*([A-Za-z0-9_-]+)"#)
        let slug = MissAV.key(page.lastPathComponent)
        let prefix = subject.replace(#"^[\s【\[（(#]+"#, "")
        let identified = identify(prefix)
        let titleCode = identified.0
        let explicit = MissAV.key(declared)
        if !declared.isEmpty && explicit.isEmpty { return nil }
        if !titleCode.isEmpty {
            let remainder = String(prefix.dropFirst(identified.2))
            if remainder.has(#"(?i)^[a-z0-9]|^-\d+(?:\D|$)"#) { return nil }
        }
        let code = explicit.isEmpty ? titleCode : explicit
        guard !code.isEmpty, (key.isEmpty || matchesSearchCode(key, code)),
              (titleCode.isEmpty || matchesSearchCode(titleCode, code)),
              (slug.isEmpty || matchesSearchCode(slug, code)), (!slug.isEmpty || !explicit.isEmpty),
              [group,"未识别"].contains(region(code)), (group == "FC2") == code.hasPrefix("FC2-")
        else { return nil }
        if let canonicalLink = MissAV.cleanLink(html.meta("og:url")), let target = URL(string: canonicalLink) {
            let other = MissAV.key(target.lastPathComponent)
            if !other.isEmpty && !matchesSearchCode(other, code) { return nil }
        }
        let brand = identify(code).1
        let fromPath = identify(page.lastPathComponent).1
        if !studio.isEmpty && !fromPath.isEmpty && studio != fromPath { return nil }
        var matchedStudio = !brand.isEmpty ? brand : (!fromPath.isEmpty ? fromPath : (key.isEmpty ? "" : studio))
        if matchedStudio.isEmpty {
            for a in section.matches(#"(?is)<a\b([^>]*)>(.*?)</a>"#) {
                guard a[1].attr("href").has(#"(?i)/makers?/[^/?#]+"#) else { continue }
                let maker = a[2].htmlText.titleKey
                if let name = studios.keys.first(where: { $0.titleKey == maker || ($0 == "S1" && maker == "s1no1style") }),
                   region(code, name) == group {
                    matchedStudio = name
                    break
                }
            }
        }
        var title = titleCode.isEmpty ? subject : String(prefix.dropFirst(identified.2))
        title = title.replace(#"^[\s:：|｜\-_\]】）)]+"#, "").trim
        guard !title.isEmpty, !key.isEmpty || title.titleKey.contains(query.titleKey) else { return nil }

        var actors = [String]()
        for a in section.matches(#"(?is)<a\b([^>]*)>(.*?)</a>"#) {
            let href = a[1].attr("href")
            guard href.has(#"(?i)/actress(?:es)?/[^/?#]+"#) else { continue }
            let name = a[2].htmlText
            if !name.isEmpty && name.count <= 80 && !actors.contains(name) { actors.append(name) }
        }
        if actors.isEmpty {
            for field in ["actor", "actors"] {
                let entries = video[field] as? [Any] ?? [video[field] as Any]
                for entry in entries {
                    let name = ((entry as? Map)?["name"] as? String ?? entry as? String ?? "").htmlText
                    if !name.isEmpty && name.count <= 80 && !actors.contains(name) { actors.append(name) }
                }
            }
        }
        let release = text.first(#"(?i)(?:发行日期|發行日期|发行日|發行日|配信開始日|発売日|配信日|Release\s*Date)\s*[:：]?\s*(\d{4}[-/年]\d{1,2}[-/月]\d{1,2})"#)
        let date = release.isEmpty ? (video["datePublished"] as? String ?? "").dateValue : release.dateValue
        return Hit(site: MissAV.name, code: key.isEmpty ? code : key, studio: matchedStudio, title: title, link: link,
                   actor: actors.prefix(15).joined(separator: "、"), date: date,
                   images: MissAV.artwork(html, video, link, code))
    }

    func missLookup(_ token: Token, _ load: (String,Bool,Token) throws -> Data) throws -> [Hit] {
        func get(_ url: String) throws -> String {
            try token.test()
            let doc = try load(url, false, token).string
            if MissAV.challenge(doc) { throw Failure(MissAV.blocked) }
            return doc
        }
        var previous = Set<String>()
        if !key.isEmpty && !(key.contains("_") && studio.isEmpty) {
            for code in lookupCodes {
                let url = MissAV.base + MissAV.slug(code, studio)
                previous.insert(url)
                do {
                    let doc = try get(url)
                    if let hit = try missDetail(doc, url: url) { return [hit] }
                } catch let e as Failure where e.text == "未收录" {}
            }
        }
        let page = try get(missSearch)
        var hits = [Hit]()
        for tag in page.matches(#"(?is)<a\b([^>]*)>(.*?)</a>"#) {
            guard let link = MissAV.cleanLink(tag[1].attr("href").joinedTo(missSearch)),
                  let url = URL(string: link), !previous.contains(link) else { continue }
            let code = MissAV.key(url.lastPathComponent)
            guard !code.isEmpty && (key.isEmpty || matchesSearchCode(code, key)) else { continue }
            if key.isEmpty && !(tag[2].htmlText + tag[1].attr("title")).titleKey.contains(query.titleKey) { continue }
            previous.insert(link)
            do {
                if let hit = try missDetail(get(link), url: link), matchesSearchCode(hit.code, code) { hits.append(hit) }
            } catch let e as Failure where e.text == "未收录" {}
            if hits.count >= 4 || previous.count >= 6 { break }
        }
        return hits
    }
}
