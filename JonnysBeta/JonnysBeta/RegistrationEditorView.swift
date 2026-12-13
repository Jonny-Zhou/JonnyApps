import SwiftUI

struct RegistrationEditorView: View {
    @EnvironmentObject private var store: RegistrationStore
    @Environment(\.dismiss) private var dismiss

    var existing: Registration?

    @State private var appName: String
    @State private var bundleID: String
    @State private var extensionCount: Int
    @State private var registeredAt: Date
    @State private var note: String

    init(existing: Registration?) {
        self.existing = existing
        _appName = State(initialValue: existing?.appName ?? "")
        _bundleID = State(initialValue: existing?.bundleID ?? "")
        _extensionCount = State(initialValue: existing?.extensionCount ?? 0)
        _registeredAt = State(initialValue: existing?.registeredAt ?? Date())
        _note = State(initialValue: existing?.note ?? "")
    }

    private var isValid: Bool {
        !appName.trimmingCharacters(in: .whitespaces).isEmpty
            && !bundleID.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("应用") {
                    TextField("应用名称", text: $appName)
                    TextField("Bundle ID", text: $bundleID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section("App ID 占用") {
                    Stepper("扩展数量：\(extensionCount)", value: $extensionCount, in: 0...20)
                    HStack {
                        Text("共占用")
                        Spacer()
                        Text("\(1 + extensionCount) 个")
                            .fontWeight(.semibold)
                    }
                    Text("主 App 占 1 个，每个扩展再占 1 个。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("注册时间") {
                    DatePicker("注册于", selection: $registeredAt, displayedComponents: [.date, .hourAndMinute])
                    HStack {
                        Text("到期释放")
                        Spacer()
                        Text(Format.dateTime(registeredAt.addingTimeInterval(7 * 24 * 3600)))
                            .fontWeight(.semibold)
                    }
                }
                Section("备注") {
                    TextField("可选", text: $note)
                }
                if existing != nil {
                    Section {
                        Button("删除这条记录", role: .destructive) {
                            if let existing { store.delete(existing) }
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "添加记录" : "编辑记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!isValid)
                }
            }
        }
    }

    private func save() {
        let registration = Registration(
            id: existing?.id ?? UUID(),
            appName: appName.trimmingCharacters(in: .whitespaces),
            bundleID: bundleID.trimmingCharacters(in: .whitespaces),
            extensionCount: extensionCount,
            registeredAt: registeredAt,
            note: note.trimmingCharacters(in: .whitespaces)
        )
        if existing == nil {
            store.add(registration)
        } else {
            store.update(registration)
        }
        dismiss()
    }
}
