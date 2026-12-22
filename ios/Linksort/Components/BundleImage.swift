import SwiftUI

/// Resolves an image from the asset catalog, falling back to a loose file in the
/// bundle (used by the simulator smoke-test build, which has no compiled catalog).
struct BundleImage: View {
    let name: String

    var body: some View {
        if let ui = UIImage(named: name) {
            Image(uiImage: ui).resizable()
        } else {
            Image(name).resizable()
        }
    }
}
