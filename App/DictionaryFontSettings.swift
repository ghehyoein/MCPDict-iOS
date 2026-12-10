import SwiftUI
import CoreText
import UniformTypeIdentifiers

enum DictionaryFonts {
    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DictionaryFonts", isDirectory: true)
    }
    static func registerSaved() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in urls { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
    }
    static func install(_ source: URL) throws -> String {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(source as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first, let name = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String,
              !name.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        if UIFont(name: name, size: 17) != nil { return name }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(source.pathExtension)
        try fm.copyItem(at: source, to: path)
        var error: Unmanaged<CFError>?
        guard CTFontManagerRegisterFontsForURL(path as CFURL, .process, &error) else {
            try? fm.removeItem(at: path)
            if let error { throw error.takeRetainedValue() as Error }
            throw CocoaError(.fileReadCorruptFile)
        }
        return name
    }
}

struct DictionaryFontSettings: View {
    @AppStorage("readingFont") private var name = ""
    @State private var picking = false
    @State private var importing = false
    @State private var error: String?
    var body: some View {
        Form {
            LabeledContent(ui("選擇字體"), value: name.isEmpty ? ui("默認") : name)
            SystemText("廣韻　𠀀　ɕiŋ˥˧")
            Button(ui("選擇字體")) { picking = true }
            Button(ui("匯入字體")) { importing = true }
            Button(ui("恢復默認")) { name = "" }
        }.navigationTitle(ui("選擇字體")).navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $picking) { InstalledFontPicker { selected in
            if let selected { name = selected }; picking = false
        } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.font]) { result in
            do { name = try DictionaryFonts.install(result.get()) } catch { self.error = error.localizedDescription }
        }
        .alert(ui("提示"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(ui("好")) {}
        } message: { Text(error ?? "") }
    }
}

private struct InstalledFontPicker: UIViewControllerRepresentable {
    let completion: (String?) -> Void
    final class Coordinator: NSObject, UIFontPickerViewControllerDelegate {
        let completion: (String?) -> Void
        init(_ completion: @escaping (String?) -> Void) { self.completion = completion }
        func fontPickerViewControllerDidPickFont(_ viewController: UIFontPickerViewController) {
            completion(viewController.selectedFontDescriptor?.postscriptName)
        }
        func fontPickerViewControllerDidCancel(_ viewController: UIFontPickerViewController) { completion(nil) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> UIFontPickerViewController {
        let configuration = UIFontPickerViewController.Configuration()
        configuration.includeFaces = true
        let picker = UIFontPickerViewController(configuration: configuration); picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ view: UIFontPickerViewController, context: Context) {}
}
