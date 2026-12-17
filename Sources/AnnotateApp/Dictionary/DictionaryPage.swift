import AnnotateCore
import SwiftUI

/// The page "Dictionary".
struct DictionaryPage: View {
    let model: DictionaryModel
    let state: SessionsState

    var body: some View {
        VStack(spacing: 0) {
            HeaderRow(line: false) { WindowButtonsSpace(); Spacer() }
            PageTitle("Dictionary", detail: "The words of your meetings.")
            Spacer()
        }
        .fills()
        .background(Palette.ground, ignoresSafeAreaEdges: [])
    }
}
