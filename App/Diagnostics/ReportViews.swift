import SwiftUI
import UIKit

/// Makes the report and opens the share sheet. Works in a list as well as on its own.
struct SendReportButton: View {
    let report: ReportModel
    /// nil = as the button style says.
    var colour: Color?
    @State private var sharing = ReportSharing()

    var body: some View {
        Button { sharing.start(report) } label: {
            let label = Label(sharing.isWorking ? "Making the report…" : "Send report", systemImage: "square.and.arrow.up")
            if let colour { label.foregroundStyle(colour) } else { label }
        }
        .disabled(sharing.isWorking)
        .modifier(ReportSheet(sharing: sharing))
    }
}

/// Asks after a crash whether to make a report. Sits on the root view.
struct CrashReportOffer: ViewModifier {
    @Bindable var report: ReportModel
    @State private var sharing = ReportSharing()

    func body(content: Content) -> some View {
        content
            .alert("ProCam closed unexpectedly last time", isPresented: $report.offersReport) {
                Button("Make report") { sharing.start(report) }
                Button("Not now", role: .cancel) {}
            } message: {
                Text("A report shows what went wrong. It has no pictures, names or places, and only goes where you send it.")
            }
            .modifier(ReportSheet(sharing: sharing))
    }
}

/// Each place that shares a report has its own, because only the topmost screen can open a sheet.
@MainActor @Observable private final class ReportSharing {
    struct File: Identifiable {
        let url: URL
        var id: URL { url }
    }
    var file: File?
    var problem: String?
    private(set) var isWorking = false

    func start(_ report: ReportModel) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            do {
                file = File(url: try await report.export())
            } catch {
                Log.error(.app, "report not written", ["error": "\(error)"])
                problem = error.localizedDescription
            }
            isWorking = false
        }
    }
}

private struct ReportSheet: ViewModifier {
    @Bindable var sharing: ReportSharing

    func body(content: Content) -> some View {
        content
            .sheet(item: $sharing.file) { file in
                ShareSheet(url: file.url).ignoresSafeArea()
            }
            .alert("The report couldn’t be made", isPresented: Binding(get: { sharing.problem != nil },
                                                                       set: { if !$0 { sharing.problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(sharing.problem ?? "")
            }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
