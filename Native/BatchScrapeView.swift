import SwiftUI

struct BatchScrapeView: View {
    @ObservedObject var vm: Review

    var body: some View {
        let available = Set(vm.batchRows.filter { $0.proposal != nil }.map(\.id))
        let selected = available.subtracting(vm.excluded)
        let waiting = vm.batchRows.filter { $0.query != nil && !$0.finished }.count
        let pending = vm.batchRows.filter(\.needsReview)
        let retry = vm.batchRows.contains(where: \.retryable)
        let missAV = vm.site == allSites || vm.site == MissAV.name
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("批量刮削", systemImage: "rectangle.stack.badge.plus").font(.title2.bold())
                Text("ToDo   ·   \(vm.ids.count) 部").foregroundStyle(.secondary)
                Spacer()
                Button("完成") {
                    vm.stop()
                    vm.store.review = nil
                }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 10) {
                Picker("网站", selection: $vm.site) { ForEach(sites, id: \.self) { Text($0) } }
                    .frame(width: 220).onChange(of: vm.site) { _, site in
                        vm.store.site = site
                        vm.store.remember()
                        vm.progress = ""
                        vm.rebuildBatch()
                    }.disabled(vm.busy || vm.clearing)
                if missAV {
                    Button("MissAV 登录") { vm.browser = MissAVBrowser(nil) { _ in } }
                        .disabled(vm.busy || vm.clearing)
                    Button("清除登录状态") { vm.clearMissAV() }.disabled(vm.busy || vm.clearing)
                }
                Spacer()
                if vm.busy {
                    ProgressView().controlSize(.small)
                    Button("停止刮削") { vm.stop() }
                } else {
                    if missAV && !vm.pendingMissAV.isEmpty {
                        Button("验证并继续（\(vm.pendingMissAV.count)）") { vm.verifyMissAV() }
                            .disabled(vm.clearing)
                    }
                    if waiting > 0 {
                        Button(vm.batchRows.contains(where: \.finished) ? "继续刮削（\(waiting)）" : "开始刮削（\(waiting)）") {
                            vm.searchBatch()
                        }.buttonStyle(.borderedProminent).disabled(vm.clearing)
                    } else if retry {
                        Button("重试未匹配项") { vm.searchBatch(retry: true) }.disabled(vm.clearing)
                    }
                }
            }
            Text("按番号查询所选网站，只补空缺，保留已有资料和配图。应用后可在主界面核对，确认整理时才写入文件。")
                .font(.callout).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Toggle("全选可应用项", isOn: Binding(
                        get: { !available.isEmpty && selected == available },
                        set: { all in
                            if all { vm.excluded.subtract(available) } else { vm.excluded.formUnion(available) }
                        }
                    )).toggleStyle(.checkbox).disabled(available.isEmpty || vm.busy || vm.pendingOnly)
                    Spacer()
                    Text("可应用 \(available.count) 部").foregroundStyle(accent)
                    Toggle("待核对 \(pending.count) 部", isOn: $vm.pendingOnly)
                        .toggleStyle(.button).help("只看待核对的影片，再点一次显示全部")
                    Text("已处理 \(vm.batchRows.filter { $0.applied && !$0.needsReview }.count) 部")
                }.font(.callout).monospacedDigit().padding(.horizontal, 12).frame(height: 36)
                    .background(Color.secondary.opacity(0.075))
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(vm.pendingOnly ? pending : vm.batchRows) { item in
                            BatchLine(item: item, vm: vm)
                            Divider().padding(.leading, 42)
                        }
                    }
                }.overlay {
                    if vm.pendingOnly && pending.isEmpty {
                        ContentUnavailableView("当前没有待核对的影片", systemImage: "checkmark.circle")
                    }
                }
            }.background(tile, in: RoundedRectangle(cornerRadius: 10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.16)))
            HStack {
                Text(vm.progress.isEmpty ? "点「手动核对」可直接填写资料，无需联网。" : vm.progress)
                    .foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                Spacer()
                if vm.pendingOnly {
                    Button("显示全部") { vm.pendingOnly = false }.controlSize(.large)
                } else {
                    Button("应用到预览（\(selected.count)）") { vm.applyBatch() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(vm.busy || vm.clearing || selected.isEmpty)
                }
            }
        }
    }
}

private struct BatchLine: View {
    let item: BatchRow
    @ObservedObject var vm: Review

    var body: some View {
        let film = item.proposal?.preview ?? item.film
        let applied = vm.done.contains(item.id)
        let active = vm.currentQuery == item.id
        HStack(spacing: 12) {
            Toggle("应用 \(film.file.lastPathComponent)", isOn: Binding(
                get: { item.proposal != nil && !vm.excluded.contains(item.id) },
                set: { use in
                    if use { vm.excluded.remove(item.id) } else { vm.excluded.insert(item.id) }
                }
            )).labelsHidden().toggleStyle(.checkbox).disabled(vm.busy || item.proposal == nil)
            ZStack {
                Color.secondary.opacity(0.08)
                if let pic = film.picture, let image = scaled(pic, 220) {
                    Image(nsImage: image).resizable().scaledToFit().onTapGesture { showPicture(pic) }
                        .help("点击查看完整配图")
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }.frame(width: 88, height: 56).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(film.code.nonEmpty ?? "待识别").fontWeight(.semibold).monospacedDigit()
                    Text(film.title.nonEmpty ?? film.file.lastPathComponent)
                }
                Text([film.studio, film.actor, film.date].filter { !$0.isEmpty }.joined(separator: "   ·   ")
                    .nonEmpty ?? film.file.lastPathComponent).foregroundStyle(.secondary).font(.callout)
            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).help(film.file.lastPathComponent)
            VStack(alignment: .trailing, spacing: 5) {
                if active {
                    Text("正在查询…").foregroundStyle(accent)
                } else if let match = item.proposal {
                    Text("补" + item.status).foregroundStyle(accent)
                    let art = match.cover?.site
                    Text(match.candidate.site + (art != nil && art != match.candidate.site ? "  ·  配图 \(art ?? "")" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(item.status).foregroundStyle(item.needsReview ? Color.orange :
                        applied ? Color(nsColor: .systemTeal) : .secondary)
                }
            }.lineLimit(2).frame(width: 230, alignment: .trailing)
                .help(([item.status] + (vm.messages[item.id] ?? [])).joined(separator: "\n"))
            Button("刮削匹配") { vm.inspect(item) }.disabled(vm.busy || vm.clearing || (applied && !item.needsReview))
            Button("手动核对") { vm.manual = item.film }.disabled(vm.busy || vm.clearing)
        }.padding(.horizontal, 12).padding(.vertical, 9)
    }
}
