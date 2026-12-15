import SwiftUI

/// The separate performance app reuses the normal App implementation.
@main
@MainActor
struct PerformanceAppMain {
    static func main() {
        MainThreadDisplayProbe.install()
        HarklightApp.main()
    }
}
