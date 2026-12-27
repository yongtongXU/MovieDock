import Darwin
import Foundation

func locked<T>(_ root: URL, _ task: () throws -> T) throws -> T {
    let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    try check(fd >= 0, "无法锁定本机根目录")
    defer { close(fd) }
    try check(flock(fd, LOCK_EX | LOCK_NB) == 0, "另一个任务正在整理这个目录")
    return try task()
}
func writeNew(_ data: Data, _ url: URL) throws {
    try data.write(to: url, options: .withoutOverwriting)
    let h = try FileHandle(forWritingTo: url)
    defer { try? h.close() }
    try h.synchronize()
}
extension Film {
    func verify(_ root: URL, allowRepair: Bool = false) throws {
        let folder = shelf == .todo ? root.file("ToDo") : complete(root)
        try check(file.safe && file.path.hasPrefix(folder.path + "/"), "文件路径已更改")
        try check(try file.stamp() == stamp, "视频已变更，请重新扫描")
        try check(fault.isEmpty || (allowRepair && repair), fault)
        if ready {
            try check(file.parent != folder && file.parent.lastPathComponent.nfc == file.stem, "文件夹结构不符合要求")
            try check(file.nfo.safe && (try file.nfo.bytes(3_000_000).digest) == nfoHash, "NFO 已变更")
            let actual = Set(try file.parent.files().map { $0.lastPathComponent.nfc })
            try check(
                actual
                    == Set(oldPictures.keys).union([
                        file.lastPathComponent.nfc, file.nfo.lastPathComponent.nfc,
                    ]), "文件清单有变化，请重新扫描")
            for (name, hash) in oldPictures {
                let f = file.parent.file(name)
                try check(f.safe && (try f.bytes().digest) == hash, "旧配图已变更")
            }
            if !allowRepair {
                try check(oldPictures.count == 3 && Set(oldPictures.values) == [picture?.hash ?? ""], "配图不完整")
            }
        } else {
            guard let pic = picture else { throw Failure("缺少配图") }
            try check(pic.url.safe && (try pic.url.bytes().digest) == pic.hash, "配图已变更")
        }
    }
    func package() throws -> [URL] {
        let doc = try parseXML(file.nfo.bytes(3_000_000))
        let names = refs(doc.rootElement()!).map { $0.stringValue?.nfc ?? "" }
        try check(
            names.count == 3 && Set(names) == Set(oldPictures.keys) && names.allSatisfy { !$0.contains("/") },
            "NFO 图片清单不符")
        return [file, file.nfo] + names.map { file.parent.file($0) }
    }
    func organized(_ root: URL) throws -> Film {
        try check(problem.isEmpty, problem)
        try verify(root)
        if shelf == .done { return self }
        let dest = destination(root)
        try check(
            !dest.exists && dest.parent.parent.path == complete(root).path && dest.parent.safe,
            "目标文件夹已存在或路径异常")
        try dest.parent.folder()
        try check(dest.parent.safe, "目标目录异常")
        guard let pic = picture else { throw Failure("缺少配图") }
        var r = self
        r.shelf = .done
        r.ready = true
        r.dirty = false
        if ready {
            _ = try package()
            try check(try fm.contentsOfDirectory(atPath: file.parent.path).count == 5, "原成套文件夹还有其他项目，请先核对")
            try file.parent.moveNew(to: dest)
            r.file = dest.file(file.lastPathComponent)
            r.picture = try Picture(dest.file(pic.url.lastPathComponent))
            r.stamp = try r.file.stamp()
            r.readAddedDate()
            return r
        }
        let stage = dest.parent.file(".moviedock-" + UUID().uuidString)
        try stage.folder()
        let name = base + "." + file.pathExtension
        let video = stage.file(name)
        let nf = stage.file(base + ".nfo")
        let poster = stage.file(base + "-poster." + pic.ext)
        let moveArt = pic.url.path.hasPrefix(root.file("ToDo").path + "/")
        var movedArt = false
        var movedVideo = false
        do {
            let xml = Data(try nfoText().utf8)
            let data = try pic.url.bytes()
            try writeNew(xml, nf)
            for role in roles {
                let img = stage.file(base + "-" + role + "." + pic.ext)
                if moveArt && role == "poster" {
                    try pic.url.moveNew(to: poster)
                    movedArt = true
                } else {
                    try writeNew(data, img)
                }
                try check(try img.bytes().digest == pic.hash, "配图校验失败")
                r.oldPictures[img.lastPathComponent.nfc] = pic.hash
            }
            try check(try nf.bytes() == xml, "NFO 校验失败")
            try file.moveNew(to: video)
            movedVideo = true
            r.stamp = try video.stamp()
            try check(r.stamp.prefix(4) == stamp.prefix(4), "视频发生变化")
            r.file = dest.file(name)
            r.nfoHash = xml.digest
            r.picture = pic.at(dest.file(poster.lastPathComponent))
            try stage.moveNew(to: dest)
            r.readAddedDate()
            return r
        } catch {
            do {
                if movedVideo { try video.moveNew(to: file) }
                if movedArt { try poster.moveNew(to: pic.url) }
            } catch { throw Failure("请核对保留的临时目录 " + stage.path) }
            try? fm.removeItem(at: stage)
            throw error
        }
    }

    func replaceCover(_ art: Picture, root: URL) throws -> Film {
        try updatePackage(root: root, cover: art)
    }

    // Work on the existing XML so IDs, artwork references and unrelated tags survive manual edits.
    private func updateMetadata(_ movie: XMLElement, to next: Film) {
        func set(_ key: String, _ value: String) {
            let elements = movie.elements(forName: key)
            if value.isEmpty { elements.forEach { $0.detach() } }
            else if elements.isEmpty { movie.addChild(XMLElement(name: key, stringValue: value)) }
            else { elements.forEach { $0.stringValue = value } }
        }
        if title != next.title {
            let prefix = ["id", "num"].compactMap { movie.elements(forName: $0).first?.stringValue?.trim.nonEmpty }
                .first ?? code
            set("title", prefix + " " + next.title)
            set("originaltitle", next.title)
            set("sorttitle", prefix + " " + next.title)
        }
        if date != next.date {
            set("premiered", next.date)
            set("releasedate", next.date)
            set("year", String(next.date.prefix(4)))
        }
        if actor != next.actor {
            var previous = movie.elements(forName: "actor")
            previous.forEach { $0.detach() }
            for (i, name) in next.labels.enumerated() {
                let entry: XMLElement
                if let j = previous.firstIndex(where: { $0.elements(forName: "name").first?.stringValue == name }) {
                    entry = previous.remove(at: j)
                } else {
                    entry = XMLElement(name: "actor")
                    entry.addChild(XMLElement(name: "name", stringValue: name))
                }
                if let order = entry.elements(forName: "order").first { order.stringValue = String(i) }
                else { entry.addChild(XMLElement(name: "order", stringValue: String(i))) }
                movie.addChild(entry)
            }
        }
    }

    func updatePackage(root: URL, cover: Picture?, metadata: Film? = nil) throws -> Film {
        try locked(root) {
            try check(ready && canChange, "当前影片无法修改")
            try verify(root, allowRepair: true)
            let art = !repair && picture?.hash == cover?.hash ? nil : cover
            let data = try art?.url.bytes()
            try check(data?.digest == art?.hash, "新图已变化")
            let raw = try file.nfo.bytes(3_000_000)
            let xml = try parseXML(raw)
            let m = xml.rootElement()!
            var r = self
            var updated = false
            if let metadata {
                try check(canEditNFO && metadata.id == id && metadata.code == code && metadata.studio == studio,
                          "成套影片不可更改番号或片商")
                r = manualPreview(metadata, root: root)
                try check(r.problem.isEmpty, r.problem)
                updated = metadataDiffers(from: r)
                if updated { updateMetadata(m, to: r) }
            }
            if !updated && art == nil { return self }
            var names = art == nil ? oldPictures : [:]
            if let art {
                for role in roles {
                    let stem = file.stem + "-" + role
                    let name = stem + "." + art.ext
                    names[name] = art.hash
                    if let node = refs(m).first(where: {
                        (($0.stringValue ?? "") as NSString).deletingPathExtension.nfc == stem
                    }) {
                        if node.stringValue != name {
                            node.stringValue = name
                            updated = true
                        }
                    } else {
                        updated = true
                        let tag = XMLElement(name: "thumb", stringValue: name)
                        if role == "fanart" {
                            let parent = m.elements(forName: "fanart").first ?? XMLElement(name: "fanart")
                            if parent.parent == nil { m.addChild(parent) }
                            parent.addChild(tag)
                        } else {
                            tag.addAttribute(XMLNode.attribute(withName: "aspect", stringValue: role) as! XMLNode)
                            m.addChild(tag)
                        }
                    }
                }
            }
            let newXML = updated ? xml.xmlData(options: .nodePreserveAll) : raw
            let checked = try parseXML(newXML)
            try check(
                Set(refs(checked.rootElement()!).compactMap { $0.stringValue?.nfc }) == Set(names.keys),
                "新图引用不一致")
            let backup = home.file("配图备份").file(stampTime() + "-" + String(file.stem.prefix(32)))
            try backup.folder()
            let folder = file.parent
            let old = art == nil ? [] : oldPictures.keys.map { folder.file($0) }
            for f in old + [file.nfo] {
                let b = backup.file(f.lastPathComponent)
                let bytes = try f.bytes()
                try writeNew(bytes, b)
                try check(try b.bytes() == bytes, "无法验证配图备份")
            }
            let stage = folder.file(".moviedock-art-" + UUID().uuidString)
            let saved = stage.file("old")
            try saved.folder()
            var moved = [URL]()
            var placed = [URL]()
            do {
                let images = art == nil ? [] : names.keys.map { folder.file($0) }
                if let data {
                    for dest in images { try writeNew(data, stage.file(dest.lastPathComponent)) }
                }
                let nf = updated ? [file.nfo] : []
                if updated { try writeNew(newXML, stage.file(file.nfo.lastPathComponent)) }
                try verify(root, allowRepair: true)
                for f in old + nf {
                    try f.moveNew(to: saved.file(f.lastPathComponent))
                    moved.append(f)
                }
                for f in images + nf {
                    try stage.file(f.lastPathComponent).moveNew(to: f)
                    placed.append(f)
                }
                if let art {
                    r.oldPictures = names
                    r.picture = art.at(folder.file(file.stem + "-poster." + art.ext))
                }
                r.nfoHash = newXML.digest
                r.fault = ""
                r.repair = false
                if !attention || status.isEmpty {
                    r.status = ""
                    r.reason = metadata == nil ? "本机配图已更换，原图已备份" : "本机资料已更新，原件已备份"
                    r.existing = ""
                }
                r.assess(root)
                try r.verify(root)
                _ = try r.package()
                try? fm.removeItem(at: stage)
                return r
            } catch {
                do {
                    for f in placed.reversed() { try f.moveNew(to: stage.file(f.lastPathComponent)) }
                    for f in moved.reversed() { try saved.file(f.lastPathComponent).moveNew(to: f) }
                } catch { throw Failure("恢复不完整，备份位于 " + backup.path) }
                try? fm.removeItem(at: stage)
                throw error
            }
        }
    }
}
