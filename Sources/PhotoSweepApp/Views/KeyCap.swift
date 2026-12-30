import SwiftUI

struct KeyCap: View {
    let text: String
    var subtle: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: subtle ? 10 : 10.5, weight: .bold, design: .monospaced))
            .foregroundStyle(subtle ? Darkroom.textSecondary : Darkroom.textPrimary)
            .padding(.horizontal, text.count > 1 ? 5 : 4.5)
            .padding(.vertical, subtle ? 1.5 : 2)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(subtle ? Color.white.opacity(0.06) : Color.white.opacity(0.13))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(subtle ? Darkroom.border : Darkroom.borderStrong, lineWidth: 0.75)
            )
    }
}
