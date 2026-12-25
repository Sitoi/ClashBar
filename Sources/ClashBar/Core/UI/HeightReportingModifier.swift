import SwiftUI

extension View {
    func reportHeight(_ onChange: @escaping (CGFloat) -> Void) -> some View {
        self.onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: onChange)
    }
}
