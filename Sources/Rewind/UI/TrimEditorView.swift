import AVKit
import Defaults
import SwiftUI

struct TrimEditorView: View {
	let clip: Clip
	@ObservedObject var appState: AppState
	@State private var draft: ClipDraft?
	@State private var compositionDuration = CMTime.zero

	@Default(.enabledUploadProviderIDs) private var enabledUploadProviderIDs
	@Default(.container) private var exportContainer
	@State private var playerView = AVPlayerView()
	@State private var isUploading = false
	@State private var uploadSuccess = false
	@State private var uploadFailed = false
	@State private var isTrimming = false
	@State private var showExportSheet = false
	@State private var isPreparing = false
	@State private var uploadTask: Task<Void, Never>?
	@State private var uploadProgress: Double = 0.0
	@State private var uploadErrorMessage: String?
	@State private var showProgressPopover = false
	@State private var shareMenuAnchor = ToolbarMenuAnchor()

	var body: some View {
		VStack {
			NativeVideoPlayerWrapper(playerView: playerView)
		}
		.toolbar {
			ToolbarItem {
				Button("Trim", systemImage: "timeline.selection") {
					if playerView.canBeginTrimming {
						playerView.beginTrimming { result in
							if result == .okButton {
								Task { @MainActor in
									saveTrimmedClip()
								}
							}
						}
					}
				}
				.labelStyle(.iconOnly)
				.help("Trim")
				.disabled(isTrimming || isPreparing)
			}
			if let draft, draft.audioRoles.contains(.desktop) {
				ToolbarItem {
					Button {
						toggleMute(.desktop)
					} label: {
						Image(systemName: draft.desktopMuted ? "speaker.slash" : "speaker.wave.2")
					}
					.help("Desktop Audio")
					.disabled(isPreparing)
				}
			}
			if let draft, draft.audioRoles.contains(.microphone) {
				ToolbarItem {
					Button {
						toggleMute(.microphone)
					} label: {
						Image(systemName: draft.microphoneMuted ? "mic.slash" : "mic")
					}
					.help("Microphone")
					.disabled(isPreparing)
				}
			}
			if clip.kind == .draft {
				ToolbarItem {
					Button("Export…", systemImage: "tray.and.arrow.up") {
						showExportSheet = true
					}
					.labelStyle(.iconOnly)
					.help("Export…")
					.disabled(draft == nil || isTrimming || isPreparing)
				}
			}
			ToolbarItem {
				if isPreparing && !isUploading {
					ProgressView()
						.controlSize(.small)
						.help("Preparing clip…")
				} else {
					Button("Share", systemImage: "square.and.arrow.up") {
						shareMenuAnchor.popUp(shareMenuItems)
					}
					.labelStyle(.iconOnly)
					.help("Share")
					.background(ToolbarMenuAnchorView(anchor: shareMenuAnchor))
					.disabled(isUploading || isTrimming)
					.popover(isPresented: $showProgressPopover, arrowEdge: .bottom) {
						VStack(spacing: 16) {
							if uploadSuccess {
								Image(systemName: "checkmark.circle.fill")
									.resizable()
									.frame(width: 32, height: 32)
									.foregroundStyle(.green)
								Text("Upload Successful!")
									.font(.headline)
								Text("Link copied to clipboard.")
									.font(.subheadline)
									.foregroundStyle(.secondary)
							} else if uploadFailed {
								Image(systemName: "exclamationmark.triangle.fill")
									.resizable()
									.frame(width: 32, height: 32)
									.foregroundStyle(.orange)
								Text("Oops! Upload failed.")
									.font(.headline)
								Text(uploadErrorMessage ?? "The clip couldn't be uploaded.")
									.font(.subheadline)
									.foregroundStyle(.secondary)
									.multilineTextAlignment(.center)
							} else if isPreparing {
								Text("Preparing clip…")
									.font(.headline)
								ProgressView()
									.progressViewStyle(.linear)
							} else {
								Text("Uploading...")
									.font(.headline)
								ProgressView(value: uploadProgress)
									.progressViewStyle(.linear)
								HStack {
									Text("\(Int(uploadProgress * 100))%")
										.font(.caption)
										.foregroundStyle(.secondary)
									Spacer()
									Button("Cancel") {
										uploadTask?.cancel()
									}
								}
							}
						}
						.padding()
						.frame(width: 250)
					}
				}
			}
		}
		.sheet(isPresented: $showExportSheet) {
			DraftExportSheet(
				clip: clip, container: exportContainer, appState: appState,
				playbackAsset: playerView.player?.currentItem?.asset)
		}
		.task(id: clip.kind) {
			playerView.showsSharingServiceButton = clip.kind == .file
			playerView.showsFullScreenToggleButton = true
			guard clip.kind == .draft else {
				draft = nil
				playerView.player = AVPlayer(url: clip.url)
				return
			}
			do {
				let loaded = try ClipDraft.load(from: clip.url)
				let (item, duration) = try await DraftPlayback.makePlayerItem(
					draft: loaded, folder: clip.url)
				guard !Task.isCancelled else { return }
				draft = loaded
				compositionDuration = duration
				playerView.player = AVPlayer(playerItem: item)
			} catch {
				guard !Task.isCancelled else { return }
				AppLog.error(.library, "Failed to load draft:", error)
				playerView.player = AVPlayer()
			}
		}
	}

	private func saveTrimmedClip() {
		guard let currentItem = playerView.player?.currentItem else { return }

		if clip.kind == .draft {
			guard var updated = draft else { return }
			guard updated.applyTrim(
				start: currentItem.reversePlaybackEndTime,
				end: currentItem.forwardPlaybackEndTime,
				compositionDuration: compositionDuration)
			else { return }
			isTrimming = true
			draft = updated
			Task { @MainActor in
				do {
					_ = try await appState.clipLibrary.updateDraft(clip, draft: updated)
				} catch {
					AppLog.error(.library, "Failed to save draft trim:", error)
				}
				isTrimming = false
			}
			return
		}

		let asset = currentItem.asset

		var start = currentItem.reversePlaybackEndTime
		var end = currentItem.forwardPlaybackEndTime

		isTrimming = true
		Task {
			if !start.isValid { start = .zero }
			if !end.isValid {
				end = (try? await asset.load(.duration)) ?? .zero
			}

			let timeRange = CMTimeRange(start: start, end: end)

			guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
				isTrimming = false
				return
			}

			let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(clip.url.pathExtension)

			exportSession.outputURL = tempURL
			exportSession.outputFileType = clip.url.pathExtension.lowercased() == "mp4" ? .mp4 : .mov
			exportSession.timeRange = timeRange

			await exportSession.export()
			if exportSession.status == .completed {
				do {
					try ClipFileReplacer.replace(at: clip.url, with: tempURL)
					// The clip was rewritten in place, so its cached first frame
					// is no longer the frame it starts on.
					ClipThumbnailCache.shared.invalidate(clipID: clip.id)
				} catch {
					try? FileManager.default.removeItem(at: tempURL)
					print("Error saving trimmed clip: \(error)")
				}
			}
			isTrimming = false
		}
	}

	private func toggleMute(_ role: ExportAudioMix.Role) {
		guard var updated = draft else { return }
		switch role {
		case .desktop: updated.desktopMuted.toggle()
		case .microphone: updated.microphoneMuted.toggle()
		}
		draft = updated
		if let item = playerView.player?.currentItem {
			let tracks = (item.asset as? AVComposition)?.tracks(withMediaType: .audio) ?? []
			item.audioMix = DraftPlayback.audioMix(for: updated, tracks: tracks)
		}
		Task { @MainActor in
			do {
				_ = try await appState.clipLibrary.updateDraft(clip, draft: updated)
			} catch {
				AppLog.error(.library, "Failed to save draft mute:", error)
			}
		}
	}

	private var shareMenuItems: [ToolbarMenuItem] {
		[
			ToolbarMenuItem(title: "Copy to clipboard") {
				withShareableFile(copyClipToPasteboard)
			},
			ToolbarMenuItem(title: "Show in Finder") {
				withShareableFile { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
			},
		]
			+ ClipUploadProvider.enabled(ids: enabledUploadProviderIDs).map { provider in
				ToolbarMenuItem(title: "Upload to \(provider.displayName)") {
					uploadClip(provider: provider)
				}
			}
	}

	private func withShareableFile(_ action: @escaping (URL) -> Void) {
		isPreparing = true
		Task { @MainActor in
			defer { isPreparing = false }
			do {
				action(try await appState.shareableFile(for: clip))
			} catch {
				AppLog.error(.library, "Failed to prepare clip:", error)
			}
		}
	}

	private func copyClipToPasteboard(_ url: URL) {
		NSPasteboard.general.clearContents()
		NSPasteboard.general.writeObjects([url as NSURL])
	}

	private func showUploadFailure(_ error: Error, provider: ClipUploadProvider) {
		isUploading = false
		uploadSuccess = false
		uploadErrorMessage = (error as? LocalizedError)?.errorDescription
		uploadFailed = true
		Task {
			try? await Task.sleep(nanoseconds: 5_000_000_000)
			uploadFailed = false
			uploadErrorMessage = nil
			showProgressPopover = false
		}
	}

	private func uploadClip(provider: ClipUploadProvider) {
		isUploading = true
		uploadSuccess = false
		uploadFailed = false
		uploadErrorMessage = nil
		showProgressPopover = true
		uploadProgress = 0.0

		uploadTask = Task { @MainActor in
			do {
				isPreparing = true
				let url: URL
				do {
					defer { isPreparing = false }
					url = try await appState.shareableFile(for: clip)
				}
				try Task.checkCancellation()
				let link = try await ClipUploader.shared.upload(clipAt: url, provider: provider) { fraction in
					Task { @MainActor in uploadProgress = fraction }
				}

				NSPasteboard.general.clearContents()
				NSPasteboard.general.setString(link.absoluteString, forType: .string)
				uploadSuccess = true
				try? await Task.sleep(nanoseconds: 2_500_000_000)
				uploadSuccess = false
				isUploading = false
				showProgressPopover = false
			} catch is CancellationError {
				isUploading = false
				showProgressPopover = false
			} catch {
				AppLog.error(.library, "Upload to \(provider.id) failed:", error)
				showUploadFailure(error, provider: provider)
			}
		}
	}
}

struct NativeVideoPlayerWrapper: NSViewRepresentable {
	let playerView: AVPlayerView

	func makeNSView(context _: Context) -> AVPlayerView {
		playerView
	}

	func updateNSView(_: AVPlayerView, context _: Context) {}
}
