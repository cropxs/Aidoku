//
//  GitHubSyncTokenSheet.swift
//  Aidoku
//
//  Sheet for configuring, viewing, copying, and disconnecting the GitHub PAT used for Gist sync.
//

import SwiftUI

struct GitHubSyncTokenSheet: View {
    @ObservedObject private var sync = GitHubSyncManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var tokenInput = ""
    @State private var checking = false
    @State private var errorText: String?
    @State private var showBoundToken = false
    @State private var copied = false
    @State private var confirmDisconnect = false

    private func maskedToken(_ token: String) -> String {
        guard token.count > 12 else { return String(repeating: "•", count: token.count) }
        return "\(token.prefix(8))••••••••\(token.suffix(4))"
    }

    var body: some View {
        PlatformNavigationStack {
            List {
                if let bound = sync.currentToken, !bound.isEmpty {
                    Section {
                        HStack {
                            Text("已绑定账号")
                            Spacer()
                            Text("@\(sync.username)")
                                .foregroundStyle(.secondary)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("当前 Token")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    showBoundToken.toggle()
                                } label: {
                                    Label(
                                        showBoundToken ? "隐藏" : "显示",
                                        systemImage: showBoundToken ? "eye.slash" : "eye"
                                    )
                                    .font(.caption)
                                }
                                .buttonStyle(.borderless)

                                Button {
                                    UIPasteboard.general.string = bound
                                    copied = true
                                } label: {
                                    Text(copied ? "已复制" : "复制")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                            }

                            Text(showBoundToken ? bound : maskedToken(bound))
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section {
                    HStack(spacing: 8) {
                        SecureField("粘贴 ghp_ 或 github_pat_ 开头的 Token", text: $tokenInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.callout, design: .monospaced))

                        if let pasted = UIPasteboard.general.string, !pasted.isEmpty, tokenInput.isEmpty {
                            Button("粘贴") {
                                tokenInput = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    Button {
                        connectToken()
                    } label: {
                        HStack {
                            Spacer()
                            if checking {
                                ProgressView()
                            } else {
                                Text(sync.hasToken ? "验证并更换 Token" : "验证并开启同步")
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .disabled(checking || tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("绑定或更换 Token")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let errorText {
                            Text(errorText)
                                .foregroundStyle(.red)
                        }
                        Text(
                            """
                            获取步骤（仅需 1 分钟）：
                            1. 打开 GitHub → Settings → Developer settings → Personal access tokens
                            2. 生成 Token 时仅勾选 gist（Gists 读写）权限
                            3. 在两台 iPhone 分别粘贴同一个账号的 Token 即可自动双向同步
                            """
                        )
                    }
                }

                if sync.hasToken {
                    Section {
                        Button(role: .destructive) {
                            confirmDisconnect = true
                        } label: {
                            HStack {
                                Spacer()
                                Text("解除 GitHub Token 绑定")
                                Spacer()
                            }
                        }
                    }
                }
            }
            .navigationTitle("GitHub 云同步")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton {
                        dismiss()
                    }
                }
            }
            .alert("解除绑定？", isPresented: $confirmDisconnect) {
                Button(NSLocalizedString("CANCEL"), role: .cancel) {}
                Button("解除绑定", role: .destructive) {
                    sync.disconnect()
                    dismiss()
                }
            } message: {
                Text("仅移除本机保存的 Token 与同步状态，不会删除本地书架数据或云端 Gist。")
            }
        }
    }

    private func connectToken() {
        checking = true
        errorText = nil
        Task {
            do {
                _ = try await sync.connect(token: tokenInput)
                checking = false
                dismiss()
            } catch {
                errorText = error.localizedDescription
                checking = false
            }
        }
    }
}
