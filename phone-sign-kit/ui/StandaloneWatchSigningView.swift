#if os(iOS)
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct StandaloneWatchSigningLauncher: View {
    @State private var showing = false

    var body: some View {
        SwiftUI.Button("Подписать приложение для Watch") { showing = true }
            .sheet(isPresented: $showing) {
                StandaloneWatchSigningSheet { showing = false }.interactiveDismissDisabled()
            }
    }
}

private struct StandaloneWatchSigningSheet: UIViewControllerRepresentable {
    let close: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = StandaloneWatchSigningController()
        controller.onClose = close
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}

private final class StandaloneWatchSigningController: UIViewController, UIDocumentPickerDelegate {
    var onClose: (() -> Void)?
    private let workspace = FileManager.default.temporaryDirectory
        .appendingPathComponent("WatchSign-" + UUID().uuidString, isDirectory: true)
    private let udid = UITextField()
    private let fileName = UILabel()
    private let status = UILabel()
    private let choose = UIButton(type: .system)
    private let sign = UIButton(type: .system)
    private let save = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var selected: URL?
    private var signed: URL?
    private weak var exportPicker: UIDocumentPickerViewController?
    private var busy = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Подпись для Apple Watch"
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Закрыть", style: .plain,
                                                            target: self, action: #selector(close))

        let instructions = UILabel()
        instructions.text = "Выберите ZIP или IPA самостоятельного приложения watchOS. SideStore подпишет приложение и виджет для указанных часов. Готовый IPA можно сохранить в «Файлы»."
        let deviceLabel = UILabel()
        deviceLabel.text = "UDID ваших Apple Watch"
        for label in [instructions, deviceLabel, fileName, status] {
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
        }
        deviceLabel.font = .preferredFont(forTextStyle: .headline)
        udid.text = WatchSupportSettings.udid
        udid.accessibilityLabel = deviceLabel.text
        udid.placeholder = "Введите UDID часов"
        udid.borderStyle = .roundedRect
        udid.autocapitalizationType = .none
        udid.autocorrectionType = .no
        udid.spellCheckingType = .no
        udid.keyboardType = .asciiCapable
        udid.clearButtonMode = .whileEditing
        udid.font = .preferredFont(forTextStyle: .body)
        udid.adjustsFontForContentSizeCategory = true
        udid.addTarget(self, action: #selector(deviceChanged), for: .editingChanged)
        udid.addTarget(self, action: #selector(endEditing), for: .editingDidEndOnExit)
        configure(choose, "Выбрать ZIP или IPA…", #selector(selectArchive))
        configure(sign, "Подписать", #selector(signArchive))
        configure(save, "Сохранить IPA в «Файлы»…", #selector(exportArchive))
        spinner.hidesWhenStopped = true
        let stack = UIStackView(arrangedSubviews: [instructions, deviceLabel, udid, choose, fileName, sign, spinner, status, save])
        stack.axis = .vertical
        stack.spacing = 12
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
        updateControls()
    }

    private func configure(_ button: UIButton, _ text: String, _ action: Selector) {
        button.setTitle(text, for: .normal)
        button.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 0
        button.contentHorizontalAlignment = .leading
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func updateControls() {
        choose.isEnabled = !busy
        udid.isEnabled = !busy
        navigationItem.leftBarButtonItem?.isEnabled = !busy
        sign.isEnabled = !busy && selected != nil && !(udid.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        save.isHidden = signed == nil
        save.isEnabled = !busy
        fileName.isHidden = fileName.text == nil
        status.isHidden = (status.text ?? "").isEmpty
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    private func setBusy(_ value: Bool, _ message: String) {
        busy = value
        status.text = message
        updateControls()
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    @objc private func close() {
        guard !busy else { return }
        try? FileManager.default.removeItem(at: workspace)
        onClose?()
    }

    @objc private func endEditing() { view.endEditing(true) }

    @objc private func deviceChanged() {
        if signed != nil {
            signed = nil
            status.text = nil
        }
        updateControls()
    }

    @objc private func selectArchive() {
        view.endEditing(true)
        let ipa = UTType(filenameExtension: "ipa") ?? .data
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.zip, ipa], asCopy: false)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        if controller === exportPicker {
            setBusy(false, "Файл сохранён: " + url.lastPathComponent)
            return
        }
        let directory = workspace
        setBusy(true, "Чтение файла…")
        Task {
            do {
                let copy = try await Task.detached(priority: .userInitiated) {
                    try Self.copyDocument(url, to: directory)
                }.value
                if let selected { try? FileManager.default.removeItem(at: selected) }
                selected = copy
                signed = nil
                fileName.text = url.lastPathComponent
                setBusy(false, "Проверьте UDID часов и нажмите «Подписать».")
            } catch {
                setBusy(false, "Не удалось выбрать файл. " + error.localizedDescription)
            }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        if controller === exportPicker {
            setBusy(false, "Подписанный IPA готов. Можно снова выбрать папку для сохранения.")
        }
    }

    nonisolated private static func copyDocument(_ source: URL, to directory: URL) throws -> URL {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let destination = directory.appendingPathComponent(UUID().uuidString + ".zip")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var coordinationError: NSError?
        var readError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, let size = values.fileSize, (22...64 * 1024 * 1024).contains(size) else {
                    throw WatchArchiveError("Выберите ZIP или IPA размером до 64 МБ.")
                }
                try FileManager.default.copyItem(at: url, to: destination)
            } catch { readError = error }
        }
        if let error = readError ?? coordinationError {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return destination
    }

    @objc private func signArchive() {
        guard !busy, let selected, let device = udid.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !device.isEmpty else { return }
        view.endEditing(true)
        let job = workspace.appendingPathComponent("job", isDirectory: true)
        signed = nil
        setBusy(true, "Проверка и распаковка приложения…")
        Task {
            do {
                let app = try await Task.detached(priority: .userInitiated) {
                    if FileManager.default.fileExists(atPath: job.path) { try FileManager.default.removeItem(at: job) }
                    return try StandaloneWatchArchive.unpack(selected, in: job)
                }.value
                setBusy(true, "Получение профилей и подпись приложения и виджета…")
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    StandaloneWatchSigner.sign(appAt: app.appURL, watchUDID: device, presenting: self) { result in
                        continuation.resume(with: result)
                    }
                }
                setBusy(true, "Упаковка подписанного IPA…")
                signed = try await Task.detached(priority: .userInitiated) { try app.packageSignedApp() }.value
                setBusy(false, "Готово. Сохраните подписанный IPA в «Файлы».")
            } catch {
                try? FileManager.default.removeItem(at: job)
                setBusy(false, error.localizedDescription)
            }
        }
    }

    @objc private func exportArchive() {
        guard let signed, !busy else { return }
        let picker = UIDocumentPickerViewController(forExporting: [signed], asCopy: true)
        exportPicker = picker
        picker.delegate = self
        present(picker, animated: true)
    }
}
#endif
