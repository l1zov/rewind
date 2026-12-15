import SwiftUI

struct SnippSetupSheet: View {
	let keySaved: Bool
	let onChange: (Bool) -> Void
	@Environment(\.dismiss) private var dismiss
	@State private var input = ""
	@State private var working = false
	@State private var confirmingRemoval = false
	@State private var error: String?

	private var key: String {
		input.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 18) {
			Text(keySaved ? "Manage Snipp API Key" : "Set Up Snipp.gg")
				.font(.title3.weight(.semibold))
				.accessibilityAddTraits(.isHeader)

			VStack(alignment: .leading, spacing: 12) {
				if keySaved {
					Text("Paste a new key from [Snipp settings](https://snipp.gg/settings/apps) to replace the saved key. Removing the key turns off Snipp.gg in Rewind.")
				} else {
					Text("Create an app in [Snipp settings](https://snipp.gg/settings/apps) and paste its API key below. Anyone with the link can view your unlisted clips.")
				}

				VStack(alignment: .leading, spacing: 5) {
					Text(keySaved ? "New API key" : "API key")
						.font(.caption)
						.foregroundStyle(.secondary)
					SecureField("Paste API key", text: $input)
						.textFieldStyle(.roundedBorder)
					Text("Rewind saves your key in Keychain on this Mac.")
						.font(.callout)
						.foregroundStyle(.secondary)
				}
			}

			if let error {
				Text(error)
					.font(.callout)
					.foregroundStyle(.red)
			}

			VStack(spacing: 12) {
				Divider()
				footer
			}
		}
		.padding(24)
		.frame(width: 424)
		.disabled(working)
		.interactiveDismissDisabled(working)
		.onChange(of: input) { error = nil }
	}

	private var footer: some View {
		HStack(spacing: 8) {
			if keySaved {
				Button("Remove Key…", role: .destructive) { confirmingRemoval = true }
					.confirmationDialog("Remove the key and disable Snipp.gg?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
						Button("Remove Key", role: .destructive) { updateKey(nil) }
					}
			}
			Spacer(minLength: 12)
			Button("Cancel") { dismiss() }
				.keyboardShortcut(.cancelAction)
			Button(keySaved ? "Replace Key" : "Save and Enable") { updateKey(key) }
				.keyboardShortcut(.defaultAction)
				.disabled(!SnippAPIKey.isValid(key))
		}
		.frame(minHeight: 34)
	}

	private func updateKey(_ value: String?) {
		working = true
		Task {
			defer { working = false }
			do {
				if let value {
					try await SnippAPIKey.save(value)
				} else {
					try await SnippAPIKey.remove()
				}
				onChange(value != nil)
				dismiss()
			} catch {
				self.error = error.localizedDescription
			}
		}
	}
}
