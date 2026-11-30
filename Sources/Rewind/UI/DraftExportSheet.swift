import AVFoundation
import SwiftUI

struct DraftExportSheet: View {
	let clip: Clip
	let container: CaptureContainer
	let appState: AppState
	let revealInFinder: Bool
	let playbackAsset: AVAsset?

	@Environment(\.dismiss) private var dismiss
	@FocusState private var filenameIsFocused: Bool
	@State private var name: String
	@State private var sourceVideo: DraftExportEncoding.SourceVideo?
	@State private var includesAudio = false
	@State private var isLoadingSource = true
	@State private var smallerResolutions: [CaptureResolution] = []
	@State private var resolution: CaptureResolution?
	@State private var compression: DraftExportEncoding.Compression = .original
	@State private var isExporting = false
	@State private var errorMessage: String?

	init(clip: Clip, container: CaptureContainer, appState: AppState, revealInFinder: Bool, playbackAsset: AVAsset?) {
		self.clip = clip
		self.container = container
		self.appState = appState
		self.revealInFinder = revealInFinder
		self.playbackAsset = playbackAsset
		let formatter = DateFormatter()
		formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
		_name = State(initialValue: "Rewind \(formatter.string(from: clip.createdAt))")
	}

	private var encoding: DraftExportEncoding {
		DraftExportEncoding(resolution: resolution?.alignedSize, compression: compression)
	}

	private var estimatedByteCount: Int64? {
		guard let sourceVideo else { return nil }
		return encoding.estimatedByteCount(for: sourceVideo, duration: clip.duration, includesAudio: includesAudio)
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 18) {
			Text("Export Draft")
				.font(.title3.weight(.semibold))
				.accessibilityAddTraits(.isHeader)

			exportFields
				.defaultFocus($filenameIsFocused, true)
				.disabled(isExporting)

			if let errorMessage {
				Text(errorMessage)
					.font(.callout)
					.foregroundStyle(.red)
			}

			VStack(spacing: 12) {
				Divider()
				exportFooter
			}
		}
		.padding(24)
		.frame(width: 424)
		.interactiveDismissDisabled(isExporting)
		.task { await loadSource() }
		.onChange(of: encoding) { errorMessage = nil }
		.onChange(of: container) { errorMessage = nil }
		.onChange(of: name) { errorMessage = nil }
	}

	private var exportFields: some View {
		VStack(alignment: .leading, spacing: 12) {
			exportField("Filename") {
				HStack(spacing: 8) {
					TextField("Filename", text: $name)
						.textFieldStyle(.roundedBorder)
						.focused($filenameIsFocused)
					Text(".\(container.fileExtension)")
						.font(.callout)
						.foregroundStyle(.secondary)
				}
			}

			HStack(alignment: .top, spacing: 16) {
				exportField("Resolution") {
					Picker("Resolution", selection: $resolution) {
						if let sourceVideo {
							let width = Int(sourceVideo.size.width)
							let height = Int(sourceVideo.size.height)
							Text("Original (\(width, format: .number.grouping(.never)) × \(height, format: .number.grouping(.never)))")
								.tag(nil as CaptureResolution?)
						} else {
							Text("Original").tag(nil as CaptureResolution?)
						}
						ForEach(smallerResolutions) { option in
							Text(option.label).tag(Optional(option))
						}
					}
				}

				exportField("Compression") {
					Picker("Compression", selection: $compression) {
						ForEach(DraftExportEncoding.Compression.allCases, id: \.self) { option in
							Text(option.rawValue).tag(option)
						}
					}
				}
			}
		}
	}

	private func exportField<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
		VStack(alignment: .leading, spacing: 5) {
			Text(title)
				.font(.caption)
				.foregroundStyle(.secondary)
				.accessibilityHidden(true)
			content()
				.labelsHidden()
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}

	private var exportFooter: some View {
		HStack(spacing: 8) {
			if isExporting {
				ProgressView("Exporting…")
					.controlSize(.small)
			} else {
				VStack(alignment: .leading, spacing: 3) {
					Text("Estimated size")
						.font(.caption)
						.foregroundStyle(.secondary)
					if let estimatedByteCount {
						Text(estimatedByteCount.formatted(.byteCount(style: .file)))
							.font(.callout.weight(.semibold))
							.monospacedDigit()
					} else {
						Text(isLoadingSource ? "Estimating…" : "Unavailable")
							.font(.callout)
							.foregroundStyle(.secondary)
					}
				}
				.accessibilityElement(children: .combine)
			}

			Spacer(minLength: 12)

			Button("Cancel") { dismiss() }
				.keyboardShortcut(.cancelAction)
				.disabled(isExporting)
			Button("Export") {
				Task { await export() }
			}
			.keyboardShortcut(.defaultAction)
			.disabled(isExporting || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
		}
		.frame(minHeight: 34)
	}

	private func loadSource() async {
		defer { isLoadingSource = false }
		do {
			let asset: AVAsset
			if let playbackAsset {
				asset = playbackAsset
			} else {
				let draft = try ClipDraft.load(from: clip.url)
				let replay = try await ReplayComposition.build(segmentURLs: draft.segmentURLs(in: clip.url))
				asset = replay.composition
			}
			guard let track = try await asset.loadTracks(withMediaType: .video).first else { return }
			let video = try await DraftExportEncoding.SourceVideo.load(from: track)
			let audioTracks = try await asset.loadTracks(withMediaType: .audio)
			guard !Task.isCancelled else { return }
			includesAudio = !audioTracks.isEmpty
			smallerResolutions = Self.smallerResolutions(width: Int(video.size.width), height: Int(video.size.height))
			sourceVideo = video
		} catch {
			return
		}
	}

	private static func smallerResolutions(width: Int, height: Int) -> [CaptureResolution] {
		let shortEdge = min(width, height)
		let presets = [2160, 1440, 1080, 720, 480, 360].filter { $0 < shortEdge }
		let targetEdges = presets.isEmpty ? [shortEdge / 2] : presets
		return targetEdges.compactMap { edge in
			let scale = Double(edge) / Double(shortEdge)
			let targetWidth = Int(Double(width) * scale) & ~1
			let targetHeight = Int(Double(height) * scale) & ~1
			guard targetWidth >= 2, targetHeight >= 2 else { return nil }
			return CaptureResolution(
				id: "\(targetWidth)x\(targetHeight)", label: "\(targetWidth) × \(targetHeight)",
				width: targetWidth, height: targetHeight, isNative: false)
		}
	}

	private func export() async {
		guard !isExporting else { return }
		isExporting = true
		errorMessage = nil
		defer { isExporting = false }
		do {
			let exported = try await appState.exportDraft(
				clip, container: container, name: name, encoding: encoding)
			dismiss()
			if revealInFinder {
				NSWorkspace.shared.activateFileViewerSelecting([exported.url])
			}
		} catch {
			errorMessage = error.localizedDescription
		}
	}
}
