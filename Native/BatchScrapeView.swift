import SwiftUI

struct BatchScrapeView: View {
    @ObservedObject var vm: Review

    var body: some View {
        let available = Set(vm.batchRows.filter { $0.proposal != nil }.map(\.id))
        let selected = available.subtracting(vm.excluded)
        let waiting = vm.batchRows.filter { $0.query != nil && !$0.finished }.count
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
                    )).toggleStyle(.checkbox).disabled(available.isEmpty || vm.busy)
                    Spacer()
                    Text("可应用 \(available.count) 部").foregroundStyle(accent)
                    Text("待核对 \(vm.ids.count - available.count - waiting - vm.done.count) 部")
                    Text("已应用 \(vm.done.count) 部")
                }.font(.callout).monospacedDigit().padding(.horizontal, 12).frame(height: 36)
                    .background(Color.secondary.opacity(0.075))
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(vm.batchRows) { item in
                            BatchLine(item: item, vm: vm)
                            Divider().padding(.leading, 42)
                        }
                    }
                }
            }.background(tile, in: RoundedRectangle(cornerRadius: 10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.16)))
            HStack {
                Text(vm.progress.isEmpty ? "不上传影片或本机图片。可点「核对」查看每个站点的结果。" : vm.progress)
                    .foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                Spacer()
                Button("应用到预览（\(selected.count)）") { vm.applyBatch() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(vm.busy || vm.clearing || selected.isEmpty)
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
                    Text(item.status).foregroundStyle(applied ? Color(nsColor: .systemTeal) :
                        item.query == nil || item.finished ? .orange : .secondary)
                }
            }.lineLimit(2).frame(width: 230, alignment: .trailing)
                .help(([item.status] + (vm.messages[item.id] ?? [])).joined(separator: "\n"))
            Button("核对") { vm.inspect(item) }.disabled(vm.busy || vm.clearing || applied)
        }.padding(.horizontal, 12).padding(.vertical, 9)
    }
}
