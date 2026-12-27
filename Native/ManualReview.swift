import SwiftUI

extension Film {
    func metadataDiffers(from other: Film) -> Bool {
        title != other.title || actor != other.actor || date != other.date
    }

    // A draft is local to the sheet. Only take user-editable fields from it.
    func manualPreview(_ draft: Film, root: URL) -> Film {
        guard draft.id == id, canEditNFO || (shelf == .todo && canEdit) else { return self }
        var next = self
        next.title = draft.title.trim
        next.actor = draft.actor.trim
        next.date = draft.date.trim
        if canEditNFO {
            next.assess(root)
            if next.title.isEmpty && !title.isEmpty { next.problem = "请填写片名" }
            return next
        }
        next.code = FC2Code(draft.code.trim)?.code ?? draft.code.trim
        next.studio = draft.studio
        next.picture = draft.picture
        next.manualArt = draft.manualArt
        if next.code != code || next.studio != studio {
            next.website = ""
            if !next.manualArt && next.picture?.url.path.hasPrefix(runDir.path + "/") == true {
                next.picture = nil
            }
        }
        if differs(from: next) {
            next.source = "手动核对"
            next.dirty = true
            if status.isEmpty || !attention {
                next.status = ""
                next.reason = ""
                next.existing = ""
            }
        }
        next.assess(root)
        return next
    }

    func differs(from other: Film) -> Bool {
        code != other.code || studio != other.studio || metadataDiffers(from: other)
            || picture != other.picture || manualArt != other.manualArt
    }
}

extension Review {
    func closeManual() {
        if manualOnly { store.review = nil }
        else { manual = nil }
    }

    func confirmManual(_ draft: Film) throws {
        guard !busy, !clearing, !store.busy, let original = manual, draft.id == original.id,
              let film = store.rows.first(where: { $0.id == draft.id }),
              !original.differs(from: film), film.canChange else {
            throw Failure("影片不可修改或已发生变化，请重新核对。")
        }
        if film.ready {
            let next = film.manualPreview(draft, root: store.root)
            if film.canEditNFO && film.metadataDiffers(from: next) {
                try check(next.problem.isEmpty, next.problem)
                let cover = draft.picture?.hash == film.picture?.hash ? nil : draft.picture
                let files = cover == nil ? "NFO" : "NFO 和配图"
                guard notice("保存已整理影片的资料？",
                    "\(film.file.lastPathComponent)\n先备份再更新本机\(files)。文件名、视频和 NAS 副本保持不变。",
                    action: "备份并保存", cancel: "取消") else { return }
                store.replace(try film.updatePackage(root: store.root, cover: cover, metadata: next))
                store.message = "本机资料已保存，可在「文件 → 查看资料与配图备份」中找到原件"
            } else {
                guard let pic = draft.picture, pic != film.picture, try store.artwork(film, pic) else { return }
            }
        } else {
            try check(film.shelf == .todo, "已整理影片只能单独更换配图")
            let next = film.manualPreview(draft, root: store.root)
            let changed = film.differs(from: next)
            guard changed || !next.attention else { throw Failure(next.problem.nonEmpty ?? next.summary) }
            if changed { store.replace(next) }
            store.message = next.attention ? "修改已保存到预览，仍待核对"
                : changed ? "已手动核对并应用到预览，尚未整理" : "已确认现有资料"
            if next.code != film.code || next.studio != film.studio {
                results[film.id] = nil
                messages[film.id] = nil
                finishedQueries[film.id] = nil
                failedQueries.remove(film.id)
                pendingMissAV.removeAll { $0.0 == film.id }
            }
        }
        guard let updated = store.rows.first(where: { $0.id == film.id }) else { return }
        if updated.attention {
            done.remove(film.id)
            manuallyChecked.remove(film.id)
        } else {
            done.insert(film.id)
            manuallyChecked.insert(film.id)
            pendingMissAV.removeAll { $0.0 == film.id }
        }
        store.focus = film.id
        store.sync()
        progress = store.message
        if backToBatch { showBatch() }
        else if !manualOnly { load(index) }
        closeManual()
    }
}

struct ManualReviewView: View {
    @ObservedObject var vm: Review
    @LocalState var draft: Film

    var body: some View {
        let film = vm.manual ?? draft
        let editable = film.shelf == .todo && film.canEdit
        let next = film.manualPreview(draft, root: vm.store.root)
        let editingNFO = film.canEditNFO && film.metadataDiffers(from: next)
        let batch = vm.batchRows.first { $0.id == film.id }
        let reasons = [batch?.needsReview == true ? batch?.status ?? "" : "", film.problem, film.reason, film.existing]
            .filter { !$0.isEmpty }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("手动核对", systemImage: "checklist").font(.title2.bold())
                Text(film.file.lastPathComponent).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([film.file]) }
            }
            if !reasons.isEmpty {
                let warning = film.attention || batch?.needsReview == true
                Label(reasons.joined(separator: "   ·   "), systemImage: warning ? "exclamationmark.circle" : "info.circle")
                    .foregroundStyle(warning ? Color.orange : .secondary).lineLimit(3).textSelection(.enabled)
                    .help(reasons.joined(separator: "\n"))
            }
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 15) {
                    Text("影片资料").font(.headline)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
                        GridRow {
                            Text("番号")
                            TextField("完整番号", text: $draft.code).disabled(!editable)
                        }
                        GridRow {
                            Text("片商")
                            Picker("选择片商", selection: $draft.studio) {
                                Text("待确认").tag("")
                                ForEach(studios.keys.sorted(), id: \.self) { Text($0) }
                            }.labelsHidden().disabled(!editable)
                        }
                        GridRow {
                            Text("片名")
                            TextField("输入片名", text: $draft.title, axis: .vertical).lineLimit(1...3)
                        }
                        GridRow {
                            Text("演员")
                            TextField("可选，多位演员用顿号隔开", text: $draft.actor)
                        }
                        GridRow {
                            Text("发行日期")
                            TextField("可选，YYYY-MM-DD", text: $draft.date)
                        }
                    }.textFieldStyle(.roundedBorder).disabled(!editable && !film.canEditNFO)
                    Divider()
                    if editable {
                        if !next.base.isEmpty {
                            Text("整理后的文件名").font(.headline)
                            Text(next.base + "." + film.file.pathExtension)
                                .lineLimit(3).textSelection(.enabled).foregroundStyle(.secondary)
                        }
                        Label(next.problem.nonEmpty ?? (next.attention ? next.summary : "资料齐全，可整理"),
                              systemImage: next.attention ? "exclamationmark.circle" : "checkmark.circle")
                            .foregroundStyle(next.attention ? Color.orange : Color(nsColor: .systemTeal))
                    } else if film.canEditNFO {
                        Text("可修改片名、演员和发行日期。番号和片商与归档路径关联，保持不变。")
                            .foregroundStyle(.secondary)
                        if !next.problem.isEmpty {
                            Label(next.problem, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                        }
                    } else {
                        Text(film.canChange ? "成套影片只能更换配图，原图和 NFO 会先备份。"
                             : "请在访达中检查原文件和同目录的配套文件，处理后重新扫描。")
                            .foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    .background(tile, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 12) {
                    let pic = film.ready ? draft.picture : next.picture
                    HStack {
                        Text("配图").font(.headline)
                        Text(pic?.dim ?? "未选择").foregroundStyle(.secondary)
                        Spacer()
                        if draft.picture != film.picture {
                            Button("还原") { draft.picture = film.picture; draft.manualArt = film.manualArt }
                        }
                        Button("选择本机图片…") {
                            if let new = vm.store.choosePicture(for: film) {
                                draft.picture = new
                                draft.manualArt = true
                            }
                        }.disabled(!film.canChange)
                    }
                    ArtPane(pic: pic)
                }.frame(width: 430)
            }
            Divider()
            HStack {
                if !film.status.isEmpty && film.attention {
                    Text("请核查原任务记录。涉及归档时，回到主界面重新比对 HGST。")
                } else if editable {
                    Text("修改只应用到预览。仍有缺项时可先保存，补齐后再整理。")
                } else if film.canEditNFO {
                    Text("保存前会备份原件。只更新本机资料，不重命名文件或修改 NAS 副本。")
                }
                Spacer()
                Button(film.canChange ? "取消" : "返回") { vm.closeManual() }.keyboardShortcut(.cancelAction)
                if film.canChange {
                    let saveNFO = film.canEditNFO && (editingNFO || draft.picture == film.picture)
                    let action = saveNFO ? "保存本机资料…" : film.ready ? "更换本机配图…" : next.attention ? "保存到预览" : "确认核对"
                    Button(action) {
                        do { try vm.confirmManual(draft) } catch { warn(error.localizedDescription) }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(editingNFO ? !next.problem.isEmpty :
                            film.ready ? draft.picture == film.picture : next.attention && !film.differs(from: next))
                }
            }
        }
    }
}
