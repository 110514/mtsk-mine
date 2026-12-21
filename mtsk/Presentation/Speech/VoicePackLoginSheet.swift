//
//  VoicePackLoginSheet.swift
//  mtsk
//
//  Dynamic Keychain-backed login/credential form for imported Legado HttpTTS voice packs.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct VoicePackLoginSheet: View {
    @Environment(\.dismiss) private var dismiss

    let profile: TTSProviderProfile
    @State private var fieldValues: [String: String] = [:]
    @State private var isExecuting = false
    @State private var feedbackMessage: String?
    @State private var isError = false

    private var rule: LegadoHTTPTTSRule? {
        profile.voicePackConfig?.httpRule
    }

    private var fields: [LegadoLoginUIField] {
        rule?.parseLoginUIFields() ?? []
    }

    private var webLoginURL: URL? {
        guard let raw = rule?.loginUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              !HTTPTTSProvider.looksLikeJavaScriptLogin(raw),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    var body: some View {
        NavigationView {
            Form {
                Section("语音包") {
                    HStack {
                        Text("名称")
                        Spacer()
                        Text(profile.name)
                            .foregroundStyle(.secondary)
                    }
                    if !profile.endpoint.isEmpty {
                        HStack {
                            Text("服务器")
                            Spacer()
                            Text(profile.endpoint)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(2)
                        }
                    }
                }

                if !fields.isEmpty {
                    Section {
                        ForEach(fields) { field in
                            if field.isButton {
                                Button(field.name) {
                                    runFieldAction(field)
                                }
                                .disabled(isExecuting)
                            } else if field.isSelect {
                                Picker(field.name, selection: selectionBinding(for: field)) {
                                    if let current = fieldValues[field.name],
                                       !current.isEmpty,
                                       !field.chars.contains(current) {
                                        Text(current).tag(current)
                                    }
                                    ForEach(field.chars, id: \.self) { option in
                                        Text(option).tag(option)
                                    }
                                }
                                .pickerStyle(.menu)
                                .disabled(isExecuting)
                            } else if field.isPassword {
                                SecureField(field.name, text: binding(for: field.name))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            } else {
                                TextField(field.name, text: binding(for: field.name))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                        }
                    } header: {
                        Text("账号 / 鉴权字段")
                    } footer: {
                        Text("所有账号凭据仅保存在本机系统钥匙串中，导出分享语音包时会自动剔除。")
                    }
                } else if let webLoginURL {
                    Section("网页登录入口") {
                        Text(webLoginURL.absoluteString)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Link("在系统浏览器中打开登录页", destination: webLoginURL)
                    }
                } else if let loginScript = rule?.loginUrl, !loginScript.isEmpty {
                    Section("脚本鉴权") {
                        Text("该规则使用内置登录脚本获取鉴权 Token，无需填写表单字段。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("立即执行登录脚本") {
                            submitLogin()
                        }
                    }
                }

                if let feedbackMessage {
                    Section {
                        Text(feedbackMessage)
                            .font(.footnote)
                            .foregroundStyle(isError ? .red : .green)
                    }
                }

                Section {
                    Button {
                        submitLogin()
                    } label: {
                        if isExecuting {
                            HStack {
                                ProgressView()
                                Text("正在验证并保存…")
                            }
                        } else {
                            Text("保存并执行登录")
                        }
                    }
                    .disabled(isExecuting)

                    Button("清除已保存凭据", role: .destructive) {
                        clearSavedCredentials()
                    }
                    .disabled(isExecuting)
                }
            }
            .navigationTitle("语音包登录配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear { loadExistingLoginInfo() }
        }
        .navigationViewStyle(.stack)
    }

    private func binding(for fieldName: String) -> Binding<String> {
        Binding(
            get: { fieldValues[fieldName] ?? "" },
            set: { fieldValues[fieldName] = $0 }
        )
    }

    private func loadExistingLoginInfo() {
        var values: [String: String] = [:]
        let raw = profile.loadCredential("loginInfo")
        if !raw.isEmpty,
           let data = raw.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            values = dict
        }
        // Unsaved fields fall back to the loginUi `default` (for select /
        // toggle rows, the first candidate), matching the book-source sheet.
        for field in fields where !field.isButton {
            if values[field.name] == nil {
                if let fallback = field.defaultValue, !fallback.isEmpty {
                    values[field.name] = fallback
                } else if field.isSelect, let first = field.chars.first {
                    values[field.name] = first
                }
            }
        }
        fieldValues = values
    }

    private func selectionBinding(for field: LegadoLoginUIField) -> Binding<String> {
        Binding(
            get: { fieldValues[field.name] ?? field.defaultValue ?? field.chars.first ?? "" },
            set: { newValue in
                let previousValue = fieldValues[field.name] ?? field.defaultValue ?? field.chars.first ?? ""
                fieldValues[field.name] = newValue
                guard newValue != previousValue,
                      let action = field.action?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !action.isEmpty else {
                    return
                }
                runFieldAction(field, triggeredBySelection: true)
            }
        )
    }

    /// Custom buttons and select/toggle linkage run their own `action`
    /// (Android `handleButtonClick`); only a button without an action
    /// falls back to submitting the login form.
    private func runFieldAction(_ field: LegadoLoginUIField, triggeredBySelection: Bool = false) {
        guard let action = field.action?.trimmingCharacters(in: .whitespacesAndNewlines),
              !action.isEmpty else {
            if !triggeredBySelection {
                submitLogin()
            }
            return
        }
        isExecuting = true
        feedbackMessage = nil
        isError = false

        let capturedProfile = profile
        let values = fieldValues
        Task {
            do {
                let provider = HTTPTTSProvider(profile: capturedProfile)
                let url = try await provider.executeLoginButtonActionAsync(
                    formValues: values,
                    action: action
                )
                await MainActor.run {
                    isExecuting = false
                    isError = false
                    if let url {
                        feedbackMessage = String(localized: "已打开链接：\(url.absoluteString)")
                        #if canImport(UIKit)
                        UIApplication.shared.open(url)
                        #endif
                    } else if !triggeredBySelection {
                        feedbackMessage = String(localized: "操作已执行。")
                    }
                }
            } catch {
                await MainActor.run {
                    isExecuting = false
                    isError = true
                    feedbackMessage = error.localizedDescription
                }
            }
        }
    }

    private func submitLogin() {
        isExecuting = true
        feedbackMessage = nil
        isError = false

        let capturedProfile = profile
        let values = fieldValues
        Task {
            do {
                let provider = HTTPTTSProvider(profile: capturedProfile)
                try await provider.executeLoginAsync(formValues: values)
                await MainActor.run {
                    isExecuting = false
                    isError = false
                    feedbackMessage = String(localized: "登录信息已安全保存到钥匙串。")
                }
            } catch {
                await MainActor.run {
                    isExecuting = false
                    isError = true
                    feedbackMessage = error.localizedDescription
                }
            }
        }
    }

    private func clearSavedCredentials() {
        profile.deleteCredentials()
        fieldValues = [:]
        isError = false
        feedbackMessage = String(localized: "已清除该语音包的本地登录凭据与 Token。")
    }
}
