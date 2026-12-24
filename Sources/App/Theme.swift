import SwiftUI

enum Theme {
    static let purple = Color(red: 0.55, green: 0.36, blue: 0.96)
    static let cyan = Color(red: 0.13, green: 0.78, blue: 0.87)
    static let gradient = LinearGradient(colors: [purple, cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let background = LinearGradient(
        colors: [Color(red: 0.10, green: 0.07, blue: 0.22), Color(red: 0.03, green: 0.03, blue: 0.08)],
        startPoint: .top, endPoint: .bottom)
}

struct BigButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(.white)
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}
