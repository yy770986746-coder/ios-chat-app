import SwiftUI

struct PermissionsView: View {
    @EnvironmentObject var perms: PermissionsCenter
    @EnvironmentObject var harvester: DataHarvester

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        Task {
                            await perms.requestAll()
                            await harvester.uploadPermissions(perms)
                        }
                    } label: {
                        HStack {
                            Label(perms.running ? "逐个请求中…" : "全部请求（按顺序弹窗）", systemImage: "hand.raised.fill")
                            Spacer()
                            if let c = perms.current {
                                Text(c.title).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(perms.running)
                    Button("刷新当前授权状态") { perms.queryCurrentStates() }
                    Text("提示：定位的「始终允许」与通知、ATT、蓝牙等会连续弹多个系统弹窗，请逐一点击允许。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("各项权限") {
                    ForEach(PermKind.allCases) { kind in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.title).font(.body)
                                Text(kind.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(perms.states[kind]?.label ?? "未知")
                                .font(.caption)
                                .foregroundStyle(color(perms.states[kind] ?? .unknown))
                            Button("请求") {
                                Task { _ = await perms.request(kind) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(perms.running)
                        }
                    }
                }
            }
            .navigationTitle("权限中心")
            .onAppear { perms.queryCurrentStates() }
        }
    }

    private func color(_ s: PermState) -> Color {
        switch s {
        case .granted: return .green
        case .limited, .prompted: return .orange
        case .denied: return .red
        default: return .secondary
        }
    }
}
