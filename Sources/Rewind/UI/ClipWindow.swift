import SwiftUI

struct ClipWindow: View {
	@ObservedObject var appState: AppState
	let clipID: UUID

	var body: some View {
		if let clip = appState.clipLibrary.clips.first(where: { $0.id == clipID }) {
			TrimEditorView(clip: clip, appState: appState)
				.id(clip.id)
				.navigationTitle(clip.title)
		} else {
			Text("This clip was deleted.")
				.foregroundStyle(.secondary)
				.frame(maxWidth: .infinity, maxHeight: .infinity)
		}
	}
}
