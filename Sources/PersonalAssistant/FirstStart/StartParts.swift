import SwiftUI

struct StepHead: View {
    let step: String
    var body: some View {
        HStack(spacing: 9) {
            LedgerMark()
            Text("Personal Assistant").font(.controlStrong)
            Spacer()
            Text(step).font(.control).foregroundStyle(Theme.second)
        }
    }
}

/// The bar at the bottom of a start screen or sheet.
struct StartFoot<Buttons: View>: View {
    let note: String
    @ViewBuilder let buttons: Buttons
    var body: some View {
        VStack(spacing: 0) {
            Rule()
            HStack(spacing: 10) {
                Text(note).font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                buttons
            }.padding(.horizontal, 40).padding(.vertical, 14)
        }
    }
}
