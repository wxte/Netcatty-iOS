import SwiftUI
import PhotosUI
import ImageIO

@MainActor @Observable private final class BackgroundStore {
    static let shared = BackgroundStore()
    var image: UIImage?
    private static var path: URL { URL.applicationSupportDirectory.appendingPathComponent("Background.jpg") }
    private init() { image = UIImage(contentsOfFile: Self.path.path) }

    func replace(_ data: Data?) async throws {
        let file = Self.path
        let prepared: Data? = try await Task.detached(priority: .userInitiated) {
            guard let data else {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                return nil
            }
            let options: [String: Any] = [kCGImageSourceThumbnailMaxPixelSize as String: 2048,
                           kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                           kCGImageSourceCreateThumbnailWithTransform as String: true]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let jpg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.88) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpg.write(to: file, options: [.atomic, .completeFileProtection])
            return jpg
        }.value
        image = prepared.flatMap { UIImage(data: $0) }
    }
}

struct PageBackground: View {
    @AppStorage("image.alpha") private var alpha = 0.12
    @AppStorage("image.position") private var position = 4
    @AppStorage("image.scope") private var scope = "terminal"
    let terminal: Bool
    var preview = false

    private var alignment: Alignment {
        let positions: [Alignment] = [.topLeading, .top, .topTrailing, .leading, .center, .trailing, .bottomLeading, .bottom, .bottomTrailing]
        return positions.indices.contains(position) ? positions[position] : .center
    }

    var body: some View {
        if let image = BackgroundStore.shared.image, preview || scope == "all" || (scope == "terminal" && terminal) {
            GeometryReader { size in
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: size.size.width, height: size.size.height, alignment: alignment)
                    .clipped().opacity(min(0.30, max(0.02, alpha)))
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct BackgroundSettings: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("image.alpha") private var alpha = 0.12
    @AppStorage("image.position") private var position = 4
    @AppStorage("image.scope") private var scope = "terminal"
    @State private var photo: PhotosPickerItem?
    @State private var busy = false
    @State private var failed = false
    var body: some View {
        Form {
            Section {
                Text(verbatim: "Netcatty\n~ $ echo hello\nhello")
                    .font(.body.monospaced()).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 170, alignment: .leading)
                    .background { PageBackground(terminal: true, preview: true) }
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("终端背景预览")
                PhotosPicker(selection: $photo, matching: .images) { Label("选择背景图片", systemImage: "photo") }
                if busy { ProgressView() }
                if BackgroundStore.shared.image != nil {
                    Button("移除本机背景", role: .destructive) { change(nil) }
                }
            } footer: { Text("图片只保存在本机。为保留文字对比度，最高不透明度为 30%。") }
            Section("显示范围") {
                if typeSize.isAccessibilitySize {
                    scopePicker.pickerStyle(.inline)
                } else {
                    ViewThatFits(in: .horizontal) {
                        scopePicker.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
                        scopePicker.pickerStyle(.menu)
                    }.frame(maxWidth: .infinity)
                }
                LabeledContent("不透明度", value: alpha.formatted(.percent.precision(.fractionLength(0))))
                Slider(value: $alpha, in: 0.02...0.3, step: 0.01)
                    .accessibilityLabel("背景不透明度")
                    .accessibilityValue(alpha.formatted(.percent.precision(.fractionLength(0))))
            }
            Section("图片对齐") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
                    ForEach(0..<9, id: \.self) { i in
                        Button {
                            position = i
                        } label: {
                            Image(systemName: position == i ? "circle.inset.filled" : "circle")
                                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.borderless)
                            .accessibilityLabel(["左上","上","右上","左","居中","右","左下","下","右下"][i])
                            .accessibilityAddTraits(position == i ? .isSelected : [])
                    }
                }
            }
        }
        .navigationTitle("背景图片").navigationBarTitleDisplayMode(.inline)
        .disabled(busy)
        .onChange(of: photo) { _, item in if let item { change(item) } }
        .alert("无法处理图片，请重试", isPresented: $failed) { Button("好") {} }
    }

    private var scopePicker: some View {
        Picker("范围", selection: $scope) {
            Text("仅终端").tag("terminal")
            Text("全部主页").tag("all")
            Text("关闭").tag("off")
        }
    }

    private func change(_ item: PhotosPickerItem?) {
        busy = true
        Task {
            defer { photo = nil; busy = false }
            do {
                if let item {
                    guard let data = try await item.loadTransferable(type: Data.self) else { failed = true; return }
                    try await BackgroundStore.shared.replace(data)
                } else { try await BackgroundStore.shared.replace(nil) }
            } catch { failed = true }
        }
    }
}
