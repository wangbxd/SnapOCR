import SwiftUI
import UIKit

struct ContentView: View {
    @State private var selectedImage: UIImage?
    @State private var recognizedText: String = ""
    @State private var isRecognizing: Bool = false
    @State private var showImagePicker: Bool = false
    @State private var pickerSourceType: UIImagePickerController.SourceType = .photoLibrary
    @State private var errorMessage: String?
    @State private var showCopyToast: Bool = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                imagePreviewSection
                actionButtonsSection
                resultSection
            }
            .padding()
            .navigationTitle("拍照识字")
            .toolbar {
                if selectedImage != nil || !recognizedText.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清空") {
                            selectedImage = nil
                            recognizedText = ""
                        }
                    }
                }
            }
            .sheet(isPresented: $showImagePicker) {
                ImagePicker(sourceType: pickerSourceType, selectedImage: $selectedImage)
                    .ignoresSafeArea()
            }
            .onChange(of: selectedImage) { newImage in
                guard let image = newImage else { return }
                runOCR(on: image)
            }
            .alert("提示", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .overlay(alignment: .bottom) {
                if showCopyToast {
                    Text("已复制到剪贴板")
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 24)
                        .transition(.opacity)
                }
            }
        }
    }

    private var imagePreviewSection: some View {
        Group {
            if let image = selectedImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(radius: 2)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.viewfinder")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                    Text("拍照或选择图片以识别文字")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 180)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var actionButtonsSection: some View {
        HStack(spacing: 12) {
            Button {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    pickerSourceType = .camera
                    showImagePicker = true
                } else {
                    errorMessage = "当前设备不支持相机（模拟器请使用“从相册选择”）。"
                }
            } label: {
                Label("拍照识别", systemImage: "camera")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Button {
                pickerSourceType = .photoLibrary
                showImagePicker = true
            } label: {
                Label("从相册选择", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
    }

    private var resultSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("识别结果")
                    .font(.headline)
                Spacer()
                if !recognizedText.isEmpty {
                    Button {
                        UIPasteboard.general.string = recognizedText
                        withAnimation {
                            showCopyToast = true
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            withAnimation {
                                showCopyToast = false
                            }
                        }
                    } label: {
                        Label("复制文字", systemImage: "doc.on.doc")
                            .font(.subheadline)
                    }
                }
            }

            if isRecognizing {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("正在识别文字...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                TextEditor(text: $recognizedText)
                    .padding(8)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color(.separator), lineWidth: 0.5)
                    )
            }
        }
    }

    private func runOCR(on image: UIImage) {
        isRecognizing = true
        recognizedText = ""

        Task {
            do {
                let text = try await TextRecognizer.recognizeText(from: image)
                await MainActor.run {
                    recognizedText = text
                    isRecognizing = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isRecognizing = false
                }
            }
        }
    }
}

#Preview {
    ContentView()
}
