//
//  VidSaver
//  Copyright © 2026 KKsarkar. All rights reserved.
//

import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct ContentView: View {
    @EnvironmentObject var store: DownloadStore
    @State private var showLog = false
    @State private var logoPulse = false

    private let green = Color(red: 0.12, green: 0.62, blue: 0.24)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                linkField
                Picker("", selection: $store.kind) {
                    Text(audioLabel == "MP3" ? "Video (MP4)" : "Video").tag(MediaKind.video)
                    Text("Audio (\(audioLabel))").tag(MediaKind.audio)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)

                HStack(spacing: 12) {
                    qualityMenu
                    Toggle("Auto download", isOn: $store.autoDownload)
                        .toggleStyle(.switch)
                        .tint(green)
                        .font(.footnote)
                        .fixedSize()
                }
                .controlSize(.small)

                downloadButton

                if store.busy || store.progress != nil {
                    if let p = store.progress {
                        ProgressView(value: p).tint(green)
                    } else if store.busy {
                        ProgressView().progressViewStyle(.linear).tint(green)
                    }
                }
                Text(store.status)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if store.loginSuggested {
                    Button { store.showLogin = true } label: {
                        Label("Instagram login — for restricted reels", systemImage: "person.crop.circle.badge.checkmark")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(green)
                }

                HStack(spacing: 16) {
                    if store.failed || !store.log.isEmpty {
                        Button("Show details") { showLog = true }.font(.footnote)
                    }
                    #if os(macOS)
                    if store.lastSaved != nil {
                        Button("Show in Finder") {
                            if let u = store.lastSaved { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                        }.font(.footnote)
                    }
                    Button("Open VidSaver folder") { NSWorkspace.shared.open(Saver.folder) }.font(.footnote)
                    Button("Update engine") { store.updateEngine() }.font(.footnote).disabled(store.busy)
                    #endif
                }

                Text(note)
                    .font(.caption)
                    .foregroundColor(.secondary)

                Divider().padding(.top, 12)
                footer
            }
            .padding(20)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showLog) { LogSheet(log: store.log) }
        .sheet(isPresented: $store.showLogin) { InstagramLoginView { ok in store.loginFinished(ok) } }
        .onOpenURL { store.open($0) }
    }

    private var audioLabel: String {
        #if os(macOS)
        return "MP3"
        #else
        return "M4A"
        #endif
    }

    private var note: String {
        #if os(macOS)
        return "Files are saved in Downloads › VidSaver. Only download videos you own or have permission to save."
        #else
        return "Videos go to Photos and to Files › On My iPhone › VidSaver. YouTube works in the Mac and Android versions. Only download videos you own or have permission to save."
        #endif
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image("AppLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("VidSaver").font(.title.bold())
                Text("YouTube · Facebook · Instagram · TikTok · Threads · X")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.top, 8)
    }

    private var linkField: some View {
        HStack(spacing: 8) {
            TextField("Paste video link", text: $store.link)
                .textFieldStyle(.roundedBorder)
                .font(.footnote)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .onSubmit { store.start() }
            PasteButton(payloadType: String.self) { strings in
                guard let text = strings.first else { return }
                DispatchQueue.main.async { store.pasted(text) }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.roundedRectangle)
            .controlSize(.small)
            // One tap clears the pasted link.
            Button { store.link = "" } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.link.isEmpty)
            .help("Clear link")
        }
    }

    private var qualityMenu: some View {
        Picker(store.kind == .video ? "Video quality" : "Audio quality", selection: $store.quality) {
            ForEach(store.qualityChoices) { c in Text(c.label).tag(c.value) }
        }
        .pickerStyle(.menu)
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.4)))
    }

    private var downloadButton: some View {
        Group {
            if store.busy {
                Button(role: .cancel) { store.cancel() } label: {
                    Label("Cancel", systemImage: "xmark")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
            } else {
                Button { store.start() } label: {
                    Label("Download", systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .tint(green)
            }
        }
        .controlSize(.regular)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image("CompanyLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 34)
                    .scaleEffect(logoPulse ? 1.12 : 1.0)
                    .rotationEffect(.degrees(logoPulse ? 5 : -5))
                    .shadow(color: Color.orange.opacity(logoPulse ? 0.55 : 0.1), radius: logoPulse ? 8 : 2)
                    .onAppear {
                        withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: true)) { logoPulse = true }
                    }
                Text("A product of KKsarkar").font(.subheadline.weight(.semibold))
            }
            Text("© \(String(Calendar.current.component(.year, from: Date()))) KKsarkar. All rights reserved.\nVidSaver v\(appVersion)")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(.bottom, 12)
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }
}

struct LogSheet: View {
    let log: String
    @Environment(\.dismiss) private var dismiss

    init(log: String) { self.log = log }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Error details").font(.headline)
                Spacer()
                Button("Copy") {
                    #if os(iOS)
                    UIPasteboard.general.string = log
                    #else
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log, forType: .string)
                    #endif
                }
                Button("Close") { dismiss() }
            }
            ScrollView {
                Text(log.isEmpty ? "—" : log)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 420)
        #endif
    }
}
