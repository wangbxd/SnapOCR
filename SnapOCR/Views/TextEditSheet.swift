import SwiftUI
import UIKit

struct TextEditSheet: View {
    let block: RecognizedTextBlock
    let activeProvider: AIProviderKind
    let onApply: (String, TextReplacementStyle, ImageEditEngineMode) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var newText: String
    @State private var engineMode: ImageEditEngineMode = .local
    @State private var fontSizeScale: Double = 1.0
    @State private var fontWeight: ReplacementFontWeight = .regular
    @State private var useCustomColor: Bool = false
    @State private var pickedColor: Color = .black
    @State private var offsetX: Double = 0.0
    @State private var offsetY: Double = 0.0

    init(
        block: RecognizedTextBlock,
        activeProvider: AIProviderKind,
        onApply: @escaping (String, TextReplacementStyle, ImageEditEngineMode) -> Void
    ) {
        self.block = block
        self.activeProvider = activeProvider
        self.onApply = onApply
        _newText = State(initialValue: block.currentText)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("文字替换") {
                    LabeledContent("原文字") {
                        Text(block.originalText)
                            .foregroundStyle(.secondary)
                    }
                    TextField("输入要替换的新文字", text: $newText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Picker("修图引擎", selection: $engineMode) {
                        ForEach(ImageEditEngineMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if engineMode == .local {
                        Text("纯本地离线处理：自动采样背景擦除原字、自动匹配原字颜色与字号，速度快、零费用。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("使用当前 AI 服务商（\(activeProvider.displayName)）进行云端局部重绘，适合复杂背景与真实光影。")
                            .font(.caption)
                            .foregroundStyle(activeProvider.supportsImageEditing ? Color.secondary : Color.orange)
                    }
                } header: {
                    Text("修图方式")
                }

                if engineMode == .local {
                    Section("样式微调（可选）") {
                        VStack(alignment: .leading) {
                            HStack {
                                Text("字号缩放")
                                Spacer()
                                Text("\(Int(fontSizeScale * 100))%")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $fontSizeScale, in: 0.6...1.6, step: 0.05)
                        }

                        Picker("字体粗细", selection: $fontWeight) {
                            ForEach(ReplacementFontWeight.allCases) { weight in
                                Text(weight.rawValue).tag(weight)
                            }
                        }

                        Toggle("自定义文字颜色", isOn: $useCustomColor)
                        if useCustomColor {
                            ColorPicker("选择颜色", selection: $pickedColor, supportsOpacity: false)
                        }

                        VStack(alignment: .leading) {
                            HStack {
                                Text("水平微调")
                                Spacer()
                                Text(String(format: "%.0f%%", offsetX * 100))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $offsetX, in: -0.4...0.4, step: 0.02)
                        }

                        VStack(alignment: .leading) {
                            HStack {
                                Text("垂直微调")
                                Spacer()
                                Text(String(format: "%.0f%%", offsetY * 100))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $offsetY, in: -0.4...0.4, step: 0.02)
                        }
                    }
                }
            }
            .navigationTitle("原位改字")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用修改") {
                        let style = TextReplacementStyle(
                            fontSizeScale: CGFloat(fontSizeScale),
                            fontWeight: fontWeight,
                            customColor: useCustomColor ? UIColor(pickedColor) : nil,
                            offsetX: CGFloat(offsetX),
                            offsetY: CGFloat(offsetY)
                        )
                        onApply(newText, style, engineMode)
                        dismiss()
                    }
                    .disabled(newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
