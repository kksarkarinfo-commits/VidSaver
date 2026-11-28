//
//  VidSaver
//  Copyright © 2026 KKsarkar. All rights reserved.
//

import SwiftUI

@main
struct VidSaverApp: App {
    @StateObject private var store = DownloadStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                #if os(macOS)
                .frame(minWidth: 480, minHeight: 680)
                #endif
        }
        #if os(macOS)
        .windowResizability(.contentMinSize)
        #endif
    }
}
