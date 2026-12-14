import SwiftUI

struct PanelLayout {
    let area: CGRect
    let centerX: CGFloat

    init(visible: CGRect, menuBottom: CGFloat, centerX: CGFloat) {
        let top = min(visible.maxY, menuBottom) - 6
        area = CGRect(x: visible.minX + 6, y: visible.minY + 6,
                      width: max(1, visible.width - 12), height: max(1, top - visible.minY - 6))
        self.centerX = centerX
    }

    func frame(height: CGFloat) -> CGRect {
        let w = min(368, area.width), h = min(ceil(height), area.height)
        let left = min(max(round(centerX - w / 2), area.minX), area.maxX - w)
        return CGRect(x: left, y: area.maxY - h, width: w, height: h)
    }
}

struct DisplayPanel: View {
    @ObservedObject var store: DisplayStore
    var available = CGSize(width: 368, height: 800)

    private var listHeight: CGFloat {
        let reserved: CGFloat = store.pending != nil ? 205 : (store.busy || store.notice != nil ? 166 : 92)
        return min(store.busy ? 330 : 440, max(0, available.height - reserved))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Best Display").font(.system(size: 17, weight: .semibold, design: .rounded))
                Spacer()
                reload.help("重新检测显示器").disabled(store.busy)
                Button(action: store.closePanel) {
                    Label("收起", systemImage: "xmark").labelStyle(.iconOnly)
                        .frame(width: 29, height: 29).contentShape(Circle())
                }.buttonStyle(.plain).controlSurface().help("收起面板")
            }.padding(.horizontal, 18).padding(.top, 13)
            if let pending = store.pending {
                VStack(alignment: .leading, spacing: 8) {
                    if available.height >= 200 {
                        Text(pending.message).font(.callout).lineLimit(2)
                    }
                    HStack {
                        TimelineView(.periodic(from: .now, by: 1)) { time in
                            let seconds = max(0, Int(ceil(pending.deadline.timeIntervalSince(time.date))))
                            Text(available.width < 310 ? "\(seconds) 秒" : "\(seconds) 秒后自动还原")
                                .lineLimit(1).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("还原") { store.respond(keep: false) }.keyboardShortcut(.cancelAction)
                        Button("保留") { store.respond(keep: true) }
                            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    }
                }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 15))
                    .padding(.horizontal, 16).padding(.top, 10)
            } else if store.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在更新显示设置…").foregroundStyle(.secondary)
                }.padding(.top, 12)
            } else if let notice = store.notice {
                HStack {
                    Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("知道了") { store.notice = nil }.buttonStyle(.borderless)
                }.padding(.horizontal, 18).padding(.top, 12)
            }
            if let error = store.error {
                Text(error).padding()
            } else if store.monitors.isEmpty {
                Text("未检测到显示器").padding()
            } else if listHeight > 0 {
                ViewThatFits(in: .vertical) {
                    rows.fixedSize(horizontal: false, vertical: true)
                    ScrollView { rows }.frame(height: listHeight)
                }.frame(maxHeight: listHeight).disabled(store.busy)
            }
            Divider()
            HStack {
                Label("退出后恢复原设置", systemImage: "arrow.uturn.backward.circle")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless).keyboardShortcut("q")
            }.padding(.horizontal, 19).padding(.vertical, 12)
        }
        .frame(width: min(368, available.width))
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var reload: some View {
        let button = Button(action: store.reload) {
            Label("重新检测", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                .foregroundStyle(Color(nsColor: .labelColor))
                .frame(width: 29, height: 29).contentShape(Circle())
        }
        if #available(macOS 26, *) {
            button.buttonStyle(.plain).controlSurface()
        } else {
            button.buttonStyle(.borderless)
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(store.monitors) { monitor in
                if monitor.id != store.monitors.first?.id { Divider().padding(.horizontal, 16) }
                MonitorRow(monitor: monitor, duplicate: store.monitors.filter {
                    $0.device.name == monitor.device.name
                }.count > 1) { store.request($0, for: monitor) }
            }
        }
    }
}

private struct MonitorRow: View {
    let monitor: Monitor
    let duplicate: Bool
    let action: (Change) -> Void
    private var blocked: Bool {
        Bridge.toggle == nil || monitor.mirrored || (monitor.enabled && !monitor.canDisable)
    }
    private var note: String? {
        if monitor.mirrored { return "镜像显示中，请先在系统设置中停止镜像。" }
        if Bridge.toggle == nil { return "此系统不支持单屏开关。" }
        if !monitor.enabled {
            return monitor.device.builtin ? "开盖时，拔掉最后一台外屏会自动恢复内屏" : "未启用 · 请确保显示器已连接"
        }
        if !monitor.canDisable { return "保留最后一块可用屏幕" }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                DisplayGlyph(laptop: monitor.device.builtin, enabled: monitor.enabled)
                VStack(alignment: .leading, spacing: 3) {
                    Text(monitor.device.name + (duplicate ? " #\(monitor.id)" : ""))
                        .font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Toggle("启用\(monitor.device.name)", isOn: Binding(
                    get: { monitor.enabled }, set: { action(.enabled($0)) }
                )).toggleStyle(.switch).labelsHidden().disabled(blocked)
                    .help(monitor.enabled ? "关闭此显示器" : "启用此显示器")
            }
            if let catalog = monitor.catalog, let current = catalog.current, !monitor.mirrored {
                if #available(macOS 26, *) {
                    GlassEffectContainer(spacing: 5) { controls(catalog, current) }
                } else {
                    controls(catalog, current)
                }
            }
            if let note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 18).padding(.vertical, 16)
    }

    private var subtitle: String {
        guard monitor.enabled else { return "已关闭" }
        let role = monitor.isMain ? "主显示器" : "扩展显示器"
        let count = monitor.catalog?.sizes(hidpi: true).count ?? 0
        return count > 0 ? "\(role) · \(count) 种 HiDPI 分辨率" : role
    }

    private func controls(_ catalog: Catalog, _ current: Choice) -> some View {
        HStack(spacing: 10) {
            Menu {
                resolutionSection(catalog, current, true)
                resolutionSection(catalog, current, false)
            } label: {
                menuLabel(current.size.title, hiDPI: current.size.hidpi)
            }
            .accessibilityLabel("分辨率 \(current.size.title)")
            .help("分辨率 · 渲染像素 \(current.size.buffer)")
            .controlSurface()
            Menu {
                rates(catalog.choices(current.size), current, catalog)
            } label: {
                menuLabel(current.rate, hiDPI: false)
            }
            .accessibilityLabel("刷新率 \(current.rate)").help("刷新率")
            .frame(width: 119).controlSurface()
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    }

    private func menuLabel(_ title: String, hiDPI: Bool) -> some View {
        HStack(spacing: 7) {
            Text(title).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            if hiDPI {
                Text("HiDPI").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(nsColor: .secondaryLabelColor))
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
        }.foregroundStyle(Color(nsColor: .labelColor)).padding(.horizontal, 13).frame(height: 34).contentShape(Capsule())
    }

    @ViewBuilder
    private func resolutionSection(_ catalog: Catalog, _ current: Choice, _ hidpi: Bool) -> some View {
        let sizes = catalog.sizes(hidpi: hidpi)
        if !sizes.isEmpty {
            Section(hidpi ? "HiDPI" : "标准分辨率") {
                ForEach(sizes, id: \.self) { size in
                    let choices = catalog.choices(size)
                    let prefix = current.size == size ? "✓  " : ""
                    if choices.count > 1 {
                        Menu(prefix + size.title) { rates(choices, current, catalog) }
                    } else if let choice = choices.first {
                        Button(prefix + size.title + "   ·   " + choice.rate + (catalog.extended(choice) ? "（扩展）" : "")) {
                            action(.mode(choice))
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rates(_ choices: [Choice], _ current: Choice, _ catalog: Catalog) -> some View {
        ForEach(choices, id: \.self) { choice in
            Button((choice == current ? "✓  " : "") + choice.rate + (catalog.extended(choice) ? "（扩展）" : "")) {
                action(.mode(choice))
            }
        }
    }
}

private struct ControlSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) var reduced
    func body(content: Content) -> some View {
        if reduced {
            content.background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                .overlay(Capsule().strokeBorder(.secondary.opacity(0.4)))
        } else if #available(macOS 26, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}

private extension View {
    func controlSurface() -> some View { modifier(ControlSurface()) }
}
