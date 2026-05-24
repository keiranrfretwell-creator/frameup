import SwiftUI

@main
struct FrameUpApp: App {
    var body: some Scene {
        WindowGroup {
            CameraView()
                .preferredColorScheme(.dark)
                .statusBarHidden()
        }
    }
}
